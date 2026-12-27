import 'dart:async';
import 'dart:convert';

import 'package:autolink/src/controller.dart';
import 'package:autolink/src/profile.dart';
import 'package:autolink/src/traffic.dart';
import 'package:autolink/src/website.dart';
import 'package:flutter_test/flutter_test.dart';

import 'controller_test.dart' show FakeNetwork, MemoryStore, healthy, profile;
import 'website_recovery_test.dart'
    show FakeWebsite, FakeWifi, available, failed;

class _Desktop extends FakeWifi {
  final running = <String>{};
  final islandFrames =
      <
        ({
          IslandSettings settings,
          DateTime? start,
          Duration? recovery,
          bool speak,
        })
      >[];
  final islandRates = <(String, String)>[];
  @override
  Future<void> configureIsland(
    IslandSettings settings, {
    required bool animations,
    DateTime? offlineSince,
    Duration? recoveredAfter,
    bool announce = false,
  }) async {
    islandFrames.add((
      settings: settings,
      start: offlineSince,
      recovery: recoveredAfter,
      speak: announce,
    ));
  }

  @override
  Future<void> islandTraffic(String down, String up) async =>
      islandRates.add((down, up));
  bool snapshotFails = false;
  final notices = <MonitorMode>[];
  final frames = <List<String>?>[];

  @override
  Future<bool> anyGameRunning(List<String> games) async {
    if (snapshotFails) throw StateError('snapshot failed');
    return games.any(running.contains);
  }

  @override
  Future<void> notifyMode(MonitorMode mode) async => notices.add(mode);

  @override
  Future<void> showTrafficOverlay(List<String>? lines) async =>
      frames.add(lines);
}

class _Counters implements DownloadMonitor {
  int calls = 0;
  final gate = Completer<DownloadTraffic?>();
  bool wait = false;
  static const heavy = DownloadTraffic(
    1024 * 1024,
    1024 * 1024,
    uploadBytesPerSecond: 4096,
  );

  @override
  Future<DownloadTraffic?> sample() async {
    calls++;
    return wait ? gate.future : heavy;
  }
}

