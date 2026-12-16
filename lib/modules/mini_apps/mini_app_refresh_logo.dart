import 'package:material_ui/material_ui.dart';

import '../../widgets/preheat_logo_motion.dart';
import '../../widgets/preheat_logo_motion.g.dart';

/// 青橘无框单叶 Q 徽标的刷新反馈。光带只沿 Q 圆环流动，徽标轮廓保持静止。
/// Pull, refresh and settle share the same phase.
class MiniAppRefreshLogo extends StatefulWidget {
  const MiniAppRefreshLogo({
    super.key,
    required this.progress,
    required this.refreshing,
  });

  final double progress;
  final bool refreshing;

  @override
  State<MiniAppRefreshLogo> createState() => _MiniAppRefreshLogoState();
}

class _MiniAppRefreshLogoState extends State<MiniAppRefreshLogo>
    with SingleTickerProviderStateMixin {
  late final _flow = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 2000),
  );
  double _phaseAtRelease = 0;
  double? _finishingPhase;
  bool _reduceMotion = false;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _reduceMotion =
        (MediaQuery.disableAnimationsOf(context) ||
        MediaQuery.reduceMotionOf(context));
    _syncMotion();
  }

  @override
  void didUpdateWidget(MiniAppRefreshLogo oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!oldWidget.refreshing && widget.refreshing) {
      _phaseAtRelease = _pullPhase(oldWidget.progress);
      _finishingPhase = null;
      _flow.value = 0;
    } else if (oldWidget.refreshing && !widget.refreshing) {
      _finishingPhase = _phaseAtRelease + _flow.value;
    } else if (!widget.refreshing && widget.progress > oldWidget.progress) {
      _finishingPhase = null;
    }
    _syncMotion();
  }

  void _syncMotion() {
    if (widget.refreshing && !_reduceMotion) {
      if (!_flow.isAnimating) _flow.repeat();
    } else {
      _flow.stop();
    }
  }

  double _pullPhase(double progress) => (progress * .22).clamp(0, .3);

  @override
  void dispose() {
    _flow.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => RepaintBoundary(
    child: AnimatedBuilder(
      animation: _flow,
      builder: (context, _) => CustomPaint(
        key: const ValueKey('mini-app-refresh-logo-paint'),
        size: const Size.square(40),
        painter: _SingleLeafQRefreshPainter(
          phase: _reduceMotion
              ? null
              : widget.refreshing
              ? (_phaseAtRelease + _flow.value) % 1
              : (_finishingPhase ?? _pullPhase(widget.progress)) % 1,
          colors: Theme.of(context).colorScheme,
        ),
      ),
    ),
  );
}

/// 单叶 Q 刷新徽标。
///
/// 几何与配色直接取自共享启动图形规格 `classicLogoMotion`
/// （`lib/widgets/preheat_logo_motion.g.dart`，由
/// `tool/splash_motion/logo_motion.json` 生成）：Q 圆环外半径 195、内半径
/// 126、圆心 (241, 298)，叶片与 Q 轮廓的圆弧/圆角同源于同一份品牌数据，此处
/// 不再另存硬编码圆角；浅色 Q #E7660B / 叶 #167C50，深色 Q #FFB044 /
/// 叶 #A3D772。透明背景，无底板与白 C。
class _SingleLeafQRefreshPainter extends CustomPainter {
  const _SingleLeafQRefreshPainter({required this.phase, required this.colors});

  final double? phase;
  final ColorScheme colors;

  /// 共享启动规格（经典品牌配色）是几何与填充色的唯一数据源。
  static final LogoMotionSpec _spec = classicLogoMotion;
  static final LogoMotionShape _leafShape = _spec.shapes.firstWhere(
    (shape) => shape.id == 'leaf',
  );
  static final LogoMotionShape _bodyShape = _spec.body;

  static final Offset _center = _spec.bodyCenter;
  static final double _outerRadius = _spec.bodyRadius;

  /// Q 圆环内半径：共享规格只给出圆体外半径，内半径沿用同一品牌几何值。
  static const _innerRadius = 126.0;
  static const _lightAlpha = .55;

  /// 光带拖尾占整圈的比例，与刷新进度相位同源。
  static const _tail = .76;
  static const _shaderSamples = 48;

  static final _ring = Path.combine(
    PathOperation.difference,
    Path()..addOval(Rect.fromCircle(center: _center, radius: _outerRadius)),
    Path()..addOval(Rect.fromCircle(center: _center, radius: _innerRadius)),
  );

  static double _lightStrength(double t) {
    if (t <= 0 || t >= 1) return 0;
    final fraction = t < .65 ? t / .65 : (1 - t) / .35;
    return fraction * fraction * (3 - 2 * fraction);
  }

  /// 头部在 [phase] 处、向逆时针拖尾的环形光带；几何保持静止，只有亮度流动。
  static Shader _lightShader(double phase) {
    final shades = <Color>[];
    final stops = <double>[];
    for (var i = 0; i <= _shaderSamples; i++) {
      final theta = i / _shaderSamples;
      final delta = (phase - theta) % 1.0;
      final strength = delta <= _tail
          ? _lightStrength(delta / _tail)
          : 0.0;
      shades.add(Colors.white.withValues(alpha: strength * _lightAlpha));
      stops.add(theta);
    }
    return SweepGradient(colors: shades, stops: stops).createShader(
      Rect.fromCircle(center: _center, radius: _outerRadius),
    );
  }

  @override
  void paint(Canvas canvas, Size size) {
    canvas.save();
    final viewBox = _spec.viewBox;
    canvas.scale(size.width / viewBox.width, size.height / viewBox.width);
    final brightness = colors.brightness;
    // 共享规格的 path 为全局缓存，只读绘制与裁剪，绝不改动其内容。
    final leafPath = _leafShape.fillPath!;
    final bodyPath = _bodyShape.fillPath!;
    canvas.drawPath(leafPath, Paint()..color = _leafShape.fillFor(brightness)!);
    canvas.drawPath(bodyPath, Paint()..color = _bodyShape.fillFor(brightness)!);
    final phase = this.phase;
    if (phase != null) {
      canvas.save();
      canvas.clipPath(_ring);
      canvas.drawRect(
        Rect.fromCircle(center: _center, radius: _outerRadius),
        Paint()..shader = _lightShader(phase),
      );
      canvas.restore();
    }
    canvas.restore();
  }

  @override
  bool shouldRepaint(_SingleLeafQRefreshPainter oldDelegate) =>
      phase != oldDelegate.phase || colors != oldDelegate.colors;
}
