import 'dart:async';
import 'dart:typed_data';
import 'dart:convert';
import 'dart:io';

import 'package:autolink/src/updater.dart';
import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';

// Route only the metadata requests to a local server in these tests.
class _DirectClient extends HttpOverrides {}

class _MetadataClient implements HttpClient {
  _MetadataClient(this.inner, this.port, this.requests);
  final HttpClient inner;
  final int port;
  final List<Uri> requests;

  @override
  set connectionTimeout(Duration? value) => inner.connectionTimeout = value;
  @override
  set userAgent(String? value) => inner.userAgent = value;
  @override
  Future<HttpClientRequest> getUrl(Uri url) {
    requests.add(url);
    return inner.getUrl(Uri.http('127.0.0.1:$port', url.path));
  }

  @override
  void close({bool force = false}) => inner.close(force: force);
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  final fixture = utf8.encode('test-only installer bytes, not an executable');
  final hash = sha256.convert(fixture);
  const installed = ReleaseVersion(1, 9, 0);
  Map<String, dynamic> asset({String? digest, String? name, int? size}) => {
    'name': name ?? 'AutoLink-Setup-1.10.0-Windows-x64.exe',
    'state': 'uploaded',
    'size': size ?? fixture.length,
    'digest': digest ?? 'sha256:$hash',
    'browser_download_url': 'https://not-trusted.invalid/installer.exe',
  };
  Map<String, dynamic> release({
    List<Map<String, dynamic>>? assets,
    String tag = 'v1.10.0',
    bool draft = false,
    bool prerelease = false,
  }) => {
    'tag_name': tag,
    'draft': draft,
    'prerelease': prerelease,
    'assets': assets ?? [asset()],
  };

  test(
    'release uses numeric versions and constructs the official download URL',
    () {
      final update = ReleaseCheck.fromJson(release(), installed).update!;
      expect(update.version.toString(), '1.10.0');
      expect(update.uri.host, 'github.com');
      expect(
        update.uri.path,
        '/BLxieFox/AutoLink/releases/download/v1.10.0/AutoLink-Setup-1.10.0-Windows-x64.exe',
      );
      expect(
        ReleaseCheck.fromJson(release(), installed).message,
        '可更新到 v1.10.0。',
      );
    },
  );

  test('same version reports the exact GitHub release', () {
    final check = ReleaseCheck.fromJson(
      release(),
      const ReleaseVersion(1, 10, 0),
    );
    expect(check.update, isNull);
    expect(check.message, '与 GitHub 正式版 v1.10.0 一致。');
  });

  test(
    'a local build ahead of GitHub is not reported as the latest release',
    () {
      final check = ReleaseCheck.fromJson(
        release(tag: 'v1.12.0', assets: []),
        const ReleaseVersion(1, 13, 0),
      );
      expect(check.update, isNull);
      expect(check.message, '本机 v1.13.0 高于 GitHub 正式版 v1.12.0。');
    },
  );

  test('rejects draft, prerelease and ambiguous or unverifiable assets', () {
    for (final invalid in [
      release(draft: true),
      release(prerelease: true),
      release(tag: 'v1.10.0-rc.1'),
      release(assets: [asset(), asset()]),
      release(assets: [asset(digest: '')]),
      release(assets: [asset(size: 0)]),
      release(assets: [asset(size: 256 * 1024 * 1024)]),
      release(assets: [asset(name: 'AutoLink-Setup.exe')]),
    ]) {
      expect(
        () => ReleaseCheck.fromJson(invalid, installed),
        throwsFormatException,
      );
    }
  });

  for (final status in [200, 403, 429, 502]) {
    test(
      'release API HTTP $status uses only the necessary endpoints',
      () async {
        final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
        addTearDown(() => server.close(force: true));
        final urls = <Uri>[];
        server.listen((request) async {
          final api = request.uri.path.startsWith('/repos/');
          request.response.statusCode = api ? status : 200;
          request.response.write(jsonEncode(release()));
          await request.response.close();
        });
        final result = await HttpOverrides.runZoned(
          () => const ReleaseUpdateService().check(installed),
          createHttpClient: (context) => _MetadataClient(
            _DirectClient().createHttpClient(context),
            server.port,
            urls,
          ),
        );
        expect(result.update!.version.toString(), '1.10.0');
        expect(urls.map((uri) => uri.toString()), [
          'https://api.github.com/repos/BLxieFox/AutoLink/releases/latest',
          if (status != 200) 'https://github.com/BLxieFox/AutoLink/releases/latest/download/AutoLink-update.json',
        ]);
      },
    );
  }

