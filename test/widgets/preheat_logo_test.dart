import 'dart:io';

import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fluxdo/providers/app_icon_provider.dart';
import 'package:fluxdo/widgets/preheat_logo.dart';
import 'package:fluxdo/widgets/preheat_logo_motion.g.dart';

void main() {
  for (final style in AppIconStyle.values) {
    for (final brightness in Brightness.values) {
      testWidgets('${style.name} ${brightness.name} 光晕响应交接与减少动态效果', (
        tester,
      ) async {
        final shown = ValueNotifier(false);
        addTearDown(shown.dispose);

        Future<void> pumpLogo({required bool reduceMotion}) =>
            tester.pumpWidget(
              MaterialApp(
                theme: ThemeData(brightness: brightness),
                home: MediaQuery(
                  data: MediaQueryData(disableAnimations: reduceMotion),
                  child: Center(
                    child: PreheatLogo(
                      style: style,
                      entry: const AlwaysStoppedAnimation(1),
                      shown: shown,
                    ),
                  ),
                ),
              ),
            );

        CustomPainter glowPainter() => tester
            .widgetList<CustomPaint>(
              find.descendant(
                of: find.byType(PreheatLogo),
                matching: find.byType(CustomPaint),
              ),
            )
            .first
            .painter!;

        await pumpLogo(reduceMotion: true);
        final hidden = glowPainter();
        await tester.pump(const Duration(seconds: 1));
        expect(glowPainter().shouldRepaint(hidden), isFalse);
        expect(tester.binding.transientCallbackCount, 0);

        shown.value = true;
        await tester.pump();
        final steady = glowPainter();
        expect(steady.shouldRepaint(hidden), isTrue);
        await tester.pump(const Duration(seconds: 1));
        expect(glowPainter().shouldRepaint(steady), isFalse);
        expect(tester.binding.transientCallbackCount, 0);

        // 用户关闭减少动态效果后恢复呼吸，再打开时停在当前阶段。
        await pumpLogo(reduceMotion: false);
        await tester.pump(const Duration(milliseconds: 800));
        final breathing = glowPainter();
        expect(breathing.shouldRepaint(steady), isTrue);
        await pumpLogo(reduceMotion: true);
        expect(glowPainter().shouldRepaint(breathing), isFalse);
        await tester.pump(const Duration(seconds: 1));
        expect(glowPainter().shouldRepaint(breathing), isFalse);
        expect(tester.binding.transientCallbackCount, 0);

        // 交接状态撤回时，光晕也应收起并停止刷新。
        shown.value = false;
        await tester.pump();
        expect(glowPainter().shouldRepaint(hidden), isFalse);
        expect(tester.binding.transientCallbackCount, 0);
        await tester.pumpWidget(const SizedBox());
      });
    }
  }

  test('启动 logo 几何来自无框单叶金 Q，并带 evenOdd 镂空', () {
    for (final spec in [classicLogoMotion, modernLogoMotion]) {
      expect(spec.viewBox, const Rect.fromLTWH(0, 0, 512, 512));
      expect(spec.bodyCenter, const Offset(241, 298));
      expect(spec.bodyRadius, 195.0);
      expect(spec.shapes.map((s) => s.id).toList(), ['leaf', 'body']);
      final body = spec.body;
      expect(body.fillPath, isNotNull);
      expect(body.fillPath!.fillType, PathFillType.evenOdd);
      expect(body.strokePath, isNotNull);
      final leaf = spec.shapes.firstWhere((s) => s.id == 'leaf');
      expect(leaf.fillPath, isNotNull);
      expect(leaf.strokePath, isNotNull);
    }
  });

  test('classic 跟随日夜切换浅底/深底配色', () {
    final spec = PreheatLogo.specOf(AppIconStyle.classic);
    final leaf = spec.shapes.firstWhere((s) => s.id == 'leaf');
    final body = spec.body;
    expect(leaf.fillLight, const Color(0xFF167C50));
    expect(leaf.fillDark, const Color(0xFFA3D772));
    expect(body.fillLight, const Color(0xFFE7660B));
    expect(body.fillDark, const Color(0xFFFFB044));
  });

  test('modern 始终使用深底配色，与 classic 以配色区分', () {
    final classic = PreheatLogo.specOf(AppIconStyle.classic);
    final modern = PreheatLogo.specOf(AppIconStyle.modern);
    final modernLeaf = modern.shapes.firstWhere((s) => s.id == 'leaf');
    final modernBody = modern.body;
    expect(modernLeaf.fillLight, const Color(0xFFA3D772));
    expect(modernLeaf.fillDark, const Color(0xFFA3D772));
    expect(modernBody.fillLight, const Color(0xFFFFB044));
    expect(modernBody.fillDark, const Color(0xFFFFB044));
    // 同一图形基准，浅色模式用配色区分。
    expect(modernLeaf.fillPath!.getBounds(), classic.shapes.first.fillPath!.getBounds());
    expect(modernBody.fillLight, isNot(classic.body.fillLight));
  });

  test('启动底色与描线颜色保持中性', () {
    expect(logoMotionBackgroundLight, const Color(0xFFF8F9FF));
    expect(logoMotionBackgroundDark, const Color(0xFF111418));
    expect(logoMotionStrokeLight, const Color(0xFF1C1C1E));
    expect(logoMotionStrokeDark, const Color(0xFFF0F0F3));
  });

  test('preheat title uses the canonical site name', () async {
    final source = await File('lib/widgets/preheat_gate.dart').readAsString();

    expect(source, contains('SiteIdentity.name'));
    expect(source, isNot(contains("'FluxDO'")));
  });
}
