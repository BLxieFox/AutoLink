import 'dart:async';

import 'package:flutter/foundation.dart';

import 'activity.dart';
import 'desktop.dart';
import 'outages.dart';
import 'profile.dart';
import 'replay.dart';
import 'srun.dart';
import 'traffic.dart';
import 'website.dart';

enum LinkState {
  initial,
  online,
  degraded,
  external,
  unavailable,
  offline,
  unconfirmed,
  connecting,
  cooldown,
}

class ActionOutcome {
  const ActionOutcome(this.ok, this.message);
  final bool ok;
  final String message;
}

class LinkController extends ChangeNotifier {
  LinkController(
    this.store,
    this.network, {
    DateTime Function()? now,
    Future<void> Function(Duration)? delay,
    this.poll = true,
    this.journal,
    this.outageStore,
    this.desktop,
    this.websiteProbe,
    this.downloadMonitor,
  }) : _now = now ?? DateTime.now,
       _delay = delay ?? Future<void>.delayed;
  final ProfileStore store;
  final NetworkService network;
  final ActivityStore? journal;
  final OutageStore? outageStore;
  final List<NetworkOutage> _outages = [];
  int get outageCount => _outages.length;
  Iterable<NetworkOutage> outagesIn(OutageRange range) =>
      _outages.where(range.includes);
  bool outageStorageFailed = false;
  DateTime? _outageSaveRetryAt;
  bool _outageReadFailed = false, _outageWriting = false, _outageDirty = false;
  final Desktop? desktop;
  final WebsiteProbe? websiteProbe;
  final DownloadMonitor? downloadMonitor;
  DownloadTraffic? downloadTraffic;
  final _trafficHistory = <DownloadTraffic>[];
  List<DownloadTraffic> get trafficHistory =>
      List.unmodifiable(_trafficHistory);
  int downloadedThisSession = 0;
  bool downloadRechecking = false;
  bool get heavyDownload =>
      (downloadTraffic?.bytesPerSecond ?? 0) >= busyDownloadBytesPerSecond;
  bool _gameRunning = false;
  bool get gameTriggered => _gameRunning;
  MonitorMode get monitorMode =>
      _gameRunning ? MonitorMode.game : profile.modes.manual;
  Timer? _gameTimer, _overlayTimer;
  Future<void>? _gameFlight;
  Future<DownloadTraffic?>? _trafficFlight;
  int _gameGeneration = 0;
  Map<Uri, WebsiteResult> websiteResults = const {};
  DateTime? websiteCheckedAt;
  final _replay = ReplayBuffer();
  List<ProbeRound> replay() => _replay.snapshot();
  // Oldest first. Only completed rounds for the active target set are retained.
  final _websiteHistory = <Uri, List<bool>>{};
  List<bool> historyFor(Uri target) =>
      List.unmodifiable(_websiteHistory[target] ?? const <bool>[]);
  Duration? lastRecoveryTime;
  (WifiConnection, DateTime)? _lastWorkingWifi;
  bool _rememberingWifi = false;
  Completer<void>? _routineStatus;
  List<Uri>? _targets;
  List<Uri> get websiteTargets => _targets ??=
      parseWebsiteList(profile.websites) ?? parseWebsiteList(defaultWebsites)!;
  bool get anyWebsiteReachable =>
      websiteResults.values.any((item) => item.reachable);
  bool get websiteOutageConfirmed => _websiteFailures >= websiteFailureRounds;
  Timer? _websiteTimer;
  Future<void>? _websiteFlight;
  int _websiteRevision = 0, _websiteFailures = 0;
  DateTime? _nextRecoveryCheck, _nextWifiRepair;
  bool _recovering = false;
  bool journalFailed = false;
  bool _journalWriting = false, _journalDirty = false;
  final DateTime Function() _now;
  final Future<void> Function(Duration) _delay;
  final bool poll;
  Profile profile = const Profile();
  bool storageFailed = false, saving = false, busy = false, ready = false;
  bool? internetReachable;
  PortalStatus? lastPortal;
  LinkState state = LinkState.initial;
  String detail = '正在读取本机配置';
  DateTime? lastCheck, nextCheck, _retryAfter, _policyUntil;
  final List<Activity> _activity = [];
  Activity? get latestActivity => _activity.firstOrNull;
  List<Activity> get activity => List.unmodifiable(_activity);
  final Set<String> _rejected = {};
  bool _disposed = false, _pending = false, _editingAccount = false;
  int _revision = 0;
  Timer? _timer;
  String? _lastKnownAccount;

  final Map<TraceChannel, (String, DateTime)> _traceSeen = {};
  DateTime? _traceThrough;
  bool _traceInOperation = false;

  String? get currentIdentity =>
      lastPortal?.state == PortalState.online ? lastPortal?.user : null;
  CampusAccount? get currentAccount =>
      profile.accounts.where((a) => a.user == currentIdentity).firstOrNull;
  Object? _lastTray;
  void _emit() {
    if (_disposed) return;
    final system = desktop;
    if (system != null && ready) {
      final up = websiteResults.values.where((r) => r.reachable).length;
      final total = websiteResults.length;
      final pause = pausedUntil;
      final enabled =
          automaticEnabled && !storageFailed && profile.portal.isNotEmpty;
      final key = (
        up,
        total,
        websiteOutageConfirmed,
        monitorMode,
        enabled,
        pause,
      );
      if (key != _lastTray) {
        _lastTray = key;
        final connection = total == 0
            ? '等待检测'
            : websiteOutageConfirmed
            ? '公网连接中断'
            : up == 0
            ? '正在复核'
            : '公网可达 · $up/$total';
        final mode = monitorMode == MonitorMode.game ? '游戏模式' : '日常模式';
        final recovery = enabled
            ? '自动恢复开启'
            : pause == null
            ? '仅监测'
            : '暂停至 ${pause.toString().substring(11, 19)}';
        unawaited(
          system.updateTray('AutoLink · $connection\n$mode · $recovery'),
        );
      }
    }
    notifyListeners();
  }

  void _log(
    String message, [
    ActivityKind kind = ActivityKind.info,
    String? info,
  ]) {
    final prior = _activity.firstOrNull;
    if (prior?.message == message && prior?.detail == info) return;
    _activity.insert(0, Activity(message, kind, _now(), detail: info));
    if (_activity.length > activityLimit) _activity.removeLast();
    _writeJournal();
  }

