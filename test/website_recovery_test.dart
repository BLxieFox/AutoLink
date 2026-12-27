import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:autolink/src/controller.dart';
import 'package:autolink/src/desktop.dart';
import 'package:autolink/src/profile.dart';
import 'package:autolink/src/srun.dart';
import 'package:autolink/src/website.dart';
import 'package:flutter_test/flutter_test.dart';

import 'controller_test.dart' show FakeNetwork, MemoryStore, profile, healthy;

const failed = WebsiteResult(WebsiteOutcome.timeout, websiteTimeout);
const available = WebsiteResult(
  WebsiteOutcome.success,
  Duration(milliseconds: 30),
  statusCode: 200,
);

class FakeWebsite implements WebsiteProbe {
  FutureOr<WebsiteResult> Function(Uri) respond = (_) => failed;
  final targets = <String>[];
  final timeouts = <Duration>[];
  @override
  Future<WebsiteResult> check(
    Uri target, {
    Duration timeout = websiteTimeout,
  }) async {
    timeouts.add(timeout);
    targets.add(target.host);
    return await respond(target);
  }
}

class FakeWifi extends Desktop {
  @override
  Future<void> updateTray(String status) async {}

  FakeWifi({this.onConnect}) {
    connection = target;
  }
  final void Function()? onConnect;
  final target = WifiConnection(
    'wifi',
    Uint8List.fromList('Campus'.codeUnits),
    'Campus',
    95,
  );
  WifiConnection? connection;
  int disconnects = 0;
  int connects = 0;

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
    onConnect?.call();
  }
}

final hosts = defaultWebsites.map((url) => Uri.parse(url).host).toList();

