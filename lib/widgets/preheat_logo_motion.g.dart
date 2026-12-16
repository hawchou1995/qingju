// 由 tool/gen_splash_motion.dart 根据 tool/splash_motion/logo_motion.json 生成，勿手改。
// 修改动画请改规格文件后执行 `mise r splash-motion`。

import 'package:flutter/animation.dart';
import 'package:flutter/painting.dart';

import 'preheat_logo_motion.dart';

/// 描线动画总时长
const Duration logoMotionDuration = Duration(milliseconds: 1000);

/// 规格基准 logo 边长（逻辑像素），与原生启动屏 logo 等大
const double logoMotionLogoSize = 108.0;

/// 基准 logo 边长下的描线宽度（逻辑像素），随 logo 尺寸等比缩放
const double logoMotionStrokeWidth = 2.5;

const Cubic logoMotionStrokeCurve = Cubic(0.645, 0.045, 0.355, 1.0);
const Cubic logoMotionFillCurve = Cubic(0.42, 0.0, 0.58, 1.0);
const Cubic logoMotionStrokeFadeCurve = Cubic(0.0, 0.0, 0.58, 1.0);

/// 描线整体淡出区间（占总时长比例）
const double logoMotionStrokeFadeStart = 0.84;
const double logoMotionStrokeFadeEnd = 1.0;

/// 启动页底色，与原生启动屏同值
const Color logoMotionBackgroundLight = Color(0xFFF8F9FF);
const Color logoMotionBackgroundDark = Color(0xFF111418);

/// 描线颜色（品牌色，不随主题变化）
const Color logoMotionStrokeLight = Color(0xFF1C1C1E);
const Color logoMotionStrokeDark = Color(0xFFF0F0F3);

final LogoMotionSpec classicLogoMotion = LogoMotionSpec(
  viewBox: const Rect.fromLTWH(0, 0, 512, 512),
  bodyCenter: const Offset(241, 298),
  bodyRadius: 195.0,
  shapes: [
    LogoMotionShape(
      id: 'leaf',
      fillPath: Path()
        ..moveTo(229, 77)
        ..arcToPoint(
          const Offset(389, 25),
          radius: const Radius.circular(118),
          largeArc: false,
          clockwise: true,
        )
        ..arcToPoint(
          const Offset(229, 77),
          radius: const Radius.circular(118),
          largeArc: false,
          clockwise: true,
        )
        ..close(),
      fillLight: const Color(0xFF167C50),
      fillDark: const Color(0xFFA3D772),
      fillStart: 0.36,
      fillEnd: 0.56,
      strokePath: Path()
        ..moveTo(229, 77)
        ..arcToPoint(
          const Offset(389, 25),
          radius: const Radius.circular(118),
          largeArc: false,
          clockwise: true,
        )
        ..arcToPoint(
          const Offset(229, 77),
          radius: const Radius.circular(118),
          largeArc: false,
          clockwise: true,
        )
        ..close(),
      strokeStart: 0.0,
      strokeEnd: 0.32,
    ),
    LogoMotionShape(
      id: 'body',
      isBody: true,
      fillPath: Path()
        ..moveTo(350.043, 459.662)
        ..arcToPoint(
          const Offset(400.735, 409.847),
          radius: const Radius.circular(195),
          largeArc: true,
          clockwise: true,
        )
        ..arcToPoint(
          const Offset(463, 449),
          radius: const Radius.circular(157),
          largeArc: false,
          clockwise: false,
        )
        ..cubicTo(467, 451, 467, 453, 463, 455)
        ..arcToPoint(
          const Offset(350.043, 459.662),
          radius: const Radius.circular(130),
          largeArc: false,
          clockwise: true,
        )
        ..close()
        ..moveTo(313.271, 401.213)
        ..arcToPoint(
          const Offset(355.195, 351.25),
          radius: const Radius.circular(126),
          largeArc: true,
          clockwise: true,
        )
        ..arcToPoint(
          const Offset(285, 335),
          radius: const Radius.circular(118),
          largeArc: false,
          clockwise: false,
        )
        ..cubicTo(281.6667, 335.6667, 281.3333, 337.3333, 284, 340)
        ..arcToPoint(
          const Offset(313.271, 401.213),
          radius: const Radius.circular(174),
          largeArc: false,
          clockwise: true,
        )
        ..close()
        ..fillType = PathFillType.evenOdd,
      fillLight: const Color(0xFFE7660B),
      fillDark: const Color(0xFFFFB044),
      fillStart: 0.56,
      fillEnd: 0.84,
      strokePath: Path()
        ..moveTo(350.043, 459.662)
        ..arcToPoint(
          const Offset(400.735, 409.847),
          radius: const Radius.circular(195),
          largeArc: true,
          clockwise: true,
        )
        ..arcToPoint(
          const Offset(463, 449),
          radius: const Radius.circular(157),
          largeArc: false,
          clockwise: false,
        )
        ..cubicTo(467, 451, 467, 453, 463, 455)
        ..arcToPoint(
          const Offset(350.043, 459.662),
          radius: const Radius.circular(130),
          largeArc: false,
          clockwise: true,
        )
        ..close(),
      strokeStart: 0.14,
      strokeEnd: 0.62,
    ),
  ],
);

