import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';

/// 青橘品牌守卫（无框单叶金 Q）。
///
/// 原生启动屏 `splash_logo_*` 由 `tool/gen_splash_motion.dart` 从
/// `tool/splash_motion/logo_motion.json` 与受 git 跟踪的品牌源图
/// `tool/brand/qingju.svg` / `qingju_dark.svg` 生成；自适应图标前景、单色层
/// 与位图由 `tool/generate_qingju_icons.py` 从同一批源图生成。
/// 这里校验语义：几何就是品牌源图、classic/modern 以配色区分、完整落在
/// 画布与安全区内、原生动效保留、各平台图标格式与不透明底色正确。
void main() {
  const res = 'android/app/src/main/res';
  const masterLight = 'tool/brand/qingju.svg';
  const masterDark = 'tool/brand/qingju_dark.svg';

  // 品牌母版配色
  const lightBody = '#E7660B';
  const lightLeaf = '#167C50';
  const darkBody = '#FFB044';
  const darkLeaf = '#A3D772';

  // Android 12+ 启动屏：288dp 画布，logo 居中占 108dp，安全区半径 96dp。
  const canvas = 288.0;
  const logoInset = 90.0;
  const safeRadius = 96.0;

  // Android 自适应图标：108dp 画布，关键内容收进直径 66dp 的安全圆。
  const adaptiveCanvas = 108.0;
  const adaptiveSafeRadius = 33.0;

  List<String> splashLogos() => [
    for (final night in [false, true])
      for (final style in ['classic', 'modern'])
        '$res/drawable${night ? '-night' : ''}/splash_logo_$style.xml',
  ];

  String readSplash(String night, String style) =>
      File('$res/drawable$night/splash_logo_$style.xml').readAsStringSync();

  Map<String, String> masterPaths(String svg) {
    final text = File(svg).readAsStringSync();
    final tags = RegExp(
      r'<path\b[^>]*>',
    ).allMatches(text).map((m) => m.group(0)!).toList();
    String? attr(String tag, String name) =>
        RegExp('$name="([^"]*)"').firstMatch(tag)?.group(1);
    final body = tags.firstWhere(
      (t) => (attr(t, 'fill-rule') ?? '').toLowerCase() == 'evenodd',
    );
    final leaf = tags.firstWhere((t) => t != body);
    return {
      'leaf': _normalizePath(attr(leaf, 'd')!),
      'body': _normalizePath(attr(body, 'd')!),
    };
  }

  /// 提取填色路径：启动屏 AVD 命名为 `leaf_fill`/`body_fill`（另有
  /// `*_stroke` 描线路径，无 fillColor 会被跳过）；自适应图标矢量不带
  /// android:name，按 `fillType="evenOdd"` 区分果身与叶片。
  Map<String, String> fillPaths(String xml) {
    final out = <String, String>{};
    for (final chunk in xml.split('<path')) {
      final rawName = RegExp(r'android:name="(\w+)"').firstMatch(chunk)?.group(1);
      final color = RegExp(r'android:fillColor="(#\w+)"').firstMatch(chunk);
      final data = RegExp(r'android:pathData="([^"]+)"').firstMatch(chunk);
      if (color == null || data == null) continue;
      final name = rawName != null
          ? rawName.replaceFirst(RegExp(r'_(fill|stroke)$'), '')
          : (chunk.contains('android:fillType="evenOdd"') ? 'body' : 'leaf');
      out[name] = _normalizePath(data.group(1)!);
      out['${name}_color'] = color.group(1)!;
    }
    return out;
  }

  test('品牌母版为无框单叶金 Q（无底板）', () {
    for (final svg in [masterLight, masterDark]) {
      final text = File(svg).readAsStringSync();
      expect(text, contains('350.043 459.662'));
      expect(text, isNot(contains('<rect')));
    }
    final light = File(masterLight).readAsStringSync().toUpperCase();
    expect(light, contains(lightBody));
    expect(light, contains(lightLeaf));
    final dark = File(masterDark).readAsStringSync().toUpperCase();
    expect(dark, contains(darkBody));
    expect(dark, contains(darkLeaf));
  });

  test('日夜 × 经典/现代四份启动屏资源都被对应主题引用', () {
    for (final night in ['', '-night']) {
      final styles =
          File('$res/values$night-v31/styles.xml').readAsStringSync();
      for (final style in ['Classic', 'Modern']) {
        final block = _styleBlock(styles, 'SplashTheme.$style');
        expect(block, isNotNull, reason: 'values$night-v31 缺少 SplashTheme.$style');
        expect(
          block,
          contains('@drawable/splash_logo_${style.toLowerCase()}'),
          reason: 'SplashTheme.$style 应引用同名的青橘标志 drawable',
        );
        expect(
          block,
          contains('@integer/splash_motion_duration'),
          reason: 'SplashTheme.$style 应保留原生描线动效时长',
        );
      }
    }
    for (final path in splashLogos()) {
      expect(File(path).existsSync(), isTrue, reason: '$path 缺失');
      final text = File(path).readAsStringSync();
      expect(text, contains('<animated-vector'), reason: '$path 应仍是描线动画');
      expect(text, contains('android:fillType="evenOdd"'), reason: '$path 果身应镂空');
    }
  });

  test('四份启动屏的填色几何就是品牌母版的无框金 Q', () {
    final light = masterPaths(masterLight);
    final dark = masterPaths(masterDark);
    final expected = <String, Map<String, String>>{
      'drawable/splash_logo_classic.xml': {
        'leaf': light['leaf']!,
        'leaf_color': lightLeaf,
        'body': light['body']!,
        'body_color': lightBody,
      },
      'drawable-night/splash_logo_classic.xml': {
        'leaf': dark['leaf']!,
        'leaf_color': darkLeaf,
        'body': dark['body']!,
        'body_color': darkBody,
      },
      'drawable/splash_logo_modern.xml': {
        'leaf': dark['leaf']!,
        'leaf_color': darkLeaf,
        'body': dark['body']!,
        'body_color': darkBody,
      },
      'drawable-night/splash_logo_modern.xml': {
        'leaf': dark['leaf']!,
        'leaf_color': darkLeaf,
        'body': dark['body']!,
        'body_color': darkBody,
      },
    };
    for (final entry in expected.entries) {
      final fills = fillPaths(File('$res/${entry.key}').readAsStringSync());
      for (final key in entry.value.keys) {
        expect(fills[key], entry.value[key], reason: '${entry.key} 的 $key 应来自品牌母版');
      }
    }
  });

  test('四份启动屏的几何完整落在画布与动效安全区内', () {
    for (final path in splashLogos()) {
      final text = File(path).readAsStringSync();
      final transform = _groupTransform(text);
      expect(transform.scaleX, transform.scaleY, reason: '$path 不应被非等比拉伸');
      expect(
        [transform.dx, transform.dy],
        [logoInset, logoInset],
        reason: '$path 应把 512 单位 viewBox 居中放进 288dp 画布',
      );
      final extent = _extent(text);
      expect(extent.width, greaterThan(60), reason: '$path 的标志不应退化');
      final left = extent.left * transform.scaleX + transform.dx;
      final right = extent.right * transform.scaleX + transform.dx;
      final top = extent.top * transform.scaleY + transform.dy;
      final bottom = extent.bottom * transform.scaleY + transform.dy;
      expect(
        [left, top, right, bottom].every((v) => v >= 0 && v <= canvas),
        isTrue,
        reason: '$path 的标志超出 ${canvas.toInt()}dp 画布：$extent',
      );
      final center = canvas / 2;
      for (final corner in [
        [left, top],
        [right, top],
        [left, bottom],
        [right, bottom],
      ]) {
        final distance = math.sqrt(
          math.pow(corner[0] - center, 2) + math.pow(corner[1] - center, 2),
        );
        expect(
          distance,
          lessThanOrEqualTo(safeRadius),
          reason: '$path 的标志 "$corner" 落在系统裁切区',
        );
      }
    }
  });

  test('日夜配色对比足够，classic 随主题切换而 modern 始终深底配色', () {
    final backgrounds = <String, String>{
      for (final night in ['', '-night'])
        night: _hexColor(
          File('$res/values$night/splash_colors.xml').readAsStringSync(),
          'splash_background',
        ),
    };
    expect(backgrounds[''], '#F8F9FF');
    expect(backgrounds['-night'], '#111418');

    final expectations = <String, Map<String, String>>{
      '': {
        'classic': '$lightBody/$lightLeaf',
        'modern': '$darkBody/$darkLeaf',
      },
      '-night': {
        'classic': '$darkBody/$darkLeaf',
        'modern': '$darkBody/$darkLeaf',
      },
    };
    for (final night in ['', '-night']) {
      for (final style in ['classic', 'modern']) {
        final text = readSplash(night, style);
        final fills = fillPaths(text);
        final pair = '${fills['body_color']}/${fills['leaf_color']}';
        expect(
          pair,
          expectations[night]![style],
          reason: 'values$night 的 $style 配色应为 ${expectations[night]![style]}',
        );
        expect(
          text,
          contains('android:strokeColor="${night.isEmpty ? '#1C1C1E' : '#F0F0F3'}"'),
          reason: 'values$night 的描线颜色应跟随亮/暗主题',
        );
      }
      final minContrast = night.isEmpty ? 1.5 : 3.0;
      for (final color in [
        if (night.isEmpty) ...[lightBody, lightLeaf]
        else ...[darkBody, darkLeaf],
        if (night.isEmpty) ...[darkBody, darkLeaf],
      ]) {
        expect(
          _contrast(color, backgrounds[night]!),
          greaterThan(minContrast),
          reason: '$color 在 values$night 底色 ${backgrounds[night]} 上对比不足',
        );
      }
    }
  });

  test('四份启动屏保留原生动效时长与描线/填色动画', () {
    final duration = RegExp(
      r'splash_motion_duration">(\d+)<',
    ).firstMatch(File('$res/values-v31/splash_motion.xml').readAsStringSync());
    expect(duration, isNotNull);
    expect(int.parse(duration!.group(1)!), greaterThanOrEqualTo(500));
    for (final path in splashLogos()) {
      final text = File(path).readAsStringSync();
      for (final interpolator in [
        'splash_motion_stroke',
        'splash_motion_fill',
        'splash_motion_stroke_fade',
      ]) {
        expect(
          text,
          contains('@interpolator/$interpolator'),
          reason: '$path 缺少 $interpolator 动画',
        );
      }
      expect(
        RegExp(r'<target android:name="\w+_(fill|stroke)">').allMatches(text),
        hasLength(4),
        reason: '$path 应对叶片与果身各有一份填色与描线动画目标',
      );
    }
  });

  test('Android 自适应前景与单色层来自品牌母版并收进安全圆', () {
    final light = masterPaths(masterLight);
    final dark = masterPaths(masterDark);
    final variants = <String, ({String leaf, String leafColor, String body, String bodyColor})>{
      'drawable/ic_launcher_foreground.xml': (
        leaf: light['leaf']!,
        leafColor: lightLeaf,
        body: light['body']!,
        bodyColor: lightBody,
      ),
      'drawable-night/ic_launcher_foreground.xml': (
        leaf: dark['leaf']!,
        leafColor: darkLeaf,
        body: dark['body']!,
        bodyColor: darkBody,
      ),
      'drawable/ic_launcher_modern_light_foreground.xml': (
        leaf: dark['leaf']!,
        leafColor: darkLeaf,
        body: dark['body']!,
        bodyColor: darkBody,
      ),
      'drawable/ic_launcher_modern_foreground.xml': (
        leaf: dark['leaf']!,
        leafColor: darkLeaf,
        body: dark['body']!,
        bodyColor: darkBody,
      ),
    };
    for (final entry in variants.entries) {
      final text = File('$res/${entry.key}').readAsStringSync();
      expect(text, contains('android:viewportWidth="108"'));
      expect(text, contains('android:fillType="evenOdd"'));
      final fills = fillPaths(text);
      expect(fills['leaf'], entry.value.leaf, reason: '${entry.key} 叶片几何');
      expect(fills['body'], entry.value.body, reason: '${entry.key} 果身几何');
      expect(fills['leaf_color'], entry.value.leafColor);
      expect(fills['body_color'], entry.value.bodyColor);

      final transform = _groupTransform(text);
      expect(transform.scaleX, transform.scaleY);
      final extent = _extent(text);
      for (final corner in [
        [extent.left, extent.top],
        [extent.right, extent.top],
        [extent.left, extent.bottom],
        [extent.right, extent.bottom],
      ]) {
        final x = corner[0] * transform.scaleX + transform.dx;
        final y = corner[1] * transform.scaleY + transform.dy;
        final distance = math.sqrt(
          math.pow(x - adaptiveCanvas / 2, 2) +
              math.pow(y - adaptiveCanvas / 2, 2),
        );
        expect(
          distance,
          lessThanOrEqualTo(adaptiveSafeRadius + 0.6),
          reason: '${entry.key} 的标志角落在自适应图标安全圆外（$distance dp）',
        );
      }
    }

    for (final rel in [
      'drawable/ic_launcher_monochrome.xml',
      'drawable-night/ic_launcher_monochrome.xml',
      'drawable/ic_launcher_modern_monochrome.xml',
    ]) {
      final text = File('$res/$rel').readAsStringSync();
      final fills = fillPaths(text);
      expect(fills['leaf_color'], '#FFFFFFFF', reason: '$rel 单色层应为纯白');
      expect(fills['body_color'], '#FFFFFFFF', reason: '$rel 单色层应为纯白');
      expect(text, contains('android:fillType="evenOdd"'));
      expect(fills['body'], dark['body']);
    }

    final values = File('$res/values/ic_launcher_background.xml').readAsStringSync();
    final night = File('$res/values-night/ic_launcher_background.xml').readAsStringSync();
    expect(values, contains('name="ic_launcher_background">#FFFFFF<'));
    expect(values, contains('name="ic_launcher_dark_background">#111418<'));
    expect(values, contains('name="ic_launcher_modern_background">#152A22<'));
    expect(values, contains('name="ic_launcher_modern_light_background">#214E35<'));
    expect(night, contains('name="ic_launcher_background">#111418<'));
    expect(night, contains('name="ic_launcher_modern_background">#152A22<'));
  });

  test('五平台图标格式与强制底色正确', () {
    const opaque = <String, List<int>>{
      'ios/Runner/Assets.xcassets/AppIcon.appiconset/AppIcon-Light-1024x1024.png': [1024, 1024],
      'ios/Runner/Assets.xcassets/AppIcon.appiconset/AppIcon-Dark-1024x1024.png': [1024, 1024],
      'ios/Runner/Assets.xcassets/ModernIcon.appiconset/ModernIcon-Light-1024x1024.png': [1024, 1024],
      'ios/Runner/Assets.xcassets/ModernIcon.appiconset/ModernIcon-Dark-1024x1024.png': [1024, 1024],
      'assets/images/icon_default_preview.png': [256, 256],
      'assets/images/icon_default_dark_preview.png': [256, 256],
      'assets/images/icon_modern_preview.png': [256, 256],
      'assets/images/icon_modern_light_preview.png': [256, 256],
      'web/favicon.png': [32, 32],
      'web/icons/Icon-192.png': [192, 192],
      'web/icons/Icon-512.png': [512, 512],
      'web/icons/Icon-maskable-192.png': [192, 192],
      'web/icons/Icon-maskable-512.png': [512, 512],
      'android/app/src/main/res/mipmap-mdpi/ic_launcher.png': [48, 48],
      'android/app/src/main/res/mipmap-xxxhdpi/ic_launcher.png': [192, 192],
      'android/app/src/main/res/mipmap-night-xxxhdpi/ic_launcher.png': [192, 192],
      'android/app/src/main/res/mipmap-xxxhdpi/ic_launcher_modern.png': [192, 192],
      'android/app/src/main/res/mipmap-night-xxxhdpi/ic_launcher_modern.png': [192, 192],
    };
    for (final entry in opaque.entries) {
      final bytes = File(entry.key).readAsBytesSync();
      final (w, h, colorType) = _pngInfo(bytes);
      expect([w, h], entry.value, reason: '${entry.key} 尺寸');
      expect(colorType, 2, reason: '${entry.key} 应为不透明 RGB（无 alpha）');
    }
    const rounded = <String, List<int>>{
      'macos/Runner/Assets.xcassets/AppIcon.appiconset/app_icon_16.png': [16, 16],
      'macos/Runner/Assets.xcassets/AppIcon.appiconset/app_icon_1024.png': [1024, 1024],
      'linux/runner/qingju.png': [256, 256],
    };
    for (final entry in rounded.entries) {
      final bytes = File(entry.key).readAsBytesSync();
      final (w, h, colorType) = _pngInfo(bytes);
      expect([w, h], entry.value, reason: '${entry.key} 尺寸');
      expect(colorType, 6, reason: '${entry.key} 应为圆角透明 RGBA');
    }
    // Windows ICO：16/32/48/64/96/128/256 七帧。
    final ico = File('windows/runner/resources/app_icon.ico').readAsBytesSync();
    final data = ByteData.sublistView(ico);
    expect(data.getUint16(0, Endian.little), 0);
    expect(data.getUint16(2, Endian.little), 1);
    final count = data.getUint16(4, Endian.little);
    final sizes = <int>{};
    for (var i = 0; i < count; i++) {
      final width = ico[6 + i * 16];
      sizes.add(width == 0 ? 256 : width);
    }
    expect(sizes, {16, 32, 48, 64, 96, 128, 256});
  });

  test('Web 清单与入口为青橘品牌', () {
    final manifest = File('web/manifest.json').readAsStringSync();
    expect(manifest, contains('"name": "青橘"'));
    expect(manifest, contains('"short_name": "青橘"'));
    expect(manifest, contains('"theme_color": "#214E35"'));
    expect(manifest, contains('"background_color": "#FFFFFF"'));
    final html = File('web/index.html').readAsStringSync();
    expect(html, contains('<title>青橘</title>'));
    expect(html, isNot(contains('FluxDO')));
  });
}

/// 取某个 style 块的原文（`<style name="x" ...>…</style>`）。
String? _styleBlock(String xml, String name) {
  final match = RegExp(
    '<style name="$name"[^>]*>(.*?)</style>',
    dotAll: true,
  ).firstMatch(xml);
  return match?.group(1);
}

(int, int, int) _pngInfo(Uint8List bytes) {
  final data = ByteData.sublistView(bytes);
  return (
    data.getUint32(16),
    data.getUint32(20),
    bytes[25], // IHDR color type: 2=RGB, 6=RGBA
  );
}

class _Transform {
  const _Transform(this.dx, this.dy, this.scaleX, this.scaleY);
  final double dx;
  final double dy;
  final double scaleX;
  final double scaleY;
}

_Transform _groupTransform(String xml) {
  final group = RegExp(r'<group\b[^>]*>', dotAll: true).firstMatch(xml)?.group(0);
  expect(group, isNotNull, reason: '缺少 <group> 变换');
  double attr(String name) {
    final match = RegExp('android:$name="(-?[\\d.]+)"').firstMatch(group!);
    expect(match, isNotNull, reason: '<group> 缺少 android:$name');
    return double.parse(match!.group(1)!);
  }

  return _Transform(
    attr('translateX'),
    attr('translateY'),
    attr('scaleX'),
    attr('scaleY'),
  );
}

/// 把路径解析成绝对坐标命令，与生成器一致（Q 换算为等价三次曲线）。
List<String> _commands(String d) {
  final tokens = RegExp(
    r'[MmLlHhVvCcQqAaZz]|[-+]?(?:\d+\.?\d*|\.\d+)(?:[eE][-+]?\d+)?',
  ).allMatches(d).map((m) => m.group(0)!).toList();
  final out = <String>[];
  var i = 0;
  double cx = 0, cy = 0, sx = 0, sy = 0;
  String? op;
  bool isCommand(String t) => RegExp(r'^[A-Za-z]$').hasMatch(t);
  double next() => double.parse(tokens[i++]);
  String n(double v) {
    final rounded = (v * 10000).round() / 10000;
    return rounded == rounded.roundToDouble()
        ? rounded.toInt().toString()
        : rounded.toString();
  }

  while (i < tokens.length) {
    if (isCommand(tokens[i])) {
      op = tokens[i++];
    } else if (op == null) {
      fail('路径缺少起始命令: $d');
    }
    final rel = op == op.toLowerCase();
    switch (op.toUpperCase()) {
      case 'M':
        {
          var x = next(), y = next();
          if (rel) {
            x += cx;
            y += cy;
          }
          out.add('M${n(x)},${n(y)}');
          cx = sx = x;
          cy = sy = y;
          op = rel ? 'l' : 'L';
        }
      case 'L':
        {
          var x = next(), y = next();
          if (rel) {
            x += cx;
            y += cy;
          }
          out.add('L${n(x)},${n(y)}');
          cx = x;
          cy = y;
        }
      case 'H':
        {
          var x = next();
          if (rel) x += cx;
          out.add('L${n(x)},${n(cy)}');
          cx = x;
        }
      case 'V':
        {
          var y = next();
          if (rel) y += cy;
          out.add('L${n(cx)},${n(y)}');
          cy = y;
        }
      case 'C':
        {
          final a = [for (var k = 0; k < 6; k++) next()];
          if (rel) {
            for (var k = 0; k < 6; k += 2) {
              a[k] += cx;
              a[k + 1] += cy;
            }
          }
          out.add('C${a.map(n).join(',')}');
          cx = a[4];
          cy = a[5];
        }
      case 'Q':
        {
          var qx = next(), qy = next();
          var x = next(), y = next();
          if (rel) {
            qx += cx;
            qy += cy;
            x += cx;
            y += cy;
          }
          final c1x = cx + 2 / 3 * (qx - cx), c1y = cy + 2 / 3 * (qy - cy);
          final c2x = x + 2 / 3 * (qx - x), c2y = y + 2 / 3 * (qy - y);
          out.add('C${n(c1x)},${n(c1y)},${n(c2x)},${n(c2y)},${n(x)},${n(y)}');
          cx = x;
          cy = y;
        }
      case 'A':
        {
          final rx = next(), ry = next(), rot = next();
          final large = next(), sweep = next();
          var x = next(), y = next();
          if (rel) {
            x += cx;
            y += cy;
          }
          out.add('A${n(rx)},${n(ry)},${n(rot)},${n(large)},${n(sweep)},${n(x)},${n(y)}');
          cx = x;
          cy = y;
        }
      case 'Z':
        out.add('Z');
        cx = sx;
        cy = sy;
        op = null;
    }
  }
  return out;
}

String _normalizePath(String d) => _commands(d).join(' ');

class _Extent {
  const _Extent(this.left, this.top, this.right, this.bottom);
  final double left;
  final double top;
  final double right;
  final double bottom;
  double get width => right - left;
  double get height => bottom - top;
  @override
  String toString() =>
      '(${left.toStringAsFixed(1)}, ${top.toStringAsFixed(1)}) - '
      '(${right.toStringAsFixed(1)}, ${bottom.toStringAsFixed(1)})';
}

/// 路径包围盒（viewBox 单位）。圆弧按起止点与半径保守外扩。
_Extent _extent(String xml) {
  var left = double.infinity, top = double.infinity;
  var right = -double.infinity, bottom = -double.infinity;
  void include(double x, double y) {
    left = math.min(left, x);
    top = math.min(top, y);
    right = math.max(right, x);
    bottom = math.max(bottom, y);
  }

  for (final chunk in xml.split('<path')) {
    final data = RegExp(r'android:pathData="([^"]+)"').firstMatch(chunk);
    if (data == null) continue;
    var cx = 0.0, cy = 0.0;
    for (final command in _commands(data.group(1)!)) {
      final op = command[0];
      final args = command
          .substring(1)
          .split(',')
          .where((s) => s.isNotEmpty)
          .map(double.parse)
          .toList();
      switch (op) {
        case 'M':
        case 'L':
          cx = args[0];
          cy = args[1];
          include(cx, cy);
        case 'C':
          for (var k = 0; k < 6; k += 2) {
            include(args[k], args[k + 1]);
          }
          cx = args[4];
          cy = args[5];
        case 'A':
          {
            final rx = args[0], ry = args[1];
            final large = args[3] != 0, sweep = args[4] != 0;
            final x = args[5], y = args[6];
            // 圆弧端点参数化求圆心，只纳入真正落在弧段内的 0/90/180/270°
            // 极值点（品牌路径 rx == ry 且旋转为 0，等价于圆）。
            final r = math.max(rx, ry);
            final dx = x - cx, dy = y - cy;
            final d = math.sqrt(dx * dx + dy * dy);
            include(cx, cy);
            include(x, y);
            if (d > 0 && r > 0) {
              final half = r * r - d * d / 4;
              final h = half > 0 ? math.sqrt(half) : 0.0;
              final mx = (cx + x) / 2, my = (cy + y) / 2;
              final sign = large != sweep ? 1.0 : -1.0;
              final ox = -dy / d * h * sign;
              final oy = dx / d * h * sign;
              final acx = mx + ox, acy = my + oy;
              final start = math.atan2(cy - acy, cx - acx);
              final end = math.atan2(y - acy, x - acx);
              var delta = end - start;
              if (sweep) {
                while (delta <= 0) {
                  delta += 2 * math.pi;
                }
              } else {
                while (delta >= 0) {
                  delta -= 2 * math.pi;
                }
              }
              for (var k = 0; k < 4; k++) {
                final angle = k * math.pi / 2;
                var t = angle - start;
                if (sweep) {
                  while (t < 0) {
                    t += 2 * math.pi;
                  }
                } else {
                  while (t > 0) {
                    t -= 2 * math.pi;
                  }
                }
                if (sweep ? t <= delta : t >= delta) {
                  include(
                    acx + r * math.cos(angle),
                    acy + r * math.sin(angle),
                  );
                }
              }
            }
            cx = x;
            cy = y;
          }
        case 'Z':
          break;
      }
    }
  }
  return _Extent(left, top, right, bottom);
}

String _hexColor(String xml, String name) {
  final match = RegExp(
    '<color name="$name">(#[0-9A-Fa-f]+)</color>',
  ).firstMatch(xml);
  expect(match, isNotNull, reason: '缺少 $name');
  return match!.group(1)!;
}

/// WCAG 相对亮度对比度。
double _contrast(String a, String b) {
  double luminance(String hex) {
    final r = int.parse(hex.substring(1, 3), radix: 16) / 255;
    final g = int.parse(hex.substring(3, 5), radix: 16) / 255;
    final b = int.parse(hex.substring(5, 7), radix: 16) / 255;
    double linear(double c) =>
        c <= 0.04045 ? c / 12.92 : math.pow((c + 0.055) / 1.055, 2.4) as double;
    return 0.2126 * linear(r) + 0.7152 * linear(g) + 0.0722 * linear(b);
  }

  final la = luminance(a), lb = luminance(b);
  final hi = math.max(la, lb), lo = math.min(la, lb);
  return (hi + 0.05) / (lo + 0.05);
}