  void recordTrace(PortalTrace entry) {
    if (_disposed || !ready) return;
    final now = _now();
    final previous = _traceSeen[entry.channel];
    final verbose = _traceInOperation || (_traceThrough?.isAfter(now) ?? false);
    if (entry.channel.routine &&
        !verbose &&
        previous != null &&
        previous.$1 == entry.signature &&
        now.difference(previous.$2) < const Duration(minutes: 3)) {
      return;
    }
    _traceSeen[entry.channel] = (entry.signature, now);
    final warning =
        entry.outcome != TraceOutcome.response ||
        const {
          'unknown',
          'speed_limit_error',
          'retryable',
          'accountRejected',
          'blocked',
          'throttled',
          'not_acknowledged',
          'already_offline',
        }.contains(entry.result);
    _log(
      '${entry.channel.label}：${entry.outcome.label}',
      warning ? ActivityKind.warning : ActivityKind.info,
      entry.detail,
    );
    _emit();
  }

  void recordStartupSetting(bool enabled, {required bool verified}) {
    if (!ready || _disposed) return;
    _log(
      verified ? 'Windows 自启动设置已更新' : 'Windows 自启动设置未生效',
      verified ? ActivityKind.success : ActivityKind.warning,
      '当前用户 Windows Run 注册项 · 目标：${enabled ? '用户登录时静默启动' : '不随用户登录启动'}',
    );
    _emit();
  }

  void _writeJournal() {
    if (journal == null) return;
    _journalDirty = true;
    if (_journalWriting) return;
    _journalWriting = true;
    unawaited(() async {
      while (_journalDirty) {
        _journalDirty = false;
        try {
          await journal!.save(List.of(_activity));
          if (journalFailed) {
            journalFailed = false;
            _emit();
          }
        } catch (_) {
          if (!journalFailed) {
            journalFailed = true;
            _emit();
          }
        }
      }
      _journalWriting = false;
    }());
  }

  void _writeOutages() {
    final target = outageStore;
    if (target == null || _outageReadFailed) return;
    _outageDirty = true;
    if (_outageWriting) return;
    _outageWriting = true;
    unawaited(() async {
      try {
        while (_outageDirty) {
          _outageDirty = false;
          var failed = false;
          try {
            await target.save(List.of(_outages));
          } catch (_) {
            failed = true;
          }
          if (outageStorageFailed != failed) {
            outageStorageFailed = failed;
            _emit();
          }
        }
      } finally {
        _outageWriting = false;
      }
    }());
  }

  void _updateOutages({
    required bool wasOutage,
    required bool reachable,
    required DateTime at,
  }) {
    final latest = _outages.firstOrNull;
    final unfinished = latest != null && latest.recoveredAt == null;
    if (!wasOutage && websiteOutageConfirmed && !unfinished) {
      _outages.insert(
        0,
        NetworkOutage(
          at,
          mode: monitorMode,
          automatic:
              automaticEnabled && profile.portal.isNotEmpty && !storageFailed,
          failures: [
            for (final result in websiteResults.values) result.outcome,
          ],
        ),
      );
      _writeOutages();
    } else if (reachable && unfinished) {
      // The first good sample after reopening the app can close the same
      // incident; restarting during an outage never adds another count.
      _outages[0] = latest.recover(at);
      lastRecoveryTime = _outages[0].duration;
      if (lastRecoveryTime case final elapsed?) {
        _log(
          '至少一个检测网站恢复可达',
          ActivityKind.success,
          '从判定断网到检测到恢复：${elapsed.inMilliseconds} ms · 目标 ${recoveryTarget.inSeconds} 秒',
        );
      }
      _writeOutages();
    } else if (outageStorageFailed &&
        !_outageReadFailed &&
        _outages.isNotEmpty &&
        !_outageWriting) {
      // Retry temporary I/O failures less often than the probe loop below.
      final retryAt = _outageSaveRetryAt;
      if (retryAt == null || !at.isBefore(retryAt)) {
        _outageSaveRetryAt = at.add(const Duration(seconds: 30));
        _writeOutages();
      }
    }
  }

  void _set(LinkState value, String message) {
    if ((state != value || detail != message) &&
        value != LinkState.connecting) {
      _log(
        message,
        value == LinkState.online
            ? ActivityKind.success
            : value == LinkState.cooldown || value == LinkState.degraded
            ? ActivityKind.warning
            : ActivityKind.info,
      );
    }
    state = value;
    detail = message;
    _emit();
  }

  Future<void> initialize({
    bool checkOnLoad = true,
    bool hiddenLaunch = false,
  }) async {
    try {
      if (journal case final source?) {
        _activity.addAll((await source.load()).take(activityLimit));
      }
    } catch (_) {
      journalFailed = true;
    }
    try {
      if (outageStore case final source?) {
        _outages.addAll(await source.load());
        lastRecoveryTime = _outages
            .map((item) => item.duration)
            .whereType<Duration>()
            .firstOrNull;
      }
    } catch (_) {
      _outageReadFailed = true;
      outageStorageFailed = true;
    }
    try {
      profile = await store.load();
      _targets = null;
    } catch (_) {
      storageFailed = true;
      _log('无法读取本机配置；已停用自动登录，原文件未覆盖。', ActivityKind.warning);
    }
    if (_disposed) return;
    ready = true;
    _log(
      '监测服务已启动',
      ActivityKind.info,
      hiddenLaunch ? '启动方式：托盘静默启动' : '启动方式：打开主窗口',
    );
    _syncGameRules();
    _syncIsland();
    _syncOverlay();
    _emit();
    if (checkOnLoad) {
      if (websiteProbe != null) unawaited(monitorWebsite());
      await check();
    }
  }

  Future<bool> save(Profile next, {bool affectsConnection = true}) async {
    if (saving || !ready || storageFailed || _disposed) return false;
    saving = true;
    if (affectsConnection) ++_revision;
    _emit();
    var saved = false;
    try {
      await store.save(next);
      if (_disposed) return false;
      if (affectsConnection) {
        if (next.portal != profile.portal) {
          _lastKnownAccount = null;
          _policyUntil = null;
          lastPortal = null;
        }
        final previous = {
          for (final account in profile.accounts) account.id: account,
        };
        _rejected.removeWhere((id) {
          final account = next.accounts.where((a) => a.id == id).firstOrNull;
          return next.portal != profile.portal ||
              account == null ||
              account.user != previous[id]?.user ||
              account.password != previous[id]?.password;
        });
        _retryAfter = null;
      }
      final websiteChanged = !listEquals(next.websites, profile.websites);
      final oldMode = monitorMode;
      final oldSettings = profile.modes;
      final animationsChanged =
          profile.appearance.animations != next.appearance.animations;
      profile = next;
      if (oldSettings.autoGame != next.modes.autoGame ||
          !listEquals(oldSettings.games, next.modes.games)) {
        _syncGameRules();
      }
      if (animationsChanged || oldSettings.island != next.modes.island) {
        _syncIsland();
      }
      _modeChanged(oldMode);
      if (oldMode == monitorMode &&
          (oldSettings.overlay != next.modes.overlay ||
              oldSettings.island.needsTraffic !=
                  next.modes.island.needsTraffic)) {
        _syncOverlay();
      }
      if (websiteChanged) {
        _targets = null;
        ++_websiteRevision;
        _websiteFlight = null;
        _websiteHistory.clear();
        _replay.clear();
        websiteResults = const {};
        downloadRechecking = false;
        websiteCheckedAt = null;
        internetReachable = null;
        _websiteFailures = 0;
        _syncIsland();
        _nextRecoveryCheck = null;
        if (poll) unawaited(monitorWebsite());
      }
      saved = true;
      _log(affectsConnection ? '连接配置已保存' : '本机偏好已保存');
      return true;
    } catch (_) {
      _log('配置保存失败，原设置未修改。', ActivityKind.warning);
      return false;
    } finally {
      saving = false;
      _emit();
      if (saved && affectsConnection && !_disposed) {
        if (busy) {
          _pending = true;
        } else {
          unawaited(check());
        }
      }
    }
  }

