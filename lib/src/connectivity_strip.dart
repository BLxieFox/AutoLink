import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';

import 'website.dart';

/// A short bar represents a failure, so the strip does not rely on color alone.
class ConnectivityStrip extends StatelessWidget {
  const ConnectivityStrip({super.key, required this.rounds});
  final List<bool> rounds;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final count = rounds.where((ok) => ok).length;
    final description = rounds.isEmpty
        ? '尚无检测记录'
        : '最近 ${rounds.length} 轮中 $count 轮可达，最右侧为最新一轮';
    return Tooltip(
      message: description,
      child: CustomPaint(
        size: const Size(double.infinity, 20),
        painter: _StripPainter(
          rounds,
          colors.primary,
          colors.error,
          colors.outlineVariant,
        ),
      ),
    );
  }
}

class _StripPainter extends CustomPainter {
  const _StripPainter(this.rounds, this.up, this.down, this.empty);
  final List<bool> rounds;
  final Color up, down, empty;

  @override
  void paint(Canvas canvas, Size size) {
    final step = size.width / websiteHistoryLimit;
    final paint = Paint();
    for (var i = 0; i < websiteHistoryLimit; i++) {
      final index = i + rounds.length - websiteHistoryLimit;
      final ok = index < 0 ? null : rounds[index];
      final (color, height) = switch (ok) {
        true => (up, 1.0),
        false => (down, .52),
        null => (empty, .24),
      };
      paint.color = color;
      final bar = Rect.fromCenter(
        center: Offset(step * (i + .5), size.height / 2),
        width: step * .68,
        height: size.height * height,
      );
      canvas.drawRRect(
        RRect.fromRectAndRadius(bar, const Radius.circular(2)),
        paint,
      );
    }
  }

  @override
  bool shouldRepaint(_StripPainter oldDelegate) =>
      up != oldDelegate.up ||
      down != oldDelegate.down ||
      empty != oldDelegate.empty ||
      !listEquals(rounds, oldDelegate.rounds);
}
