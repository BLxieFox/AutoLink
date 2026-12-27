import 'dart:convert';
import 'dart:io';

import 'profile.dart';
import 'website.dart';

class NetworkOutage {
  const NetworkOutage(
    this.detectedAt, {
    this.recoveredAt,
    this.mode,
    this.automatic,
    this.failures = const [],
  });
  final MonitorMode? mode;
  final bool? automatic;
  final List<WebsiteOutcome> failures;

  NetworkOutage recover(DateTime end) => NetworkOutage(
    detectedAt,
    recoveredAt: end,
    mode: mode,
    automatic: automatic,
    failures: failures,
  );
  final DateTime detectedAt;
  final DateTime? recoveredAt;

  Duration? get duration {
    final elapsed = recoveredAt?.difference(detectedAt);
    // An earlier wall clock after a correction cannot give a valid duration.
    return elapsed == null || elapsed.isNegative ? null : elapsed;
  }

  Map<String, Object> toJson() => {
    'mode': ?mode?.name,
    'automatic': ?automatic,
    if (failures.isNotEmpty) 'failures': [for (final f in failures) f.name],
    'detectedAt': detectedAt.toUtc().toIso8601String(),
    if (recoveredAt case final end?)
      'recoveredAt': end.toUtc().toIso8601String(),
  };

  factory NetworkOutage.fromJson(Object? raw) {
    if (raw is! Map<String, dynamic>) {
      throw const FormatException('Invalid outage');
    }
    final start = DateTime.parse(raw['detectedAt'] as String).toLocal();
    final endText = raw['recoveredAt'] as String?;
    final end = endText == null ? null : DateTime.parse(endText).toLocal();
    final reasons = raw['failures'];
    return NetworkOutage(
      start,
      recoveredAt: end,
      mode: MonitorMode.values.where((m) => m.name == raw['mode']).firstOrNull,
      automatic: raw['automatic'] is bool ? raw['automatic'] as bool : null,
      failures: reasons is! List
          ? const []
          : [
              for (final reason in reasons.take(maxWebsites))
                for (final outcome in WebsiteOutcome.values)
                  if (!outcome.reachable && reason == outcome.name) outcome,
            ],
    );
  }
}

class OutageRange {
  const OutageRange({this.start, this.end});
  final DateTime? start, end;

  // [start, end) lets adjacent time windows partition events exactly once.
  bool includes(NetworkOutage item) =>
      (start == null || !item.detectedAt.isBefore(start!)) &&
      (end == null || item.detectedAt.isBefore(end!));
}

abstract interface class OutageStore {
  Future<List<NetworkOutage>> load();
  Future<void> save(List<NetworkOutage> records);
}

class LocalOutageStore implements OutageStore {
  LocalOutageStore(this.directory);
  final Directory directory;
  File get _file =>
      File('${directory.path}${Platform.pathSeparator}outages.json');

  @override
  Future<List<NetworkOutage>> load() async {
    if (!await _file.exists()) return [];
    final data = jsonDecode(await _file.readAsString());
    if (data is! Map<String, dynamic> ||
        data['v'] != 1 ||
        data['records'] is! List) {
      throw const FormatException('Unsupported outage history');
    }
    return (data['records'] as List).map(NetworkOutage.fromJson).toList();
  }

  @override
  Future<void> save(List<NetworkOutage> records) async {
    await directory.create(recursive: true);
    final temp = File('${_file.path}.tmp');
    try {
      await temp.writeAsString(
        jsonEncode({
          'v': 1,
          'records': records.map((item) => item.toJson()).toList(),
        }),
        flush: true,
      );
      await temp.rename(_file.path);
    } finally {
      if (await temp.exists()) await temp.delete();
    }
  }
}