void main() {
  Future<LinkController> start(
    FakeWebsite web,
    FakeNetwork net,
    FakeWifi? wifi, {
    Profile settings = profile,
    DateTime Function()? now,
  }) async {
    final c = LinkController(
      MemoryStore(settings),
      net,
      websiteProbe: web,
      desktop: wifi,
      delay: (_) async {},
      poll: false,
      now: now,
    );
    addTearDown(c.dispose);
    await c.initialize(checkOnLoad: false);
    return c;
  }

  test(
    'two failures reconnect Wi-Fi even if campus session is online',
    () async {
      final web = FakeWebsite();
      final net = FakeNetwork()..view = healthy;
      final wifi = FakeWifi(onConnect: () => web.respond = (_) => available);
      final c = await start(web, net, wifi);
      await c.monitorWebsite();
      expect(c.websiteResults.values, contains(failed));
      expect(wifi.disconnects, 0);
      await c.monitorWebsite();
      expect(wifi.disconnects, 1);
      expect(wifi.connects, 1);
      expect(c.websiteResults.values, everyElement(available));
      expect(c.anyWebsiteReachable, true);
      expect(net.attempts, isEmpty);
      expect(net.logouts, 0);
      expect(c.currentIdentity, healthy.user);
    },
  );

  test(
    'initial setup monitors without cycling an unconfigured Wi-Fi',
    () async {
      final wifi = FakeWifi();
      final network = FakeNetwork();
      final c = await start(
        FakeWebsite(),
        network,
        wifi,
        settings: const Profile(),
      );
      await c.monitorWebsite();
      await c.monitorWebsite();
      expect(c.websiteOutageConfirmed, isTrue);
      expect(wifi.disconnects, 0);
      expect(network.attempts, isEmpty);
    },
  );

  test(
    'recovery during authentication clears the pending connection state',
    () async {
      final web = FakeWebsite();
      final net = FakeNetwork();
      final c = await start(web, net, null);
      net.respond = (_, allowed) async {
        web.respond = (_) => available;
        await c.refreshWebsite();
        expect(allowed(), isFalse);
        return const LoginResult(LoginKind.canceled, 'canceled');
      };
      await c.monitorWebsite();
      await c.monitorWebsite();
      expect(net.attempts, ['1']);
      expect(c.state, LinkState.unconfirmed);
      expect(c.busy, isFalse);
      expect(c.anyWebsiteReachable, isTrue);
    },
  );

  test('keeps only 30 chronological rounds for the dashboard trend', () async {
    final web = FakeWebsite();
    final c = await start(web, FakeNetwork(), null);
    for (var i = 0; i < websiteHistoryLimit + 5; i++) {
      final succeeds = i.isEven;
      web.respond = (_) => succeeds ? available : failed;
      await c.refreshWebsite();
    }
    final history = c.historyFor(c.websiteTargets.first);
    expect(history, hasLength(websiteHistoryLimit));
    expect(history.first, isFalse);
    expect(history.last, isTrue);
  });

  test(
    'single site outage stays visible without reconnecting or authenticating',
    () async {
      final web = FakeWebsite()
        ..respond = (uri) => uri.host == 'www.163.com' ? available : failed;
      final wifi = FakeWifi();
      final net = FakeNetwork();
      final c = await start(web, net, wifi);
      await c.monitorWebsite();
      await c.monitorWebsite();
      expect(c.websiteResults.values, contains(failed));
      expect(web.targets, [...hosts, ...hosts]);
      expect(c.websiteOutageConfirmed, false);
      expect(wifi.disconnects, 0);
      expect(net.attempts, isEmpty);
    },
  );

  test(
    'if Wi-Fi does not restore internet, login then use backup after rejection',
    () async {
      final web = FakeWebsite();
      final wifi = FakeWifi();
      final net = FakeNetwork()..reachable = true;
      net.respond = (account, _) {
        expect(wifi.connects, 1);
        if (account.id == '1') {
          return const LoginResult(LoginKind.accountRejected, 'invalid');
        }
        net.view = healthy;
        web.respond = (_) => available;
        return const LoginResult(LoginKind.accepted, 'ok');
      };
      final c = await start(web, net, wifi);
      await c.check();
      expect(net.attempts, isEmpty);
      await c.monitorWebsite();
      await c.monitorWebsite();
      expect(net.attempts, ['1', '2']);
      expect(c.websiteResults.values, everyElement(available));
      expect(c.anyWebsiteReachable, true);
      expect(c.state, LinkState.online);
    },
  );

  test('reconnects last known Wi-Fi directly after link loss and measures from detection', () async {
    final web = FakeWebsite()..respond = (_) => available;
    var time = DateTime(2026);
    final wifi = FakeWifi(
      onConnect: () {
        time = time.add(const Duration(milliseconds: 650));
        web.respond = (_) => available;
      },
    );
    final net = FakeNetwork();
    final c = await start(web, net, wifi, now: () => time);
    await c.monitorWebsite();
    wifi.connection = null;
    web.respond = (_) => failed;
    time = time.add(const Duration(seconds: 1));
    await c.monitorWebsite();
    expect(wifi.connects, 0);
    time = time.add(const Duration(seconds: 1));
    await c.monitorWebsite();
    expect(wifi.disconnects, 0);
    expect(wifi.connects, 1);
    expect(c.lastRecoveryTime, const Duration(milliseconds: 650));
    expect(net.attempts, isEmpty);
  });

  test(
    'local recovery does not wait for an outstanding routine portal read',
    () async {
      final response = Completer<PortalStatus>();
      final associated = Completer<void>();
      final web = FakeWebsite();
      final wifi = FakeWifi(
        onConnect: () {
          web.respond = (_) => available;
          associated.complete();
        },
      );
      var reads = 0;
      final net = FakeNetwork()
        ..statusResponse = (_) => reads++ == 0 ? response.future : healthy;
      final c = await start(web, net, wifi);
      final background = c.check();
      await c.monitorWebsite();
      final repair = c.monitorWebsite();
      await associated.future.timeout(const Duration(seconds: 1));
      expect(response.isCompleted, false);
      expect(wifi.disconnects, 1);
      response.complete(healthy);
      await (repair, background).wait;
      expect(c.busy, false);
      expect(c.anyWebsiteReachable, true);
    },
  );

  test('manual check and paused monitoring never start recovery', () async {
    final net = FakeNetwork();
    final web = FakeWebsite();
    final wifi = FakeWifi();
    final c = await start(web, net, wifi);
    await c.refreshStatus();
    await c.refreshStatus();
    expect(wifi.disconnects, 0);
    expect(await c.save(profile.copyWith(autoConnect: false)), true);
    await c.monitorWebsite();
    expect(net.attempts, isEmpty);
    expect(wifi.disconnects, 0);
    expect(c.websiteResults.values, contains(failed));
  });

  test(
    'ongoing outage rate-limits Wi-Fi repair, never logs out an online user',
    () async {
      final net = FakeNetwork()..view = healthy;
      final wifi = FakeWifi();
      var time = DateTime(2026);
      final c = await start(FakeWebsite(), net, wifi, now: () => time);
      await c.monitorWebsite();
      await c.monitorWebsite();
      expect(wifi.disconnects, 1);
      time = time.add(const Duration(seconds: 15));
      await c.monitorWebsite();
      expect(wifi.disconnects, 1);
      time = time.add(const Duration(seconds: 50));
      await c.monitorWebsite();
      expect(wifi.disconnects, 2);
      expect(net.logouts, 0);
      expect(net.attempts, isEmpty);
    },
  );

  test(
    'failing websites without Wi-Fi still allow safe portal login',
    () async {
      final web = FakeWebsite();
      final net = FakeNetwork();
      net.respond = (_, _) {
        net.view = healthy;
        web.respond = (_) => available;
        return const LoginResult(LoginKind.accepted, 'ok');
      };
      final c = await start(web, net, null);
      await c.monitorWebsite();
      await c.monitorWebsite();
      expect(net.attempts, ['1']);
      expect(c.websiteResults.values, everyElement(available));
      expect(c.anyWebsiteReachable, true);
    },
  );

  test('coalesces reads and discards results for a replaced website', () async {
    final response = Completer<WebsiteResult>();
    final web = FakeWebsite()..respond = (_) => response.future;
    final c = await start(web, FakeNetwork(), null);
    final first = c.refreshWebsite();
    final second = c.refreshWebsite();
    expect(web.targets, hosts); // All hosts started before any completed.
    await c.save(
      profile.copyWith(websites: ['https://example.com/', defaultWebsite]),
    );
    web.respond = (_) => available;
    final newSite = c.refreshWebsite();
    await newSite.timeout(const Duration(milliseconds: 500));
    response.complete(failed);
    await (first, second, newSite).wait;
    expect(c.websiteTargets.first.host, 'example.com');
    expect(c.websiteResults.values, everyElement(available));
    expect(c.anyWebsiteReachable, true);
    expect(web.targets, [...hosts, 'example.com', 'www.baidu.com']);
  });

  test(
    'website probe interprets HTTP responses without following redirects',
    () {
      final target = Uri.parse('https://baidu.com/');
      expect(
        HttpsWebsiteProbe.classify(target, 200, null),
        WebsiteOutcome.success,
      );
      expect(
        HttpsWebsiteProbe.classify(target, 403, null),
        WebsiteOutcome.httpError,
      );
      expect(
        HttpsWebsiteProbe.classify(target, 500, null),
        WebsiteOutcome.httpError,
      );
      expect(
        HttpsWebsiteProbe.classify(target, 302, '/home'),
        WebsiteOutcome.redirect,
      );
      expect(
        HttpsWebsiteProbe.classify(target, 301, 'https://www.baidu.com/'),
        WebsiteOutcome.redirect,
      );
      expect(
        HttpsWebsiteProbe.classify(
          Uri.parse('https://www.baidu.com/'),
          301,
          'https://baidu.com/',
        ),
        WebsiteOutcome.redirect,
      );
      expect(
        HttpsWebsiteProbe.classify(target, 302, 'http://baidu.com/'),
        WebsiteOutcome.externalRedirect,
      );
      expect(
        HttpsWebsiteProbe.classify(target, 302, 'https://portal.example/'),
        WebsiteOutcome.externalRedirect,
      );
    },
  );

  test(
    'website URL is validated and persists without breaking older profiles',
    () {
      expect(parseWebsite('baidu.com')?.scheme, 'https');
      expect(parseWebsite('http://example.com'), isNull);
      expect(parseWebsite('https://u:p@example.com'), isNull);
      expect(parseWebsite('https://example.com/?secret=123'), isNull);
      expect(parseWebsite('https://example.com/#secret'), isNull);
      final updated = profile.copyWith(
        websites: ['https://example.com/ping', defaultWebsite],
      );
      expect(Profile.decode(updated.encode()).websites, updated.websites);
      final legacy = jsonDecode(profile.encode()) as Map<String, dynamic>;
      legacy.remove('websites');
      expect(Profile.decode(jsonEncode(legacy)).websites, defaultWebsites);
      legacy['website'] = 'https://example.com/ping';
      expect(Profile.decode(jsonEncode(legacy)).websites, [
        'https://example.com/ping',
        ...defaultWebsites,
      ]);
      expect(
        parseWebsiteList(['https://example.com/', 'www.example.com']),
        isNull,
      );
      expect(parseWebsiteList(['example.com']), isNull);
    },
  );
}
