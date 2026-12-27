import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';

const updateProject = 'BLxieFox/AutoLink';
final updateReleasesPage = Uri.https('github.com', '/$updateProject/releases');
const _maxInstaller = 128 * 1024 * 1024;
const _idleTimeout = Duration(seconds: 15);

class ReleaseVersion implements Comparable<ReleaseVersion> {
  const ReleaseVersion(this.major, this.minor, this.patch);
  final int major, minor, patch;

  static ReleaseVersion? parse(String input) {
    final match = RegExp(
      r'^(0|[1-9]\d{0,5})\.(0|[1-9]\d{0,5})\.(0|[1-9]\d{0,5})$',
    ).firstMatch(input);
    return match == null
        ? null
        : ReleaseVersion(
            int.parse(match[1]!),
            int.parse(match[2]!),
            int.parse(match[3]!),
          );
  }

  @override
  int compareTo(ReleaseVersion other) => major != other.major
      ? major.compareTo(other.major)
      : minor != other.minor
      ? minor.compareTo(other.minor)
      : patch.compareTo(other.patch);
  @override
  String toString() => '$major.$minor.$patch';
}

class ReleaseCheck {
  const ReleaseCheck._(this.installed, this.latest, this.update);

  final ReleaseVersion installed, latest;
  final ReleaseUpdate? update;

  String get message => switch (latest.compareTo(installed)) {
    > 0 => '可更新到 v$latest。',
    0 => '与 GitHub 正式版 v$latest 一致。',
    _ => '本机 v$installed 高于 GitHub 正式版 v$latest。',
  };

  factory ReleaseCheck.fromJson(
    Map<String, dynamic> json,
    ReleaseVersion installed,
  ) {
    final tag = json['tag_name'];
    final version = tag is String && tag.startsWith('v')
        ? ReleaseVersion.parse(tag.substring(1))
        : null;
    if (version == null ||
        json['draft'] != false ||
        json['prerelease'] != false) {
      throw const FormatException('Invalid stable release');
    }
    return ReleaseCheck._(
      installed,
      version,
      version.compareTo(installed) > 0
          ? ReleaseUpdate._fromAssets(json, version)
          : null,
    );
  }
}

class ReleaseUpdate {
  const ReleaseUpdate._(this.version, this.size, this.hash);
  final ReleaseVersion version;
  final int size;
  final String hash;
  String get name => 'AutoLink-Setup-$version-Windows-x64.exe';
  Uri get uri => Uri.https(
    'github.com',
    '/$updateProject/releases/download/v$version/$name',
  );

  factory ReleaseUpdate._fromAssets(
    Map<String, dynamic> json,
    ReleaseVersion version,
  ) {
    final assets = (json['assets'] as List?)
        ?.whereType<Map<String, dynamic>>()
        .where(
          (asset) => asset['name'] == 'AutoLink-Setup-$version-Windows-x64.exe',
        )
        .toList();
    if (assets == null || assets.length != 1) {
      throw const FormatException('Expected one Windows installer');
    }
    final asset = assets.single;
    final size = asset['size'];
    final digest = asset['digest'];
    if (asset['state'] != 'uploaded' ||
        size is! int ||
        size <= 0 ||
        size > _maxInstaller ||
        digest is! String ||
        !RegExp(r'^sha256:[0-9a-fA-F]{64}$').hasMatch(digest)) {
      throw const FormatException(
        'Missing or invalid installer verification data',
      );
    }
    return ReleaseUpdate._(version, size, digest.substring(7).toLowerCase());
  }

  Future<bool> verify(File file) async =>
      await file.length() == size &&
      (await sha256.bind(file.openRead()).single).toString() == hash;
}

bool trustedUpdateDownload(Uri uri) =>
    uri.scheme == 'https' &&
    uri.port == 443 &&
    uri.userInfo.isEmpty &&
    !uri.hasFragment &&
    const {
      'github.com',
      'release-assets.githubusercontent.com',
      'objects.githubusercontent.com',
    }.contains(uri.host);

class ReleaseUpdateService {
  const ReleaseUpdateService();

  HttpClient _client() => HttpClient()
    ..connectionTimeout = const Duration(seconds: 8)
    ..userAgent = 'AutoLink Windows updater';

  Future<ReleaseCheck> check(ReleaseVersion installed) async {
    try {
      return await _readRelease(installed, useManifest: false);
    } on IOException {
      // Network failures and HTTP errors can affect only the GitHub API.
    } on TimeoutException {
      // The release asset uses a different host and a fresh connection.
    }
    return _readRelease(installed, useManifest: true);
  }