final LogoMotionSpec modernLogoMotion = LogoMotionSpec(
  viewBox: const Rect.fromLTWH(0, 0, 512, 512),
  bodyCenter: const Offset(241, 298),
  bodyRadius: 195.0,
  shapes: [
    LogoMotionShape(
      id: 'leaf',
      fillPath: Path()
        ..moveTo(229, 77)
        ..arcToPoint(
          const Offset(389, 25),
          radius: const Radius.circular(118),
          largeArc: false,
          clockwise: true,
        )
        ..arcToPoint(
          const Offset(229, 77),
          radius: const Radius.circular(118),
          largeArc: false,
          clockwise: true,
        )
        ..close(),
      fillLight: const Color(0xFFA3D772),
      fillDark: const Color(0xFFA3D772),
      fillStart: 0.36,
      fillEnd: 0.56,
      strokePath: Path()
        ..moveTo(229, 77)
        ..arcToPoint(
          const Offset(389, 25),
          radius: const Radius.circular(118),
          largeArc: false,
          clockwise: true,
        )
        ..arcToPoint(
          const Offset(229, 77),
          radius: const Radius.circular(118),
          largeArc: false,
          clockwise: true,
        )
        ..close(),
      strokeStart: 0.0,
      strokeEnd: 0.32,
    ),
    LogoMotionShape(
      id: 'body',
      isBody: true,
      fillPath: Path()
        ..moveTo(350.043, 459.662)
        ..arcToPoint(
          const Offset(400.735, 409.847),
          radius: const Radius.circular(195),
          largeArc: true,
          clockwise: true,
        )
        ..arcToPoint(
          const Offset(463, 449),
          radius: const Radius.circular(157),
          largeArc: false,
          clockwise: false,
        )
        ..cubicTo(467, 451, 467, 453, 463, 455)
        ..arcToPoint(
          const Offset(350.043, 459.662),
          radius: const Radius.circular(130),
          largeArc: false,
          clockwise: true,
        )
        ..close()
        ..moveTo(313.271, 401.213)
        ..arcToPoint(
          const Offset(355.195, 351.25),
          radius: const Radius.circular(126),
          largeArc: true,
          clockwise: true,
        )
        ..arcToPoint(
          const Offset(285, 335),
          radius: const Radius.circular(118),
          largeArc: false,
          clockwise: false,
        )
        ..cubicTo(281.6667, 335.6667, 281.3333, 337.3333, 284, 340)
        ..arcToPoint(
          const Offset(313.271, 401.213),
          radius: const Radius.circular(174),
          largeArc: false,
          clockwise: true,
        )
        ..close()
        ..fillType = PathFillType.evenOdd,
      fillLight: const Color(0xFFFFB044),
      fillDark: const Color(0xFFFFB044),
      fillStart: 0.56,
      fillEnd: 0.84,
      strokePath: Path()
        ..moveTo(350.043, 459.662)
        ..arcToPoint(
          const Offset(400.735, 409.847),
          radius: const Radius.circular(195),
          largeArc: true,
          clockwise: true,
        )
        ..arcToPoint(
          const Offset(463, 449),
          radius: const Radius.circular(157),
          largeArc: false,
          clockwise: false,
        )
        ..cubicTo(467, 451, 467, 453, 463, 455)
        ..arcToPoint(
          const Offset(350.043, 459.662),
          radius: const Radius.circular(130),
          largeArc: false,
          clockwise: true,
        )
        ..close(),
      strokeStart: 0.14,
      strokeEnd: 0.62,
    ),
  ],
);
