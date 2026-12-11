import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';

import 'profile.dart';

enum PortalState { online, offline, unavailable }

class PortalStatus {
  const PortalStatus(
    this.state, {
    this.ip,
    this.user,
    this.reason,
    this.retryAfter,
  });
  final PortalState state;
  final String? ip, user, reason;
  final Duration? retryAfter;
  bool get isIdentifiedSession =>
      state == PortalState.online && ip != null && (user?.isNotEmpty ?? false);
}

enum LoginKind {
  accepted,
  alreadyOnline,
  accountRejected,
  retryable,
  blocked,
  throttled,
  canceled,
}

class LoginResult {
  const LoginResult(this.kind, this.message, {this.wait});
  final LoginKind kind;
  final String message;
  final Duration? wait;
}

abstract interface class NetworkService {
  Future<PortalStatus> status(PortalConfig portal, {String? ip});
  Future<LoginResult> logout(PortalConfig portal, PortalStatus session);
  Future<bool> internet();
  Future<LoginResult> login(
    PortalConfig portal,
    CampusAccount account,
    String ip, {
    required bool Function() stillAllowed,
  });
}

enum TraceChannel {
  statusDiscovery('校园在线状态', '/cgi-bin/rad_user_info', '当前连接'),
  statusScoped('校园在线状态', '/cgi-bin/rad_user_info', '指定本机 IP'),
  challenge('获取认证挑战', '/cgi-bin/get_challenge', '登录准备'),
  login('提交校园认证', '/cgi-bin/srun_portal', 'login'),
  logout('退出校园会话', '/cgi-bin/srun_portal', 'logout'),
  cloudflare('公网探测 · Cloudflare', '/generate_204', 'HTTPS'),
  google('公网探测 · Google', '/generate_204', 'HTTPS');

  const TraceChannel(this.label, this.path, this.scope);
  final String label, path, scope;
  bool get routine =>
      this == statusDiscovery ||
      this == statusScoped ||
      this == cloudflare ||
      this == google;
}

enum TraceOutcome {
  response('收到响应'),
  redirect('重定向未跟随'),
  httpError('HTTP 状态异常'),
  timeout('超时'),
  tlsError('TLS 校验失败'),
  socketError('网络连接失败'),
  formatError('响应格式异常'),
  otherError('请求未完成');

  const TraceOutcome(this.label);
  final String label;
}

class PortalTrace {
  const PortalTrace(
    this.channel,
    this.outcome,
    this.elapsedMs, {
    this.http,
    this.bytes,
    this.portalCode,
    this.result,
    this.acId,
    this.socketCode,
  });
  final TraceChannel channel;
  final TraceOutcome outcome;
  final int elapsedMs;
  final int? http, bytes, acId, socketCode;
  final String? portalCode, result;
  String get signature =>
      '$outcome:$http:$portalCode:$result:$socketCode:$acId';
  String get detail => [
    'GET ${channel.path}',
    '范围：${channel.scope}',
    if (acId != null) 'AC：$acId',
    if (http != null) 'HTTP $http',
    if (portalCode != null) '门户码：$portalCode',
    if (result != null) '结果：$result',
    if (socketCode != null) '系统网络码：$socketCode',
    if (bytes != null) '响应：$bytes B',
    '耗时：$elapsedMs ms',
  ].join('  ·  ');
}

class SrunService implements NetworkService {
  SrunService({this.onTrace, DateTime Function()? now})
    : _now = now ?? DateTime.now;
  final DateTime Function() _now;
  final _statusRetryAt = <String, DateTime>{};
  static const _statusBackoff = Duration(seconds: 11);
  final void Function(PortalTrace event)? onTrace;
  static const callback = 'autolink';
  static const _timeout = Duration(seconds: 4);
  static const _probes = [
    'https://cp.cloudflare.com/generate_204',
    'https://connectivitycheck.gstatic.com/generate_204',
  ];

  Future<T> _request<T>(
    Uri uri,
    Future<T> Function(HttpClientResponse) read,
  ) async {
    final client = HttpClient()
      ..connectionTimeout = _timeout
      ..findProxy = (_) => 'DIRECT';
    try {
      return await (() async {
        final request = await client.getUrl(uri);
        request.followRedirects = false;
        request.headers.set(HttpHeaders.acceptHeader, '*/*');
        request.headers.set(HttpHeaders.cacheControlHeader, 'no-cache');
        return await read(await request.close());
      })().timeout(_timeout);
    } finally {
      client.close(force: true);
    }
  }