  void _syncGameRules() {
    _gameTimer?.cancel();
    ++_gameGeneration;
    if (!profile.modes.autoGame || profile.modes.games.isEmpty) {
      _gameRunning = false;
      return;
    }
    if (!poll || desktop == null) return;
    _gameTimer = Timer.periodic(
      const Duration(seconds: 1),
      (_) => unawaited(refreshGameMode()),
    );
    unawaited(refreshGameMode());
  }

  Future<void> refreshGameMode() async {
    final system = desktop;
    final settings = profile.modes;
    if (_disposed ||
        !ready ||
        system == null ||
        !settings.autoGame ||
        settings.games.isEmpty) {
      return;
    }
    final generation = _gameGeneration;
    if (_gameFlight case final flight?) {
      await flight;
      if (!_disposed && generation != _gameGeneration) return;
      // A scheduled lookup can share the current scan, but changed rules
      // must be read immediately after it completes.
      if (_lastScanGeneration == generation) return;
      return refreshGameMode();
    }
    _lastScanGeneration = generation;
    final flight = _scanGames(system, settings.games, generation);
    _gameFlight = flight;
    try {
      await flight;
    } finally {
      _gameFlight = null;
    }
  }

  int _lastScanGeneration = -1;

  Future<void> _scanGames(
    Desktop system,
    List<String> games,
    int generation,
  ) async {
    try {
      final found = await system
          .anyGameRunning(games)
          .timeout(const Duration(milliseconds: 500));
      if (_disposed || generation != _gameGeneration || _gameRunning == found) {
        return;
      }
      final previous = monitorMode;
      _gameRunning = found;
      _modeChanged(previous);
      _emit();
    } catch (_) {
      // A failed snapshot is not evidence that the game exited.
    }
  }

  void _modeChanged(MonitorMode previous) {
    final current = monitorMode;
    if (current == previous) return;
    final label = current == MonitorMode.game ? '游戏模式' : '日常模式';
    _log(
      '已切换到$label',
      ActivityKind.info,
      _gameRunning ? '已检测到游戏进程' : '按手动模式设置监测',
    );
    if (profile.modes.island.modeAlerts) unawaited(_notifyMode(current));
    if (current == MonitorMode.game && downloadRechecking) {
      // Don't wait for a pending/ongoing daily-only long timeout. Preserve
      // normal failed rounds and the current recovery/incident state.
      downloadRechecking = false;
      ++_websiteRevision;
      _websiteFlight = null;
      if (poll) unawaited(monitorWebsite());
    }
    if (current == MonitorMode.game && !profile.modes.needsTraffic) {
      downloadTraffic = null;
      _trafficHistory.clear();
    }
    _syncOverlay();
  }

  Future<void> _notifyMode(MonitorMode mode) async {
    try {
      await desktop?.notifyMode(mode);
    } catch (_) {
      // A platform notification failure must not roll back the mode.
    }
  }

  void _syncIsland({Duration? recoveredAfter}) {
    final settings = profile.modes.island;
    final start = settings.alerts && websiteOutageConfirmed
        ? _outages.firstOrNull?.detectedAt
        : null;
    unawaited(_sendIsland(settings, start, recoveredAfter));
  }

  Future<void> _sendIsland(
    IslandSettings settings,
    DateTime? start,
    Duration? duration,
  ) async {
    try {
      await desktop?.configureIsland(
        settings,
        animations: profile.appearance.animations,
        offlineSince: start,
        recoveredAfter: duration,
      );
    } catch (_) {
      // A display failure must never delay or disable automatic recovery.
    }
  }

  void _syncOverlay() {
    _overlayTimer?.cancel();
    if (_disposed || desktop == null) return;
    unawaited(_renderOverlay(downloadTraffic));
    if (!profile.modes.needsTraffic) {
      if (monitorMode == MonitorMode.game) {
        downloadTraffic = null;
        _trafficHistory.clear();
      }
      return;
    }
    if (poll && (monitorMode == MonitorMode.game || websiteProbe == null)) {
      unawaited(_sampleOverlay());
      _overlayTimer = Timer.periodic(
        const Duration(seconds: 1),
        (_) => unawaited(_sampleOverlay()),
      );
    }
  }

  Future<void> _sampleOverlay() async {
    final traffic = await _sampleTraffic();
    if (_disposed ||
        !profile.modes.needsTraffic ||
        (monitorMode != MonitorMode.game && websiteProbe != null)) {
      return;
    }
    _applyTraffic(traffic);
    _emit();
  }

  void _applyTraffic(DownloadTraffic? traffic) {
    downloadTraffic = traffic;
    if (traffic != null) {
      downloadedThisSession = traffic.sessionBytes;
      if (_trafficHistory.length == websiteHistoryLimit) {
        _trafficHistory.removeAt(0);
      }
      _trafficHistory.add(traffic);
    } else {
      _trafficHistory.clear();
    }
    if (profile.modes.needsTraffic) {
      unawaited(_renderOverlay(traffic, sample: true));
    }
  }

  Future<void> _renderOverlay(
    DownloadTraffic? traffic, {
    bool sample = false,
  }) async {
    final system = desktop;
    if (system == null) return;
    final mode = profile.modes;
    final down = traffic == null
        ? '—'
        : formatDownload(traffic.bytesPerSecond, rate: true);
    final up = traffic == null
        ? '—'
        : formatDownload(traffic.uploadBytesPerSecond, rate: true);
    try {
      await Future.wait([
        if (mode.overlay || !sample)
          system.showTrafficOverlay(mode.overlay ? [down, up] : null),
        if (mode.island.needsTraffic) system.islandTraffic(down, up),
      ]);
    } catch (_) {
      // Counter display never affects recovery decisions.
    }
  }

  Future<void> refreshStatus() async {
    await (refreshWebsite(), check(observeOnly: true)).wait;
  }