void main() {
  Future<(LinkController, _Desktop, _Counters, FakeWebsite)> start(
    ModeSettings modes, {
    bool poll = false,
    bool overlayWait = false,
  }) async {
    final desktop = _Desktop();
    final sites = FakeWebsite();
    final counters = _Counters()..wait = overlayWait;
    final c = LinkController(
      MemoryStore(profile.copyWith(modes: modes)),
      FakeNetwork()..view = healthy,
      poll: poll,
      desktop: desktop,
      websiteProbe: sites,
      downloadMonitor: counters,
      delay: (_) async {},
    );
    addTearDown(c.dispose);
    await c.initialize(checkOnLoad: false);
    return (c, desktop, counters, sites);
  }

  test(
    'legacy profiles load daily defaults and new preferences round-trip',
    () {
      final oldJson =
          jsonDecode(const Profile().encode()) as Map<String, dynamic>;
      oldJson.remove('modes');
      final oldLook = oldJson['appearance'] as Map<String, dynamic>;
      for (final key in ['wallpaper', 'wallpaperShade', 'animations']) {
        oldLook.remove(key);
      }
      oldLook['liquidGlass'] = true;
      oldLook['surfaces'] = {
        'header': {'opacity': .3, 'blur': 9},
      };
      final legacy = Profile.decode(jsonEncode(oldJson));
      expect(legacy.modes.manual, MonitorMode.daily);
      expect(legacy.modes.overlay, false);
      expect(legacy.appearance.wallpaper, isEmpty);
      expect(legacy.appearance.animations, true);
      expect(legacy.appearance.toJson(), isNot(contains('liquidGlass')));
      expect(legacy.appearance.toJson(), isNot(contains('surfaces')));

      expect(parseGameExecutable(r'C:\Games\GAME.EXE '), 'game.exe');
      expect(parseGameExecutable('game.exe --arg'), isNull);
      expect(parseGameExecutable('ga*me.exe'), isNull);
      final settings = legacy.copyWith(
        modes: const ModeSettings(
          manual: MonitorMode.game,
          overlay: true,
          autoGame: false,
          games: ['GAME.EXE', 'game.exe', 'bad.dll'],
        ),
        appearance: const Appearance(
          wallpaper: r'C:\Test\bg.png',
          wallpaperShade: .4,
          animations: false,
        ),
      );
      final decoded = Profile.decode(settings.encode());
      expect(decoded.modes.manual, MonitorMode.game);
      expect(decoded.modes.overlay, true);
      expect(decoded.modes.autoGame, false);
      expect(decoded.modes.games, ['game.exe']);
      expect(decoded.appearance.animations, false);
      expect(decoded.appearance.wallpaper, settings.appearance.wallpaper);
      expect(decoded.appearance.wallpaperShade, .4);
    },
  );

  test('island preferences stay independent and ignore unknown fields', () {
    const options = IslandSettings(
      pinned: true,
      alerts: false,
      speech: false,
      text: '你好',
      fields: {
        IslandField.text,
        IslandField.cpu,
        IslandField.memory,
        IslandField.upload,
      },
    );
    final saved = Profile.decode(
      const Profile(modes: ModeSettings(island: options)).encode(),
    ).modes.island;
    expect(saved.toJson(), options.toJson());
    expect(saved.needsTraffic, true);
    expect(saved.copyWith(pinned: false, alerts: true).needsTraffic, false);
    expect(
      IslandSettings.fromJson({
        'fields': ['missing'],
      }).fields,
      isNotEmpty,
    );
    expect(IslandSettings.fromJson(null).alerts, false);
    expect(IslandSettings.fromJson(null).pinned, false);
  });

  test(
    'one alert per confirmed outage with the matching recovery duration',
    () async {
      var now = DateTime(2026, 12, 1, 15, 6, 7);
      final desktop = _Desktop();
      final sites = FakeWebsite();
      final c = LinkController(
        MemoryStore(
          profile.copyWith(
            modes: const ModeSettings(island: IslandSettings(alerts: true)),
          ),
        ),
        FakeNetwork(),
        poll: false,
        desktop: desktop,
        websiteProbe: sites,
        now: () => now,
      );
      addTearDown(c.dispose);
      await c.initialize(checkOnLoad: false);
      await c.refreshWebsite();
      expect(desktop.islandFrames, hasLength(1));
      await c.refreshWebsite();
      expect(desktop.islandFrames.last.start, now);
      expect(desktop.islandFrames.last.speak, true);
      expect(desktop.islandFrames.last.settings.pinned, false);
      now = now.add(const Duration(seconds: 9));
      await c.refreshWebsite();
      expect(desktop.islandFrames, hasLength(2));
      sites.respond = (_) => available;
      await c.refreshWebsite();
      await c.refreshWebsite();
      expect(desktop.islandFrames, hasLength(3));
      expect(desktop.islandFrames.last.start, isNull);
      expect(desktop.islandFrames.last.recovery, const Duration(seconds: 9));
      expect(desktop.islandFrames.last.speak, true);
    },
  );

  test(
    'pinned island can opt out of alerts during outages and keep its traffic',
    () async {
      const pinned = IslandSettings(pinned: true);
      final (c, d, counters, sites) = await start(
        const ModeSettings(manual: MonitorMode.game, island: pinned),
        poll: true,
      );
      await Future<void>.delayed(Duration.zero);
      expect(counters.calls, 1);
      expect(d.islandRates.last, ('1.00 MiB/s', '4.0 KiB/s'));
      expect(d.frames.last, isNull);
      await c.refreshWebsite();
      await c.refreshWebsite();
      expect(c.websiteOutageConfirmed, true);
      expect(d.islandFrames, hasLength(1));
      Future<void> update(IslandSettings settings) async {
        await c.save(
          c.profile.copyWith(modes: c.profile.modes.copyWith(island: settings)),
          affectsConnection: false,
        );
      }

      await update(pinned.copyWith(alerts: true));
      expect(d.islandFrames.last.start, isNotNull);
      expect(d.islandFrames.last.speak, false);
      await update(pinned);
      expect(d.islandFrames.last.start, isNull);
      expect(d.islandFrames.last.settings.pinned, true);
      sites.respond = (_) => available;
      await c.refreshWebsite();
      expect(d.islandFrames, hasLength(3));
      await update(pinned.copyWith(fields: {IslandField.clock}));
      expect(c.downloadTraffic, isNull);
    },
  );

  test('silent alerts never request speech', () async {
    final (c, d, _, sites) = await start(
      const ModeSettings(
        island: IslandSettings(alerts: true, speech: false),
        manual: MonitorMode.game,
      ),
    );
    await c.refreshWebsite();
    await c.refreshWebsite();
    sites.respond = (_) => available;
    await c.refreshWebsite();
    expect(d.islandFrames, hasLength(3));
    expect(d.islandFrames.any((frame) => frame.speak), false);
  });

  test('upload and download deltas handle counter resets independently', () {
    final meter = DownloadMeter();
    expect(
      meter.measure([const AdapterCounter('wifi', 100, 300)], Duration.zero),
      isNull,
    );
    final first = meter.measure([
      const AdapterCounter('wifi', 50, 430),
    ], const Duration(seconds: 1));
    expect(first?.bytesPerSecond, 0);
    expect(first?.uploadBytesPerSecond, 130);
    final second = meter.measure([
      const AdapterCounter('wifi', 250, 20),
    ], const Duration(seconds: 2));
    expect(second?.bytesPerSecond, 200);
    expect(second?.uploadBytesPerSecond, 0);
  });

  test('automatic mode lasts until all matching games exit; notice once per change', () async {
    final (c, desktop, _, _) = await start(
      const ModeSettings(games: ['a.exe', 'b.exe']),
    );
    await c.refreshGameMode();
    expect(desktop.notices, isEmpty);
    desktop.running.addAll(['a.exe', 'b.exe']);
    await c.refreshGameMode();
    expect(c.gameTriggered, true);
    desktop.running.remove('a.exe');
    await c.refreshGameMode();
    expect(desktop.notices, [MonitorMode.game]);
    desktop.running.clear();
    desktop.snapshotFails = true;
    await c.refreshGameMode();
    expect(c.monitorMode, MonitorMode.game);
    desktop.snapshotFails = false;
    await c.refreshGameMode();
    expect(c.monitorMode, MonitorMode.daily);
    expect(desktop.notices, [MonitorMode.game, MonitorMode.daily]);
    await c.save(
      c.profile.copyWith(
        modes: c.profile.modes.copyWith(manual: MonitorMode.game),
      ),
      affectsConnection: false,
    );
    desktop.running.add('a.exe');
    await c.refreshGameMode();
    desktop.running.clear();
    await c.refreshGameMode();
    expect(c.monitorMode, MonitorMode.game);
    expect(c.gameTriggered, false);
    expect(desktop.notices, [
      MonitorMode.game,
      MonitorMode.daily,
      MonitorMode.game,
    ]);
  });

  test(
    'game mode with overlay off never requests traffic for outage decisions',
    () async {
      final (c, desktop, counters, sites) = await start(
        const ModeSettings(manual: MonitorMode.game),
      );
      await c.monitorWebsite();
      await c.monitorWebsite();
      expect(counters.calls, 0);
      expect(sites.timeouts, everyElement(websiteTimeout));
      expect(c.downloadRechecking, false);
      expect(c.outageCount, 1);
      expect(desktop.disconnects, 1);
    },
  );

  test('game mode overlay can read both rates without blocking or deferring probes', () async {
    final (c, desktop, counters, sites) = await start(
      const ModeSettings(manual: MonitorMode.game, overlay: true),
      poll: true,
      overlayWait: true,
    );
    expect(counters.calls, 1);
    expect(desktop.frames.last, ['—', '—']);
    await c.refreshWebsite().timeout(const Duration(milliseconds: 500));
    await c.refreshWebsite().timeout(const Duration(milliseconds: 500));
    expect(c.outageCount, 1);
    expect(sites.timeouts, everyElement(websiteTimeout));
    counters.gate.complete(_Counters.heavy);
    await Future<void>.delayed(Duration.zero);
    expect(desktop.frames.last, ['1.00 MiB/s', '4.0 KiB/s']);
    await c.save(
      c.profile.copyWith(modes: c.profile.modes.copyWith(overlay: false)),
      affectsConnection: false,
    );
    expect(desktop.frames.last, isNull);
    expect(c.downloadTraffic, isNull);
  });

  test(
    'entering game mode bypasses a daily recheck already in flight',
    () async {
      final (c, _, _, sites) = await start(const ModeSettings());
      await c.refreshWebsite();
      await c.refreshWebsite();
      expect(c.downloadRechecking, true);
      final slow = Completer<WebsiteResult>();
      sites.respond = (_) => slow.future;
      final previous = c.refreshWebsite();
      expect(sites.timeouts.last, downloadRecheckTimeout);
      await c.save(
        c.profile.copyWith(
          modes: c.profile.modes.copyWith(manual: MonitorMode.game),
        ),
        affectsConnection: false,
      );
      sites.respond = (_) => failed;
      await c.refreshWebsite().timeout(const Duration(milliseconds: 500));
      expect(sites.timeouts.last, websiteTimeout);
      expect(c.outageCount, 1);
      slow.complete(available);
      await previous;
      expect(c.outageCount, 1);
      expect(c.websiteOutageConfirmed, true);
      expect(c.anyWebsiteReachable, false);
    },
  );
}