  Future<ReleaseCheck> _readRelease(
    ReleaseVersion installed, {
    required bool useManifest,
  }) async {
    final client = _client();
    try {
      return await (() async {
        final HttpClientResponse response;
        if (useManifest) {
          final (asset, _) = await _downloadResponse(
            client,
            Uri.https(
              'github.com',
              '/$updateProject/releases/latest/download/AutoLink-update.json',
            ),
            null,
          );
          response = asset;
        } else {
          final request = await client.getUrl(
            Uri.https(
              'api.github.com',
              '/repos/$updateProject/releases/latest',
            ),
          );
          request.followRedirects = false;
          request.headers.set(
            HttpHeaders.acceptHeader,
            'application/vnd.github+json',
          );
          request.headers.set(HttpHeaders.cacheControlHeader, 'no-cache');
          response = await request.close();
        }
        if (response.statusCode != 200) {
          await response.listen(null).cancel();
          throw HttpException('Release metadata HTTP ${response.statusCode}');
        }
        final data = BytesBuilder(copy: false);
        await for (final chunk in response.timeout(_idleTimeout)) {
          if (data.length + chunk.length > 512 * 1024) {
            throw const FormatException('Release metadata too large');
          }
          data.add(chunk);
        }
        return ReleaseCheck.fromJson(
          jsonDecode(utf8.decode(data.takeBytes())) as Map<String, dynamic>,
          installed,
        );
      })().timeout(Duration(seconds: useManifest ? 15 : 10));
    } finally {
      client.close(force: true);
    }
  }

  Future<File> download(
    ReleaseUpdate update, {
    void Function(double)? onProgress,
  }) async {
    final client = _client()..autoUncompress = false;
    try {
      return await downloadInstaller(update, (uri, range) async {
        final (response, source) = await _downloadResponse(
          client,
          uri,
          range,
        ).timeout(const Duration(seconds: 30));
        return (
          source: source,
          status: response.statusCode,
          range: response.headers.value(HttpHeaders.contentRangeHeader),
          length: response.contentLength,
          body: response.timeout(_idleTimeout),
        );
      }, onProgress: onProgress);
    } finally {
      client.close(force: true);
    }
  }

  Future<(HttpClientResponse, Uri)> _downloadResponse(
    HttpClient client,
    Uri uri,
    String? range,
  ) async {
    for (var i = 0; i <= 4; i++) {
      if (!trustedUpdateDownload(uri)) {
        throw const FormatException('Untrusted download address');
      }
      final request = await client.getUrl(uri);
      request.followRedirects = false;
      request.headers.set(HttpHeaders.acceptEncodingHeader, 'identity');
      request.headers.set(HttpHeaders.cacheControlHeader, 'no-cache');
      if (range != null) request.headers.set(HttpHeaders.rangeHeader, range);
      final response = await request.close();
      if (response.statusCode == 200 || response.statusCode == 206) {
        return (response, uri);
      }
      final target = response.headers.value(HttpHeaders.locationHeader);
      await response.listen(null).cancel();
      if (!const {301, 302, 303, 307, 308}.contains(response.statusCode) ||
          target == null) {
        throw HttpException('Installer HTTP ${response.statusCode}');
      }
      uri = uri.resolve(target);
    }
    throw const FormatException('Too many download redirects');
  }
}

typedef InstallerResponse = ({
  Uri source,
  int status,
  int length,
  String? range,
  Stream<List<int>> body,
});