  Future<void> refreshWebsite({bool fresh = false}) async {
    if (_disposed || !ready || websiteProbe == null) return;
    if (_websiteFlight case final flight?) {
      final revision = _websiteRevision;
      await flight;
      if (fresh && revision == _websiteRevision) {
        await refreshWebsite();
      }
      return;
    }
    final targets = websiteTargets;
    final revision = _websiteRevision;
    late final Future<void> flight;
    flight = _sample(targets, revision).whenComplete(() {
      if (identical(_websiteFlight, flight)) _websiteFlight = null;
    });
    _websiteFlight = flight;
    await flight;
  }

  Future<void> _sample(List<Uri> targets, int revision) async {
    // Start every request before awaiting the round; a slow host never
    // serializes or extends the other hosts' individual deadlines.
    final daily = monitorMode == MonitorMode.daily;
    final longer = daily && downloadRechecking;
    final timeout = longer ? downloadRecheckTimeout : websiteTimeout;
    final (results, traffic) = await (
      Future.wait(targets.map((target) => _probe(target, timeout))),
      daily ? _sampleTraffic() : Future<DownloadTraffic?>.value(),
    ).wait;
    if (_disposed || revision != _websiteRevision) return;
    final useTraffic = daily && monitorMode == MonitorMode.daily;
    if (useTraffic) _applyTraffic(traffic);
    downloadRechecking = false;
    final previous = websiteResults;
    websiteResults = Map.unmodifiable(Map.fromIterables(targets, results));
    for (final target in targets) {
      final history = _websiteHistory.putIfAbsent(target, () => []);
      if (history.length == websiteHistoryLimit) history.removeAt(0);
      history.add(websiteResults[target]!.reachable);
    }
    final checkedAt = _now();
    final gap = checkedAt.difference(websiteCheckedAt ?? checkedAt);
    websiteCheckedAt = checkedAt;
    // Two isolated failures on opposite sides of a sleep are not consecutive.
    if (!websiteOutageConfirmed &&
        (gap.isNegative || gap > const Duration(seconds: 5))) {
      _websiteFailures = 0;
    }
    final reachable = anyWebsiteReachable;
    final wasOutage = websiteOutageConfirmed;
    internetReachable = reachable;
    final maybeCongested =
        useTraffic &&
        heavyDownload &&
        results.every((result) => result.outcome == WebsiteOutcome.timeout);
    if (reachable) {
      _websiteFailures = 0;
      _nextRecoveryCheck = null;
    } else if (!wasOutage) {
      if (!longer &&
          maybeCongested &&
          previous.isNotEmpty &&
          previous.values.every(
            (item) => item.outcome == WebsiteOutcome.timeout,
          ) &&
          _websiteFailures == websiteFailureRounds - 1) {
        downloadRechecking = true;
        _log(
          '下载流量较高，延长一次网站复核；暂不判定断网或重连',
          ActivityKind.info,
          '接收 ${formatDownload(traffic!.bytesPerSecond, rate: true)} · 复核限时 ${downloadRecheckTimeout.inMilliseconds} ms',
        );
      } else {
        ++_websiteFailures;
      }
    }
    _replay.add(
      ProbeRound(
        checkedAt,
        List.unmodifiable(results),
        useTraffic
            ? traffic
            : profile.modes.needsTraffic
            ? downloadTraffic
            : null,
        daily ? MonitorMode.daily : MonitorMode.game,
        websiteOutageConfirmed,
      ),
    );
    _updateOutages(wasOutage: wasOutage, reachable: reachable, at: checkedAt);
    if (websiteOutageConfirmed != wasOutage && profile.modes.island.alerts) {
      _syncIsland(
        recoveredAfter: reachable ? lastRecoveryTime ?? Duration.zero : null,
      );
    }
    for (final MapEntry(key: target, value: result) in websiteResults.entries) {
      if (previous[target]?.outcome == result.outcome &&
          previous[target]?.statusCode == result.statusCode) {
        continue;
      }
      _log(
        maybeCongested ? '网站探测超时 · 下载流量较高' : '网站探测：${result.outcome.label}',
        result.reachable || maybeCongested
            ? ActivityKind.info
            : ActivityKind.warning,
        'HTTPS HEAD · ${target.authority} · ${result.diagnostics}',
      );
    }
    if (!wasOutage && websiteOutageConfirmed) {
      _log(
        '连续 $websiteFailureRounds 轮：${targets.length} 个检测网站全部不可达',
        ActivityKind.warning,
      );
    }
    if (reachable && automaticEnabled && profile.portal.isNotEmpty) {
      unawaited(_rememberWifi());
    }
    _emit();
  }

  Future<void> _rememberWifi() async {
    final wifi = desktop;
    if (wifi == null || _rememberingWifi || _disposed) return;
    _rememberingWifi = true;
    final observedAt = _now();
    try {
      final connection = await wifi.currentWifi();
      if (!_disposed && anyWebsiteReachable) {
        _lastWorkingWifi = connection == null || connection.profile.isEmpty
            ? null
            : (connection, observedAt);
      }
    } catch (_) {
      _lastWorkingWifi = null;
    } finally {
      _rememberingWifi = false;
    }
  }

  Future<DownloadTraffic?> _sampleTraffic() {
    return _trafficFlight ??= _readTraffic().whenComplete(
      () => _trafficFlight = null,
    );
  }

  Future<DownloadTraffic?> _readTraffic() async {
    try {
      return await downloadMonitor?.sample();
    } catch (_) {
      return null;
    }
  }

  Future<WebsiteResult> _probe(Uri uri, Duration timeout) async {
    try {
      return await websiteProbe!.check(uri, timeout: timeout);
    } catch (_) {
      return const WebsiteResult(WebsiteOutcome.requestError, Duration.zero);
    }
  }

  Future<void> monitorWebsite() async {
    if (_disposed || !ready || websiteProbe == null) return;
    _websiteTimer?.cancel();
    final revision = _websiteRevision;
    final clock = Stopwatch()..start();
    await refreshWebsite();
    if (_disposed || revision != _websiteRevision) return;
    if (poll) {
      final remaining = websiteInterval - clock.elapsed;
      const minimum = Duration(milliseconds: 20);
      _websiteTimer?.cancel();
      _websiteTimer = Timer(
        remaining > minimum ? remaining : minimum,
        () => unawaited(monitorWebsite()),
      );
    }
    await _maybeRecover();
  }

  DateTime? get pausedUntil => profile.pausedUntil(_now());
  bool get automaticEnabled => profile.autoConnect && pausedUntil == null;