  Future<Map<String, dynamic>> _api(
    PortalConfig portal,
    String path, [
    Map<String, String> query = const {},
  ]) async {
    final uri = portal.uri.replace(
      path: '/cgi-bin/$path',
      queryParameters: {
        'callback': callback,
        ...query,
        '_': '${DateTime.now().millisecondsSinceEpoch}',
      },
    );
    final channel = switch (path) {
      'rad_user_info' =>
        query.containsKey('ip')
            ? TraceChannel.statusScoped
            : TraceChannel.statusDiscovery,
      'get_challenge' => TraceChannel.challenge,
      _ =>
        query['action'] == 'logout' ? TraceChannel.logout : TraceChannel.login,
    };
    final clock = Stopwatch()..start();
    int? http;
    int? size;
    final ac = int.tryParse(portal.acId);
    try {
      final data = await _request(uri, (response) async {
        http = response.statusCode;
        if (response.statusCode != 200) {
          throw _PortalHttpStatus(response.statusCode);
        }
        final bytes = <int>[];
        await for (final chunk in response) {
          if (bytes.length + chunk.length > 65536) {
            throw const FormatException('Response too large');
          }
          bytes.addAll(chunk);
        }
        size = bytes.length;
        return parsePayload(utf8.decode(bytes));
      });
      _report(
        PortalTrace(
          channel,
          TraceOutcome.response,
          clock.elapsedMilliseconds,
          http: http,
          bytes: size,
          acId: ac,
          portalCode:
              _code(data) ??
              (_reportsOffline(data) ? 'not_online_error' : null),
          result: _resultTag(channel, data, requestedIp: query['ip']),
        ),
      );
      return data;
    } catch (error) {
      _report(
        PortalTrace(
          channel,
          _failure(error),
          clock.elapsedMilliseconds,
          http: http,
          bytes: size,
          acId: ac,
          socketCode: error is SocketException
              ? error.osError?.errorCode
              : null,
        ),
      );
      rethrow;
    }
  }

  void _report(PortalTrace trace) {
    // Observability should never alter authentication behavior.
    try {
      onTrace?.call(trace);
    } catch (_) {
      /* Ignore consumer failures. */
    }
  }

  static TraceOutcome _failure(Object error) {
    if (error is TimeoutException) return TraceOutcome.timeout;
    if (error is HandshakeException) return TraceOutcome.tlsError;
    if (error is SocketException) return TraceOutcome.socketError;
    if (error is FormatException) return TraceOutcome.formatError;
    if (error is _PortalHttpStatus) {
      return error.code >= 300 && error.code < 400
          ? TraceOutcome.redirect
          : TraceOutcome.httpError;
    }
    return TraceOutcome.otherError;
  }

  static String _resultTag(
    TraceChannel channel,
    Map<String, dynamic> body, {
    String? requestedIp,
  }) {
    if (_isRateLimited(body)) return 'speed_limit_error';
    if (channel == TraceChannel.statusDiscovery ||
        channel == TraceChannel.statusScoped) {
      return switch (parseStatus(body, requestedIp: requestedIp).state) {
        PortalState.online => 'online',
        PortalState.offline => 'offline',
        PortalState.unavailable => 'unknown',
      };
    }
    if (channel == TraceChannel.challenge && body['challenge'] is String) {
      return 'challenge_received';
    }
    if (channel == TraceChannel.logout) {
      if (_logoutAlreadyOffline(body)) return 'already_offline';
      return _logoutAcknowledged(body) ? 'acknowledged' : 'not_acknowledged';
    }
    return classify(
      body,
      challenge: channel == TraceChannel.challenge,
    ).kind.name;
  }

  static Map<String, dynamic> parsePayload(String value) {
    final text = value.trim();
    if (text.startsWith('{')) return jsonDecode(text) as Map<String, dynamic>;
    final match = RegExp(
      r'^autolink\s*\((.*)\)\s*;?$',
      dotAll: true,
    ).firstMatch(text);
    if (match == null) throw const FormatException('Not an Srun response');
    return jsonDecode(match.group(1)!) as Map<String, dynamic>;
  }

