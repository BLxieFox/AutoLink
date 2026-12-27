import 'dart:async';
import 'dart:io';

const defaultWebsite = 'https://www.baidu.com/';
const defaultWebsites = [
  defaultWebsite,
  'https://www.163.com/',
  'https://cp.cloudflare.com/generate_204',
];
const websiteInterval = Duration(seconds: 1);
const websiteTimeout = Duration(milliseconds: 850);
const websiteFailureRounds = 2;
const recoveryTarget = Duration(seconds: 3);
const maxWebsites = 5;
const websiteHistoryLimit = 30;

Uri? parseWebsite(String input) {
  final text = input.trim();
  if (text.isEmpty || RegExp(r'[\s\x00-\x1f\x7f\\]').hasMatch(text)) {
    return null;
  }
  final uri = Uri.tryParse(text.contains('://') ? text : 'https://$text');
  if (uri == null ||
      uri.scheme != 'https' ||
      !RegExp(r'^[a-z0-9.-]+\.[a-z0-9.-]+$').hasMatch(uri.host) ||
      uri.authority.contains('@') ||
      uri.hasQuery ||
      uri.hasFragment ||
      uri.port < 1 ||
      uri.port > 65535) {
    return null;
  }
  return uri;
}

String websiteHostKey(Uri uri) => uri.host
    .replaceFirst(RegExp(r'^www\.'), '')
    .replaceFirst(RegExp(r'\.$'), '');

List<Uri>? parseWebsiteList(Iterable<String> input) {
  final targets = <Uri>[];
  final hosts = <String>{};
  for (final line in input) {
    if (line.trim().isEmpty) continue;
    final uri = parseWebsite(line);
    if (uri == null || !hosts.add(websiteHostKey(uri))) return null;
    targets.add(uri);
    if (targets.length > maxWebsites) return null;
  }
  return targets.length >= 2 ? List.unmodifiable(targets) : null;
}

enum WebsiteOutcome {
  success('可达', true),
  httpError('可达 · 网站返回错误', true),
  redirect('可达 · 站内跳转', true),
  externalRedirect('不可达 · 出现站外跳转', false),
  timeout('不可达 · 超时', false),
  networkError('不可达 · DNS 或连接失败', false),
  tlsError('不可达 · TLS 失败', false),
  requestError('不可达 · 请求失败', false);

  const WebsiteOutcome(this.label, this.reachable);
  final String label;
  final bool reachable;
}

class WebsiteResult {
  const WebsiteResult(this.outcome, this.elapsed, {this.statusCode});
  final WebsiteOutcome outcome;
  final Duration elapsed;
  final int? statusCode;
  bool get reachable => outcome.reachable;
  String get diagnostics => [
    if (statusCode case final code?) 'HTTP $code',
    '${elapsed.inMilliseconds} ms',
  ].join(' · ');
}

abstract interface class WebsiteProbe {
  Future<WebsiteResult> check(Uri target, {Duration timeout = websiteTimeout});
}

class HttpsWebsiteProbe implements WebsiteProbe {
  final _clients = <Uri, HttpClient>{};

  void close() {
    for (final client in _clients.values) {
      client.close(force: true);
    }
    _clients.clear();
  }

  static WebsiteOutcome classify(Uri target, int code, String? location) {
    if (code >= 200 && code < 300) return WebsiteOutcome.success;
    if (code >= 300 && code < 400 && code != 304) {
      final redirect = location == null ? null : Uri.tryParse(location);
      final next = redirect == null ? null : target.resolveUri(redirect);
      return next != null &&
              next.scheme == target.scheme &&
              next.port == target.port &&
              !next.authority.contains('@') &&
              websiteHostKey(target) == websiteHostKey(next)
          ? WebsiteOutcome.redirect
          : WebsiteOutcome.externalRedirect;
    }
    return WebsiteOutcome.httpError;
  }

  @override
  Future<WebsiteResult> check(
    Uri target, {
    Duration timeout = websiteTimeout,
  }) async {
    final clock = Stopwatch()..start();
    // Keep healthy connections between rounds. A failed host only retires
    // its own sockets, leaving the other probes' time budgets intact.
    if (_clients.length >= maxWebsites && !_clients.containsKey(target)) {
      _clients.remove(_clients.keys.first)?.close();
    }
    final client = _clients.putIfAbsent(
      target,
      () => HttpClient()
        ..idleTimeout = const Duration(seconds: 3)
        ..findProxy = (_) => 'DIRECT',
    );
    var complete = false;
    try {
      return await (() async {
        final request = await client.headUrl(target);
        request.followRedirects = false;
        request.headers.set(HttpHeaders.cacheControlHeader, 'no-cache');
        final response = await request.close();
        await response.drain<void>();
        complete = true;
        return WebsiteResult(
          classify(
            target,
            response.statusCode,
            response.headers.value(HttpHeaders.locationHeader),
          ),
          clock.elapsed,
          statusCode: response.statusCode,
        );
      })().timeout(timeout);
    } on TimeoutException {
      return WebsiteResult(WebsiteOutcome.timeout, clock.elapsed);
    } on TlsException {
      return WebsiteResult(WebsiteOutcome.tlsError, clock.elapsed);
    } on SocketException {
      return WebsiteResult(WebsiteOutcome.networkError, clock.elapsed);
    } catch (_) {
      return WebsiteResult(WebsiteOutcome.requestError, clock.elapsed);
    } finally {
      if (!complete && identical(_clients[target], client)) {
        _clients.remove(target)?.close(force: true);
      }
    }
  }
}
