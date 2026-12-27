import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import 'profile.dart';
import 'replay.dart';
import 'traffic.dart';

class ReplayDialog extends StatefulWidget {
  const ReplayDialog({
    super.key,
    required this.history,
    required this.targets,
    this.initialSite = 0,
    this.focusTime,
    this.private = false,
  });
  final List<ProbeRound> history;
  final List<Uri> targets;
  final int initialSite;
  final DateTime? focusTime;
  final bool private;
  @override
  State<ReplayDialog> createState() => _ReplayDialogState();
}

class _ReplayDialogState extends State<ReplayDialog> {
  late int site = widget.initialSite;
  late int count = widget.focusTime == null ? 300 : ReplayBuffer.limit;
  late ReplayWindow data = ReplayWindow(widget.history, count);
  late int cursor = widget.focusTime == null
      ? data.rounds.length - 1
      : data.rounds
            .indexWhere((r) => r.at == widget.focusTime)
            .clamp(0, data.rounds.length - 1);
  String? copyLabel;
  String label(int i) =>
      widget.private ? "站点 ${i + 1}" : widget.targets[i].authority;

  void select(int index) {
    final next = index.clamp(0, data.rounds.length - 1);
    if (next != cursor) setState(() => cursor = next);
  }

  void choose(int amount) {
    setState(() {
      final fromEnd = data.rounds.length - 1 - cursor;
      count = amount;
      data = ReplayWindow(widget.history, count);
      cursor = math.max(0, data.rounds.length - 1 - fromEnd);
      copyLabel = null;
    });
  }

  int? previousFailure() {
    final rounds = data.rounds;
    for (int i = 1; i <= rounds.length; i++) {
      final at = (cursor - i) % rounds.length;
      if (!rounds[at].results[site].reachable) return at;
    }
    return null;
  }

