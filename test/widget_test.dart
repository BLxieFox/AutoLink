import 'dart:typed_data';

import 'package:autolink/src/app.dart';
import 'package:autolink/src/controller.dart';
import 'package:autolink/src/desktop.dart';
import 'package:autolink/src/outages.dart';
import 'package:autolink/src/profile.dart';
import 'package:autolink/src/srun.dart';
import 'package:autolink/src/steam.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'controller_test.dart' show MemoryStore, FakeNetwork, profile;
import 'outages_test.dart' show MemoryOutages;
import 'website_recovery_test.dart' show FakeWebsite, available;

class _TestGame extends SteamGame {
  const _TestGame(String id, String title) : super(id, title, '');
  @override
  Future<List<String>> executables() async => [
    'sample-win64.exe',
    'launcher.exe',
  ];
}

class _Desktop extends Desktop {
  @override
  Future<List<SteamGame>> steamGames() async => const [
    _TestGame('42', 'Ocean Trek'),
    _TestGame('123', 'Paper City'),
  ];
  IslandStyle? previewStyle;
  String? previewSample;
  @override
  Future<void> previewIslandStyle(IslandStyle style, String sample) async {
    previewStyle = style;
    previewSample = sample;
  }

  int previews = 0;
  @override
  Future<void> previewIsland() async {
    previews++;
  }

  Uri? openedPortal;
  @override
  Future<List<String>> runningExecutables() async => [
    'explorer.exe',
    'game-win64.exe',
  ];

  @override
  Future<String?> pickGame() async => r'C:\Test\GAME.EXE';

  @override
  Future<bool> startupEnabled() async => false;

  @override
  Future<void> openPortal(Uri uri) async => openedPortal = uri;
}

class _WifiDesktop extends _Desktop {
  final target = WifiConnection(
    'test-adapter',
    Uint8List.fromList('Campus Test'.codeUnits),
    'test-profile',
    97,
  );
  WifiConnection? connection;
  int disconnects = 0, connects = 0;
  @override
  Future<WifiConnection?> currentWifi({String? interfaceId}) async =>
      connection;
  @override
  Future<void> disconnectWifi(WifiConnection target) async {
    disconnects++;
    connection = null;
  }

  @override
  Future<void> connectWifi(WifiConnection target) async {
    connects++;
    connection = target;
  }
}

