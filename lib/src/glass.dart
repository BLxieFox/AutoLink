import 'dart:io';
import 'dart:ui' show ImageFilter;

import 'package:flutter/material.dart';

import 'profile.dart';

/// A renderer-safe simulation: shared background, clipped blur and a painted
/// highlight around each surface. No shader dependency or continuous ticker.
class GlassScene extends StatelessWidget {
  const GlassScene({
    super.key,
    required this.appearance,
    required this.shade,
    required this.duration,
  });
  final Appearance appearance;
  final double shade;
  final Duration duration;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final dark = theme.brightness == Brightness.dark;
    final colors = theme.colorScheme;
    return LayoutBuilder(
      builder: (context, size) {
        final width = (size.maxWidth * MediaQuery.devicePixelRatioOf(context))
            .round()
            .clamp(1, 3840);
        final wallpaper = appearance.wallpaper;
        return Stack(
          fit: StackFit.expand,
          children: [
            RepaintBoundary(
              child: CustomPaint(
                painter: _GlassScenePainter(
                  base: theme.scaffoldBackgroundColor,
                  accent: colors.primary,
                  secondary: colors.tertiary,
                  dark: dark,
                ),
              ),
            ),
            if (wallpaper.isNotEmpty) ...[
              RepaintBoundary(
                child: Image.file(
                  File(wallpaper),
                  key: ValueKey(wallpaper),
                  fit: BoxFit.cover,
                  cacheWidth: width,
                  excludeFromSemantics: true,
                  errorBuilder: (_, _, _) => const SizedBox.shrink(),
                ),
              ),
              AnimatedContainer(
                duration: duration,
                color: colors.surface.withValues(alpha: shade),
              ),
            ],
          ],
        );
      },
    );
  }
}

class GlassFrame extends StatelessWidget {
  const GlassFrame({
    super.key,
    required this.style,
    required this.radius,
    required this.liquid,
    required this.child,
  });
  final SurfaceStyle style;
  final double radius;
  final bool liquid;
  final Widget child;

  @override
  Widget build(BuildContext context) => ClipRRect(
    borderRadius: BorderRadius.circular(radius),
    child: BackdropFilter(
      enabled: style.blur > 0 && style.opacity < 1,
      filter: ImageFilter.blur(sigmaX: style.blur, sigmaY: style.blur),
      child: CustomPaint(
        foregroundPainter: liquid
            ? _GlassRimPainter(
                radius,
                Theme.of(context).brightness == Brightness.dark,
              )
            : null,
        child: child,
      ),
    ),
  );
}

class _GlassScenePainter extends CustomPainter {
  const _GlassScenePainter({
    required this.base,
    required this.accent,
    required this.secondary,
    required this.dark,
  });
  final Color base, accent, secondary;
  final bool dark;

  @override
  void paint(Canvas canvas, Size size) {
    final bounds = Offset.zero & size;
    canvas.drawRect(bounds, Paint()..color = base);
    for (final (center, color, strength, radius) in [
      (const Alignment(-.78, -.64), accent, dark ? .57 : .43, 1.03),
      (const Alignment(.79, -.16), secondary, dark ? .47 : .35, .93),
      (
        const Alignment(-.28, .98),
        const Color(0xff4b91e5),
        dark ? .43 : .33,
        .74,
      ),
    ]) {
      canvas.drawRect(
        bounds,
        Paint()
          ..shader = RadialGradient(
            center: center,
            radius: radius,
            colors: [
              color.withValues(alpha: strength),
              color.withValues(alpha: 0),
            ],
          ).createShader(bounds),
      );
    }
  }

  @override
  bool shouldRepaint(covariant _GlassScenePainter oldDelegate) =>
      oldDelegate.base != base ||
      oldDelegate.accent != accent ||
      oldDelegate.secondary != secondary ||
      oldDelegate.dark != dark;
}

class _GlassRimPainter extends CustomPainter {
  const _GlassRimPainter(this.radius, this.dark);
  final double radius;
  final bool dark;

  @override
  void paint(Canvas canvas, Size size) {
    if (size.width < 3 || size.height < 3) return;
    final bounds = (Offset.zero & size).deflate(.65);
    final edge = RRect.fromRectAndRadius(bounds, Radius.circular(radius));
    canvas.drawRRect(
      edge,
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1.3
        ..shader = LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: [
            Colors.white.withValues(alpha: dark ? .56 : .94),
            Colors.white.withValues(alpha: dark ? .12 : .52),
            Colors.white.withValues(alpha: .09),
            Colors.white.withValues(alpha: dark ? .30 : .72),
          ],
          stops: const [0, .28, .70, 1],
        ).createShader(bounds),
    );
    final inner = edge.deflate(2);
    if (inner.width > 0 && inner.height > 0) {
      canvas.drawRRect(
        inner,
        Paint()
          ..style = PaintingStyle.stroke
          ..strokeWidth = .7
          ..shader = LinearGradient(
            begin: Alignment.topCenter,
            end: Alignment.bottomCenter,
            colors: [
              Colors.white.withValues(alpha: dark ? .20 : .40),
              Colors.transparent,
            ],
            stops: const [0, .6],
          ).createShader(bounds),
      );
    }
  }

  @override
  bool shouldRepaint(covariant _GlassRimPainter oldDelegate) =>
      oldDelegate.radius != radius || oldDelegate.dark != dark;
}
