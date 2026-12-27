import 'package:autolink/src/app.dart';
import 'package:autolink/src/controller.dart';
import 'package:autolink/src/outages.dart';
import 'package:autolink/src/profile.dart';
import 'package:autolink/src/replay.dart';
import 'package:autolink/src/website.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

import 'controller_test.dart' show MemoryStore, FakeNetwork, profile, healthy;
import 'website_recovery_test.dart'
    show FakeWebsite, FakeWifi, available, failed;

class _Desktop extends FakeWifi {
  final tips = <String>[];
  @override
  Future<void> updateTray(String status) async {
    tips.add(status);
  }
}

void main() {
  late DateTime now;
  late FakeWebsite web;
  late _Desktop d;
  late FakeNetwork net;
  setUp(() {
    now = DateTime(2026, 3, 1, 20);
    web = FakeWebsite();
    d = _Desktop();
    net = FakeNetwork()..view = healthy;
  });
  Future<LinkController> start([Profile settings = profile]) async {
    final c = LinkController(
      MemoryStore(settings),
      net,
      now: () => now,
      delay: (_) async {},
      poll: false,
      desktop: d,
      websiteProbe: web,
    );
    addTearDown(c.dispose);
    await c.initialize(checkOnLoad: false);
    return c;
  }

  test('replay caps memory, freezes selection and computes per-site response percentiles', () {
    final buffer = ReplayBuffer();
    for (int i = 0; i < 910; i++) {
      buffer.add(
        ProbeRound(
          now.add(Duration(seconds: i)),
          [
            WebsiteResult(WebsiteOutcome.success, Duration(milliseconds: i)),
            failed,
          ],
          null,
          MonitorMode.daily,
          false,
        ),
      );
    }
    final snapshot = buffer.snapshot();
    expect(snapshot.length, 900);
    expect(snapshot.first.at, now.add(const Duration(seconds: 10)));
    buffer.clear();
    expect(buffer.snapshot(), isEmpty);
    final view = ReplayWindow(snapshot, 100);
    expect(view.rounds.length, 100);
    expect(view.rate, '100.0%');
    expect(view.sites.first.percentile(95), 904);
    expect(view.sites.last.percentile(50), isNull);
    expect(view.report, contains('站点 2 · 可达 0 / 100'));
  });

  test(
    'ignores previous errors after sleep but preserves confirmed incidents',
    () async {
      final c = await start();
      await c.refreshWebsite();
      now = now.add(const Duration(minutes: 15));
      await c.refreshWebsite();
      expect(c.outageCount, 0);
      expect(c.websiteOutageConfirmed, false);
      await c.refreshWebsite();
      now = now.add(const Duration(hours: 1));
      await c.refreshWebsite();
      expect(c.outageCount, 1);
      expect(c.websiteOutageConfirmed, true);
      web.respond = (_) => available;
      await c.refreshWebsite();
      final event = c.outagesIn(const OutageRange()).single;
      final after = NetworkOutage.fromJson(event.toJson());
      expect(after.mode, MonitorMode.daily);
      expect(after.automatic, true);
      expect(after.failures, List.filled(3, WebsiteOutcome.timeout));
      expect(after.duration, const Duration(hours: 1));
      expect(after.toJson().toString(), isNot(contains('baidu')));
      expect(
        NetworkOutage.fromJson({'detectedAt': now.toIso8601String()}).failures,
        isEmpty,
      );
    },
  );

  test(
    'replacing probe targets drops previous samples and does not leak hosts',
    () async {
      final c = await start();
      web.respond = (_) => available;
      await c.refreshWebsite();
      expect(c.replay().length, 1);
      await c.save(
        profile.copyWith(
          websites: const [
            'https://private.example/lab',
            'https://school.test/',
          ],
        ),
      );
      expect(c.replay(), isEmpty);
      await c.refreshWebsite();
      final view = ReplayWindow(c.replay(), 30);
      expect(view.sites, hasLength(2));
      for (final private in [
        'private',
        'school',
        'lab',
        'backup',
        '10.2.3.1',
        'Campus',
      ]) {
        expect(view.report, isNot(contains(private)));
      }
    },
  );

  test(
    'timed pause survives restart, keeps monitoring and recovers on expiry',
    () async {
      final c = await start();
      expect(await c.pauseRecovery(const Duration(minutes: 15)), isTrue);
      final next = await start(Profile.decode(c.profile.encode()));
      expect(next.automaticEnabled, false);
      await next.monitorWebsite();
      await next.monitorWebsite();
      expect(next.outageCount, 1);
      expect(d.disconnects, 0);
      now = now.add(const Duration(minutes: 15));
      expect(next.automaticEnabled, true);
      await next.monitorWebsite();
      expect(d.disconnects, 1);
    },
  );

  test('explicit logout cancels any scheduled resume', () async {
    final c = await start();
    await c.pauseRecovery(const Duration(minutes: 15));
    await Future<void>.delayed(Duration.zero);
    expect((await c.logoutCurrent()).ok, true);
    expect(c.profile.pauseUntilMs, 0);
    now = now.add(const Duration(hours: 4));
    await c.monitorWebsite();
    await c.monitorWebsite();
    expect(c.automaticEnabled, false);
    expect(d.disconnects, 0);
    expect(net.attempts, isEmpty);
  });

  test(
    'tray is deduplicated and includes no identifying information',
    () async {
      final c = await start();
      web.respond = (_) => available;
      await c.refreshWebsite();
      final n = d.tips.length;
      await c.refreshWebsite();
      expect(d.tips.length, n);
      expect(d.tips.last, contains('3/3'));
      web.respond = (_) => failed;
      await c.refreshWebsite();
      expect(d.tips.last, contains('复核'));
      await c.refreshWebsite();
      expect(d.tips.last, contains('中断'));
      expect(d.tips.join(), isNot(contains('backup')));
    },
  );

  testWidgets(
    'shortcut search jumps to a settings section and filters by keyboard',
    (t) async {
      final c = await start();
      await t.pumpWidget(AutoLinkApp(controller: c, desktop: d));
      await t.pumpAndSettle();
      await t.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
      await t.sendKeyEvent(LogicalKeyboardKey.keyK);
      await t.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
      await t.pumpAndSettle();
      await t.enterText(find.byType(TextField), '灵动岛');
      await t.pump();
      await t.testTextInput.receiveAction(TextInputAction.done);
      await t.pumpAndSettle();
      expect(find.text('灵动岛').hitTestable(), findsOneWidget);
      await t.tap(find.byTooltip('快捷搜索  Ctrl+K'));
      await t.pumpAndSettle();
      await t.enterText(find.byType(TextField), '灵动岛');
      await t.pumpAndSettle();
      await t.sendKeyEvent(LogicalKeyboardKey.arrowDown);
      await t.pumpAndSettle();
      await t.testTextInput.receiveAction(TextInputAction.done);
      await t.pumpAndSettle();
      expect(find.text('灵动岛外观'), findsOneWidget);
    },
  );

  testWidgets(
    'small dashboard masks details, replays inaccessible probes and scrubs',
    (t) async {
      t.view.devicePixelRatio = 1;
      t.view.physicalSize = const Size(620, 450);
      addTearDown(t.view.resetDevicePixelRatio);
      addTearDown(t.view.resetPhysicalSize);
      final c = await start();
      await c.check();
      await c.refreshWebsite();
      now = now.add(const Duration(seconds: 1));
      web.respond = (_) => available;
      await c.refreshWebsite();
      await t.pumpWidget(AutoLinkApp(controller: c, desktop: d));
      await t.pumpAndSettle();
      expect(find.text('backup'), findsOneWidget);
      await t.tap(find.byTooltip('隐藏总览敏感信息'));
      await t.pumpAndSettle();
      expect(find.text('backup'), findsNothing);
      expect(find.textContaining('Campus'), findsNothing);
      expect(find.textContaining('10.2.3.1'), findsNothing);
      expect(find.text('www.baidu.com'), findsNothing);
      await t.ensureVisible(find.text('站点 2'));
      await t.tap(find.text('站点 2'));
      await t.pumpAndSettle();
      expect(
        find.descendant(of: find.byType(Dialog), matching: find.text('站点 2')),
        findsNWidgets(2),
      );
      expect(find.text('www.163.com'), findsNothing);
      await t.tap(find.text('上次失败'));
      await t.pumpAndSettle();
      expect(find.text('等待复核'), findsOneWidget);
      final chart = find.byKey(const ValueKey('replay-chart'));
      await t.ensureVisible(chart);
      await t.pumpAndSettle();
      await t.tapAt(t.getTopRight(chart) + const Offset(-4, 10));
      await t.pumpAndSettle();
      expect(find.text('全部可达'), findsOneWidget);
      expect(t.takeException(), isNull);
    },
  );

  testWidgets('incident review jumps to the exact failed sample', (t) async {
    now = DateTime.now().subtract(const Duration(seconds: 4));
    final c = await start();
    await c.refreshWebsite();
    now = now.add(const Duration(seconds: 1));
    await c.refreshWebsite();
    now = now.add(const Duration(seconds: 1));
    web.respond = (_) => available;
    await c.refreshWebsite();
    await t.pumpWidget(AutoLinkApp(controller: c, desktop: d));
    await t.tap(find.text('异常统计'));
    await t.pumpAndSettle();
    await t.tap(find.text('全部'));
    await t.pumpAndSettle();
    await t.tap(find.textContaining('判定断网 ·'));
    await t.pumpAndSettle();
    expect(find.text('超时 × 3'), findsOneWidget);
    await t.tap(find.text('回放此刻'));
    await t.pumpAndSettle();
    expect(find.text('已判定断网'), findsOneWidget);
    expect(t.takeException(), isNull);
  });

  testWidgets(
    'dashboard timer can be started, cancelled and permanently disabled',
    (t) async {
      final c = await start();
      await t.pumpWidget(AutoLinkApp(controller: c, desktop: d));
      await t.pumpAndSettle();
      final timer = find.byTooltip('定时暂停自动恢复');
      await t.ensureVisible(timer);
      await t.tap(timer);
      await t.pumpAndSettle();
      await t.tap(find.text('暂停 15 分钟'));
      await t.pumpAndSettle();
      expect(c.automaticEnabled, isFalse);
      expect(find.text('暂停至 20:15:00'), findsOneWidget);
      await t.tap(find.byType(Switch));
      await t.pumpAndSettle();
      expect(c.automaticEnabled, isTrue);
      expect(c.profile.pauseUntilMs, 0);
      await t.tap(timer);
      await t.pumpAndSettle();
      await t.tap(find.text('暂停 1 小时'));
      await t.pumpAndSettle();
      await t.tap(timer);
      await t.pumpAndSettle();
      await t.tap(find.text('保持关闭'));
      await t.pumpAndSettle();
      expect(c.profile.autoConnect, isFalse);
      expect(c.profile.pauseUntilMs, 0);
    },
  );
}