  Future<bool> pauseRecovery(Duration duration) async {
    if (busy ||
        !profile.autoConnect ||
        profile.portal.isEmpty ||
        duration <= Duration.zero ||
        duration > const Duration(hours: 24)) {
      return false;
    }
    final until = _now().add(duration);
    final ok = await save(
      profile.copyWith(pauseUntilMs: until.millisecondsSinceEpoch),
    );
    if (ok) {
      _lastWorkingWifi = null;
      _log(
        '已定时暂停自动恢复',
        ActivityKind.info,
        '暂停至 ${until.toString().substring(0, 19)}',
      );
      _emit();
    }
    return ok;
  }

  bool get _canRecover =>
      !_disposed &&
      !storageFailed &&
      !saving &&
      (!busy || _routineStatus != null) &&
      !_editingAccount &&
      profile.portal.isNotEmpty &&
      automaticEnabled &&
      websiteOutageConfirmed;

  Future<void> _maybeRecover() async {
    if (!_canRecover ||
        _recovering ||
        (_nextRecoveryCheck?.isAfter(_now()) ?? false)) {
      return;
    }
    _recovering = true;
    final revision = _revision;
    bool allowed() => _canRecover && revision == _revision;
    try {
      _log('检测网站全部不可达，启动自动恢复', ActivityKind.warning);
      final wifi = desktop;
      Future<void>? pendingStatus;
      if (wifi != null && !(_nextWifiRepair?.isAfter(_now()) ?? false)) {
        WifiConnection? target;
        var alreadyDisconnected = false;
        try {
          target = await wifi.currentWifi();
          if (target == null) {
            final previous = _lastWorkingWifi;
            if (previous != null &&
                !_now().isBefore(previous.$2) &&
                _now().difference(previous.$2) < const Duration(seconds: 20)) {
              target = previous.$1;
              alreadyDisconnected = true;
            }
          }
        } catch (_) {
          _log('Windows 未提供当前 Wi-Fi 状态', ActivityKind.warning);
        }
        if (!allowed()) return;
        if (target != null && target.profile.isNotEmpty) {
          // A background portal read is observational. Retire its result so
          // a slow HTTP reply doesn't hold up local Windows Wi-Fi recovery.
          if (_routineStatus case final status?) {
            pendingStatus = status.future;
            _routineStatus = null;
            busy = false;
          }
          _nextWifiRepair = _now().add(const Duration(minutes: 1));
          _log(
            alreadyDisconnected
                ? '自动恢复：直接连回掉线前的 Wi-Fi'
                : '自动恢复：短暂断开并重连当前 Wi-Fi',
          );
          await changeLocalWifi(
            wifi,
            target,
            reconnect: true,
            alreadyDisconnected: alreadyDisconnected,
            automaticAllowed: () =>
                revision == _revision && automaticEnabled && !_editingAccount,
          );
          if (_disposed || revision != _revision) return;
          if (!anyWebsiteReachable) await refreshWebsite(fresh: true);
          if (anyWebsiteReachable) {
            await pendingStatus;
            if (_disposed || revision != _revision) return;
            _set(LinkState.initial, '网站已恢复可达；正在复查校园会话');
            await check(observeOnly: true);
            return;
          }
          if (!allowed()) return;
        }
      }
      // Keep authentication serialized with a read that was retired above.
      await (pendingStatus ?? _routineStatus?.future);
      if (allowed()) await check(recover: true);
    } finally {
      if (revision == _revision && websiteOutageConfirmed) {
        _nextRecoveryCheck = _now().add(const Duration(seconds: 10));
      }
      _recovering = false;
    }
  }

  Future<bool?> _legacyInternet() async {
    if (websiteProbe == null) return await network.internet();
    return null;
  }

  Future<bool> _verifyInternet() async {
    if (websiteProbe == null) return network.internet();
    await refreshWebsite(fresh: true);
    return anyWebsiteReachable;
  }

