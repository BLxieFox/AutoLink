import 'dart:async';

import 'package:autolink/src/controller.dart';
import 'package:autolink/src/desktop.dart';
import 'package:autolink/src/profile.dart';
import 'package:autolink/src/srun.dart';
import 'package:flutter_test/flutter_test.dart';

const primary = CampusAccount(
  id: '1',
  user: 'student',
  password: 'secret',
  label: '常用',
);
const backup = CampusAccount(
  id: '2',
  user: 'backup',
  password: 'backup-secret',
  label: '备用',
);
const offline = PortalStatus(PortalState.offline, ip: '10.2.3.4');
const healthy = PortalStatus(
  PortalState.online,
  ip: '10.2.3.4',
  user: 'backup',
);
const testPortal = 'http://10.2.3.1/srun_portal_pc?ac_id=1&theme=pro';
const profile = Profile(
  portal: testPortal,
  accounts: [primary, backup],
  httpConsent: true,
  attempts: 2,
);

class MemoryStore implements ProfileStore {
  MemoryStore(this.value);
  Profile value;
  bool fail = false;
  @override
  Future<Profile> load() async => value;
  @override
  Future<void> save(Profile profile) async {
    if (fail) throw StateError('save error');
    value = profile;
  }
}

class FakeNetwork implements NetworkService {
  PortalStatus view = offline;
  bool reachable = false;
  final attempts = <String>[];
  FutureOr<LoginResult> Function(CampusAccount, bool Function())? respond;
  @override
  Future<bool> internet() async => reachable;
  FutureOr<PortalStatus> Function(String?)? statusResponse;
  @override
  Future<PortalStatus> status(PortalConfig portal, {String? ip}) async =>
      await statusResponse?.call(ip) ?? view;
  int logouts = 0;
  PortalStatus? logoutTarget;
  PortalStatus afterLogout = offline;
  LoginResult logoutResult = const LoginResult(LoginKind.accepted, 'ok');
  @override
  Future<LoginResult> logout(PortalConfig portal, PortalStatus session) async {
    logouts++;
    logoutTarget = session;
    view = afterLogout;
    return logoutResult;
  }

  @override
  Future<LoginResult> login(
    PortalConfig portal,
    CampusAccount account,
    String ip, {
    required bool Function() stillAllowed,
  }) async {
    attempts.add(account.id);
    return await respond?.call(account, stillAllowed) ??
        const LoginResult(LoginKind.accepted, 'ok');
  }
}

