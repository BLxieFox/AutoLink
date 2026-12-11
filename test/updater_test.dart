import 'dart:convert';
import 'dart:io';

import 'package:autolink/src/updater.dart';
import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';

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
      final update = ReleaseUpdate.newerFromJson(release(), installed)!;
      expect(update.version.toString(), '1.10.0');
      expect(update.uri.host, 'github.com');
      expect(
        update.uri.path,
        '/BLxieFox/AutoLink/releases/download/v1.10.0/AutoLink-Setup-1.10.0-Windows-x64.exe',
      );
      expect(
        ReleaseUpdate.newerFromJson(release(), const ReleaseVersion(1, 10, 0)),
        isNull,
      );
      expect(
        ReleaseUpdate.newerFromJson(release(), const ReleaseVersion(2, 0, 0)),
        isNull,
      );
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
        () => ReleaseUpdate.newerFromJson(invalid, installed),
        throwsFormatException,
      );
    }
  });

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
      final update = ReleaseUpdate.newerFromJson(release(), installed)!;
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
}
