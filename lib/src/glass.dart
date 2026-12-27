import 'dart:io';
import 'dart:ui' show ImageFilter;

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';

import 'profile.dart';

/// Shared, renderer-safe background for the desktop glass workspace.
///
/// This deliberately uses Flutter primitives instead of a platform-specific
/// shader: Windows software/ANGLE renderers get the same visual fallback as
/// the hardware renderer, while BackdropFilter provides the refraction-like
/// depth behind each surface.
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
        // Bucket resize events and bound both dimensions, including portraits.
        final width =
            ((size.maxWidth * MediaQuery.devicePixelRatioOf(context) / 256)
                        .ceil() *
                    256)
                .clamp(256, 2048);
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
                child: Image(
                  image: ResizeImage(
                    FileImage(File(wallpaper)),
                    policy: ResizeImagePolicy.fit,
                    width: width,
                    height: 1440,
                  ),
                  key: ValueKey(wallpaper),
                  fit: BoxFit.cover,
                  excludeFromSemantics: true,
                  errorBuilder: (_, _, _) => const SizedBox.shrink(),
                ),
              ),
              AnimatedContainer(
                duration: duration,
                color: colors.surface.withValues(alpha: shade),
              ),
            ],
            IgnorePointer(
              child: DecoratedBox(
                decoration: BoxDecoration(
                  gradient: LinearGradient(
                    begin: Alignment.topCenter,
                    end: Alignment.bottomCenter,
                    colors: [
                      Colors.white.withValues(alpha: dark ? .035 : .16),
                      Colors.transparent,
                      Colors.black.withValues(alpha: dark ? .12 : .025),
                    ],
                  ),
                ),
              ),
            ),
          ],
        );
      },
    );
  }
}

class GlassFrame extends StatefulWidget {
  const GlassFrame({
    super.key,
    required this.style,
    required this.radius,
    required this.liquid,
    this.keepStructure = false,
    required this.child,
  });
  final SurfaceStyle style;
  final double radius;
  final bool liquid;
  final bool keepStructure;
  final Widget child;

  @override
  State<GlassFrame> createState() => _GlassFrameState();
}

class _GlassFrameState extends State<GlassFrame> {
  final ValueNotifier<Offset?> _pointer = ValueNotifier(null);

  @override
  void dispose() {
    _pointer.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final dark = Theme.of(context).brightness == Brightness.dark;
    final enabled = widget.style.blur > 0 && widget.style.opacity < 1;
    if (!enabled && !widget.liquid && !widget.keepStructure) {
      return widget.child;
    }
    return MouseRegion(
      onHover: widget.liquid
          ? (event) => _pointer.value = event.localPosition
          : null,
      onExit: widget.liquid ? (_) => _pointer.value = null : null,
      child: ClipRRect(
        borderRadius: BorderRadius.circular(widget.radius),
        child: BackdropFilter(
          enabled: enabled,
          filter: ImageFilter.blur(
            sigmaX: widget.style.blur,
            sigmaY: widget.style.blur,
          ),
          child: CustomPaint(
            painter: widget.liquid
                ? _GlassSurfacePainter(
                    radius: widget.radius,
                    dark: dark,
                    pointer: _pointer,
                    opacity: widget.style.opacity,
                  )
                : null,
            foregroundPainter: widget.liquid
                ? _GlassRimPainter(widget.radius, dark, _pointer)
                : null,
            child: widget.child,
          ),
        ),
      ),
    );
  }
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
      (const Alignment(-.86, -.72), accent, dark ? .60 : .38, 1.08),
      (const Alignment(.82, -.18), secondary, dark ? .52 : .30, .90),
      (
        const Alignment(-.20, 1.02),
        const Color(0xff4b91e5),
        dark ? .40 : .25,
        .78,
      ),
      (
        const Alignment(.76, .94),
        const Color(0xffb455d8),
        dark ? .22 : .13,
        .64,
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
    final sheen = Paint()
      ..shader = LinearGradient(
        begin: Alignment.topLeft,
        end: Alignment.bottomRight,
        colors: [
          Colors.white.withValues(alpha: dark ? .05 : .11),
          Colors.transparent,
          Colors.black.withValues(alpha: dark ? .10 : .025),
        ],
        stops: const [.0, .34, 1],
      ).createShader(bounds);
    canvas.drawRect(bounds, sheen);
  }