  static String? address(dynamic candidate) =>
      candidate is String &&
          InternetAddress.tryParse(candidate) != null &&
          candidate != '0.0.0.0' &&
          candidate != '::'
      ? candidate
      : null;

  static bool _isRateLimited(Map<String, dynamic> body) =>
      [body['error'], body['res']].any(
        (value) =>
            value is String &&
            value.trim().toLowerCase() == 'speed_limit_error',
      );

  static bool _reportsOffline(Map<String, dynamic> body) =>
      [body['error'], body['res'], body['error_msg']].any(
        (value) =>
            value is String && value.trim().toLowerCase() == 'not_online_error',
      );

  static PortalStatus _limited(Duration wait) => PortalStatus(
    PortalState.unavailable,
    reason: '校园门户限制了状态查询频率，请稍候再试',
    retryAfter: wait,
  );

  static PortalStatus parseStatus(
    Map<String, dynamic> body, {
    String? requestedIp,
  }) {
    if (_isRateLimited(body)) return _limited(_statusBackoff);
    final state = '${body['error'] ?? body['res'] ?? ''}'.trim().toLowerCase();
    final raw = body['data'];
    final data = raw is Map<String, dynamic> ? raw : body;
    final clientIp = address(data['client_ip']) ?? address(body['client_ip']);
    final onlineIp = address(data['online_ip']) ?? address(body['online_ip']);
    final ip = clientIp ?? onlineIp ?? requestedIp;
    final user =
        data['user_name'] ??
        data['username'] ??
        data['userName'] ??
        body['user_name'] ??
        body['username'] ??
        body['userName'];
    final domain = data['domain'] ?? body['domain'];
    if ((requestedIp != null &&
            ((clientIp != null && clientIp != requestedIp) ||
                (onlineIp != null && onlineIp != requestedIp))) ||
        (clientIp != null && onlineIp != null && clientIp != onlineIp)) {
      return const PortalStatus(
        PortalState.unavailable,
        reason: '门户报告的客户端地址发生变化',
      );
    }
    if (state == 'not_online_error') {
      return PortalStatus(PortalState.offline, ip: ip);
    }
    final success =
        const {'ok', 'success'}.contains(state) ||
        (state.isEmpty && body['code'] == 0);
    if (success &&
        user is String &&
        user.trim().isNotEmpty &&
        user.length <= 256 &&
        !RegExp(r'[\x00-\x1f\x7f]').hasMatch(user)) {
      final base = user.trim();
      final validDomain =
          domain is String &&
          RegExp(r'^@?[a-zA-Z0-9_.-]{1,100}$').hasMatch(domain);
      final name = validDomain && !base.contains('@')
          ? '$base${domain.startsWith('@') ? '' : '@'}$domain'
          : base;
      return PortalStatus(PortalState.online, ip: ip, user: name);
    }
    if (success && onlineIp != null) {
      return PortalStatus(
        PortalState.online,
        ip: ip,
        reason: '门户确认在线但没有提供登录账号',
      );
    }
    return PortalStatus(
      PortalState.unavailable,
      ip: clientIp,
      reason: '门户响应未能确认在线状态',
    );
  }

  // Srun Pro's own online check reads CONFIG.ip from the login page and
  // sends it to rad_user_info. Read only those config fields; do not execute JS
  // or follow redirects/alternate authentication hosts from the page.
  Future<String?> _proClientIp(PortalConfig portal) async {
    if (portal.uri.queryParameters['theme'] != 'pro') return null;
    try {
      return await _request(portal.uri, (response) async {
        if (response.statusCode != 200) return null;
        final bytes = <int>[];
        await for (final chunk in response) {
          if (bytes.length + chunk.length > 256 * 1024) return null;
          bytes.addAll(chunk);
        }
        final html = utf8.decode(bytes, allowMalformed: true);
        final config = RegExp(
          r'^\s*(?:var|let|const)\s+CONFIG\s*=\s*\{',
          multiLine: true,
        ).firstMatch(html);
        if (config == null) return null;
        final fields = html.substring(config.end).split(RegExp(r'[{}]')).first;
        String? field(String name) => RegExp(
          r'''(?:^|,)\s*'''
          '$name'
          r'''\s*:\s*(['"])([^'"\r\n]*)\1\s*(?:,|$)''',
        ).firstMatch(fields)?.group(2);
        if (field('acid') != portal.acId) return null;
        return address(field('ip'));
      });
    } catch (_) {
      return null; // Older layouts or failures fall back to discovery.
    }
  }

