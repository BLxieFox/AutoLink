import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter/foundation.dart' show ValueNotifier;

import 'profile.dart';
import 'steam.dart';
import 'traffic.dart';
import 'updater.dart';

class WifiConnection {
  const WifiConnection(this.id, this.ssidBytes, this.profile, this.signal);
  final String id, profile;
  final Uint8List ssidBytes;
  final int signal;

  String get name {
    final text = utf8
        .decode(ssidBytes, allowMalformed: true)
        .replaceAll(RegExp(r'[\x00-\x1f\x7f]'), '�');
    return text.isEmpty ? '隐藏网络' : text;
  }

  bool sameAs(WifiConnection? other) =>
      other != null &&
      id == other.id &&
      profile == other.profile &&
      ssidBytes.length == other.ssidBytes.length &&
      Iterable<int>.generate(ssidBytes.length)
          .every((i) => ssidBytes[i] == other.ssidBytes[i]);

  Map<String, Object> get _target => {
    'id': id,
    'ssid': ssidBytes,
    'profile': profile,
  };
}

class DesktopAppInfo {
  const DesktopAppInfo(this.version, {required this.installed});
  final ReleaseVersion version;
  final bool installed;
}

class Desktop {
  static const channel = MethodChannel('autolink/desktop');
  Future<bool> startupEnabled() async =>
      await channel.invokeMethod<bool>('startupEnabled') ?? false;
  Future<void> setStartup(bool value) =>
      channel.invokeMethod<void>('setStartup', value);
  Future<DesktopAppInfo> appInfo() async {
    final info = await channel.invokeMapMethod<String, Object>('appInfo');
    final version = ReleaseVersion.parse(info?['version'] as String? ?? '');
    if (version == null) throw const FormatException('Invalid desktop version');
    return DesktopAppInfo(version, installed: info?['installed'] == true);
  }

  Future<List<SteamGame>> steamGames() async {
    final path = await channel.invokeMethod<String>('steamInstallPath');
    return installedSteamGames(path ?? '');
  }

  Future<List<String>> runningExecutables() async {
    final raw =
        await channel.invokeListMethod<String>('runningExecutables') ?? [];
    return raw.map(parseGameExecutable).whereType<String>().toSet().toList()
      ..sort();
  }

  Future<void> installUpdate(ReleaseUpdate update, File file) async {
    final info = await appInfo();
    if (!info.installed ||
        update.version.compareTo(info.version) <= 0 ||
        !await update.verify(file)) {
      throw const FormatException(
        'Installer is not valid for this copy of AutoLink',
      );
    }
    await Process.start(
      file.path,
      [
        '/CLOSEAPPLICATIONS',
        '/NORESTART',
        '/DIR=${File(Platform.resolvedExecutable).parent.path}',
      ],
      mode: ProcessStartMode.detached,
      workingDirectory: file.parent.path,
    );
    await channel.invokeMethod<void>('quit');
  }

  Future<void> updateTray(String status) async {
    try {
      await channel.invokeMethod<void>('trayStatus', status);
    } on MissingPluginException {
      // No shell integration on other platforms.
    } on PlatformException {
      // Tray availability must not affect the monitor.
    }
  }

  Future<void> hide() => channel.invokeMethod<void>('hide');
  Future<bool> anyGameRunning(List<String> games) async =>
      await channel.invokeMethod<bool>('anyGameRunning', games) ?? false;
  Future<void> notifyMode(MonitorMode mode) =>
      channel.invokeMethod<void>('notifyMode', mode == MonitorMode.game);
  Future<String?> pickGame() => channel.invokeMethod<String>('pickGame');
  Future<String?> pickWallpaper() =>
      channel.invokeMethod<String>('pickWallpaper');
  Future<void> configureIsland(
    IslandSettings settings, {
    required bool animations,
    DateTime? offlineSince,
    Duration? recoveredAfter,
  }) => channel.invokeMethod<void>('configureIsland', {
    ...settings.toJson(),
    'animations': animations,
    'since': offlineSince?.millisecondsSinceEpoch,
    'duration': recoveredAfter?.inSeconds,
  });

