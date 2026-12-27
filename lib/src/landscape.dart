import 'dart:math' as math;

import 'package:flutter/material.dart';

/// Day and night versions of the same campus. Entirely static between
/// connection/theme changes, with a clear reading area at the left.
class CampusLandscape extends CustomPainter {
  const CampusLandscape(this.ink, this.dark, this.online);
  final Color ink;
  final bool dark, online;

  @override
  void paint(Canvas canvas, Size size) {
    final w = size.width, h = size.height;
    final p = Paint();
    Color mix(Color a, Color b, double t) => Color.lerp(a, b, t)!;
    final base = dark ? const Color(0xff151d2a) : Colors.white;
    final left = mix(base, ink, dark ? .095 : .065);
    final right = mix(base, ink, dark ? .26 : .34);
    canvas.drawRect(
      Offset.zero & size,
      Paint()
        ..shader = LinearGradient(
          colors: [left, left, right],
          stops: const [0, .32, 1],
        ).createShader(Offset.zero & size),
    );
    if (w < 470) return;
    final scale = math.min(h / 166, w / 720);
    canvas.save();
    canvas.translate(w - 540 * scale, h - 166 * scale);
    canvas.scale(scale);
    final lit = dark ? const Color(0xffffdfa0) : const Color(0xfffff6d6);
    final dusk = mix(const Color(0xff14243c), ink, .24);
    final front = dark
        ? mix(const Color(0xff09132a), ink, .13)
        : mix(ink, const Color(0xff08383e), .35);
    void disc(double x, double y, double r, Color c) =>
        canvas.drawCircle(Offset(x, y), r, p..color = c);
    void block(double x, double y, double width, double height, Color c) =>
        canvas.drawRect(Rect.fromLTWH(x, y, width, height), p..color = c);
    void shape(List<double> points, Color color) {
      final path = Path()..moveTo(points.first, points[1]);
      for (int i = 2; i < points.length; i += 2) {
        path.lineTo(points[i], points[i + 1]);
      }
      canvas.drawPath(path..close(), p..color = color);
    }

    void ridge(List<double> points, Color color) {
      shape([...points, 545, 168, points.first, 168], color);
    }

    if (dark) {
      for (var i = 0; i < 43; i++) {
        disc(
          100 + (i * 79 % 435).toDouble(),
          8 + (i * 41 % 86).toDouble(),
          i % 4 == 0 ? 1 : .55,
          Colors.white70,
        );
      }
    }
    disc(334, 59, 52, lit.withValues(alpha: .08));
    disc(334, 59, 38, lit.withValues(alpha: .17));
    disc(334, 59, 27, lit);
    if (dark) disc(345, 52, 24, mix(left, right, .80));
    final haze = Colors.white.withValues(alpha: dark ? .07 : .45);
    for (final (x, y, len) in [
      (170.0, 56.0, 65.0),
      (289.0, 75.0, 100.0),
      (475.0, 48.0, 80.0),
      (100.0, 98.0, 89.0),
    ]) {
      canvas.drawOval(
        Rect.fromCenter(center: Offset(x, y), width: len, height: 3),
        p..color = haze,
      );
      canvas.drawOval(
        Rect.fromCenter(
          center: Offset(x + 8, y - 2),
          width: len * .46,
          height: 6,
        ),
        p,
      );
    }
    final back = mix(right, dark ? dusk : ink, .27);
    ridge([
      25,
      155,
      127,
      103,
      136,
      106,
      191,
      70,
      204,
      79,
      223,
      68,
      240,
      79,
      266,
      57,
      295,
      81,
      339,
      96,
      406,
      57,
      461,
      86,
      525,
      42,
      542,
      56,
    ], back);
    shape([230, 88, 266, 57, 295, 81, 268, 70, 259, 75, 260, 69], haze);
    shape([165, 87, 191, 70, 204, 79, 193, 77, 186, 82, 187, 78], haze);
    ridge([
      64,
      164,
      155,
      114,
      186,
      119,
      221,
      96,
      241,
      100,
      260,
      92,
      317,
      116,
      366,
      101,
      392,
      88,
      410,
      96,
      460,
      78,
      486,
      91,
      545,
      66,
    ], mix(back, front, .25));
    for (var i = 0; i < 50; i++) {
      final x = 163 + (i * 31 % 340).toDouble();
      final height = 3 + (i * 23 % 17).toDouble();
      block(x, 133 - height, 7, height, mix(back, front, .35));
    }
    ridge([
      0,
      162,
      142,
      148,
      237,
      126,
      287,
      128,
      354,
      112,
      448,
      120,
      547,
      95,
    ], mix(back, front, .48));
    final wall = dark ? dusk : mix(ink, Colors.white, .29);
    final shade = mix(front, wall, .4);
    // Bell tower and the two wings of the library.
    block(378, 94, 91, 35, wall);
    for (var x = 382.0; x < 469; x += 7) {
      for (var y = 99.0; y < 125; y += 10) {
        block(x, y, 3, 6, dark && (x + y) % 3 == 0 ? lit : shade);
      }
    }
    shape([370, 95, 382, 85, 464, 85, 477, 95], front);
    block(402, 64, 24, 61, wall);
    block(420, 64, 6, 61, shade);
    block(400, 65, 28, 4, front);
    shape([397, 65, 408, 57, 414, 41, 420, 57, 431, 65], front);
    block(413.35, 32, 1.3, 17, front);
    disc(414, 32, 2, front);
    disc(412, 78, 6.5, lit);
    block(411.5, 74, 1, 5, shade);
    block(412, 78, 3.5, 1, shade);
    for (double x = 405; x < 420; x += 5) {
      block(x, 91, 2.5, 20, front);
    }
    if (online) {
      for (final radius in [8.0, 14.0, 20.0]) {
        canvas.drawArc(
          Rect.fromCircle(center: const Offset(414, 32), radius: radius),
          -2.34,
          1.54,
          false,
          Paint()
            ..color = (dark ? lit : front).withValues(alpha: .84)
            ..style = PaintingStyle.stroke
            ..strokeWidth = 1.75
            ..strokeCap = StrokeCap.round,
        );
      }
    }
    void pine(double x, double y, double height, Color c) {
      final a = height * .21;
      shape([
        x,
        y - height,
        x + a * .77,
        y - height * .47,
        x + a * .42,
        y - height * .52,
        x + a,
        y - height * .18,
        x + a * .58,
        y - height * .23,
        x + a * 1.18,
        y,
        x - a * 1.18,
        y,
        x - a * .58,
        y - height * .23,
        x - a,
        y - height * .18,
        x - a * .42,
        y - height * .52,
        x - a * .77,
        y - height * .47,
      ], c);
    }

    final mid = mix(back, front, .7);
    for (var i = 0; i < 82; i++) {
      final x = 167 + i * 4.7;
      final y = 155 - (x - 168) * .119 + math.sin(x * .04) * 7;
      pine(x, y, 5 + (i * 17 % 23).toDouble(), mid);
    }
    ridge([
      79,
      167,
      187,
      149,
      251,
      136,
      302,
      145,
      384,
      123,
      437,
      111,
      507,
      119,
      545,
      93,
    ], mid);
    ridge([
      160,
      168,
      240,
      151,
      306,
      157,
      352,
      143,
      426,
      134,
      489,
      116,
      544,
      106,
    ], front);
    for (final (x, y, height) in [
      (238, 160, 26),
      (255, 158, 39),
      (267, 159, 21),
      (318, 157, 26),
      (359, 148, 40),
      (376, 146, 24),
      (475, 127, 30),
      (488, 126, 54),
      (510, 130, 68),
      (530, 124, 46),
    ]) {
      pine(x.toDouble(), y.toDouble(), height.toDouble(), front);
    }
    for (final (x, y) in [(237.0, 33.0), (251.0, 41.0), (263.0, 28.0)]) {
      canvas.drawPath(
        Path()
          ..moveTo(x - 5, y - 2)
          ..quadraticBezierTo(x - 2, y - 2, x, y + 1)
          ..quadraticBezierTo(x + 2, y - 2, x + 5, y - 3),
        Paint()
          ..style = PaintingStyle.stroke
          ..strokeWidth = 1.35
          ..color = dark ? lit : front,
      );
    }
    canvas.restore();
    final start = w - 540 * scale;
    canvas.drawRect(
      Offset.zero & size,
      Paint()
        ..shader = LinearGradient(
          colors: [left, left.withValues(alpha: 0)],
          stops: [
            math.max(.34, start / w),
            math.max(.68, (start + 320 * scale) / w),
          ],
        ).createShader(Offset.zero & size),
    );
  }

  @override
  bool shouldRepaint(CampusLandscape oldDelegate) =>
      ink != oldDelegate.ink ||
      dark != oldDelegate.dark ||
      online != oldDelegate.online;
}