  @override
  Future<PortalStatus> status(PortalConfig portal, {String? ip}) async {
    final key = portal.uri.origin;
    final remaining = _statusRetryAt[key]?.difference(_now());
    if (remaining != null && remaining > Duration.zero) {
      return _limited(remaining);
    }
    _statusRetryAt.remove(key);

    Future<PortalStatus> query(String? clientIp) async {
      final response = await _api(portal, 'rad_user_info', {'ip': ?clientIp});
      final result = parseStatus(response, requestedIp: clientIp);
      final wait = result.retryAfter;
      if (wait != null) _statusRetryAt[key] = _now().add(wait);
      return result;
    }

    try {
      final scopedIp = ip ?? await _proClientIp(portal);
      if (scopedIp != null) return await query(scopedIp);
      final first = await query(null);
      if (first.retryAfter == null &&
          first.state != PortalState.online &&
          first.ip != null) {
        return await query(first.ip);
      }
      return first;
    } catch (error) {
      return PortalStatus(
        PortalState.unavailable,
        reason: _diagnostic(error, '状态查询'),
      );
    }
  }

  @override
  Future<LoginResult> logout(PortalConfig portal, PortalStatus session) async {
    if (session.state != PortalState.online ||
        address(session.ip) == null ||
        session.user == null ||
        session.user!.isEmpty) {
      return const LoginResult(LoginKind.blocked, '未能确认要退出的本机校园网会话');
    }
    try {
      final data = await _api(portal, 'srun_portal', {
        'action': 'logout',
        'username': session.user!,
        'ip': session.ip!,
        'ac_id': portal.acId,
      });
      if (_isRateLimited(data)) {
        return const LoginResult(LoginKind.throttled, '校园门户限制了退出请求频率，请稍候再试');
      }
      if (_logoutAlreadyOffline(data)) {
        return LoginResult(
          LoginKind.blocked,
          '门户报告目标账号已不在线，未确认本次注销${_codeSuffix(data)}',
        );
      }
      if (_logoutAcknowledged(data)) {
        return const LoginResult(LoginKind.accepted, '门户已受理退出请求，等待复查');
      }
      return LoginResult(LoginKind.blocked, '门户未确认退出${_codeSuffix(data)}');
    } catch (error) {
      return LoginResult(LoginKind.retryable, _diagnostic(error, '退出请求'));
    }
  }

  // The portal dictionary distinguishes E6503 (not online) from E6504
  // (logout succeeded). HTTP 200 only says that the endpoint replied.
  static bool _logoutAlreadyOffline(Map<String, dynamic> data) =>
      _reportsOffline(data) || _code(data) == 'E6503';

  static bool _logoutAcknowledged(Map<String, dynamic> data) {
    if (_logoutAlreadyOffline(data) || _isRateLimited(data)) return false;
    final status = '${data['error'] ?? data['res'] ?? ''}'.trim().toLowerCase();
    return const {'ok', 'success'}.contains(status) ||
        (status.isEmpty && data['code'] == 0) ||
        _code(data) == 'E6504';
  }

  static String _diagnostic(Object error, String step) {
    if (error is TimeoutException) return '$step超时';
    if (error is HandshakeException) return '$step：HTTPS 证书校验失败';
    if (error is SocketException) return '$step：无法连接校园门户';
    if (error is _PortalHttpStatus) return '$step：门户返回 HTTP ${error.code}';
    if (error is FormatException) return '$step：门户响应不是预期的 JSON 或 JSONP';
    return '$step未完成';
  }

  static String? _code(Map<String, dynamic> data) {
    for (final key in [
      'ecode',
      'error_msg',
      'ploy_msg',
      'message',
      'suc_msg',
    ]) {
      final raw = '${data[key] ?? ''}'.trim().toUpperCase();
      final found = RegExp(r'^(?:E[0-9]{4}|RD[0-9]{3})(?=$|[\s:：])')
          .firstMatch(raw)
          ?.group(0);
      if (found != null) return found;
      if (key == 'ecode' && RegExp(r'^[0-9]{4}$').hasMatch(raw)) return 'E$raw';
    }
    return null;
  }

