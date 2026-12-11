import 'dart:convert';
import 'dart:io';

const activityLimit = 400;

enum ActivityKind { info, success, warning }

class Activity {
  const Activity(this.message, this.kind, this.time, {this.detail});
  final String message;
  final ActivityKind kind;
  final DateTime time;
  final String? detail;

  Map<String, Object> toJson() => {
    'time': time.toUtc().toIso8601String(),
    'kind': kind.name,
    'message': message,
    'detail': ?detail,
  };
  static Activity? fromJson(Object? raw) {
    if (raw is! Map<String, dynamic>) return null;
    final time = DateTime.tryParse('${raw['time']}')?.toLocal();
    final kind = ActivityKind.values
        .where((v) => v.name == raw['kind'])
        .firstOrNull;
    final message = raw['message'];
    final info = raw['detail'];
    return time == null ||
            kind == null ||
            message is! String ||
            message.length > 300
        ? null
        : Activity(
            message,
            kind,
            time,
            detail: info is String && info.length <= 400 ? info : null,
          );
  }
}

abstract interface class ActivityStore {
  Future<List<Activity>> load();
  Future<void> save(List<Activity> records);
}

class LocalActivityStore implements ActivityStore {
  LocalActivityStore(this.directory);
  final Directory directory;
  File get _file =>
      File('${directory.path}${Platform.pathSeparator}activity.json');

  @override
  Future<List<Activity>> load() async {
    if (!await _file.exists()) return [];
    if (await _file.length() > 1024 * 1024) {
      throw const FormatException('Activity file too large');
    }
    final values = jsonDecode(await _file.readAsString()) as List<dynamic>;
    return values
        .take(activityLimit)
        .map(Activity.fromJson)
        .whereType<Activity>()
        .toList();
  }

  @override
  Future<void> save(List<Activity> records) async {
    await directory.create(recursive: true);
    final temp = File('${_file.path}.tmp');
    try {
      await temp.writeAsString(
        jsonEncode(records.take(activityLimit).map((r) => r.toJson()).toList()),
        flush: true,
      );
      await temp.rename(_file.path);
    } finally {
      if (await temp.exists()) await temp.delete();
    }
  }
}