  Future<void> islandTraffic(String down, String up) =>
      channel.invokeMethod<void>('islandTraffic', [down, up]);

  Future<void> previewIslandStyle(IslandStyle style, String sample) =>
      channel.invokeMethod<void>('previewIslandStyle', {
        'style': style.toJson(),
        'sample': sample,
      });

  Future<void> previewIsland() => channel.invokeMethod<void>('previewIsland');

  Future<void> showTrafficOverlay(List<String>? lines) =>
      channel.invokeMethod<void>('trafficOverlay', lines);
  Future<void> openPortal(Uri uri) async {
    await Process.start('rundll32.exe', [
      'url.dll,FileProtocolHandler',
      uri.toString(),
    ], mode: ProcessStartMode.detached);
  }

  Future<WifiConnection?> currentWifi({String? interfaceId}) async {
    final value = await channel.invokeMapMethod<String, Object>(
      'wifiCurrent',
      interfaceId,
    );
    if (value == null) return null;
    return WifiConnection(
      value['id'] as String,
      value['ssid'] as Uint8List,
      value['profile'] as String,
      value['signal'] as int,
    );
  }

  Future<void> disconnectWifi(WifiConnection target) =>
      channel.invokeMethod<void>('wifiDisconnect', target._target);
  Future<void> connectWifi(WifiConnection target) =>
      channel.invokeMethod<void>('wifiConnect', target._target);

  final visible = ValueNotifier(true);

  void listen(void Function() check, {required bool hidden}) {
    visible.value = !hidden;
    channel.setMethodCallHandler((call) async {
      if (call.method == 'checkNow') check();
      if (call.method == 'visibility') visible.value = call.arguments == true;
    });
    if (hidden) {
      // A second launch may have activated this instance before Dart was ready.
      channel.invokeMethod<bool>('windowVisible').then((value) {
        if (value == true) visible.value = true;
      });
    }
  }
}

class WindowsDownloadMonitor implements DownloadMonitor {
  final _clock = Stopwatch()..start();
  final _meter = DownloadMeter();

  @override
  Future<DownloadTraffic?> sample() async {
    try {
      final raw = await Desktop.channel
          .invokeListMethod<List<Object?>>('downloadCounters')
          .timeout(const Duration(milliseconds: 150));
      if (raw == null) {
        _meter.resetBaseline();
        return null;
      }
      final rows = raw
          .map(
            (row) =>
                AdapterCounter(row[0] as String, row[1] as int, row[2] as int),
          )
          .toList();
      return _meter.measure(rows, _clock.elapsed);
    } catch (_) {
      _meter.resetBaseline();
      return null;
    }
  }
}

abstract interface class ProfileStore {
  Future<Profile> load();
  Future<void> save(Profile profile);
}

Directory windowsDataDirectory() => Directory(
  '${Platform.environment['LOCALAPPDATA'] ?? Platform.environment['USERPROFILE']}\\AutoLink',
);

class WindowsProfileStore implements ProfileStore {
  final Directory _directory = windowsDataDirectory();
  File get _file => File('${_directory.path}\\profile.dat');

  @override
  Future<Profile> load() async {
    if (!await _file.exists()) return const Profile();
    final raw = await Desktop.channel.invokeMethod<Uint8List>(
      'unprotect',
      await _file.readAsBytes(),
    );
    if (raw == null) throw const FormatException('Could not open profile');
    return Profile.decode(utf8.decode(raw));
  }

  @override
  Future<void> save(Profile profile) async {
    final sealed = await Desktop.channel.invokeMethod<Uint8List>(
      'protect',
      Uint8List.fromList(utf8.encode(profile.encode())),
    );
    if (sealed == null) {
      throw const FormatException('Could not protect profile');
    }
    await _directory.create(recursive: true);
    final temp = File('${_file.path}.tmp');
    try {
      await temp.writeAsBytes(sealed, flush: true);
      await temp.rename(_file.path);
    } finally {
      if (await temp.exists()) await temp.delete();
    }
  }
}