  static String _codeSuffix(Map<String, dynamic> data) {
    final code = _code(data);
    return code == null ? '' : '（$code）';
  }

  @override
  Future<bool> internet() async {
    final done = Completer<bool>();
    var remaining = _probes.length;
    for (var index = 0; index < _probes.length; index++) {
      final endpoint = _probes[index];
      final channel = index == 0
          ? TraceChannel.cloudflare
          : TraceChannel.google;
      unawaited(() async {
        var ok = false;
        final clock = Stopwatch()..start();
        int? http;
        try {
          ok = await _request(Uri.parse(endpoint), (response) async {
            http = response.statusCode;
            return response.statusCode == 204;
          });
          final outcome = ok
              ? TraceOutcome.response
              : (http! >= 300 && http! < 400
                    ? TraceOutcome.redirect
                    : TraceOutcome.httpError);
          _report(
            PortalTrace(
              channel,
              outcome,
              clock.elapsedMilliseconds,
              http: http,
              result: ok ? 'reachable' : 'unexpected_status',
            ),
          );
        } catch (error) {
          _report(
            PortalTrace(
              channel,
              _failure(error),
              clock.elapsedMilliseconds,
              http: http,
              socketCode: error is SocketException
                  ? error.osError?.errorCode
                  : null,
            ),
          );
        }
        if (--remaining == 0 || ok) {
          if (!done.isCompleted) done.complete(ok);
        }
      }());
    }
    return done.future;
  }

  @override
  Future<LoginResult> login(
    PortalConfig portal,
    CampusAccount account,
    String ip, {
    required bool Function() stillAllowed,
  }) async {
    const canceled = LoginResult(LoginKind.canceled, '登录已取消');
    if (!stillAllowed() || address(ip) == null) return canceled;
    var step = '获取认证挑战';
    try {
      final response = await _api(portal, 'get_challenge', {
        'username': account.user,
        'ip': ip,
      });
      if (!stillAllowed()) return canceled;
      final token = response['challenge'];
      if (token is! String ||
          !RegExp(r'^[\x21-\x7e]{16,128}$').hasMatch(token)) {
        return classify(response, challenge: true);
      }
      final challengeIp = address(response['client_ip']);
      if (challengeIp != null && challengeIp != ip) {
        return const LoginResult(LoginKind.retryable, '网络地址发生变化');
      }
      final query = SrunSignature.parameters(
        user: account.user,
        password: account.password,
        ip: ip,
        acId: portal.acId,
        token: token,
      );
      step = '提交认证';
      return classify(await _api(portal, 'srun_portal', query));
    } catch (error) {
      return LoginResult(
        error is HandshakeException ? LoginKind.blocked : LoginKind.retryable,
        _diagnostic(error, step),
      );
    }
  }

  static LoginResult classify(
    Map<String, dynamic> data, {
    bool challenge = false,
  }) {
    final fields = [
      'error',
      'res',
      'error_msg',
      'suc_msg',
      'ecode',
      'ploy_msg',
      'message',
    ].map((key) => '${data[key] ?? ''}'.trim().toLowerCase()).toSet();
    final code = _code(data);
    if (code != null) fields.add(code.toLowerCase());
    bool any(Set<String> values) => fields.any(values.contains);
    if (any({
          'speed_limit_error',
          'e2532',
          'e2533',
          'password_lock',
          'account_locked',
          'too_many_attempts',
        }) ||
        fields.any(
          (s) =>
              s.contains('captcha') ||
              s.contains('验证码') ||
              s.contains('锁定') ||
              s.contains('次数超过') ||
              s.contains('间隔太短'),
        )) {
      return LoginResult(
        LoginKind.throttled,
        '门户限制了登录频率或要求人工验证，请在网页处理${_codeSuffix(data)}',
        wait: Duration(minutes: 5),
      );
    }
    if (any({
      'e2531',
      'e2536',
      'e2553',
      'e2616',
      'e6501',
      'e6506',
      'e6508',
      'password_error',
      'user_not_exist',
      'user_not_found',
      'balance_not_enough',
      'invalid_password',
    })) {
      return const LoginResult(LoginKind.accountRejected, '该账号的凭据或账户状态未通过认证');
    }
    // E2620 is handled by the school's web client as an account/device
    // limit; it does not attest that this client IP has an online session.
    if (!challenge && any({'e2620'})) {
      return const LoginResult(
        LoginKind.blocked,
        '门户返回 E2620：该账号已有在线记录或达到设备数限制。请在学校自助服务检查在线设备。',
      );
    }
    if (!challenge &&
        any({
          'ip_already_online_error',
          'ip_already_online',
          'already_online_error',
        })) {
      return const LoginResult(LoginKind.alreadyOnline, '门户提示当前会话已在线');
    }
    if (!challenge &&
        !any({'rd000'}) &&
        (any({'e0000', 'login_ok', 'login_success'}) ||
            const {
              'ok',
              'success',
            }.contains('${data['error'] ?? data['res']}'.toLowerCase()))) {
      return const LoginResult(LoginKind.accepted, '门户接受认证，正在确认在线状态');
    }
    if (any({
      'e6500',
      'no_response_data_error',
      'challenge_expire_error',
      'challenge_expired',
      'timeout',
    })) {
      return const LoginResult(LoginKind.retryable, '认证服务暂不可用');
    }
    return LoginResult(
      LoginKind.blocked,
      '${challenge ? '门户没有提供有效的认证参数' : '门户拒绝登录，可能须在网页处理'}${_codeSuffix(data)}',
    );
  }
}

