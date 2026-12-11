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

  static ReleaseUpdate? newerFromJson(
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
    if (version.compareTo(installed) <= 0) return null;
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

  Future<ReleaseUpdate?> check(ReleaseVersion installed) async {
    final client = _client();
    try {
      return await (() async {
        final request = await client.getUrl(
          Uri.https('api.github.com', '/repos/$updateProject/releases/latest'),
        );
        request.followRedirects = false;
        request.headers.set(
          HttpHeaders.acceptHeader,
          'application/vnd.github+json',
        );
        request.headers.set(HttpHeaders.cacheControlHeader, 'no-cache');
        final response = await request.close();
        if (response.statusCode != 200) {
          throw HttpException('GitHub API HTTP ${response.statusCode}');
        }
        final data = BytesBuilder(copy: false);
        await for (final chunk in response.timeout(_idleTimeout)) {
          if (data.length + chunk.length > 512 * 1024) {
            throw const FormatException('Release metadata too large');
          }
          data.add(chunk);
        }
        return ReleaseUpdate.newerFromJson(
          jsonDecode(utf8.decode(data.takeBytes())) as Map<String, dynamic>,
          installed,
        );
      })().timeout(const Duration(seconds: 25));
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
      final response = await _downloadResponse(
        client,
        update.uri,
      ).timeout(const Duration(seconds: 30));
      if (response.contentLength != -1 &&
          response.contentLength != update.size) {
        throw const FormatException('Length differs from release metadata');
      }
      return await stageVerifiedInstaller(
        update,
        response.timeout(_idleTimeout),
        onProgress: onProgress,
      );
    } finally {
      client.close(force: true);
    }
  }

  Future<HttpClientResponse> _downloadResponse(
    HttpClient client,
    Uri uri,
  ) async {
    for (var i = 0; i <= 4; i++) {
      if (!trustedUpdateDownload(uri)) {
        throw const FormatException('Untrusted download address');
      }
      final request = await client.getUrl(uri);
      request.followRedirects = false;
      request.headers.set(HttpHeaders.acceptEncodingHeader, 'identity');
      final response = await request.close();
      if (response.statusCode == 200) return response;
      final target = response.headers.value(HttpHeaders.locationHeader);
      if (!const {301, 302, 303, 307, 308}.contains(response.statusCode) ||
          target == null) {
        throw HttpException('Installer HTTP ${response.statusCode}');
      }
      await response.listen(null).cancel();
      uri = uri.resolve(target);
    }
    throw const FormatException('Too many download redirects');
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