// Probe with the first real part. A server ignoring Range already sent the
// full installer, so use that body without making a duplicate request.
Future<File> downloadInstaller(
  ReleaseUpdate update,
  Future<InstallerResponse> Function(Uri uri, String? range) fetch, {
  Directory? tempRoot,
  void Function(double)? onProgress,
}) async {
  Future<File> single(InstallerResponse response) async {
    if (response.status != 200 ||
        (response.length != -1 && response.length != update.size)) {
      await response.body.listen(null).cancel();
      throw const FormatException('Invalid installer response');
    }
    return stageVerifiedInstaller(
      update,
      response.body,
      tempRoot: tempRoot,
      onProgress: onProgress,
    );
  }

  if (update.size < 2 * 1024 * 1024) {
    return single(await fetch(update.uri, null));
  }
  const parts = 4;
  int start(int i) => update.size * i ~/ parts;
  String span(int i) => '${start(i)}-${start(i + 1) - 1}';
  final InstallerResponse first;
  try {
    first = await fetch(update.uri, 'bytes=${span(0)}');
  } catch (_) {
    return await single(await fetch(update.uri, null));
  }
  if (first.status == 200) return single(first);
  final dir = await (tempRoot ?? Directory.systemTemp).createTemp(
    'AutoLink-parts-',
  );
  final files = List.generate(parts, (i) => File('${dir.path}/$i.part'));
  final clock = Stopwatch()..start();
  var bytes = 0, lastProgress = -100;
  var failed = false;

  Future<void> writePart(int i, Future<InstallerResponse> pending) async {
    try {
      final response = await pending;
      final size = start(i + 1) - start(i);
      if (failed ||
          response.status != 206 ||
          response.range != 'bytes ${span(i)}/${update.size}' ||
          (response.length != -1 && response.length != size)) {
        await response.body.listen(null).cancel();
        throw const FormatException('Invalid installer range');
      }
      final writer = await files[i].open(mode: FileMode.write);
      var count = 0;
      try {
        await for (final chunk in response.body) {
          count += chunk.length;
          if (failed ||
              count > size ||
              clock.elapsed > const Duration(minutes: 8)) {
            throw const FormatException('Installer range exceeded bounds');
          }
          await writer.writeFrom(chunk);
          bytes += chunk.length;
          if (clock.elapsedMilliseconds - lastProgress >= 100) {
            onProgress?.call(bytes / update.size);
            lastProgress = clock.elapsedMilliseconds;
          }
        }
        if (count != size) {
          throw const FormatException('Incomplete installer range');
        }
      } finally {
        await writer.close();
      }
    } catch (_) {
      failed = true;
      rethrow;
    }
  }

  try {
    try {
      // Wait for every writer to close before deleting partial files.
      await Future.wait([
        writePart(0, Future.value(first)),
        for (var i = 1; i < parts; i++)
          writePart(
            i,
            Future.sync(() => fetch(first.source, 'bytes=${span(i)}')),
          ),
      ]);
    } on FileSystemException {
      rethrow;
    } catch (_) {
      onProgress?.call(0);
      return await single(await fetch(update.uri, null));
    }
    Stream<List<int>> ordered() async* {
      for (final file in files) {
        yield* file.openRead();
      }
    }

    // Hash the ordered stream, not the completion order. A bad digest is fatal.
    final verified = await stageVerifiedInstaller(
      update,
      ordered(),
      tempRoot: tempRoot,
    );
    onProgress?.call(1);
    return verified;
  } finally {
    await dir.delete(recursive: true);
  }
}

// Staged under a private, per-attempt temp directory. Do not expose an .exe
// until both its length and its digest match the official release metadata.
Future<File> stageVerifiedInstaller(
  ReleaseUpdate update,
  Stream<List<int>> source, {
  Directory? tempRoot,
  void Function(double)? onProgress,
}) async {
  final directory = await (tempRoot ?? Directory.systemTemp).createTemp(
    'AutoLink-update-',
  );
  final part = File('${directory.path}${Platform.pathSeparator}installer.part');
  try {
    final writer = await part.open(mode: FileMode.write);
    var bytes = 0;
    final clock = Stopwatch()..start();
    var lastProgress = -100;
    Stream<List<int>> saveAndHash() async* {
      await for (final chunk in source) {
        bytes += chunk.length;
        if (bytes > update.size || clock.elapsed > const Duration(minutes: 8)) {
          throw const FormatException('Installer exceeded its download bounds');
        }
        await writer.writeFrom(chunk);
        yield chunk;
        if (clock.elapsedMilliseconds - lastProgress >= 100 ||
            bytes == update.size) {
          onProgress?.call(bytes / update.size);
          lastProgress = clock.elapsedMilliseconds;
        }
      }
    }

    late final Digest digest;
    try {
      digest = await sha256.bind(saveAndHash()).single;
      await writer.flush();
    } finally {
      await writer.close();
    }
    if (bytes != update.size || digest.toString() != update.hash) {
      throw const FormatException('Installer SHA-256 or size mismatch');
    }
    return await part.rename(
      '${directory.path}${Platform.pathSeparator}${update.name}',
    );
  } catch (_) {
    if (await part.exists()) await part.delete();
    await directory.delete();
    rethrow;
  }
}