  Future<void> check({
    bool manual = false,
    bool observeOnly = false,
    bool recover = false,
  }) async {
    if (busy || saving || !ready || _disposed) {
      // A timer can expire during a profile write. Rearm it even when the
      // write fails or only changes the appearance.
      if (saving && !busy && !_disposed && poll) _schedule();
      return;
    }
    _timer?.cancel();
    nextCheck = null;
    busy = true;
    _traceInOperation = manual || observeOnly;
    final routine = websiteProbe != null && !manual && !observeOnly && !recover
        ? Completer<void>()
        : null;
    _routineStatus = routine;
    bool ownsOperation() =>
        routine == null || identical(_routineStatus, routine);
    final revision = _revision;
    bool active() => !_disposed && revision == _revision && ownsOperation();
    _emit();
    try {
      final config = PortalConfig.parse(profile.portal);
      if (config == null) {
        lastPortal = null;
        _set(LinkState.unconfirmed, '尚未配置校园门户，请在「连接设置」填写学校登录入口。');
        return;
      }
      final (campus, legacyInternet) = await (
        network.status(config),
        _legacyInternet(),
      ).wait;
      if (!active()) return;
      lastPortal = campus;
      final internet = legacyInternet ?? anyWebsiteReachable;
      if (websiteProbe == null) internetReachable = internet;
      final monitoring = websiteProbe != null && !manual && !recover;
      lastCheck = _now();
      if (campus.state == PortalState.online) {
        _retryAfter = null;
        final account = currentAccount;
        if (account != null) _lastKnownAccount = account.id;
        _set(
          internet ? LinkState.online : LinkState.degraded,
          internet ? '校园网认证在线，网站可达' : '校园网认证在线；网站可达性请见主页，不会注销现有会话换号',
        );
        return;
      }
      if (campus.state == PortalState.unavailable) {
        if (campus.retryAfter != null) {
          _set(LinkState.unconfirmed, campus.reason ?? '门户状态查询需要等待');
          return;
        }
        _set(
          internet ? LinkState.external : LinkState.unavailable,
          internet ? '公网可用，未连接到配置的校园门户' : campus.reason ?? '校园门户暂不可达',
        );
        return;
      }
      if (internet && !manual && automaticEnabled) {
        _set(LinkState.unconfirmed, '公网可用，但门户未确认校园会话；不会自动重复登录');
        return;
      }
      if (observeOnly || monitoring || (_editingAccount && !manual)) {
        _set(
          LinkState.offline,
          automaticEnabled ? '门户报告本机未认证；网站可达性请见主页' : '门户未查到本机在线会话，自动恢复已暂停',
        );
        return;
      }
      if (storageFailed || (!automaticEnabled && !manual)) {
        _set(
          LinkState.offline,
          storageFailed ? '配置不可用；未发送登录凭据' : '门户未查到本机在线会话，自动认证已暂停',
        );
        return;
      }
      if (config.isHttp && !profile.httpConsent) {
        _set(LinkState.offline, '请在「连接设置」确认信任此 HTTP 门户后再登录');
        return;
      }
      if (campus.ip == null) {
        _set(LinkState.offline, '门户未提供当前客户端 IP，暂不尝试认证');
        return;
      }
      final now = _now();
      if (_policyUntil?.isAfter(now) ?? false) {
        _set(LinkState.cooldown, '门户要求等待或人工处理；冷却期间不会发送登录请求');
        return;
      }
      if (manual) {
        _retryAfter = null;
        _rejected.clear();
      }
      if (_retryAfter?.isAfter(now) ?? false) {
        _set(LinkState.cooldown, '本轮未能恢复，正在等待下一次重连');
        return;
      }
      final eligible = profile.accounts.where((a) => a.enabled).toList();
      if (eligible.isEmpty) {
        _set(LinkState.offline, '添加并启用一个校园网账号以开始自动登录');
        return;
      }
      // A healthy backup becomes sticky until it fails or is disabled. The
      // explicit order is otherwise used, including on a fresh process start.
      final previous = eligible.indexWhere((a) => a.id == _lastKnownAccount);
      if (previous > 0) eligible.insert(0, eligible.removeAt(previous));
      final queue = (profile.fallback ? eligible : eligible.take(1))
          .where((a) => !_rejected.contains(a.id))
          .toList();
      if (queue.isEmpty) {
        _set(LinkState.offline, '候选账号已被拒绝，请更新凭据或手动检查');
        return;
      }
      final ip = campus.ip!;
      for (var index = 0; index < queue.length; index++) {
        final account = queue[index];
        if (index > 0) {
          _log('切换至下一启用的备用账号');
          await _delay(const Duration(seconds: 11));
        }
        for (var attempt = 1; attempt <= profile.attempts; attempt++) {
          if (!active()) return;
          if (recover && anyWebsiteReachable) {
            _set(LinkState.unconfirmed, '网站已恢复，停止自动认证和账号切换');
            return;
          }
          if (index > 0 || attempt > 1) {
            // The user may have switched Wi-Fi, or another process may have
            // authenticated while the login was backing off.
            final latest = await network.status(config);
            if (!active()) return;
            lastPortal = latest;
            lastCheck = _now();
            if (latest.state == PortalState.online) {
              final reachable = await _verifyInternet();
              if (!active()) return;
              internetReachable = reachable;
              _lastKnownAccount = currentAccount?.id;
              _set(
                reachable ? LinkState.online : LinkState.degraded,
                reachable ? '校园网认证在线，公网探测正常' : '校园网认证在线，但公网探测未通过',
              );
              return;
            }
            if (latest.state != PortalState.offline || latest.ip != ip) {
              _set(LinkState.unavailable, '网络状态已变化，将在下一轮重新检查');
              return;
            }
          }
          if (recover && anyWebsiteReachable) {
            _set(LinkState.unconfirmed, '网站已恢复，停止自动认证和账号切换');
            return;
          }
          _set(
            LinkState.connecting,
            '正在认证 ${account.name} · 第 $attempt/${profile.attempts} 次',
          );
          final slot =
              profile.accounts.indexWhere((a) => a.id == account.id) + 1;
          _log('账号 #$slot · 发起第 $attempt 次认证');
          final result = await network.login(
            config,
            account,
            ip,
            stillAllowed: () => active() && (!recover || !anyWebsiteReachable),
          );
          if (!active()) return;
          if (result.kind == LoginKind.canceled) {
            _set(
              LinkState.unconfirmed,
              recover && anyWebsiteReachable ? '网站已恢复，已停止自动认证' : '认证已取消',
            );
            return;
          }
          _log(
            '账号 #$slot · ${result.message}',
            result.kind == LoginKind.accepted ||
                    result.kind == LoginKind.alreadyOnline
                ? ActivityKind.info
                : ActivityKind.warning,
          );
          if (result.kind == LoginKind.throttled ||
              result.kind == LoginKind.blocked) {
            _policyUntil = _now().add(
              result.wait ?? Duration(seconds: profile.cooldown),
            );
            _log(result.message, ActivityKind.warning);
            _set(LinkState.cooldown, result.message);
            return;
          }
          if (result.kind == LoginKind.accountRejected) {
            _rejected.add(account.id);
            break;
          }
          if (result.kind == LoginKind.accepted ||
              result.kind == LoginKind.alreadyOnline) {
            for (var verify = 0; verify < 3; verify++) {
              await _delay(Duration(seconds: verify == 0 ? 1 : 2));
              if (!active()) return;
              final confirmed = await network.status(config, ip: ip);
              if (!active()) return;
              lastPortal = confirmed;
              lastCheck = _now();
              if (confirmed.state == PortalState.online) {
                _lastKnownAccount = currentAccount?.id;
                final connected = await _verifyInternet();
                if (!active()) return;
                internetReachable = connected;
                _retryAfter = null;
                _set(
                  connected ? LinkState.online : LinkState.degraded,
                  connected ? '校园网已恢复，公网探测正常' : '校园网认证已恢复，但公网探测未通过',
                );
                return;
              }
            }
            _log('门户响应登录后，在线查询仍未确认会话', ActivityKind.warning);
            final recovered = await _verifyInternet();
            if (!active()) return;
            internetReachable = recovered;
            if (recovered || result.kind == LoginKind.alreadyOnline) {
              _retryAfter = _now().add(Duration(seconds: profile.cooldown));
              _set(
                LinkState.unconfirmed,
                recovered ? '公网可用，但门户未确认校园会话；已停止重试' : '门户提示已在线，但在线查询未确认；暂不重复登录',
              );
              return;
            }
            if (lastPortal?.state != PortalState.offline ||
                lastPortal?.ip != ip) {
              _retryAfter = _now().add(Duration(seconds: profile.cooldown));
              _set(LinkState.cooldown, '无法确认当前网络的认证状态，暂不切换账号');
              return;
            }
          } else if (attempt == profile.attempts) {
            _retryAfter = _now().add(Duration(seconds: profile.cooldown));
            _set(LinkState.cooldown, '认证服务未响应；暂不切换账号');
            return;
          }
          if (attempt < profile.attempts) {
            await _delay(const Duration(seconds: 11));
            if (!active()) return;
          }
        }
      }
      if (queue.every((a) => _rejected.contains(a.id))) {
        _set(LinkState.offline, '候选账号已被拒绝，请更新凭据或手动检查');
      } else {
        _retryAfter = _now().add(Duration(seconds: profile.cooldown));
        _set(LinkState.cooldown, '已尝试可用账号，等待下一轮重连');
      }
    } catch (_) {
      if (active()) _set(LinkState.unavailable, '本轮监测未完成，将自动重新检查');
    } finally {
      routine?.complete();
      if (ownsOperation()) {
        _routineStatus = null;
        if (_traceInOperation) {
          _traceThrough = _now().add(const Duration(seconds: 5));
        }
        _traceInOperation = false;
        busy = false;
        if (!_disposed) {
          if (_pending && !saving) {
            _pending = false;
            unawaited(check());
          } else {
            if (poll) _schedule();
            _emit();
          }
        }
      }
    }
  }