void main() {
  Future<LinkController> start(
    FakeNetwork net, [
    Profile value = profile,
  ]) async {
    final c = LinkController(
      MemoryStore(value),
      net,
      poll: false,
      delay: (_) async {},
    );
    addTearDown(c.dispose);
    await c.initialize(checkOnLoad: false);
    return c;
  }

  test(
    'a fresh install sends no campus requests before configuring a portal',
    () async {
      final net = FakeNetwork()
        ..statusResponse = (_) => throw StateError('unexpected portal request');
      final c = await start(net, const Profile());
      await c.check();
      expect(c.lastPortal, isNull);
      expect(c.detail, contains('尚未配置校园门户'));
      expect((await c.validateAccount(primary)).ok, false);
      expect((await c.logoutCurrent()).ok, false);
      expect(net.attempts, isEmpty);
      expect(Profile.decode(const Profile().encode()).portal, isEmpty);
      expect(Profile.decode(profile.encode()).portal, testPortal);
    },
  );

  test('switches to backup after a definitive account rejection', () async {
    final net = FakeNetwork();
    final c = await start(net);
    net.respond = (account, _) {
      if (account == primary) {
        return const LoginResult(LoginKind.accountRejected, 'failed');
      }
      net.view = healthy;
      net.reachable = true;
      return const LoginResult(LoginKind.accepted, 'ok');
    };
    await c.check();
    expect(net.attempts, ['1', '2']);
    expect(c.state, LinkState.online);
    expect(c.currentAccount, backup);
    net.view = offline;
    net.reachable = false;
    await c.check();
    expect(net.attempts, ['1', '2', '2']);
  });

  test(
    'retries first account before fallback when accepted but still offline',
    () async {
      final net = FakeNetwork();
      final c = await start(net);
      net.respond = (account, _) {
        if (account == backup) {
          net.view = healthy;
          net.reachable = true;
        }
        return const LoginResult(LoginKind.accepted, 'ok');
      };
      await c.check();
      expect(net.attempts, ['1', '1', '2']);
      expect(c.state, LinkState.online);
    },
  );

  test('when fallback disabled, never tries backup', () async {
    final net = FakeNetwork()
      ..respond = (_, _) =>
          const LoginResult(LoginKind.accountRejected, 'failed');
    final c = await start(net, profile.copyWith(fallback: false));
    await c.check();
    await c.check();
    expect(net.attempts, ['1']);
  });

  test(
    'throttle blocks fallback and manual restart of the auth loop',
    () async {
      final net = FakeNetwork()
        ..respond = (_, _) => const LoginResult(
          LoginKind.throttled,
          'lock',
          wait: Duration(minutes: 5),
        );
      final c = await start(net);
      await c.check();
      await c.check(manual: true);
      expect(net.attempts, ['1']);
      expect(c.state, LinkState.cooldown);
    },
  );

  test(
    'account device limit does not retry passwords, switch accounts, or logout',
    () async {
      final net = FakeNetwork()
        ..respond = (_, _) =>
            SrunService.classify({'error': 'login_error', 'ecode': 'E2620'});
      final c = await start(net);
      await c.check();
      await c.check(manual: true);
      expect(net.attempts, ['1']);
      expect(net.logouts, 0);
      expect(c.currentIdentity, isNull);
      expect(c.state, LinkState.cooldown);
    },
  );

  test(
    'public probe failure does not override an online campus session',
    () async {
      final net = FakeNetwork()..view = healthy;
      final c = await start(net);
      await c.check(manual: true);
      expect(c.state, LinkState.degraded);
      expect(net.attempts, isEmpty);
    },
  );

  test(
    'unavailable portal and untrusted HTTP do not receive login requests',
    () async {
      final net = FakeNetwork()
        ..view = const PortalStatus(PortalState.unavailable)
        ..reachable = true;
      final c = await start(net, profile.copyWith(httpConsent: false));
      await c.check();
      expect(c.state, LinkState.external);
      net.view = offline;
      await c.check(manual: true);
      expect(c.state, LinkState.offline);
      expect(net.attempts, isEmpty);
    },
  );

  test(
    'shared authentication failures retry but never fan out to backup',
    () async {
      final net = FakeNetwork()
        ..respond = (_, _) => const LoginResult(LoginKind.retryable, 'timeout');
      final c = await start(net);
      await c.check();
      await c.check();
      expect(net.attempts, ['1', '1']);
      expect(c.state, LinkState.cooldown);
    },
  );

  test('disabling auto-connect invalidates an in-flight challenge', () async {
    final net = FakeNetwork();
    final c = await start(net);
    final gate = Completer<void>();
    final entered = Completer<void>();
    net.respond = (_, stillAllowed) async {
      entered.complete();
      await gate.future;
      expect(stillAllowed(), false);
      return const LoginResult(LoginKind.canceled, 'canceled');
    };
    final check = c.check();
    await entered.future;
    expect(await c.save(profile.copyWith(autoConnect: false)), true);
    gate.complete();
    await check;
    await Future<void>.delayed(Duration.zero);
    expect(c.state, LinkState.offline);
    expect(net.attempts, ['1']);
  });

  test('failed write leaves the old configuration intact', () async {
    final c = await start(FakeNetwork());
    (c.store as MemoryStore).fail = true;
    expect(await c.save(profile.copyWith(autoConnect: false)), false);
    expect(c.profile.autoConnect, true);
  });

  test(
    'public connectivity with unconfirmed campus does not send credentials',
    () async {
      final net = FakeNetwork()..reachable = true;
      final c = await start(net);
      await c.check();
      expect(c.state, LinkState.unconfirmed);
      expect(net.attempts, isEmpty);
    },
  );

  test(
    'already-online reply never verifies a password or rotates accounts',
    () async {
      final net = FakeNetwork()
        ..respond = (_, _) =>
            const LoginResult(LoginKind.alreadyOnline, 'already online');
      final c = await start(net);
      await c.check();
      expect(c.state, LinkState.unconfirmed);
      expect(net.attempts, ['1']);
      expect((await c.validateAccount(backup)).ok, false);
    },
  );

  test('validation requires the requested identity and does not disconnect existing sessions', () async {
    final net = FakeNetwork()..view = healthy;
    final c = await start(net);
    expect((await c.validateAccount(primary)).ok, false);
    expect(net.attempts, isEmpty);
    expect(net.logouts, 0);
    net.view = offline;
    net.respond = (a, _) {
      net.view = healthy;
      return const LoginResult(LoginKind.accepted, 'ok');
    };
    expect((await c.validateAccount(primary)).ok, false);
    net.view = offline;
    expect((await c.validateAccount(backup)).ok, true);
  });

  test(
    'logout verifies the live identity and persists a pause before logout',
    () async {
      final net = FakeNetwork()..view = healthy;
      final c = await start(net);
      final other = PortalStatus(
        PortalState.online,
        ip: healthy.ip,
        user: primary.user,
      );
      expect((await c.logoutCurrent(other)).ok, false);
      expect(net.logouts, 0);
      (c.store as MemoryStore).fail = true;
      expect((await c.logoutCurrent(healthy)).ok, false);
      expect(net.logouts, 0);
      (c.store as MemoryStore).fail = false;
      expect((await c.logoutCurrent(healthy)).ok, true);
      expect(net.logouts, 1);
      expect((await c.store.load()).autoConnect, false);
      await c.check(observeOnly: true);
      await c.check();
      expect(net.attempts, isEmpty);
    },
  );

  test('recognizes and logs out an unsaved external session with an empty account list', () async {
    const external = PortalStatus(
      PortalState.online,
      ip: '10.2.3.4',
      user: 'guest@isp',
    );
    final net = FakeNetwork()..view = external;
    final c = await start(net, profile.copyWith(accounts: []));
    await c.check();
    expect(c.currentIdentity, external.user);
    expect(c.currentAccount, isNull);
    expect((await c.logoutCurrent(external)).ok, true);
    expect(net.logoutTarget?.user, external.user);
    expect(net.attempts, isEmpty);
    expect(c.currentIdentity, isNull);
  });

  test(
    'logout waits for status throttle before verifying the unsaved identity',
    () async {
      const external = PortalStatus(
        PortalState.online,
        ip: '10.2.3.4',
        user: 'visitor',
      );
      const limited = PortalStatus(
        PortalState.unavailable,
        reason: '校园门户限制了状态查询频率',
        retryAfter: Duration(seconds: 11),
      );
      final net = FakeNetwork()..view = external;
      final delays = <Duration>[];
      final c = LinkController(
        MemoryStore(profile.copyWith(accounts: [])),
        net,
        poll: false,
        delay: (duration) async {
          delays.add(duration);
        },
      );
      addTearDown(c.dispose);
      await c.initialize();
      expect(c.currentIdentity, external.user);
      var reads = 0;
      net.statusResponse = (ip) =>
          ++reads == 1 || reads == 3 ? limited : net.view;
      expect((await c.logoutCurrent(external)).ok, true);
      expect(net.logouts, 1);
      expect(net.logoutTarget?.user, external.user);
      expect(reads, 4);
      expect(delays, [
        const Duration(seconds: 11),
        const Duration(seconds: 1),
        const Duration(seconds: 11),
      ]);
      expect((c.store as MemoryStore).value.autoConnect, false);
      expect(net.attempts, isEmpty);
    },
  );

  test(
    'does not report logout success if portal rejected the request',
    () async {
      final net = FakeNetwork()
        ..view = healthy
        ..logoutResult = const LoginResult(LoginKind.blocked, '目标账号已不在线');
      final c = await start(net);
      final result = await c.logoutCurrent(healthy);
      expect(result.ok, false);
      expect(result.message, contains('目标账号已不在线'));
      expect(net.logouts, 1);
    },
  );

  test('does not verify logout from a different client address after network change', () async {
    final net = FakeNetwork()
      ..view = healthy
      ..afterLogout = const PortalStatus(PortalState.offline, ip: '10.2.3.99');
    final c = await start(net);
    final result = await c.logoutCurrent(healthy);
    expect(result.ok, false);
    expect(result.message, contains('网络地址已变更'));
    expect(net.logouts, 1);
  });

  test(
    'trace journal keeps details but collapses routine identical results',
    () async {
      final c = await start(FakeNetwork());
      const event = PortalTrace(
        TraceChannel.statusScoped,
        TraceOutcome.response,
        14,
        http: 200,
        result: 'online',
        acId: 1,
      );
      c.recordTrace(event);
      final length = c.activity.length;
      c.recordTrace(event);
      expect(c.activity.length, length);
      expect(c.activity.first.detail, contains('HTTP 200'));
      expect(c.activity.first.detail, contains('14 ms'));
      c.recordTrace(
        const PortalTrace(
          TraceChannel.statusScoped,
          TraceOutcome.timeout,
          4000,
        ),
      );
      expect(c.activity.first.detail, contains('4000 ms'));
    },
  );

  test('profile preserves appearance and accounts on round trip', () {
    final p = profile.copyWith(
      appearance: const Appearance(
        mode: 'dark',
        accent: 0xff112233,
        radius: 16,
        compact: true,
      ),
    );
    final read = Profile.decode(p.encode());
    expect(read.httpConsent, true);
    expect(read.accounts[1].password, backup.password);
    expect(read.appearance.mode, 'dark');
    expect(read.appearance.radius, 16);
    expect(read.appearance.compact, true);
  });
}
