import 'dart:math' as math;
import 'dart:ui';

import 'package:flutter/material.dart';

/// 参考 LeiBox「点阵加载」的等待反馈：点阵围绕移动焦点呼吸。
class DotGridLoader extends StatefulWidget {
  const DotGridLoader({super.key, this.size = 120});

  final double size;

  @override
  State<DotGridLoader> createState() => _DotGridLoaderState();
}

class _DotGridLoaderState extends State<DotGridLoader>
    with SingleTickerProviderStateMixin {
  late final AnimationController _c = AnimationController(
    vsync: this,
    duration: const Duration(seconds: 3),
  )..repeat();

  @override
  void dispose() {
    _c.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return AnimatedBuilder(
      animation: _c,
      builder: (context, _) => CustomPaint(
        size: Size(widget.size, widget.size),
        painter: _DotGridPainter(_c.value),
      ),
    );
  }
}

class _DotGridPainter extends CustomPainter {
  _DotGridPainter(this.t);
  final double t;

  @override
  void paint(Canvas canvas, Size size) {
    const n = 9;
    final step = size.width / n;
    final fx = size.width * (0.5 + 0.32 * math.cos(t * 2 * math.pi));
    final fy = size.height * (0.5 + 0.32 * math.sin(t * 2 * math.pi));
    for (var i = 0; i < n; i++) {
      for (var j = 0; j < n; j++) {
        final x = step * (i + 0.5);
        final y = step * (j + 0.5);
        final dist = math.sqrt((x - fx) * (x - fx) + (y - fy) * (y - fy));
        final glow = math.max(0.0, 1 - dist / (size.width * 0.55));
        final radius = 1.6 + 3.4 * glow;
        final paint = Paint()
          ..color = Color.lerp(
            const Color(0xFF38BDF8).withValues(alpha: 0.25),
            const Color(0xFFA78BFA),
            glow,
          )!;
        canvas.drawCircle(Offset(x, y), radius, paint);
      }
    }
  }

  @override
  bool shouldRepaint(_DotGridPainter old) => old.t != t;
}

/// iOS 26 液态玻璃卡片：背景模糊 + 半透明填充 + 顶部高光描边 + 柔和投影。
/// 参考 LeiBox liquid-glass-navigation / glass-folder 的玻璃质感转译。
class LiquidGlass extends StatelessWidget {
  const LiquidGlass({
    super.key,
    required this.child,
    this.padding = const EdgeInsets.all(18),
    this.radius = 28,
    this.blur = 22,
    this.tint = Colors.white,
    this.tintAlpha = 0.10,
  });

  final Widget child;
  final EdgeInsets padding;
  final double radius;
  final double blur;
  final Color tint;
  final double tintAlpha;

  @override
  Widget build(BuildContext context) {
    final borderRadius = BorderRadius.circular(radius);
    return Container(
      decoration: BoxDecoration(
        borderRadius: borderRadius,
        boxShadow: [
          BoxShadow(
            color: Colors.black.withValues(alpha: 0.28),
            blurRadius: 28,
            offset: const Offset(0, 12),
          ),
        ],
      ),
      child: ClipRRect(
        borderRadius: borderRadius,
        child: BackdropFilter(
          filter: ImageFilter.blur(sigmaX: blur, sigmaY: blur),
          child: Container(
            padding: padding,
            decoration: BoxDecoration(
              borderRadius: borderRadius,
              gradient: LinearGradient(
                begin: Alignment.topLeft,
                end: Alignment.bottomRight,
                colors: [
                  tint.withValues(alpha: tintAlpha + 0.06),
                  tint.withValues(alpha: tintAlpha * 0.55),
                ],
              ),
              border: Border.all(
                color: Colors.white.withValues(alpha: 0.28),
                width: 0.8,
              ),
            ),
            child: child,
          ),
        ),
      ),
    );
  }
}

/// 状态胶囊（参考 LeiBox dot-status 胶囊状态）。
class StatusPill extends StatelessWidget {
  const StatusPill(this.text, this.color, {super.key});

  final String text;
  final Color color;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.16),
        borderRadius: BorderRadius.circular(999),
        border: Border.all(color: color.withValues(alpha: 0.5)),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Container(
            width: 8,
            height: 8,
            decoration: BoxDecoration(color: color, shape: BoxShape.circle),
          ),
          const SizedBox(width: 8),
          Text(text, style: TextStyle(color: color, fontSize: 13)),
        ],
      ),
    );
  }
}