  void setAccountEditing(bool editing) => _editingAccount = editing;

  void _endOperation() {
    _traceInOperation = false;
    _traceThrough = _now().add(const Duration(seconds: 5));
    busy = false;
    if (_disposed) return;
    _pending = false;
    if (poll) _schedule();
    _emit();
  }

  Future<ActionOutcome> validateAccount(CampusAccount account) async {
    if (!ready || busy || saving || storageFailed || _disposed) {
      return const ActionOutcome(false, '后台正在处理其他操作，请稍后再验证。');
    }
    final config = PortalConfig.parse(profile.portal);
    if (config == null) {
      return const ActionOutcome(false, '请先在「连接设置」填写学校登录入口。');
    }
    if (config.isHttp && !profile.httpConsent) {
      return const ActionOutcome(false, '请先在「连接设置」确认信任此 HTTP 门户，再验证账号。');
    }
    if (_policyUntil?.isAfter(_now()) ?? false) {
      return const ActionOutcome(false, '门户正在冷却，请稍后再试或在网页处理验证。');
    }
    _timer?.cancel();
    nextCheck = null;
    busy = true;
    _traceInOperation = true;
    final revision = _revision;
    bool active() => !_disposed && revision == _revision;
    ActionOutcome fail(String detail) {
      _log('账号验证未通过：$detail', ActivityKind.warning);
      return ActionOutcome(false, detail);
    }

    _log('开始验证待保存的账号');
    _emit();
    try {
      final before = await network.status(config);
      if (!active()) return const ActionOutcome(false, '验证已取消。');
      lastPortal = before;
      lastCheck = _now();
      if (before.state == PortalState.online) {
        return fail('本机已有在线会话，门户无法核验新密码。请先退出当前校园网，再添加或更改账号。');
      }
      if (before.state != PortalState.offline || before.ip == null) {
        return fail(before.reason ?? '无法确定本机的校园网状态，请先连接校网。');
      }
      final result = await network.login(
        config,
        account,
        before.ip!,
        stillAllowed: active,
      );
      if (!active()) return const ActionOutcome(false, '验证已取消。');
      if (result.kind == LoginKind.throttled ||
          result.kind == LoginKind.blocked) {
        _policyUntil = _now().add(
          result.wait ?? Duration(seconds: profile.cooldown),
        );
      }
      if (result.kind != LoginKind.accepted) {
        return fail(
          result.kind == LoginKind.alreadyOnline
              ? '门户提示已有在线会话，无法确认这次输入的密码。'
              : result.message,
        );
      }
      for (var i = 0; i < 4; i++) {
        await _delay(Duration(seconds: i == 0 ? 1 : 2));
        if (!active()) return const ActionOutcome(false, '验证已取消。');
        final confirmed = await network.status(config, ip: before.ip);
        if (!active()) return const ActionOutcome(false, '验证已取消。');
        lastPortal = confirmed;
        lastCheck = _now();
        if (confirmed.state == PortalState.online) {
          if (confirmed.user != account.user) {
            return fail('门户显示在线的是其他账号，未保存输入的凭据。');
          }
          internetReachable = await _verifyInternet();
          if (!active()) return const ActionOutcome(false, '验证已取消。');
          _retryAfter = null;
          _log('账号验证通过：门户确认该账号已上线', ActivityKind.success);
          _set(
            internetReachable == true ? LinkState.online : LinkState.degraded,
            '已确认新验证的校园网会话在线',
          );
          return const ActionOutcome(true, '账号验证通过');
        }
      }
      return fail('门户接收了请求，但未确认这个账号上线。凭据未保存，可到校园网页检查。');
    } catch (_) {
      return fail('校园门户认证未完成，请稍后重试。');
    } finally {
      _endOperation();
    }
  }

  Future<ActionOutcome> logoutCurrent([PortalStatus? expected]) async {
    if (!ready || saving || busy || _disposed) {
      return const ActionOutcome(false, '后台正在处理其他操作，请稍后再退出。');
    }
    if (expected != null && !expected.isIdentifiedSession) {
      return const ActionOutcome(false, '未确认本机在线会话，请在校园门户网页退出。');
    }
    final config = PortalConfig.parse(profile.portal);
    if (config == null) {
      return const ActionOutcome(false, '请先在「连接设置」填写学校登录入口。');
    }
    _timer?.cancel();
    nextCheck = null;
    busy = true;
    _traceInOperation = true;
    _emit();
    ActionOutcome fail(String detail) {
      _log('退出未确认：$detail', ActivityKind.warning);
      return ActionOutcome(false, detail);
    }

    try {
      // status(config) already queries the current client, using the Pro
      // portal's explicit IP when available. Avoid two back-to-back reads.
      bool active() =>
          !_disposed && PortalConfig.parse(profile.portal)?.uri == config.uri;
      Future<PortalStatus> readSession() async {
        final first = await network.status(config);
        final wait = first.retryAfter;
        if (wait == null || !active()) return first;
        _log(
          '门户状态查询限频，等待后复查',
          ActivityKind.warning,
          '等待 ${(wait.inMilliseconds / 1000).ceil()} 秒',
        );
        await _delay(wait);
        return active() ? await network.status(config) : first;
      }

      final live = await readSession();
      if (!active()) return const ActionOutcome(false, '退出已取消。');
      lastPortal = live;
      lastCheck = _now();
      if (expected != null &&
          live.isIdentifiedSession &&
          (live.ip != expected.ip || live.user != expected.user)) {
        return fail('本机当前会话已变化，未发送退出请求；请确认新显示的账号后再试。');
      }
      // A deliberate disconnect also pauses reconnect if the gateway cannot
      // identify a session, so opening the official portal won't cause relogin.
      if (profile.autoConnect &&
          !await save(profile.copyWith(autoConnect: false))) {
        return fail('无法保存暂停自动重连的设置，未发送退出请求。');
      }
      if (!active()) {
        return const ActionOutcome(false, '连接设置已变化，退出已取消。');
      }
      if (!live.isIdentifiedSession) {
        final reason = switch (live.state) {
          PortalState.offline => '门户未查到本机 IP 在此入口的在线记录',
          PortalState.online => '门户未提供完整的本机会话信息',
          PortalState.unavailable => live.reason ?? '门户未能确认当前会话',
        };
        _set(LinkState.unconfirmed, '$reason；自动重连已暂停');
        return fail('$reason，未发送退出请求。自动重连已暂停。');
      }
      _log('请求退出已确认的本机校园网会话');
      final receipt = await network.logout(config, live);
      if (_disposed) return const ActionOutcome(false, '退出状态未知。');
      _log(
        receipt.message,
        receipt.kind == LoginKind.accepted
            ? ActivityKind.info
            : ActivityKind.warning,
      );
      if (receipt.kind != LoginKind.accepted) {
        return fail('${receipt.message}。自动重连保持暂停。');
      }
      for (var i = 0; i < 4; i++) {
        await _delay(Duration(seconds: i == 0 ? 1 : 2));
        if (!active()) return const ActionOutcome(false, '退出状态未知。');
        // Resolve the current client again; querying only the old IP would
        // allow a network/interface change to look like a successful logout.
        final current = await readSession();
        if (!active()) return const ActionOutcome(false, '退出状态未知。');
        lastPortal = current;
        lastCheck = _now();
        if (current.ip != null && current.ip != live.ip) {
          _set(LinkState.unconfirmed, '本机网络地址已变更，无法核验之前会话');
          return fail('本机网络地址已变更，无法确认之前的会话已退出。');
        }
        if (current.state == PortalState.offline && current.ip == live.ip) {
          internetReachable = await _verifyInternet();
          _lastKnownAccount = null;
          _log('门户已确认本机退出校园网，自动重连已暂停', ActivityKind.success);
          _set(LinkState.offline, '已退出校园网，自动重连已暂停');
          return const ActionOutcome(true, '已退出校园网，自动重连已暂停。');
        }
        if (current.retryAfter != null ||
            (current.state == PortalState.online &&
                current.user != live.user)) {
          break;
        }
      }
      if (lastPortal?.state == PortalState.unavailable) {
        _set(LinkState.unconfirmed, lastPortal?.reason ?? '门户未能确认退出结果');
      }
      return fail('无法确认已退出；自动重连保持暂停。请刷新状态或在校园门户网页退出。');
    } catch (_) {
      return fail('退出操作未完成，可在校园门户网页检查会话状态。');
    } finally {
      _endOperation();
    }
  }

