import 'dart:io';
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:material_ui/material_ui.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fluxdo/modules/mini_apps/mini_app_refresh_logo.dart';
import 'package:fluxdo/theme/theme_registry.dart';
import 'package:fluxdo/theme/theme_resolver.dart';

import '../helpers/preview_fonts.dart';

void main() {
  testWidgets(
    'release preserves the pull frame and completion freezes the flow',
    (tester) async {
      Future<void> show(double progress, bool refreshing) => tester.pumpWidget(
        MaterialApp(
          home: Center(
            child: MiniAppRefreshLogo(
              progress: progress,
              refreshing: refreshing,
            ),
          ),
        ),
      );
      CustomPainter painter() => tester
          .widget<CustomPaint>(
            find.byKey(const ValueKey('mini-app-refresh-logo-paint')),
          )
          .painter!;

      await show(1.2, false);
      final pulled = painter();
      await show(1, true);
      expect(painter().shouldRepaint(pulled), isFalse);
      await tester.pump(const Duration(milliseconds: 300));
      final running = painter();
      expect(running.shouldRepaint(pulled), isTrue);
      await show(.9, false);
      expect(painter().shouldRepaint(running), isFalse);
      await show(.4, false);
      await tester.pump(const Duration(milliseconds: 300));
      expect(painter().shouldRepaint(running), isFalse);
      expect(tester.binding.hasScheduledFrame, isFalse);

      // A fresh pull can take over a settled logo without a leftover ticker.
      await show(.8, false);
      expect(painter().shouldRepaint(running), isTrue);
      final nextPull = painter();
      await show(1, true);
      expect(painter().shouldRepaint(nextPull), isFalse);
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );

  testWidgets('flow loops without flashing or moving the logo', (tester) async {
    final boundary = GlobalKey();
    await tester.pumpWidget(
      MediaQuery(
        data: const MediaQueryData(),
        child: Theme(
          data: ThemeData.dark(),
          child: Center(
            child: RepaintBoundary(
              key: boundary,
              child: const MiniAppRefreshLogo(progress: 1, refreshing: true),
            ),
          ),
        ),
      ),
    );
    Future<Uint8List> pixels() async => (await tester.runAsync(() async {
      final render =
          boundary.currentContext!.findRenderObject()! as RenderRepaintBoundary;
      final image = await render.toImage(pixelRatio: 2);
      final bytes = await image.toByteData(format: ui.ImageByteFormat.rawRgba);
      image.dispose();
      return bytes!.buffer.asUint8List();
    }))!;

    final start = await pixels();
    await tester.pump(const Duration(milliseconds: 400));
    final moving = await pixels();
    expect(moving, isNot(orderedEquals(start)));
    // The middle tone remains steady while light follows the other bands
    // and the right rim. A full-image shimmer would brighten this pixel too.
    const center = (40 * 80 + 40) * 4;
    expect(
      moving.sublist(center, center + 4),
      orderedEquals(start.sublist(center, center + 4)),
    );
    await tester.pump(const Duration(milliseconds: 1600));
    expect(await pixels(), orderedEquals(start));
    await tester.pumpWidget(const SizedBox.shrink());
  });

  for (final brightness in Brightness.values) {
    testWidgets('static logo uses single-leaf Q brand palette ($brightness)', (
      tester,
    ) async {
      final boundary = GlobalKey();
      await tester.pumpWidget(
        MediaQuery(
          data: const MediaQueryData(disableAnimations: true),
          child: Directionality(
            textDirection: TextDirection.ltr,
            child: Theme(
              data: ThemeData(brightness: brightness),
              child: Center(
                child: RepaintBoundary(
                  key: boundary,
                  child: const MiniAppRefreshLogo(progress: 1, refreshing: true),
                ),
              ),
            ),
          ),
        ),
      );
      Future<Uint8List> pixels() async => (await tester.runAsync(() async {
        final render =
            boundary.currentContext!.findRenderObject()!
                as RenderRepaintBoundary;
        final image = await render.toImage(pixelRatio: 10);
        final bytes = await image.toByteData(format: ui.ImageByteFormat.rawRgba);
        image.dispose();
        return bytes!.buffer.asUint8List();
      }))!;
      // 512 viewBox 映射到 40dp × 10 = 400px 图像。
      const scale = 400 / 512;
      int at(double x, double y) =>
          (((y * scale).round() * 400 + (x * scale).round()) * 4);
      List<int> rgb(Uint8List image, int index) =>
          image.sublist(index, index + 3);
      final image = await pixels();
      final dark = brightness == Brightness.dark;
      // 叶 #167C50 / #A3D772，Q 环 #E7660B / #FFB044。
      expect(
        rgb(image, at(309, 51)),
        dark ? [0xA3, 0xD7, 0x72] : [0x16, 0x7C, 0x50],
      );
      expect(
        rgb(image, at(80.5, 298)),
        dark ? [0xFF, 0xB0, 0x44] : [0xE7, 0x66, 0x0B],
      );
      // 透明背景：中心镂空与画布角落都没有底板。
      expect(image[at(256, 256) + 3], 0);
      expect(image[at(8, 8) + 3], 0);
      await tester.pumpWidget(const SizedBox.shrink());
    });

    testWidgets(
      'refresh light flows along the Q ring without moving the silhouette ($brightness)',
      (tester) async {
        final boundary = GlobalKey();
        await tester.pumpWidget(
          MaterialApp(
            theme: ThemeData(brightness: brightness),
            home: Center(
              child: RepaintBoundary(
                key: boundary,
                child: const MiniAppRefreshLogo(progress: 1, refreshing: true),
              ),
            ),
          ),
        );
        Future<Uint8List> pixels() async => (await tester.runAsync(() async {
          final render =
              boundary.currentContext!.findRenderObject()!
                  as RenderRepaintBoundary;
          final image = await render.toImage(pixelRatio: 10);
          final bytes = await image.toByteData(
            format: ui.ImageByteFormat.rawRgba,
          );
          image.dispose();
          return bytes!.buffer.asUint8List();
        }))!;
        const scale = 400 / 512;
        int at(double x, double y) =>
            (((y * scale).round() * 400 + (x * scale).round()) * 4);
        List<int> rgb(Uint8List image, int index) =>
            image.sublist(index, index + 3);
        // 沿 Q 圆环中线（圆心 241,298，半径 160.5）每 2° 取一点。
        List<int> ring(Uint8List image) => [
          for (var degrees = 0; degrees < 360; degrees += 2)
            ...rgb(
              image,
              at(
                241 + 160.5 * math.cos(degrees * math.pi / 180),
                298 + 160.5 * math.sin(degrees * math.pi / 180),
              ),
            ),
        ];
        final initial = await pixels();
        final leafIndex = at(309, 51);
        final holeIndex = at(256, 256);
        final initialRing = ring(initial);
        for (var frame = 1; frame <= 20; frame++) {
          await tester.pump(const Duration(milliseconds: 100));
          final image = await pixels();
          expect(
            rgb(image, leafIndex),
            orderedEquals(rgb(initial, leafIndex)),
            reason: 'leaf changed at ${frame * 100}ms',
          );
          expect(
            rgb(image, holeIndex),
            orderedEquals(rgb(initial, holeIndex)),
            reason: 'hole changed at ${frame * 100}ms',
          );
          final current = ring(image);
          for (var i = 0; i < current.length; i += 3) {
            final next = (i + 3) % current.length;
            final jump =
                (current[next] - initialRing[next]) -
                (current[i] - initialRing[i]);
            expect(
              jump.abs(),
              lessThanOrEqualTo(24),
              reason:
                  'ring light has a hard edge at ${i ~/ 3 * 2} degrees / '
                  '${frame * 100}ms',
            );
          }
        }
        await tester.pump(const Duration(milliseconds: 300));
        expect(ring(await pixels()), isNot(orderedEquals(initialRing)));
        await tester.pumpWidget(const SizedBox.shrink());
      },
    );
  }

  const output = String.fromEnvironment('MINI_APP_MOTION_DIR');
  testWidgets(
    'export actual Flutter refresh motion in both themes',
    skip: output.isEmpty,
    (tester) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(640, 440);
      addTearDown(tester.view.resetDevicePixelRatio);
      addTearDown(tester.view.resetPhysicalSize);
      await loadPreviewCjkFont();
      final themes = ThemeResolver.resolve(
        spec: ThemeRegistry.material,
        mode: ThemeMode.system,
        black: false,
        seed: Colors.blue,
        variant: DynamicSchemeVariant.tonalSpot,
      );
      Widget sample(ColorScheme scheme) => Expanded(
        child: Theme(
          data: ThemeData(colorScheme: scheme, fontFamily: 'MiSans'),
          child: ColoredBox(
            color: scheme.surfaceContainerLow,
            child: DefaultTextStyle(
              style: TextStyle(color: scheme.onSurface, fontFamily: 'MiSans'),
              child: Column(
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  Text(scheme.brightness == Brightness.light ? '浅色' : '深色'),
                  const SizedBox(height: 24),
                  const MiniAppRefreshLogo(progress: 1, refreshing: true),
                  const SizedBox(height: 8),
                  const Text('正在刷新'),
                  const SizedBox(height: 40),
                  const SizedBox.square(
                    dimension: 120,
                    child: FittedBox(
                      child: MiniAppRefreshLogo(progress: 1, refreshing: true),
                    ),
                  ),
                  const SizedBox(height: 16),
                  const Text('3 倍细节'),
                ],
              ),
            ),
          ),
        ),
      );
      final boundary = GlobalKey();
      await tester.pumpWidget(
        MediaQuery(
          data: const MediaQueryData(),
          child: Directionality(
            textDirection: TextDirection.ltr,
            child: RepaintBoundary(
              key: boundary,
              child: Row(children: [sample(themes.light), sample(themes.dark)]),
            ),
          ),
        ),
      );
      for (var frame = 0; frame < 120; frame++) {
        if (frame > 0) {
          // Integer microsecond timestamps cover exactly one 2000 ms cycle.
          final micros =
              (frame * 2000000 ~/ 120) - ((frame - 1) * 2000000 ~/ 120);
          await tester.pump(Duration(microseconds: micros));
        }
        await tester.runAsync(() async {
          final render =
              boundary.currentContext!.findRenderObject()!
                  as RenderRepaintBoundary;
          final image = await render.toImage(pixelRatio: 2);
          final bytes = await image.toByteData(format: ui.ImageByteFormat.png);
          await Directory(output).create(recursive: true);
          await File('$output/frame-${frame.toString().padLeft(3, '0')}.png')
              .writeAsBytes(bytes!.buffer.asUint8List());
          image.dispose();
        });
      }
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );
}
