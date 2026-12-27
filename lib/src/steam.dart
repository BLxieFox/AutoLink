import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:isolate';

import 'profile.dart';

class SteamGame {
  const SteamGame(this.id, this.title, this.directory);

  final String id, title, directory;

  Future<List<String>> executables() {
    final root = directory;
    return Isolate.run(() => _scanExecutables(root));
  }
}

// Read Steam's local manifests only when the picker opens. Package and DLC
// lists can contain thousands of entries, so keep file parsing off the UI.
Future<List<SteamGame>> installedSteamGames(String root) =>
    Isolate.run(() => _scanLibraries(root));

String _join(String path, String name) => '$path${Platform.pathSeparator}$name';

final _field = RegExp(r'^\s*"([^"]+)"\s+"((?:\\.|[^"\\])*)"');
final _numeric = RegExp(r'^\d+$');
final _manifest = RegExp(r'^appmanifest_(\d+)\.acf$', caseSensitive: false);

Iterable<(String, String)> _fields(File file) sync* {
  if (file.lengthSync() > 4 * 1024 * 1024) return;
  for (final line in const LineSplitter().convert(file.readAsStringSync())) {
    final match = _field.firstMatch(line);
    if (match == null) continue;
    yield (
      match[1]!.toLowerCase(),
      match[2]!.replaceAll(r'\\', '\\').replaceAll(r'\"', '"'),
    );
  }
}

List<SteamGame> _scanLibraries(String root) {
  if (root.isEmpty) return [];
  final libraries = <String, String>{root.toLowerCase(): root};
  final folders = File(_join(_join(root, 'steamapps'), 'libraryfolders.vdf'));
  try {
    for (final (key, path) in _fields(folders)) {
      // Older clients store "1" "<library path>". Nested app sizes are numeric.
      if (key != 'path' && !_numeric.hasMatch(key)) continue;
      if (Platform.isWindows
          ? !RegExp(r'^[a-zA-Z]:[\\/]').hasMatch(path)
          : !path.startsWith('/')) {
        continue;
      }
      libraries[path.toLowerCase()] = path;
    }
  } on FileSystemException {
    // A single default library can exist without libraryfolders.vdf.
  } on FormatException {
    // The client may be rewriting the file.
  }
  final games = <String, SteamGame>{};
  for (final path in libraries.values) {
    final apps = Directory(_join(path, 'steamapps'));
    List<FileSystemEntity> files;
    try {
      files = apps.listSync(followLinks: false);
    } on FileSystemException {
      continue; // Disconnected or inaccessible drive.
    }
    for (final file in files.whereType<File>()) {
      final id = _manifest.firstMatch(file.uri.pathSegments.last)?[1];
      if (id == null || id == '228980') {
        continue; // Steamworks redistributables.
      }
      try {
        final data = <String, String>{};
        for (final (key, value) in _fields(file)) {
          if (const {'name', 'installdir', 'stateflags'}.contains(key)) {
            data.putIfAbsent(key, () => value);
          }
        }
        final title = data['name']?.trim() ?? '';
        final folder = data['installdir']?.trim() ?? '';
        final flags = int.tryParse(data['stateflags'] ?? '');
        if (title.isEmpty ||
            folder.isEmpty ||
            folder == '.' ||
            folder == '..' ||
            RegExp(r'[\\/:*?"<>|\x00-\x1f]').hasMatch(folder) ||
            (flags != null && (flags & 4) == 0)) {
          continue;
        }
        final location = _join(_join(apps.path, 'common'), folder);
        if (Directory(location).existsSync()) {
          games[id] = SteamGame(id, title, location);
        }
      } on FileSystemException {
        continue;
      } on FormatException {
        continue;
      }
    }
  }
  return games.values.toList()
    ..sort((a, b) => a.title.toLowerCase().compareTo(b.title.toLowerCase()));
}

Future<List<String>> _scanExecutables(String root) async {
  final queue = [Directory(root)];
  final names = <String>{};
  final clock = Stopwatch()..start();
  while (queue.isNotEmpty) {
    if (clock.elapsed > const Duration(seconds: 12)) {
      throw TimeoutException('Steam game scan timed out');
    }
    final directory = queue.removeLast();
    try {
      // Large games can have tens of thousands of assets in one directory.
      // Stream them so the picker never retains a full directory listing.
      await for (final entry in directory.list(followLinks: false)) {
        if (clock.elapsed > const Duration(seconds: 12)) {
          throw TimeoutException('Steam game scan timed out');
        }
        if (entry is Directory) {
          final name = entry.path
              .split(Platform.pathSeparator)
              .last
              .toLowerCase();
          if (!const {
            '_commonredist',
            'redist',
            'directx',
            'vcredist',
          }.contains(name)) {
            queue.add(entry);
          }
        } else if (entry is File && entry.path.toLowerCase().endsWith('.exe')) {
          final exe = parseGameExecutable(entry.path);
          if (exe != null) names.add(exe);
        }
      }
    } on FileSystemException {
      if (directory.path == root) rethrow;
    }
  }
  final helper = RegExp(
    r'crashreport|unins|setup|installer|prereq|launcher|helper|anticheat',
  );
  return names.toList()..sort((a, b) {
    final x = helper.hasMatch(a), y = helper.hasMatch(b);
    return x == y
        ? a.compareTo(b)
        : x
        ? 1
        : -1;
  });
}
