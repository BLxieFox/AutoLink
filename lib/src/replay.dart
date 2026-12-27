import 'dart:collection';

import 'profile.dart';
import 'traffic.dart';
import 'website.dart';

/// A round shares the completed probe results. No HTTP body, SSID or credentials.
class ProbeRound {
  const ProbeRound(this.at, this.results, this.traffic, this.mode, this.outage);
  final DateTime at;
  final List<WebsiteResult> results;
  final DownloadTraffic? traffic;
  final MonitorMode mode;
  final bool outage;

  bool get reachable => results.any((r) => r.reachable);
  String get state => outage
      ? '已判定断网'
      : !reachable
      ? '等待复核'
      : results.every((r) => r.reachable)
      ? '全部可达'
      : '部分可达';
}

class ReplayBuffer {
  static const limit = 900;
  final _rounds = ListQueue<ProbeRound>();

  void clear() => _rounds.clear();

  void add(ProbeRound round) {
    if (_rounds.isNotEmpty && round.at.isBefore(_rounds.last.at)) clear();
    if (_rounds.length == limit) _rounds.removeFirst();
    _rounds.addLast(round);
  }

  // A snapshot stays still while the user inspects a point on the chart.
  List<ProbeRound> snapshot() => List.unmodifiable(_rounds);
}

class SiteStats {
  SiteStats(List<ProbeRound> rounds, int index)
    : timings = [
        for (final r in rounds)
          if (r.results[index].reachable)
            r.results[index].elapsed.inMilliseconds,
      ]..sort();
  final List<int> timings;
  int? percentile(int percent) => timings.isEmpty
      ? null
      : timings[(timings.length * percent / 100).ceil() - 1];
}

String probeTime(DateTime time) => time.toString().substring(11, 19);
String responseMs(int? value) => value == null ? '—' : '$value ms';

class ReplayWindow {
  ReplayWindow(List<ProbeRound> history, int count)
    : rounds = history
          .skip(history.length > count ? history.length - count : 0)
          .toList(growable: false);
  final List<ProbeRound> rounds;
  late final sites = List.generate(
    rounds.first.results.length,
    (i) => SiteStats(rounds, i),
  );
  late final reachable = rounds.where((r) => r.reachable).length;
  late final rate = '${(100 * reachable / rounds.length).toStringAsFixed(1)}%';

  // Explicit allowlist. Even custom hosts, paths and log messages stay local.
  String get report => [
    'AutoLink · 连接回放',
    '${rounds.first.at.toString().substring(0, 19)} 至 ${rounds.last.at.toString().substring(0, 19)}',
    '公网可达 $reachable / ${rounds.length} 轮（$rate）',
    for (final (index, site) in sites.indexed)
      '站点 ${index + 1} · 可达 ${site.timings.length} / ${rounds.length} · 中位 ${responseMs(site.percentile(50))} · P95 ${responseMs(site.percentile(95))}',
  ].join('\n');
}