  Future<ActionOutcome> changeLocalWifi(
    Desktop desktop,
    WifiConnection target, {
    required bool reconnect,
    bool Function()? automaticAllowed,
    bool alreadyDisconnected = false,
  }) async {
    if (!ready || saving || busy || _disposed) {
      return const ActionOutcome(false, '后台正在处理其他操作，请稍后再试。');
    }
    if (reconnect && target.profile.isEmpty) {
      return const ActionOutcome(false, 'Windows 未提供可用于重连的 Wi-Fi 配置。');
    }
    _timer?.cancel();
    nextCheck = null;
    busy = true;
    _emit();
    ActionOutcome finish(bool ok, String text) {
      _log(text, ok ? ActivityKind.success : ActivityKind.warning);
      return ActionOutcome(ok, text);
    }

    try {
      final live = await desktop.currentWifi(
        interfaceId: alreadyDisconnected ? null : target.id,
      );
      if ((alreadyDisconnected ? live != null : !target.sameAs(live)) ||
          _disposed) {
        return finish(false, '当前 Wi-Fi 已变化，未断开任何连接。');
      }
      if (!reconnect &&
          profile.autoConnect &&
          !await save(profile.copyWith(autoConnect: false))) {
        return finish(false, '无法暂停 AutoLink 自动认证，未断开 Wi-Fi。');
      }
      if (_disposed) return const ActionOutcome(false, '操作已取消。');
      if (automaticAllowed?.call() == false ||
          (automaticAllowed != null && anyWebsiteReachable)) {
        return finish(false, '自动重连已取消：网络已恢复或连接设置已变化。');
      }
      if (alreadyDisconnected) {
        await desktop.connectWifi(target);
      } else {
        await desktop.disconnectWifi(target);
      }
      lastPortal = null;
      lastCheck = null;
      internetReachable = null;
      _set(
        reconnect ? LinkState.connecting : LinkState.initial,
        reconnect ? '正在重新连接本机 Wi-Fi' : '本机 Wi-Fi 正在变化，校园会话有待复查',
      );
      var disconnected = alreadyDisconnected;
      if (!alreadyDisconnected) {
        final fast = automaticAllowed != null && reconnect;
        try {
          for (var i = 0; i < (fast ? 30 : 15); i++) {
            final current = await desktop.currentWifi(interfaceId: target.id);
            if (current == null) {
              disconnected = true;
              break;
            }
            if (!target.sameAs(current) || _disposed) break;
            await _delay(Duration(milliseconds: fast ? 100 : 200));
          }
        } finally {
          // Never disable the adapter. Restore the same saved profile even
          // if polling fails after requesting a disconnect.
          if (reconnect) await desktop.connectWifi(target);
        }
      }
      if (!reconnect) {
        if (disconnected) {
          await _delay(const Duration(milliseconds: 1200));
          if (await desktop.currentWifi(interfaceId: target.id) == null) {
            return finish(true, '已断开本机 Wi-Fi，AutoLink 自动认证已暂停；未向门户发送注销。');
          }
          return finish(false, 'Wi-Fi 曾断开，但 Windows 又建立了连接；未向门户发送注销。');
        }
        return finish(false, 'Windows 未确认已断开 Wi-Fi；未向门户发送注销。');
      }
      final interval = automaticAllowed == null ? 400 : 150;
      for (var i = 0; i < 12000 ~/ interval && !_disposed; i++) {
        if (target.sameAs(await desktop.currentWifi(interfaceId: target.id))) {
          if (alreadyDisconnected) {
            return finish(true, 'Windows 已连回掉线前的 Wi-Fi。');
          }
          return disconnected
              ? finish(true, '本机已断开并重新连回同一 Wi-Fi；这不是校园网账号注销。')
              : finish(true, 'Windows 当前已连接原 Wi-Fi；未观察到断开状态。');
        }
        await _delay(Duration(milliseconds: interval));
      }
      return finish(false, 'Windows 尚未确认连回原 Wi-Fi；可从任务栏手动连接。');
    } catch (_) {
      return finish(false, 'Windows 未确认完成 Wi-Fi 操作；可在系统网络菜单检查连接。');
    } finally {
      _endOperation();
    }
  }

  void _schedule() {
    _timer?.cancel();
    final interval = Duration(seconds: profile.interval);
    final portalWait = lastPortal?.retryAfter ?? Duration.zero;
    final duration = portalWait > interval ? portalWait : interval;
    nextCheck = _now().add(duration);
    _timer = Timer(duration, () => unawaited(check()));
  }

  void clearActivity() {
    _activity.clear();
    _traceSeen.clear();
    _writeJournal();
    _emit();
  }

  @override
  void dispose() {
    _disposed = true;
    _timer?.cancel();
    _websiteTimer?.cancel();
    _gameTimer?.cancel();
    _overlayTimer?.cancel();
    if (websiteProbe case final HttpsWebsiteProbe probe) probe.close();
    super.dispose();
  }
}