void main() {
  testWidgets(
    'left sidebar stays visible while scrolling and switching pages',
    (tester) async {
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final c = LinkController(
        MemoryStore(profile),
        FakeNetwork(),
        poll: false,
      );
      addTearDown(c.dispose);
      await c.initialize(checkOnLoad: false);
      await tester.pumpWidget(AutoLinkApp(controller: c, desktop: _Desktop()));
      final sidebar = find.byKey(const ValueKey('navigation-sidebar'));
      for (final size in [const Size(1160, 790), const Size(620, 450)]) {
        tester.view.physicalSize = size;
        await tester.pumpAndSettle();
        final rect = tester.getRect(sidebar);
        expect(rect.left, 0);
        expect(rect.width, 96);
        expect(rect.top, 0);
        expect(find.text("外观主题").hitTestable(), findsOneWidget);
        expect(rect.bottom, greaterThan(size.height - 20));
        await tester.tap(find.text('连接设置'));
        await tester.pumpAndSettle();
        await tester.drag(
          find.byType(SingleChildScrollView).first,
          const Offset(0, -650),
        );
        await tester.pumpAndSettle();
        expect(tester.getRect(sidebar), rect);
        expect(find.byType(Scrollbar), findsNothing);
        expect(find.byType(RawScrollbar), findsNothing);
        await tester.tap(find.text('连接总览'));
        await tester.pumpAndSettle();
        expect(find.text('实时连接监测'), findsOneWidget);
        expect(tester.takeException(), isNull);
      }
    },
  );

  testWidgets(
    'Steam search and executable selection save only checked process names',
    (tester) async {
      tester.view.physicalSize = const Size(1040, 780);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final c = LinkController(
        MemoryStore(profile),
        FakeNetwork(),
        poll: false,
      );
      addTearDown(c.dispose);
      await c.initialize(checkOnLoad: false);
      await tester.pumpWidget(AutoLinkApp(controller: c, desktop: _Desktop()));
      Future<void> tap(String text) async {
        await tester.tap(find.text(text));
        await tester.pumpAndSettle();
      }

      await tap('连接设置');
      await tap('从 Steam 选择');
      await tester.enterText(find.byType(TextField), 'OCEAN');
      await tester.pumpAndSettle();
      expect(find.text('Paper City'), findsNothing);
      await tap('Ocean Trek');
      await tap('sample-win64.exe');
      await tester.tap(find.byTooltip('返回游戏库'));
      await tester.pumpAndSettle();
      expect(find.text('OCEAN'), findsOneWidget);
      await tap('添加 1 个进程');
      expect(c.profile.modes.games, ['sample-win64.exe']);
      await tap('扫描运行中进程');
      await tap('Steam 游戏');
      await tester.enterText(find.byType(TextField), '123');
      await tester.pumpAndSettle();
      expect(find.text('Paper City'), findsOneWidget);
      expect(find.text('Ocean Trek'), findsNothing);
      await tap('取消');
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'island settings preview, customize text, toggle alerts independently',
    (tester) async {
      tester.view.physicalSize = const Size(635, 490);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final desktop = _Desktop();
      final c = LinkController(
        MemoryStore(profile),
        FakeNetwork(),
        poll: false,
      );
      addTearDown(c.dispose);
      await c.initialize(checkOnLoad: false);
      await tester.pumpWidget(AutoLinkApp(controller: c, desktop: desktop));
      await tester.pumpAndSettle();
      Future<void> tap(String label) async {
        final target = find.text(label).last;
        await tester.ensureVisible(target);
        await tester.pumpAndSettle();
        await tester.tap(target);
        await tester.pumpAndSettle();
      }

      await tap('连接设置');
      await tap('预览动效');
      expect(desktop.previews, 1);
      expect(c.profile.modes.island.pinned, false);
      await tap('常驻显示');
      await tap('文本');
      await tap('AutoLink');
      await tester.enterText(find.byType(TextFormField), '工作中');
      await tap('保存');
      await tap('CPU 利用率');
      await tap('内存利用率');
      await tap('断网预警');
      expect(c.profile.modes.island.alerts, true);
      expect(find.textContaining('语音播报'), findsNothing);
      await tap('断网预警');
      final config = c.profile.modes.island;
      expect(config.alerts, false);
      expect(config.pinned, true);
      expect(config.text, '工作中');
      expect(config.fields, containsAll(IslandField.values));
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'island style edits preview, cancel, save and reset without changing flags',
    (tester) async {
      tester.view.physicalSize = const Size(635, 490);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final desktop = _Desktop();
      final c = LinkController(
        MemoryStore(profile),
        FakeNetwork(),
        poll: false,
      );
      addTearDown(c.dispose);
      await c.initialize(checkOnLoad: false);
      await tester.pumpWidget(AutoLinkApp(controller: c, desktop: desktop));
      await tester.pumpAndSettle();
      Future<void> tap(String label) async {
        final target = find.text(label).last;
        await tester.ensureVisible(target);
        await tester.pumpAndSettle();
        await tester.tap(target);
        await tester.pumpAndSettle();
      }

      await tap('连接设置');
      await tap('模式切换提示');
      expect(c.profile.modes.island.modeAlerts, false);
      await tap('自定义外观');
      await tap('字体色');
      await tester.enterText(find.byType(TextField), '#553311');
      await tester.pumpAndSettle();
      await tap('确定');
      await tap('模式');
      await tap('屏幕预览');
      expect(desktop.previewStyle?.foreground, 0x553311);
      expect(desktop.previewSample, 'game');
      await tap('取消');
      expect(
        c.profile.modes.island.style.foreground,
        const IslandStyle().foreground,
      );
      tester.view.physicalSize = const Size(1120, 800);
      await tester.pumpAndSettle();
      await tap('自定义外观');
      await tap('加粗文字');
      await tap('尺寸与位置');
      await tap('右上');
      await tap('保存');
      final style = c.profile.modes.island.style;
      expect(style.bold, true);
      expect(style.x, 100);
      expect(style.y, 0);
      await tap('自定义外观');
      await tap('恢复默认');
      await tap('保存');
      expect(
        c.profile.modes.island.style.toJson(),
        const IslandStyle().toJson(),
      );
      expect(c.profile.modes.island.modeAlerts, false);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets('tray releases the dashboard and shows fresh status on restore', (
    tester,
  ) async {
    final desktop = _Desktop();
    final probe = FakeWebsite();
    final c = LinkController(
      MemoryStore(profile),
      FakeNetwork(),
      websiteProbe: probe,
      poll: false,
    );
    addTearDown(c.dispose);
    await c.initialize(checkOnLoad: false);
    await tester.pumpWidget(AutoLinkApp(controller: c, desktop: desktop));
    await tester.pumpAndSettle();
    expect(find.text('网站连通性'), findsOneWidget);
    desktop.visible.value = false;
    await tester.pumpAndSettle();
    expect(find.text('网站连通性'), findsNothing);
    probe.respond = (_) => available;
    await c.refreshWebsite();
    desktop.visible.value = true;
    await tester.pumpAndSettle();
    expect(find.text('3 / 3 个网站可达'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets(
    'home recovery switch persists and disabling it keeps monitoring',
    (tester) async {
      final store = MemoryStore(profile);
      final c = LinkController(
        store,
        FakeNetwork(),
        websiteProbe: FakeWebsite(),
        poll: false,
      );
      addTearDown(c.dispose);
      await c.initialize(checkOnLoad: false);
      await tester.pumpWidget(AutoLinkApp(controller: c, desktop: _Desktop()));
      await tester.pumpAndSettle();
      await tester.ensureVisible(find.byType(Switch));
      await tester.tap(find.byType(Switch));
      await tester.pumpAndSettle();
      expect(store.value.autoConnect, isFalse);
      await c.monitorWebsite();
      await c.monitorWebsite();
      await tester.pumpAndSettle();
      expect(find.text('公网连接中断'), findsOneWidget);
    },
  );

  testWidgets('dashboard remains responsive without backdrop filters', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(1280, 900);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final c = LinkController(MemoryStore(profile), FakeNetwork(), poll: false);
    addTearDown(c.dispose);
    await c.initialize(checkOnLoad: false);
    await tester.pumpWidget(AutoLinkApp(controller: c, desktop: _Desktop()));
    await tester.pumpAndSettle();
    expect(find.text('网站连通性'), findsOneWidget);
    expect(find.text('当前 Wi-Fi'), findsOneWidget);
    expect(find.text('实时连接监测'), findsOneWidget);
    expect(find.byType(BackdropFilter), findsNothing);
    expect(find.text('日常模式'), findsOneWidget);
    expect(tester.takeException(), isNull);

    tester.view.physicalSize = const Size(700, 760);
    await tester.pumpAndSettle();
    expect(find.text('网站连通性'), findsOneWidget);
    expect(find.text('当前 Wi-Fi'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });
  testWidgets(
    'selects a running game and shows only supported appearance options',
    (tester) async {
      tester.view.physicalSize = const Size(1160, 820);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final c = LinkController(
        MemoryStore(profile),
        FakeNetwork(),
        poll: false,
      );
      addTearDown(c.dispose);
      await c.initialize(checkOnLoad: false);
      await tester.pumpWidget(AutoLinkApp(controller: c, desktop: _Desktop()));
      await tester.pumpAndSettle();
      await tester.tap(find.text('连接设置'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('扫描运行中进程'));
      await tester.pumpAndSettle();
      await tester.enterText(find.byType(TextField), 'GAME');
      await tester.pumpAndSettle();
      expect(find.text('explorer.exe'), findsNothing);
      await tester.tap(find.text('game-win64.exe'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('添加 1 个进程'));
      await tester.pumpAndSettle();
      expect(c.profile.modes.games, ['game-win64.exe']);
      await tester.tap(find.text('外观主题'));
      await tester.pumpAndSettle();
      expect(find.text('液态玻璃'), findsNothing);
      expect(find.text('不透明度'), findsNothing);
      expect(find.text('背景壁纸'), findsOneWidget);
      expect(find.text('显示模式'), findsOneWidget);
      expect(find.byType(BackdropFilter), findsNothing);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets('adds games, switches mode and toggles motion', (tester) async {
    tester.view.physicalSize = const Size(1160, 820);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final c = LinkController(MemoryStore(profile), FakeNetwork(), poll: false);
    addTearDown(c.dispose);
    await c.initialize(checkOnLoad: false);
    await tester.pumpWidget(AutoLinkApp(controller: c, desktop: _Desktop()));
    await tester.pumpAndSettle();
    expect(find.text('日常模式'), findsOneWidget);
    Set<MonitorMode> selected() => tester
        .widget<SegmentedButton<MonitorMode>>(
          find.byType(SegmentedButton<MonitorMode>),
        )
        .selected;
    expect(selected(), {MonitorMode.daily});
    await tester.tap(find.text('游戏模式'));
    await tester.pumpAndSettle();
    expect(c.monitorMode, MonitorMode.game);
    expect(selected(), {MonitorMode.game});
    await tester.tap(find.text('连接设置'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('选择游戏 EXE'));
    await tester.pumpAndSettle();
    expect(c.profile.modes.games, ['game.exe']);
    expect(find.text('game.exe'), findsOneWidget);
    expect(find.byType(SegmentedButton<MonitorMode>), findsNothing);
    final overlay = find.text('流量悬浮窗');
    await tester.ensureVisible(overlay);
    await tester.tap(overlay);
    await tester.pumpAndSettle();
    expect(c.profile.modes.overlay, true);
    await tester.tap(find.text('外观主题'));
    await tester.pumpAndSettle();
    final motion = find.text('界面动效');
    await tester.ensureVisible(motion);
    await tester.tap(motion);
    await tester.pumpAndSettle();
    expect(c.profile.appearance.animations, false);
    expect(tester.takeException(), isNull);
  });

  testWidgets('queries outage count and details by local time range', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(1160, 820);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final c = LinkController(
      MemoryStore(profile),
      FakeNetwork(),
      poll: false,
      outageStore: MemoryOutages([
        NetworkOutage(DateTime(2026, 12, 11, 21)),
        NetworkOutage(
          DateTime(2026, 12, 11, 20),
          recoveredAt: DateTime(2026, 12, 11, 20, 0, 3),
        ),
        NetworkOutage(DateTime(2026, 12, 11, 19, 59)),
      ]),
    );
    addTearDown(c.dispose);
    await c.initialize(checkOnLoad: false);
    await tester.pumpWidget(AutoLinkApp(controller: c, desktop: _Desktop()));
    await tester.pumpAndSettle();
    expect(find.text('断网 3 次'), findsOneWidget);
    await tester.tap(find.text('异常统计'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('自定义时间段'));
    await tester.pumpAndSettle();
    await tester.enterText(
      find.byKey(const ValueKey('outage-start')),
      '2026-12-11 20:00',
    );
    await tester.enterText(
      find.byKey(const ValueKey('outage-end')),
      '2026-12-11 19:00',
    );
    await tester.tap(find.text('查询'));
    await tester.pumpAndSettle();
    expect(find.text('结束时间必须晚于开始时间'), findsOneWidget);
    await tester.enterText(
      find.byKey(const ValueKey('outage-end')),
      '2026-12-11 21:00',
    );
    await tester.tap(find.text('查询'));
    await tester.pumpAndSettle();
    expect(find.text('本时段异常 1 次'), findsOneWidget);
    expect(find.text('判定断网 · 2026-12-11 20:00:00'), findsOneWidget);
    expect(find.text('检测到恢复 · 2026-12-11 20:00:03'), findsOneWidget);
    expect(find.text('判定断网 · 2026-12-11 21:00:00'), findsNothing);
  });

  testWidgets(
    'dashboard does not present a stale portal session as working internet',
    (tester) async {
      tester.view.physicalSize = const Size(1160, 1000);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      final website = FakeWebsite();
      final network = FakeNetwork()
        ..view = const PortalStatus(
          PortalState.online,
          ip: '10.1.2.3',
          user: 'student',
        );
      final c = LinkController(
        MemoryStore(profile.copyWith(autoConnect: false)),
        network,
        websiteProbe: website,
        poll: false,
      );
      addTearDown(c.dispose);
      await c.initialize(checkOnLoad: false);
      await c.check(observeOnly: true);
      await c.monitorWebsite();
      await c.monitorWebsite();
      await tester.pumpWidget(AutoLinkApp(controller: c, desktop: _Desktop()));
      await tester.pumpAndSettle();
      expect(find.text('公网连接中断'), findsOneWidget);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets('dashboard updates website result on the fast timer', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(1160, 820);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final web = FakeWebsite();
    final c = LinkController(
      MemoryStore(profile.copyWith(autoConnect: false)),
      FakeNetwork(),
      websiteProbe: web,
      now: () => DateTime(2026, 12, 11, 15, 30, 20),
    );
    await c.initialize();
    await tester.pumpWidget(AutoLinkApp(controller: c, desktop: _Desktop()));
    await tester.pump();
    expect(find.text('www.baidu.com'), findsOneWidget);
    expect(find.text('不可达 · 超时'), findsNWidgets(3));
    web.respond = (_) => available;
    await tester.pump(const Duration(seconds: 1));
    await tester.pump();
    expect(find.text('3 / 3 个网站可达'), findsOneWidget);
    expect(find.text('可达'), findsNWidgets(3));
    expect(find.textContaining('HTTP 200 · 30 ms'), findsWidgets);
    expect(find.textContaining('上次检测 15:30:20'), findsOneWidget);
    await tester.pumpWidget(const SizedBox.shrink());
    c.dispose();
  });

  testWidgets('navigates dashboard, account dialog, settings and appearance', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(1160, 820);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final c = LinkController(MemoryStore(profile), FakeNetwork(), poll: false);
    addTearDown(c.dispose);
    await c.initialize(checkOnLoad: false);
    await tester.pumpWidget(AutoLinkApp(controller: c, desktop: _Desktop()));
    await tester.pumpAndSettle();
    expect(find.text('校园门户'), findsOneWidget);
    await tester.tap(find.text('校园账号'));
    await tester.pumpAndSettle();
    expect(find.text('连接顺序'), findsOneWidget);
    await tester.tap(find.text('添加账号'));
    await tester.pumpAndSettle();
    expect(find.text('添加校园账号'), findsOneWidget);
    await tester.tap(find.text('取消'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('连接设置'));
    await tester.pumpAndSettle();
    expect(find.text('允许此 HTTP 门户自动登录'), findsOneWidget);
    await tester.tap(find.text('外观主题'));
    await tester.pumpAndSettle();
    await tester.ensureVisible(find.text('深色'));
    await tester.tap(find.text('深色'));
    await tester.pumpAndSettle();
    expect(c.profile.appearance.mode, 'dark');
    await tester.tap(find.text('诊断日志'));
    await tester.pumpAndSettle();
    expect(find.text('本机日志'), findsOneWidget);
    expect(find.text('复制日志'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });
  testWidgets(
    'dashboard shows unsaved login identity and offers local logout',
    (tester) async {
      tester.view.physicalSize = const Size(1160, 820);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final network = FakeNetwork()
        ..view = const PortalStatus(
          PortalState.online,
          ip: '10.1.2.3',
          user: 'unsaved@isp',
        );
      final c = LinkController(MemoryStore(profile), network, poll: false);
      addTearDown(c.dispose);
      await c.initialize();
      await tester.pumpWidget(AutoLinkApp(controller: c, desktop: _Desktop()));
      await tester.pumpAndSettle();
      expect(find.text('当前登录账号'), findsOneWidget);
      expect(find.text('unsaved@isp'), findsOneWidget);
      expect(find.text('未保存在 AutoLink'), findsOneWidget);
      await tester.tap(find.text('退出当前登录'));
      await tester.pumpAndSettle();
      expect(find.textContaining('当前账号：unsaved@isp'), findsOneWidget);
      expect(network.logouts, 0);
    },
  );
  testWidgets('logout is actionable while the gateway reports offline', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(1160, 820);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final network = FakeNetwork()..reachable = true;
    final desktop = _Desktop();
    final c = LinkController(
      MemoryStore(profile.copyWith(accounts: [])),
      network,
      poll: false,
      delay: (_) async {},
    );
    addTearDown(c.dispose);
    await c.initialize();
    await tester.pumpWidget(AutoLinkApp(controller: c, desktop: desktop));
    await tester.pumpAndSettle();
    expect(c.lastPortal?.state, PortalState.offline);

    Future<void> clickLogout() async {
      await tester.tap(find.text('退出当前登录'));
      await tester.pumpAndSettle();
      expect(find.text('退出当前校园网登录？'), findsOneWidget);
      await tester.tap(find.text('退出校园网'));
      await tester.pumpAndSettle();
    }

    await clickLogout();
    expect(
      find.descendant(
        of: find.byType(AlertDialog),
        matching: find.textContaining('门户未查到本机 IP 在此入口的在线记录，未发送退出请求'),
      ),
      findsOneWidget,
    );
    expect(network.logouts, 0);
    expect(network.attempts, isEmpty);
    expect(c.profile.autoConnect, false);
    expect(desktop.openedPortal, isNull);
    await tester.tap(find.text('打开官方门户'));
    await tester.pumpAndSettle();
    expect(desktop.openedPortal, Uri.parse(c.profile.portal));

    // The displayed snapshot is offline, but a fresh check can now see an
    // account logged in outside of the app, without a saved account/password.
    network.view = const PortalStatus(
      PortalState.online,
      ip: '10.2.3.4',
      user: 'visitor@isp',
    );
    expect(c.lastPortal?.state, PortalState.offline);
    await clickLogout();
    expect(network.logouts, 1);
    expect(network.logoutTarget?.user, 'visitor@isp');
    expect(find.text('已退出校园网，自动重连已暂停。'), findsOneWidget);
  });
  testWidgets(
    'shows Windows SSID and offers both local reconnect and disconnect',
    (tester) async {
      tester.view.physicalSize = const Size(1160, 820);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final desktop = _WifiDesktop();
      desktop.connection = desktop.target;
      final network = FakeNetwork();
      final c = LinkController(
        MemoryStore(profile.copyWith(accounts: [])),
        network,
        poll: false,
        delay: (_) async {},
      );
      addTearDown(c.dispose);
      await c.initialize();
      await tester.pumpWidget(AutoLinkApp(controller: c, desktop: desktop));
      await tester.pumpAndSettle();
      expect(find.text('当前 Wi-Fi'), findsOneWidget);
      expect(find.textContaining('Campus Test · 信号 97%'), findsOneWidget);
      await tester.tap(find.text('重连 Wi-Fi'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('重连'));
      await tester.pumpAndSettle();
      expect(desktop.disconnects, 1);
      expect(desktop.connects, 1);
      expect(c.profile.autoConnect, true);
      await tester.tap(find.text('退出当前登录'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('断开本机 Wi-Fi'));
      await tester.pumpAndSettle();
      expect(desktop.disconnects, 2);
      expect(desktop.connects, 1);
      expect(c.profile.autoConnect, false);
      expect(find.text('Windows 未连接 Wi-Fi'), findsOneWidget);
      expect(network.logouts, 0);
    },
  );
}