  @override
  bool shouldRepaint(covariant _GlassScenePainter oldDelegate) =>
      oldDelegate.base != base ||
      oldDelegate.accent != accent ||
      oldDelegate.secondary != secondary ||
      oldDelegate.dark != dark;
}

class _GlassSurfacePainter extends CustomPainter {
  const _GlassSurfacePainter({
    required this.radius,
    required this.dark,
    required this.pointer,
    required this.opacity,
  }) : super(repaint: pointer);
  final double radius;
  final bool dark;
  final ValueListenable<Offset?> pointer;
  final double opacity;

  @override
  void paint(Canvas canvas, Size size) {
    if (size.width < 3 || size.height < 3) return;
    final bounds = Offset.zero & size;
    final edge = RRect.fromRectAndRadius(
      bounds.deflate(.5),
      Radius.circular(radius),
    );
    final fill = Paint()
      ..color = (dark ? const Color(0xffdff7f4) : Colors.white).withValues(
        alpha: (dark ? .055 : .22) * opacity.clamp(0, 1),
      );
    canvas.drawRRect(edge, fill);

    final glowCenter =
        pointer.value ?? Offset(size.width * .18, size.height * .03);
    final glowBounds = Rect.fromCircle(
      center: glowCenter,
      radius: size.shortestSide * .75,
    );
    canvas.drawRRect(
      edge,
      Paint()
        ..blendMode = BlendMode.plus
        ..shader = RadialGradient(
          colors: [
            Colors.white.withValues(
              alpha: (dark ? .14 : .30) * opacity.clamp(0, 1),
            ),
            Colors.white.withValues(alpha: 0),
          ],
        ).createShader(glowBounds),
    );
  }

  @override
  bool shouldRepaint(covariant _GlassSurfacePainter oldDelegate) =>
      oldDelegate.radius != radius ||
      oldDelegate.dark != dark ||
      oldDelegate.opacity != opacity ||
      oldDelegate.pointer != pointer;
}

class _GlassRimPainter extends CustomPainter {
  const _GlassRimPainter(this.radius, this.dark, this.pointer)
    : super(repaint: pointer);
  final double radius;
  final bool dark;
  final ValueListenable<Offset?> pointer;

  @override
  void paint(Canvas canvas, Size size) {
    if (size.width < 3 || size.height < 3) return;
    final bounds = (Offset.zero & size).deflate(.65);
    final edge = RRect.fromRectAndRadius(bounds, Radius.circular(radius));
    final highlight = pointer.value == null
        ? Colors.white.withValues(alpha: dark ? .46 : .78)
        : Colors.white.withValues(alpha: dark ? .68 : .95);
    canvas.drawRRect(
      edge,
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1.15
        ..shader = LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: [
            highlight,
            Colors.white.withValues(alpha: dark ? .10 : .36),
            Colors.white.withValues(alpha: .06),
            Colors.white.withValues(alpha: dark ? .27 : .62),
          ],
          stops: const [0, .25, .68, 1],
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
              Colors.white.withValues(alpha: dark ? .16 : .34),
              Colors.transparent,
            ],
            stops: const [0, .62],
          ).createShader(bounds),
      );
    }
  }

  @override
  bool shouldRepaint(covariant _GlassRimPainter oldDelegate) =>
      oldDelegate.radius != radius ||
      oldDelegate.dark != dark ||
      oldDelegate.pointer != pointer;
}
