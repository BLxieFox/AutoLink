class AdapterCounter {
  const AdapterCounter(this.id, this.receivedBytes, [this.sentBytes = 0]);
  final String id;
  final int receivedBytes, sentBytes;
}

class DownloadTraffic {
  const DownloadTraffic(
    this.bytesPerSecond,
    this.sessionBytes, {
    this.uploadBytesPerSecond = 0,
  });
  final double bytesPerSecond, uploadBytesPerSecond;
  final int sessionBytes;
}

abstract interface class DownloadMonitor {
  Future<DownloadTraffic?> sample();
}

// Separate baselines prevent adapter switches and counter resets from being
// mistaken for large downloads. Time comes from a monotonic stopwatch.
class DownloadMeter {
  Map<String, AdapterCounter> _previous = {};
  Duration? _at;
  int sessionBytes = 0;

  void resetBaseline() {
    _previous = {};
    _at = null;
  }

  DownloadTraffic? measure(List<AdapterCounter> counters, Duration at) {
    final current = {for (final row in counters) row.id: row};
    final previous = _previous;
    final elapsed = _at == null ? Duration.zero : at - _at!;
    // Rapid manual refreshes must not turn a single packet into a rate spike.
    if (_at != null && elapsed < const Duration(milliseconds: 200)) return null;
    _previous = current;
    _at = at;
    if (current.isEmpty) return DownloadTraffic(0, sessionBytes);
    if (previous.isEmpty || elapsed > const Duration(seconds: 5)) return null;
    var received = 0, sent = 0;
    for (final row in current.entries) {
      final before = previous[row.key];
      if (before == null) continue;
      final input = row.value.receivedBytes - before.receivedBytes;
      final output = row.value.sentBytes - before.sentBytes;
      if (input >= 0) received += input;
      if (output >= 0) sent += output;
    }
    sessionBytes += received;
    return DownloadTraffic(
      received * Duration.microsecondsPerSecond / elapsed.inMicroseconds,
      sessionBytes,
      uploadBytesPerSecond:
          sent * Duration.microsecondsPerSecond / elapsed.inMicroseconds,
    );
  }
}

const busyDownloadBytesPerSecond = 512 * 1024;
const downloadRecheckTimeout = Duration(milliseconds: 1800);

String formatDownload(num bytes, {bool rate = false}) {
  final suffix = rate ? '/s' : '';
  if (bytes >= 1024 * 1024 * 1024) {
    return '${(bytes / (1024 * 1024 * 1024)).toStringAsFixed(2)} GiB$suffix';
  }
  if (bytes >= 1024 * 1024) {
    return '${(bytes / (1024 * 1024)).toStringAsFixed(2)} MiB$suffix';
  }
  if (bytes >= 1024) return '${(bytes / 1024).toStringAsFixed(1)} KiB$suffix';
  return '${bytes.round()} B$suffix';
}