  test('restricts redirects to approved HTTPS hosts and ports', () {
    expect(
      trustedUpdateDownload(
        Uri.parse('https://release-assets.githubusercontent.com/app.exe'),
      ),
      true,
    );
    for (final url in [
      'http://github.com/a',
      'https://github.com.evil.invalid/a',
      'https://github.com:444/a',
      'https://x@github.com/a',
      'https://github.com/a#b',
    ]) {
      expect(trustedUpdateDownload(Uri.parse(url)), false, reason: url);
    }
  });

  test(
    'stages only verified data and detects a post-download alteration',
    () async {
      final update = ReleaseCheck.fromJson(release(), installed).update!;
      final root = await Directory.systemTemp.createTemp(
        'autolink-updater-test-',
      );
      addTearDown(() => root.delete(recursive: true));
      for (final stream in [
        Stream.value([0, ...fixture]),
        Stream.value(fixture.sublist(1)),
        Stream.value([0, ...fixture.sublist(1)]),
      ]) {
        await expectLater(
          stageVerifiedInstaller(update, stream, tempRoot: root),
          throwsFormatException,
        );
        expect(await root.list().toList(), isEmpty);
      }
      final progress = <double>[];
      final file = await stageVerifiedInstaller(
        update,
        Stream.fromIterable([fixture.sublist(0, 10), fixture.sublist(10)]),
        tempRoot: root,
        onProgress: progress.add,
      );
      expect(file.path, endsWith(update.name));
      expect(progress.last, 1);
      expect(await file.parent.list().length, 1);
      expect(await update.verify(file), true);
      await file.writeAsBytes([0, ...fixture.sublist(1)]);
      expect(await update.verify(file), false);
    },
  );

  for (final scenario in [
    'parallel',
    'ignored',
    'malformed',
    'truncated',
    'corrupt',
  ]) {
    test('installer ranges: $scenario', () async {
      final data = Uint8List(2 * 1024 * 1024 + 13);
      for (var i = 0; i < data.length; i++) {
        data[i] = i % 251;
      }
      final update = ReleaseCheck.fromJson(
        release(
          assets: [
            asset(size: data.length, digest: 'sha256:${sha256.convert(data)}'),
          ],
        ),
        installed,
      ).update!;
      final temp = await Directory.systemTemp.createTemp(
        'autolink-parts-test-',
      );
      addTearDown(() => temp.delete(recursive: true));
      var requests = 0, full = 0, active = 0, peak = 0;
      final ranges = <String>[];
      final firstWave = Completer<void>();
      Future<InstallerResponse> fetch(Uri uri, String? range) async {
        requests++;
        if (range == null || scenario == 'ignored') {
          full++;
          return (
            source: uri,
            status: 200,
            length: data.length,
            range: null,
            body: Stream<List<int>>.value(data),
          );
        }
        ranges.add(range);
        final bounds = range.substring(6).split('-').map(int.parse).toList();
        final a = bounds.first, b = bounds.last;
        Stream<List<int>> read() async* {
          active++;
          if (active > peak) peak = active;
          if (active == 4) firstWave.complete();
          if (scenario == 'parallel') {
            await firstWave.future.timeout(const Duration(seconds: 3));
          }
          if (a == 0) {
            await Future<void>.delayed(const Duration(milliseconds: 5));
          }
          final bytes = data.sublist(a, b + 1);
          if (a == 0 && scenario == 'corrupt') bytes[0]++;
          yield a == 0 && scenario == 'truncated' ? bytes.sublist(1) : bytes;
          active--;
        }

        return (
          source: uri,
          status: 206,
          length: b - a + 1,
          range: scenario == 'malformed' && a > 0
              ? 'bytes 0-2/3'
              : 'bytes $a-$b/${data.length}',
          body: read(),
        );
      }

      final progress = <double>[];
      final staged = downloadInstaller(
        update,
        fetch,
        tempRoot: temp,
        onProgress: progress.add,
      );
      if (scenario == 'corrupt') {
        await expectLater(staged, throwsFormatException);
        expect(full, 0);
        expect(await temp.list().length, 0);
        return;
      }
      final file = await staged;
      expect(await update.verify(file), isTrue);
      expect(await temp.list().length, 1);
      expect(progress.last, 1);
      if (scenario == 'parallel') {
        expect(peak, 4);
        expect(ranges.toSet().length, 4);
        expect(full, 0);
      } else {
        expect(full, 1);
        expect(requests, scenario == 'ignored' ? 1 : 5);
      }
    });
  }
}
