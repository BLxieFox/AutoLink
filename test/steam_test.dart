import 'dart:io';

import 'package:autolink/src/steam.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  late Directory root;
  setUp(() async {
    root = await Directory.systemTemp.createTemp('autolink-library-');
    addTearDown(() => root.delete(recursive: true));
  });

  Future<void> manifest(
    Directory library,
    int id,
    String name,
    String folder, {
    int flags = 4,
  }) async {
    final file = File('${library.path}/steamapps/appmanifest_$id.acf');
    await file.parent.create(recursive: true);
    await file.writeAsString(
      '"AppState"\n{\n"name" "$name"\n"installdir" "$folder"\n"StateFlags" "$flags"\n}\n',
    );
  }

  test('reads current and legacy Steam libraries and skips missing or partial installs', () async {
    final second = await Directory('${root.path}/另一个库').create();
    final third = await Directory('${root.path}/Other').create();
    for (final lib in [root, second, third]) {
      await Directory('${lib.path}/steamapps/common/Game')
          .create(recursive: true);
    }
    String escaped(Directory dir) => dir.path.replaceAll('\\', r'\\');
    await File('${root.path}/steamapps/libraryfolders.vdf').writeAsString(
      '"libraryfolders"\n{\n"0"\n{\n"path"  "${escaped(root)}"\n}\n"1"\n{\n"path"\t"${escaped(second)}"\n}\n"2" "${escaped(third)}"\n}',
    );
    await manifest(root, 1, 'Game A', 'Game');
    await manifest(second, 2, 'Game B', 'Game', flags: 6);
    await manifest(third, 3, 'Game C', 'Game');
    await manifest(root, 4, 'Uninstalled', 'Missing');
    await manifest(root, 5, 'Partial', 'Game', flags: 2);
    await manifest(root, 6, 'Bad folder', '..');
    await manifest(root, 228980, 'Redistributables', 'Game');
    final games = await installedSteamGames(root.path);
    expect(games.map((g) => g.id), ['1', '2', '3']);
    expect(games[1].title, 'Game B');
  });

  test(
    'finds nested EXEs, removes duplicates and ranks game above launcher',
    () async {
      await manifest(root, 88, 'Test Game', 'Test');
      for (final name in [
        'Launcher.exe',
        'bin/Win64/Actual.EXE',
        'x86/actual.exe',
        'redist/Setup.exe',
        'not.exe.txt',
      ]) {
        await File('${root.path}/steamapps/common/Test/$name')
            .create(recursive: true);
      }
      final game = (await installedSteamGames(root.path)).single;
      expect(await game.executables(), ['actual.exe', 'launcher.exe']);
      expect(await installedSteamGames(''), isEmpty);
    },
  );
}