  Future<void> copy() async {
    final snapshot = data;
    String result;
    try {
      await Clipboard.setData(ClipboardData(text: snapshot.report));
      result = '已复制';
    } catch (_) {
      result = '复制失败';
    }
    if (mounted && snapshot == data) setState(() => copyLabel = result);
  }

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final rounds = data.rounds;
    final current = rounds[cursor];
    final result = current.results[site];
    final failure = previousFailure();
    final muted = TextStyle(color: colors.onSurfaceVariant, fontSize: 12);
    final rates = current.traffic;
    final tint = result.reachable ? colors.primary : colors.error;
    return CallbackShortcuts(
      bindings: {
        const SingleActivator(LogicalKeyboardKey.arrowLeft): () =>
            select(cursor - 1),
        const SingleActivator(LogicalKeyboardKey.arrowRight): () =>
            select(cursor + 1),
      },
      child: Focus(
        autofocus: true,
        child: Dialog(
          backgroundColor: colors.surface,
          insetPadding: const EdgeInsets.symmetric(
            vertical: 22,
            horizontal: 24,
          ),
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 770),
            child: Padding(
              padding: const EdgeInsets.fromLTRB(22, 14, 22, 18),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Row(
                    children: [
                      const Expanded(
                        child: Text(
                          '连接回放',
                          style: TextStyle(
                            fontSize: 21,
                            fontWeight: FontWeight.w700,
                          ),
                        ),
                      ),
                      TextButton.icon(
                        onPressed: copy,
                        icon: const Icon(Icons.copy_all_rounded, size: 17),
                        label: Text(copyLabel ?? '复制匿名摘要'),
                      ),
                      IconButton(
                        tooltip: '关闭',
                        onPressed: () => Navigator.pop(context),
                        icon: const Icon(Icons.close_rounded),
                      ),
                    ],
                  ),
                  const SizedBox(height: 8),
                  Flexible(
                    child: SingleChildScrollView(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          Wrap(
                            alignment: WrapAlignment.spaceBetween,
                            crossAxisAlignment: WrapCrossAlignment.center,
                            spacing: 10,
                            runSpacing: 8,
                            children: [
                              Text(
                                '公网可达 ${data.rate}  ·  ${rounds.length} 轮',
                                style: TextStyle(
                                  fontWeight: FontWeight.w600,
                                  color: colors.primary,
                                ),
                              ),
                              SegmentedButton<int>(
                                showSelectedIcon: false,
                                style: const ButtonStyle(
                                  visualDensity: VisualDensity.compact,
                                ),
                                segments: [
                                  for (final n in [30, 300, ReplayBuffer.limit])
                                    ButtonSegment(
                                      value: n,
                                      label: Text('$n 轮'),
                                    ),
                                ],
                                selected: {count},
                                onSelectionChanged: (v) => choose(v.single),
                              ),
                            ],
                          ),
                          const SizedBox(height: 12),
                          Container(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 16,
                              vertical: 12,
                            ),
                            decoration: BoxDecoration(
                              color: colors.primary.withValues(alpha: .055),
                              borderRadius: BorderRadius.circular(18),
                            ),
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.stretch,
                              children: [
                                Row(
                                  children: [
                                    Expanded(
                                      child: Text(
                                        label(site),
                                        overflow: TextOverflow.ellipsis,
                                        style: const TextStyle(
                                          fontWeight: FontWeight.w600,
                                          fontSize: 16,
                                        ),
                                      ),
                                    ),
                                    if (failure != null)
                                      TextButton.icon(
                                        onPressed: () => select(failure),
                                        icon: const Icon(
                                          Icons.skip_previous_rounded,
                                          size: 17,
                                        ),
                                        label: const Text('上次失败'),
                                      ),
                                    IconButton(
                                      tooltip: '上一轮',
                                      onPressed: cursor > 0
                                          ? () => select(cursor - 1)
                                          : null,
                                      icon: const Icon(Icons.chevron_left),
                                    ),
                                    Text(
                                      probeTime(current.at),
                                      style: const TextStyle(
                                        fontFeatures: [
                                          FontFeature.tabularFigures(),
                                        ],
                                      ),
                                    ),
                                    IconButton(
                                      tooltip: '下一轮',
                                      onPressed: cursor + 1 < rounds.length
                                          ? () => select(cursor + 1)
                                          : null,
                                      icon: const Icon(Icons.chevron_right),
                                    ),
                                  ],
                                ),
                                Wrap(
                                  crossAxisAlignment: WrapCrossAlignment.center,
                                  spacing: 12,
                                  runSpacing: 4,
                                  children: [
                                    Text(
                                      result.outcome.label,
                                      style: TextStyle(
                                        color: tint,
                                        fontWeight: FontWeight.w600,
                                      ),
                                    ),
                                    Text(result.diagnostics, style: muted),
                                    Text(
                                      current.mode == MonitorMode.daily
                                          ? '日常模式'
                                          : '游戏模式',
                                      style: muted,
                                    ),
                                    Text(current.state, style: muted),
                                    if (rates != null)
                                      Text(
                                        '↓ ${formatDownload(rates.bytesPerSecond, rate: true)}   ↑ ${formatDownload(rates.uploadBytesPerSecond, rate: true)}',
                                        style: muted,
                                      ),
                                  ],
                                ),
                                const SizedBox(height: 12),
                                LayoutBuilder(
                                  builder: (_, box) {
                                    void at(Offset point) => select(
                                      (point.dx /
                                              box.maxWidth *
                                              (rounds.length - 1))
                                          .round(),
                                    );
                                    return MouseRegion(
                                      cursor: SystemMouseCursors.precise,
                                      child: GestureDetector(
                                        key: const ValueKey('replay-chart'),
                                        behavior: HitTestBehavior.opaque,
                                        onTapDown: (e) => at(e.localPosition),
                                        onHorizontalDragUpdate: (e) =>
                                            at(e.localPosition),
                                        child: CustomPaint(
                                          size: Size(box.maxWidth, 114),
                                          painter: _Trace(
                                            data,
                                            site,
                                            cursor,
                                            colors,
                                          ),
                                        ),
                                      ),
                                    );
                                  },
                                ),
                                const SizedBox(height: 6),
                                Row(
                                  mainAxisAlignment:
                                      MainAxisAlignment.spaceBetween,
                                  children: [
                                    Text(
                                      probeTime(rounds.first.at),
                                      style: muted,
                                    ),
                                    Text('响应耗时 · 拖动查看', style: muted),
                                    Text(
                                      probeTime(rounds.last.at),
                                      style: muted,
                                    ),
                                  ],
                                ),
                              ],
                            ),
                          ),
                          const SizedBox(height: 16),
                          Padding(
                            padding: const EdgeInsets.symmetric(horizontal: 12),
                            child: DefaultTextStyle.merge(
                              style: muted,
                              child: _metrics('检测网站', '可达轮次', '中位耗时', 'P95 耗时'),
                            ),
                          ),
                          const SizedBox(height: 5),
                          for (final (i, stats) in data.sites.indexed)
                            Material(
                              color: site == i
                                  ? colors.primary.withValues(alpha: .09)
                                  : Colors.transparent,
                              borderRadius: BorderRadius.circular(12),
                              child: InkWell(
                                borderRadius: BorderRadius.circular(12),
                                onTap: () => setState(() => site = i),
                                child: Padding(
                                  padding: const EdgeInsets.all(12),
                                  child: DefaultTextStyle.merge(
                                    style: TextStyle(
                                      fontSize: 13,
                                      color: site == i
                                          ? colors.primary
                                          : colors.onSurface,
                                      fontWeight: site == i
                                          ? FontWeight.bold
                                          : FontWeight.normal,
                                    ),
                                    child: _metrics(
                                      label(i),
                                      '${stats.timings.length} / ${rounds.length}',
                                      responseMs(stats.percentile(50)),
                                      responseMs(stats.percentile(95)),
                                    ),
                                  ),
                                ),
                              ),
                            ),
                          const SizedBox(height: 10),
                          Text(
                            '仅统计可达请求的耗时。匿名摘要不含网址、账号和 Wi-Fi 名称。',
                            style: muted,
                          ),
                        ],
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _metrics(String title, String hits, String median, String tail) => Row(
    children: [
      Expanded(
        flex: 5,
        child: Text(title, maxLines: 1, overflow: TextOverflow.ellipsis),
      ),
      for (final field in [hits, median, tail])
        Expanded(flex: 3, child: Text(field, textAlign: TextAlign.end)),
    ],
  );
}

class _Trace extends CustomPainter {
  const _Trace(this.data, this.site, this.cursor, this.colors);
  final ReplayWindow data;
  final int site, cursor;
  final ColorScheme colors;
  @override
  void paint(Canvas canvas, Size size) {
    final rows = data.rounds;
    final step = size.width / math.max(1, rows.length - 1);
    final peak = math.max(1, data.sites[site].timings.lastOrNull ?? 1);
    final p = Paint()..color = colors.outlineVariant;
    for (int i = 0; i <= 3; i++) {
      final y = 6 + (size.height - 12) * i / 3;
      canvas.drawLine(Offset(0, y), Offset(size.width, y), p);
    }
    final line = Path();
    bool previous = false;
    Offset mark = Offset.zero;
    for (final (i, row) in rows.indexed) {
      final res = row.results[site];
      final x = rows.length == 1 ? size.width * .5 : i * step;
      final y = res.reachable
          ? size.height -
                6 -
                (size.height - 12) * res.elapsed.inMilliseconds / peak
          : size.height - 6;
      if (i == cursor) mark = Offset(x, y);
      if (!res.reachable) {
        final width = math.max(2.0, math.min(14.0, step));
        final left = (x - width / 2).clamp(0.0, size.width - width);
        canvas.drawRect(
          Rect.fromLTWH(left, 6, width, size.height - 12),
          p..color = colors.error.withValues(alpha: row.outage ? .32 : .12),
        );
        canvas.drawRect(
          Rect.fromLTWH(left, size.height - 10, width, 4),
          p..color = colors.error,
        );
        previous = false;
      } else {
        if (previous) {
          line.lineTo(x, y);
        } else {
          line.moveTo(x, y);
          canvas.drawCircle(Offset(x, y), 2, p..color = colors.primary);
        }
        previous = true;
      }
    }
    canvas.drawPath(
      line,
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1.8
        ..strokeJoin = StrokeJoin.round
        ..color = colors.primary,
    );
    final tint = rows[cursor].results[site].reachable
        ? colors.primary
        : colors.error;
    canvas.drawLine(
      Offset(mark.dx, 0),
      Offset(mark.dx, size.height),
      p
        ..color = tint
        ..strokeWidth = 1,
    );
    canvas.drawCircle(mark, 6, p..color = colors.surface);
    canvas.drawCircle(mark, 4, p..color = tint);
  }

  @override
  bool shouldRepaint(_Trace oldDelegate) =>
      oldDelegate.data != data ||
      oldDelegate.site != site ||
      oldDelegate.cursor != cursor ||
      oldDelegate.colors != colors;
}