class _PortalHttpStatus implements Exception {
  const _PortalHttpStatus(this.code);
  final int code;
}

class SrunSignature {
  static const _ordinary =
      'ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/';
  static const _portal =
      'LVoJPiCN2R8G90yg+hmFHuacZ1OWMnrsSTXkYpUq/3dlbfKwv6xztjI7DeBE45QA';
  static const _mask = 0xffffffff;

  static Map<String, String> parameters({
    required String user,
    required String password,
    required String ip,
    required String acId,
    required String token,
  }) {
    const n = '200', type = '1';
    final hmac = Hmac(
      md5,
      utf8.encode(token),
    ).convert(utf8.encode(password)).toString();
    final plain = jsonEncode({
      'username': user,
      'password': password,
      'ip': ip,
      'acid': acId,
      'enc_ver': 'srun_bx1',
    });
    final payload = base64Encode(_encode(plain.codeUnits, token.codeUnits));
    final info =
        '{SRBX1}${payload.split('').map((s) => s == '=' ? s : _portal[_ordinary.indexOf(s)]).join()}';
    final checksum = sha1
        .convert(
          utf8.encode(
            [
              user,
              hmac,
              acId,
              ip,
              n,
              type,
              info,
            ].map((value) => '$token$value').join(),
          ),
        )
        .toString();
    return {
      'action': 'login',
      'username': user,
      'password': '{MD5}$hmac',
      'os': 'Windows NT',
      'name': 'Windows',
      'double_stack': '0',
      'chksum': checksum,
      'info': info,
      'ac_id': acId,
      'ip': ip,
      'n': n,
      'type': type,
    };
  }

  static List<int> _words(List<int> bytes) =>
      List.generate((bytes.length + 3) ~/ 4, (i) {
        var word = 0;
        for (var j = 0; j < 4 && i * 4 + j < bytes.length; j++) {
          word |= bytes[i * 4 + j] << (8 * j);
        }
        return word & _mask;
      });

  // The pro portal packs JavaScript UTF-16 code units, not UTF-8 bytes.
  static List<int> _encode(List<int> bytes, List<int> key) {
    final words = _words(bytes)..add(bytes.length);
    final keys = _words(key);
    while (keys.length < 4) {
      keys.add(0);
    }
    var sum = 0, z = words.last;
    for (var round = 6 + 52 ~/ words.length; round > 0; round--) {
      sum = (sum + 0x9e3779b9) & _mask;
      final e = (sum >>> 2) & 3;
      for (var p = 0; p < words.length; p++) {
        final y = words[(p + 1) % words.length];
        final m =
            ((z >>> 5) ^ (y << 2)) +
            ((y >>> 3) ^ (z << 4) ^ (sum ^ y)) +
            (keys[(p & 3) ^ e] ^ z);
        z = words[p] = (words[p] + m) & _mask;
      }
    }
    return [
      for (final w in words)
        for (var j = 0; j < 4; j++) (w >>> (j * 8)) & 255,
    ];
  }
}
