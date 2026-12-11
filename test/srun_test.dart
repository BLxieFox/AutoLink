import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:autolink/src/profile.dart';
import 'package:autolink/src/srun.dart';
import 'package:flutter_test/flutter_test.dart';

const token = '0123456789abcdef0123456789abcdef';
const ip = '10.1.2.3';
const valid = CampusAccount(
  id: '1',
  user: 'student@cmcc',
  password: 'Example!26',
);

void main() {
  test(
    'portal URL preserves parameters and restricts cleartext destinations',
    () {
      expect(
        PortalConfig.parse('http://10.2.3.1/srun_portal_pc?ac_id=1')?.acId,
        '1',
      );
      expect(
        PortalConfig.parse('https://campus.example/srun_portal_pc?ac_id=5')
            ?.isHttp,
        false,
      );
      for (final url in [
        'http://campus.example/srun_portal_pc?ac_id=1',
        'http://8.8.8.8/srun_portal_pc?ac_id=1',
        'http://evil@10.2.3.1/srun_portal_pc?ac_id=1',
        'http://10.2.3.1/srun_portal_pc?ac_id=1&ac_id=2',
        'http://10.2.3.1/srun_portal_pc?ac_id=0',
        'http://10.2.3.1/other?ac_id=1',
      ]) {
        expect(PortalConfig.parse(url), isNull, reason: url);
      }
    },
  );

  test(
    'signature matches pro portal JavaScript fixtures (ASCII and UTF-16)',
    () {
      final params = SrunSignature.parameters(
        user: valid.user,
        password: valid.password,
        ip: ip,
        acId: '1',
        token: token,
      );
      expect(params['password'], '{MD5}df3913ad9a4a3a1a5fb382d50b645cd6');
      expect(
        params['info'],
        '{SRBX1}ORsupdoHIW7/TfatYmeW1uk88DFTL1ZB2KCHJ/ckrHRrMySkPVW63TuyPXxAdSFP8clhZwAZGIYrg++mMoUNdOomZtmz6hvig/uA38xJI1XAZQZpsj72ZBBLeVzXHScdfNqacBJPq4+=',
      );
      expect(params['chksum'], '94c3974cda8a499f4c5b27ed11f649aafa398b35');
      final unicode = SrunSignature.parameters(
        user: '用户@campus',
        password: '口令🙂',
        ip: ip,
        acId: '1',
        token: token,
      );
      expect(unicode['password'], '{MD5}b047535224e05ec46074c15ad630929d');
      expect(unicode['chksum'], '16e0af7fb12923f05128aaceb6d6359dd8b12478');
    },
  );

  test(
    'correctly parses JSON or fixed callback; never executes response data',
    () {
      expect(SrunService.parsePayload(' autolink({"error":"ok"}); '), {
        'error': 'ok',
      });
      expect(SrunService.parsePayload('{"res":"ok"}'), {'res': 'ok'});
      expect(
        () => SrunService.parsePayload('wrong({"error":"ok"});'),
        throwsFormatException,
      );
      expect(
        () => SrunService.parsePayload('<html>Portal</html>'),
        throwsFormatException,
      );
    },
  );

  test('rate limits and captcha take precedence over rejected credentials', () {
    expect(
      SrunService.classify({'ecode': 'E2553'}).kind,
      LoginKind.accountRejected,
    );
    expect(
      SrunService.classify({'ecode': 'E2553', 'ploy_msg': 'E2533'}).kind,
      LoginKind.throttled,
    );
    expect(
      SrunService.classify({'error_msg': 'captcha_required'}).kind,
      LoginKind.throttled,
    );
    expect(
      SrunService.classify({'error': 'ok', 'error_msg': 'RD000'}).kind,
      LoginKind.blocked,
    );
    expect(
      SrunService.classify({
        'error': 'ok',
        'suc_msg': 'ip_already_online_error',
      }).kind,
      LoginKind.alreadyOnline,
    );
  });

  test(
    'E2620 is an account/device constraint, not proof that this IP is online',
    () {
      final result = SrunService.classify({
        'error': 'login_error',
        'ecode': 'E2620',
      });
      expect(result.kind, LoginKind.blocked);
      expect(result.message, contains('E2620'));
      expect(result.message, contains('在线设备'));
    },
  );

  test(
    'recovers scoped online session and logs out without sending password',
    () async {
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() => server.close(force: true));
      final portal = PortalConfig.parse(
        'http://127.0.0.1:${server.port}/srun_portal_pc?ac_id=1',
      )!;
      Map<String, String>? logout;
      server.listen((request) async {
        final q = request.uri.queryParameters;
        final Map<String, Object> payload;
        if (request.uri.path == '/cgi-bin/srun_portal') {
          logout = q;
          payload = {'error': 'ok'};
        } else if (q['ip'] == ip && logout == null) {
          payload = {
            'code': 0,
            'data': {'username': valid.user, 'online_ip': ip},
          };
        } else {
          payload = {'error': 'not_online_error', 'client_ip': ip};
        }
        request.response.write('autolink(${jsonEncode(payload)});');
        await request.response.close();
      });
      final traces = <PortalTrace>[];
      final service = SrunService(onTrace: traces.add);
      final session = await service.status(portal);
      expect(session.state, PortalState.online);
      expect(session.user, valid.user);
      expect((await service.logout(portal, session)).kind, LoginKind.accepted);
      expect(logout?['action'], 'logout');
      expect(logout?['username'], valid.user);
      expect(logout?['ac_id'], '1');
      expect(logout?['ip'], ip);
      expect(logout?.containsKey('password'), false);
      expect(
        traces.map((value) => value.channel),
        containsAll([
          TraceChannel.statusDiscovery,
          TraceChannel.statusScoped,
          TraceChannel.logout,
        ]),
      );
      final trace = traces.singleWhere(
        (value) => value.channel == TraceChannel.logout,
      );
      expect(trace.http, 200);
      expect(trace.result, 'acknowledged');
      expect(trace.detail, contains('/cgi-bin/srun_portal'));
      expect(trace.detail, isNot(contains(valid.user)));
      expect(trace.detail, isNot(contains(ip)));
      expect(trace.detail, isNot(contains('username=')));
      expect((await service.status(portal, ip: ip)).state, PortalState.offline);
    },
  );

  test(
    'Pro uses the portal-page IP and backs off without retrying on a limit',
    () async {
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() => server.close(force: true));
      final portal = PortalConfig.parse(
        'http://127.0.0.1:${server.port}/srun_portal_pc?ac_id=1&theme=pro',
      )!;
      var now = DateTime(2026, 12, 11);
      var pageReads = 0;
      final statusQueries = <Map<String, String>>[];
      const outside = 'visitor@cmcc';
      Map<String, String>? logout;
      server.listen((request) async {
        final q = request.uri.queryParameters;
        switch (request.uri.path) {
          case '/srun_portal_pc':
            pageReads++;
            request.response.write('''
<script>
    var CONFIG = {
      page: 'account', acid: "1", ip: '$ip',
      portal: {"AuthIP":"127.0.0.1"}
    };
</script>
''');
          case '/cgi-bin/rad_user_info':
            statusQueries.add(q);
            final body = statusQueries.length == 1
                ? {
                    'error': 'speed_limit_error',
                    'ecode': 0,
                    'client_ip': ip,
                    'online_ip': ip,
                  }
                : {
                    'error': 'ok',
                    'user_name': 'visitor',
                    'domain': 'cmcc',
                    'online_ip': ip,
                  };
            request.response.write('autolink(${jsonEncode(body)});');
          case '/cgi-bin/srun_portal':
            logout = q;
            request.response.write('autolink({"error":"ok"});');
        }
        await request.response.close();
      });
      final traces = <PortalTrace>[];
      final service = SrunService(onTrace: traces.add, now: () => now);
      final limited = await service.status(portal);
      expect(limited.state, PortalState.unavailable);
      expect(limited.retryAfter, const Duration(seconds: 11));
      expect(traces.single.result, 'speed_limit_error');
      expect(traces.single.detail, isNot(contains(ip)));
      now = now.add(const Duration(seconds: 6));
      expect(
        (await service.status(portal)).retryAfter,
        const Duration(seconds: 5),
      );
      expect(pageReads, 1);
      expect(statusQueries, hasLength(1));
      expect(statusQueries.single['ip'], ip);
      now = now.add(const Duration(seconds: 5));
      final session = await service.status(portal);
      expect(session.state, PortalState.online);
      expect(session.user, outside);
      expect(pageReads, 2);
      expect(statusQueries.map((q) => q['ip']), [ip, ip]);
      expect((await service.logout(portal, session)).kind, LoginKind.accepted);
      expect(logout?['action'], 'logout');
      expect(logout?['username'], outside);
      expect(logout?['ip'], ip);
      expect(logout?.containsKey('password'), false);
    },
  );

  test(
    'logout distinguishes an already-offline reply from accepted logout',
    () async {
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() => server.close(force: true));
      final portal = PortalConfig.parse(
        'http://127.0.0.1:${server.port}/srun_portal_pc?ac_id=1',
      )!;
      var body = <String, Object>{'error': 'not_online_error', 'ecode': 0};
      server.listen((request) async {
        request.response.write('autolink(${jsonEncode(body)});');
        await request.response.close();
      });
      final traces = <PortalTrace>[];
      final service = SrunService(onTrace: traces.add);
      final session = PortalStatus(
        PortalState.online,
        ip: ip,
        user: valid.user,
      );
      expect((await service.logout(portal, session)).kind, LoginKind.blocked);
      expect(traces.last.result, 'already_offline');
      expect(traces.last.portalCode, 'not_online_error');
      body = {'error': 'ok', 'ecode': 6503};
      expect((await service.logout(portal, session)).kind, LoginKind.blocked);
      expect(traces.last.portalCode, 'E6503');
      body = {'error': 'ok', 'ecode': 6504};
      expect((await service.logout(portal, session)).kind, LoginKind.accepted);
      expect(traces.last.result, 'acknowledged');
    },
  );

  test(
    'authenticates against local Srun mock without following redirects',
    () async {
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() => server.close(force: true));
      final portal = PortalConfig.parse(
        'http://127.0.0.1:${server.port}/srun_portal_pc?ac_id=1',
      )!;
      final actualLogin = Completer<Map<String, String>>();
      var redirectTargetHits = 0;
      var online = false;
      var redirectChallenge = false;
      var allowed = true;
      server.listen((request) async {
        var payload = <String, String>{};
        switch (request.uri.path) {
          case '/cgi-bin/rad_user_info':
            payload = online
                ? {
                    'error': 'ok',
                    'user_name': 'student',
                    'domain': 'cmcc',
                    'online_ip': ip,
                  }
                : {'error': 'not_online_error', 'client_ip': ip};
          case '/cgi-bin/get_challenge':
            if (redirectChallenge) {
              request.response.statusCode = 302;
              request.response.headers.set('Location', '/redirected');
              await request.response.close();
              return;
            }
            payload = {'error': 'ok', 'challenge': token, 'client_ip': ip};
          case '/cgi-bin/srun_portal':
            actualLogin.complete(request.uri.queryParameters);
            online = true;
            payload = {'error': 'ok', 'suc_msg': 'login_ok'};
          case '/redirected':
            redirectTargetHits++;
        }
        request.response.write('autolink(${jsonEncode(payload)});');
        await request.response.close();
      });
      final service = SrunService();
      expect((await service.status(portal)).state, PortalState.offline);
      redirectChallenge = true;
      expect(
        (await service.login(
          portal,
          valid,
          ip,
          stillAllowed: () => allowed,
        )).kind,
        LoginKind.retryable,
      );
      expect(redirectTargetHits, 0);
      redirectChallenge = false;
      expect(
        (await service.login(
          portal,
          valid,
          ip,
          stillAllowed: () => allowed,
        )).kind,
        LoginKind.accepted,
      );
      expect(
        (await actualLogin.future)['chksum'],
        '94c3974cda8a499f4c5b27ed11f649aafa398b35',
      );
      expect((await service.status(portal)).user, valid.user);
      allowed = false;
      expect(
        (await service.login(
          portal,
          valid,
          ip,
          stillAllowed: () => allowed,
        )).kind,
        LoginKind.canceled,
      );
    },
  );
}
