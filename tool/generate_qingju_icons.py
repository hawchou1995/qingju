"""按平台规范从受 git 跟踪的品牌源图生成青橘图标资产。

唯一图形基准是 `tool/brand/` 下的青橘无框徽标（单叶金 Q，无白 C）：

- `tool/brand/qingju.svg`       浅底配色（橘 #E7660B、青绿 #167C50）
- `tool/brand/qingju_dark.svg`  深底配色（橘金 #FFB044、叶绿 #A3D772）
- `tool/brand/qingju_micro.svg` 小于 24 像素时的加粗小尺寸变体
- `tool/brand/qingju_mono.svg`  单色印章配色

图形本身无底色；各平台图标需要的底色由本脚本按平台规范强制补齐：

- classic（经典）：浅色模式白底 + 浅底配色；深色模式墨底 #111418 + 深底配色
- modern（现代）：松绿底（浅色模式 #214E35、深色模式 #152A22）+ 深底配色

脚本只处理位图与 Android 静态矢量（自适应图标前景、单色层、底色）。启动描线
动画、启动底色等由 `tool/gen_splash_motion.dart` 从同一品牌源图生成。

用法：
    python tool/generate_qingju_icons.py          # 写入全部图标资产
    python tool/generate_qingju_icons.py --check  # 只比对是否最新，不写文件

依赖：Pillow、PyMuPDF（pymupdf）。所有输出均为确定性字节，可重复生成。
"""

from __future__ import annotations

import argparse
import math
import sys
import xml.etree.ElementTree as ET
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]

BRAND_DIR = "tool/brand"
LIGHT_SVG = f"{BRAND_DIR}/qingju.svg"
DARK_SVG = f"{BRAND_DIR}/qingju_dark.svg"
MICRO_SVG = f"{BRAND_DIR}/qingju_micro.svg"
MONO_SVG = f"{BRAND_DIR}/qingju_mono.svg"

# 平台规范底色（品牌源图不含底色，底色按平台与风格强制补齐）。
CLASSIC_LIGHT_BG = "#FFFFFF"
CLASSIC_DARK_BG = "#111418"
MODERN_LIGHT_BG = "#214E35"
MODERN_DARK_BG = "#152A22"
MONOCHROME_FILL = "#FFFFFFFF"

ANDROID_RES = "android/app/src/main/res"

# 方案表：名称 → (底色, 浅色模式源图, 深色模式源图)
# 每个条目同时描述「浅色模式」与「深色模式」两套变体。
SCHEMES = {
    "classic": {
        "light": {"background": CLASSIC_LIGHT_BG, "logo": LIGHT_SVG},
        "dark": {"background": CLASSIC_DARK_BG, "logo": DARK_SVG},
    },
    "modern": {
        "light": {"background": MODERN_LIGHT_BG, "logo": DARK_SVG},
        "dark": {"background": MODERN_DARK_BG, "logo": DARK_SVG},
    },
}

# Android 密度目录与边长（48dp 基准）。
MIPMAPS = {
    "mdpi": 48,
    "hdpi": 72,
    "xhdpi": 96,
    "xxhdpi": 144,
    "xxxhdpi": 192,
}

# Android 自适应图标：108dp 画布，关键内容收进直径 66dp 的安全圆。
ADAPTIVE_CANVAS_DP = 108.0
ADAPTIVE_SAFE_DIAMETER_DP = 66.0

# 小尺寸（≤ 24px）改用 micro 变体，其余使用常规母版。
MICRO_THRESHOLD_PX = 24

# 图标内容占画布比例（按平台规范/视觉中心留白）。
IOS_LOGO_FRACTION = 0.72
MIPMAP_LOGO_FRACTION = 0.72
PREVIEW_LOGO_FRACTION = 0.72
WEB_ICON_LOGO_FRACTION = 0.72
WEB_MASKABLE_SAFE_DIAMETER = 0.80  # maskable 安全圆占画布直径 80%
DESKTOP_LOGO_FRACTION = 0.70
MACOS_BODY_FRACTION = 824 / 1024  # macOS 图标网格：824 主体置于 1024 画布
MACOS_CORNER_FRACTION = 185.4 / 824  # macOS 圆角半径占主体边长
MACOS_LOGO_FRACTION = 0.64  # logo 占主体边长
DESKTOP_CORNER_FRACTION = 0.22  # Windows/Linux 圆角占边长

ICO_SIZES = (16, 32, 48, 64, 96, 128, 256)


# ---------------------------------------------------------------- SVG 解析


def _parse_svg(svg_rel: str) -> dict:
    """读取品牌源图的 viewBox、路径与配色。"""
    root = ET.parse(ROOT / svg_rel).getroot()
    ns = "{http://www.w3.org/2000/svg}"
    view_box = [float(v) for v in root.get("viewBox", "0 0 512 512").split()]
    paths = []
    for node in root.iter(ns + "path"):
        d = (node.get("d") or "").strip()
        if not d:
            continue
        paths.append(
            {
                "d": d,
                "fill": (node.get("fill") or "").upper(),
                "fill_rule": (node.get("fill-rule") or "").lower(),
            }
        )
    if len(paths) < 2:
        raise ValueError(f"{svg_rel} 应包含叶片与果身两条路径")
    return {"view_box": view_box, "paths": paths}


def _palette(svg_rel: str) -> dict:
    """从源图读取配色：叶片在前，带 evenodd 的果身在后。"""
    paths = _parse_svg(svg_rel)["paths"]
    body = next((p for p in paths if p["fill_rule"] == "evenodd"), None)
    leaf = next((p for p in paths if p is not body), None)
    if body is None or leaf is None:
        raise ValueError(f"{svg_rel} 缺少叶片或果身路径")
    return {"leaf": leaf["fill"], "body": body["fill"]}


# ---------------------------------------------------------------- 路径规整

_TOKEN = None


def _tokens(d: str) -> list[str]:
    import re

    return re.findall(r"[MmLlHhVvCcSsQqTtAaZz]|[-+]?(?:\d+\.?\d*|\.\d+)(?:[eE][-+]?\d+)?", d)


def _num(v: float) -> str:
    """与 tool/gen_splash_motion.dart 的 _num 一致：四舍五入到 4 位小数。"""
    scaled = v * 10000.0
    rounded = int(scaled + 0.5) if scaled >= 0 else -int(-scaled + 0.5)
    value = rounded / 10000.0
    if value == int(value):
        return str(int(value))
    text = f"{value:.4f}".rstrip("0").rstrip(".")
    return text


def _normalize_path(d: str) -> list[str]:
    """把路径解析成绝对坐标命令（M/L/C/A/Z），二次贝塞尔换算为等价三次曲线。

    与 tool/gen_splash_motion.dart 使用同一套换算规则，便于生成器与守卫测试
    逐命令比对。
    """
    tokens = _tokens(d)
    out: list[str] = []
    i = 0
    cx = cy = sx = sy = 0.0
    op: str | None = None

    def is_cmd(t: str) -> bool:
        return len(t) == 1 and t.isalpha()

    def nxt() -> float:
        nonlocal i
        if i >= len(tokens) or is_cmd(tokens[i]):
            raise ValueError(f"路径参数不足: {d}")
        v = float(tokens[i])
        i += 1
        return v

    while i < len(tokens):
        if is_cmd(tokens[i]):
            op = tokens[i]
            i += 1
        elif op is None:
            raise ValueError(f"路径缺少起始命令: {d}")
        rel = op.islower()
        cmd = op.upper()
        if cmd == "M":
            x, y = nxt(), nxt()
            if rel:
                x += cx
                y += cy
            out.append(f"M{_num(x)},{_num(y)}")
            cx = sx = x
            cy = sy = y
            op = "l" if rel else "L"
        elif cmd == "L":
            x, y = nxt(), nxt()
            if rel:
                x += cx
                y += cy
            out.append(f"L{_num(x)},{_num(y)}")
            cx, cy = x, y
        elif cmd == "H":
            x = nxt()
            if rel:
                x += cx
            out.append(f"L{_num(x)},{_num(cy)}")
            cx = x
        elif cmd == "V":
            y = nxt()
            if rel:
                y += cy
            out.append(f"L{_num(cx)},{_num(y)}")
            cy = y
        elif cmd == "C":
            a = [nxt() for _ in range(6)]
            if rel:
                for k in (0, 2, 4):
                    a[k] += cx
                    a[k + 1] += cy
            out.append("C" + ",".join(_num(v) for v in a))
            cx, cy = a[4], a[5]
        elif cmd == "Q":
            qx, qy, x, y = nxt(), nxt(), nxt(), nxt()
            if rel:
                qx += cx
                qy += cy
                x += cx
                y += cy
            c1x = cx + 2 / 3 * (qx - cx)
            c1y = cy + 2 / 3 * (qy - cy)
            c2x = x + 2 / 3 * (qx - x)
            c2y = y + 2 / 3 * (qy - y)
            out.append(
                "C" + ",".join(_num(v) for v in (c1x, c1y, c2x, c2y, x, y))
            )
            cx, cy = x, y
        elif cmd == "A":
            rx, ry, rot, large, sweep, x, y = (nxt() for _ in range(7))
            if rel:
                x += cx
                y += cy
            out.append(
                f"A{_num(rx)},{_num(ry)},{_num(rot)},{_num(large)},{_num(sweep)},"
                f"{_num(x)},{_num(y)}"
            )
            cx, cy = x, y
        elif cmd == "Z":
            out.append("Z")
            cx, cy = sx, sy
            op = None
        else:
            raise ValueError(f"不支持的路径命令 {op}: {d}")
    return out


def _svg_path(d: str) -> str:
    return " ".join(_normalize_path(d))


def _subpaths(d: str) -> list[str]:
    """按绝对 M 命令拆分路径子轮廓。"""
    cmds = _normalize_path(d)
    parts: list[list[str]] = []
    for c in cmds:
        if c.startswith("M"):
            parts.append([c])
        elif parts:
            parts[-1].append(c)
    return [" ".join(p) for p in parts]


# ---------------------------------------------------------------- 光栅化

_BBOX_CACHE: dict[str, tuple[float, float, float, float]] = {}


def _svg_bbox_units(svg_rel: str) -> tuple[float, float, float, float]:
    """品牌源图在 viewBox 坐标系里的可见包围盒（l, t, r, b）。"""
    if svg_rel in _BBOX_CACHE:
        return _BBOX_CACHE[svg_rel]
    import numpy as np
    import pymupdf

    data = (ROOT / svg_rel).read_bytes()
    doc = pymupdf.open(stream=data, filetype="svg")
    page = doc[0]
    scale = 8
    pix = page.get_pixmap(matrix=pymupdf.Matrix(scale, scale), alpha=True)
    arr = np.frombuffer(pix.samples, dtype=np.uint8).reshape(pix.height, pix.width, 4)
    alpha = arr[:, :, 3]
    ys, xs = np.nonzero(alpha > 8)
    if len(xs) == 0:
        raise ValueError(f"{svg_rel} 渲染为空")
    box = (
        xs.min() / scale,
        ys.min() / scale,
        (xs.max() + 1) / scale,
        (ys.max() + 1) / scale,
    )
    _BBOX_CACHE[svg_rel] = box
    return box


def _render_logo(svg_rel: str, target_height_px: int) -> "Image.Image":
    """按目标像素高度渲染品牌源图，裁掉透明边，返回 RGBA。"""
    import numpy as np
    import pymupdf
    from PIL import Image

    data = (ROOT / svg_rel).read_bytes()
    doc = pymupdf.open(stream=data, filetype="svg")
    page = doc[0]
    l, t, r, b = _svg_bbox_units(svg_rel)
    h_units = b - t
    w_units = r - l
    scale = target_height_px / h_units
    pix = page.get_pixmap(matrix=pymupdf.Matrix(scale, scale), alpha=True)
    img = Image.frombytes("RGBA", (pix.width, pix.height), pix.samples)
    box = (
        max(0, int(math.floor(l * scale)) - 1),
        max(0, int(math.floor(t * scale)) - 1),
        min(img.width, int(math.ceil(r * scale)) + 1),
        min(img.height, int(math.ceil(b * scale)) + 1),
    )
    crop = img.crop(box)
    target_w = max(1, round(crop.width * target_height_px / crop.height))
    if crop.size != (target_w, target_height_px):
        crop = crop.resize((target_w, target_height_px), Image.Resampling.LANCZOS)
    return crop


def _hex(color: str) -> tuple[int, int, int, int]:
    c = color.lstrip("#")
    if len(c) == 8:
        return (int(c[0:2], 16), int(c[2:4], 16), int(c[4:6], 16), int(c[6:8], 16))
    return (int(c[0:2], 16), int(c[2:4], 16), int(c[4:6], 16), 255)


def _tile(
    size: int,
    background: str,
    svg_rel: str,
    logo_fraction: float,
    *,
    corner_fraction: float = 0.0,
    body_fraction: float = 1.0,
    safe_circle_fraction: float | None = None,
    micro: bool = True,
) -> "Image.Image":
    """在底色上居中合成品牌标志；corner_fraction>0 时外部透明。"""
    from PIL import Image, ImageDraw

    ss = 4 if size <= 256 else 2
    big = size * ss
    tile = Image.new("RGBA", (big, big), (0, 0, 0, 0))
    draw = ImageDraw.Draw(tile)
    bg = _hex(background)
    body = round(big * body_fraction)
    offset = (big - body) // 2
    if corner_fraction > 0:
        radius = round(body * corner_fraction)
        draw.rounded_rectangle(
            [offset, offset, offset + body - 1, offset + body - 1],
            radius=radius,
            fill=bg,
        )
    else:
        draw.rectangle([offset, offset, offset + body, offset + body], fill=bg)

    source = svg_rel
    if micro and size <= MICRO_THRESHOLD_PX and svg_rel == LIGHT_SVG:
        source = MICRO_SVG

    body_px = size * body_fraction
    if safe_circle_fraction is not None:
        # 让标志包围盒对角落在安全圆内：对角 ≤ 安全圆直径。
        l, t, r, b = _svg_bbox_units(source)
        diag = math.hypot(r - l, b - t)
        target_h = body_px * safe_circle_fraction / diag * (b - t)
    else:
        target_h = body_px * logo_fraction
    logo = _render_logo(source, max(1, round(target_h * ss)))
    pos = ((big - logo.width) // 2, (big - logo.height) // 2)
    tile.alpha_composite(logo, pos)
    return tile.resize((size, size), Image.Resampling.LANCZOS)


def _opaque(img: "Image.Image") -> "Image.Image":
    """强制不透明底色：透明像素合成到白底，输出 RGB。"""
    from PIL import Image

    if img.mode == "RGB":
        return img
    rgba = img.convert("RGBA")
    base = Image.new("RGB", rgba.size, (255, 255, 255))
    base.paste(rgba, mask=rgba.split()[3])
    return base


def _png_bytes(img: "Image.Image") -> bytes:
    import io

    buf = io.BytesIO()
    img.save(buf, format="PNG", optimize=False, compress_level=9)
    return buf.getvalue()


def _mono_white(svg_rel: str, target_height_px: int) -> "Image.Image":
    """单色层：把源图的不透明区域染成纯白。"""
    import numpy as np
    from PIL import Image

    logo = _render_logo(svg_rel, target_height_px)
    arr = np.array(logo)
    alpha = arr[:, :, 3]
    white = np.zeros_like(arr)
    white[:, :, 0] = 255
    white[:, :, 1] = 255
    white[:, :, 2] = 255
    white[:, :, 3] = alpha
    return Image.fromarray(white, "RGBA")


# ---------------------------------------------------------------- Android 矢量


def _vector_xml(
    *,
    source_svg: str,
    fills: tuple[str, str],
    fill_type_body: bool,
    transform: tuple[float, float, float],
    comment: str,
) -> str:
    """生成 108dp Android 矢量（自适应图标前景 / 单色层）。

    transform = (translate_x, translate_y, scale)。
    fills = (叶片填充, 果身填充)。
    """
    paths = _parse_svg(source_svg)["paths"]
    body = next(p for p in paths if p["fill_rule"] == "evenodd")
    leaf = next(p for p in paths if p is not body)
    tx, ty, scale = transform
    lines = [
        '<?xml version="1.0" encoding="utf-8"?>',
        f"<!-- {comment} -->",
        '<vector xmlns:android="http://schemas.android.com/apk/res/android"',
        '    android:width="108dp"',
        '    android:height="108dp"',
        '    android:viewportWidth="108"',
        '    android:viewportHeight="108">',
        '    <group',
        f'        android:translateX="{_num(tx)}"',
        f'        android:translateY="{_num(ty)}"',
        f'        android:scaleX="{scale:.6f}"',
        f'        android:scaleY="{scale:.6f}">',
        '        <path',
        f'            android:fillColor="{fills[0]}"',
        f'            android:pathData="{_svg_path(leaf["d"])}" />',
        '        <path',
        f'            android:fillColor="{fills[1]}"',
    ]
    if fill_type_body:
        lines.append('            android:fillType="evenOdd"')
    lines.extend(
        [
            f'            android:pathData="{_svg_path(body["d"])}" />',
            "    </group>",
            "</vector>",
            "",
        ]
    )
    return "\n".join(lines)


def _adaptive_transform(source_svg: str) -> tuple[float, float, float]:
    """把源图标志的包围盒居中放进 108dp 画布的安全圆内。"""
    l, t, r, b = _svg_bbox_units(source_svg)
    diag = math.hypot(r - l, b - t)
    scale = ADAPTIVE_SAFE_DIAMETER_DP / diag
    cx = (l + r) / 2
    cy = (t + b) / 2
    tx = ADAPTIVE_CANVAS_DP / 2 - cx * scale
    ty = ADAPTIVE_CANVAS_DP / 2 - cy * scale
    return (round(tx, 4), round(ty, 4), round(scale, 6))


def _android_vectors() -> dict[str, bytes]:
    light = _palette(LIGHT_SVG)
    dark = _palette(DARK_SVG)
    mono = _palette(MONO_SVG)
    out: dict[str, bytes] = {}

    def put(rel: str, text: str) -> None:
        out[f"{ANDROID_RES}/{rel}"] = text.encode("utf-8")

    comment_light = (
        "由 tool/generate_qingju_icons.py 根据 tool/brand/qingju.svg 生成，勿手改。"
    )
    comment_dark = (
        "由 tool/generate_qingju_icons.py 根据 tool/brand/qingju_dark.svg 生成，勿手改。"
    )

    tf_light = _adaptive_transform(LIGHT_SVG)
    tf_dark = _adaptive_transform(DARK_SVG)
    tf_mono = _adaptive_transform(MONO_SVG)

    # 经典图标：浅色模式浅底配色、深色模式深底配色（drawable-night 覆盖）。
    put(
        "drawable/ic_launcher_foreground.xml",
        _vector_xml(
            source_svg=LIGHT_SVG,
            fills=(light["leaf"], light["body"]),
            fill_type_body=True,
            transform=tf_light,
            comment=comment_light,
        ),
    )
    put(
        "drawable-night/ic_launcher_foreground.xml",
        _vector_xml(
            source_svg=DARK_SVG,
            fills=(dark["leaf"], dark["body"]),
            fill_type_body=True,
            transform=tf_dark,
            comment=comment_dark,
        ),
    )
    # 现代图标：始终深底配色（浅色模式松绿底、深色模式更深松绿底）。
    put(
        "drawable/ic_launcher_modern_light_foreground.xml",
        _vector_xml(
            source_svg=DARK_SVG,
            fills=(dark["leaf"], dark["body"]),
            fill_type_body=True,
            transform=tf_dark,
            comment=comment_dark,
        ),
    )
    put(
        "drawable/ic_launcher_modern_foreground.xml",
        _vector_xml(
            source_svg=DARK_SVG,
            fills=(dark["leaf"], dark["body"]),
            fill_type_body=True,
            transform=tf_dark,
            comment=comment_dark,
        ),
    )
    # 单色层（Android 13+ 主题图标）：纯白剪影。
    mono_fills = (MONOCHROME_FILL, MONOCHROME_FILL)
    put(
        "drawable/ic_launcher_monochrome.xml",
        _vector_xml(
            source_svg=MONO_SVG,
            fills=mono_fills,
            fill_type_body=True,
            transform=tf_mono,
            comment=comment_light.replace("qingju.svg", "qingju_mono.svg"),
        ),
    )
    put(
        "drawable-night/ic_launcher_monochrome.xml",
        _vector_xml(
            source_svg=MONO_SVG,
            fills=mono_fills,
            fill_type_body=True,
            transform=tf_mono,
            comment=comment_light.replace("qingju.svg", "qingju_mono.svg"),
        ),
    )
    put(
        "drawable/ic_launcher_modern_monochrome.xml",
        _vector_xml(
            source_svg=MONO_SVG,
            fills=mono_fills,
            fill_type_body=True,
            transform=tf_mono,
            comment=comment_light.replace("qingju.svg", "qingju_mono.svg"),
        ),
    )

    put(
        "values/ic_launcher_background.xml",
        "\n".join(
            [
                '<?xml version="1.0" encoding="utf-8"?>',
                "<!-- 由 tool/generate_qingju_icons.py 生成的图标底色，勿手改。 -->",
                "<resources>",
                f'    <color name="ic_launcher_background">{CLASSIC_LIGHT_BG}</color>',
                f'    <color name="ic_launcher_dark_background">{CLASSIC_DARK_BG}</color>',
                f'    <color name="ic_launcher_modern_background">{MODERN_DARK_BG}</color>',
                f'    <color name="ic_launcher_modern_light_background">{MODERN_LIGHT_BG}</color>',
                "</resources>",
                "",
            ]
        ),
    )
    put(
        "values-night/ic_launcher_background.xml",
        "\n".join(
            [
                '<?xml version="1.0" encoding="utf-8"?>',
                "<!-- 由 tool/generate_qingju_icons.py 生成的图标底色，勿手改。 -->",
                "<resources>",
                f'    <color name="ic_launcher_background">{CLASSIC_DARK_BG}</color>',
                f'    <color name="ic_launcher_dark_background">{CLASSIC_DARK_BG}</color>',
                f'    <color name="ic_launcher_modern_background">{MODERN_DARK_BG}</color>',
                "</resources>",
                "",
            ]
        ),
    )
    # mono 变量仅用于确认单色源图可解析（配色已由 MONOCHROME_FILL 覆盖）。
    assert mono["body"]
    return out


# ---------------------------------------------------------------- 位图资产


def _bitmaps() -> dict[str, bytes]:
    out: dict[str, bytes] = {}

    def put_png(rel: str, img: "Image.Image") -> None:
        out[rel] = _png_bytes(img)

    # --- Android 传统启动图标（48dp 基准，全幅不透明底色）
    for density, size in MIPMAPS.items():
        put_png(
            f"{ANDROID_RES}/mipmap-{density}/ic_launcher.png",
            _opaque(
                _tile(
                    size,
                    SCHEMES["classic"]["light"]["background"],
                    SCHEMES["classic"]["light"]["logo"],
                    MIPMAP_LOGO_FRACTION,
                )
            ),
        )
        put_png(
            f"{ANDROID_RES}/mipmap-night-{density}/ic_launcher.png",
            _opaque(
                _tile(
                    size,
                    SCHEMES["classic"]["dark"]["background"],
                    SCHEMES["classic"]["dark"]["logo"],
                    MIPMAP_LOGO_FRACTION,
                )
            ),
        )
        put_png(
            f"{ANDROID_RES}/mipmap-{density}/ic_launcher_modern.png",
            _opaque(
                _tile(
                    size,
                    SCHEMES["modern"]["light"]["background"],
                    SCHEMES["modern"]["light"]["logo"],
                    MIPMAP_LOGO_FRACTION,
                )
            ),
        )
        put_png(
            f"{ANDROID_RES}/mipmap-night-{density}/ic_launcher_modern.png",
            _opaque(
                _tile(
                    size,
                    SCHEMES["modern"]["dark"]["background"],
                    SCHEMES["modern"]["dark"]["logo"],
                    MIPMAP_LOGO_FRACTION,
                )
            ),
        )

    # --- 设置页 / 组件预览（256，强制不透明底色）
    for name, scheme, mode in (
        ("icon_default_preview.png", "classic", "light"),
        ("icon_default_dark_preview.png", "classic", "dark"),
        ("icon_modern_light_preview.png", "modern", "light"),
        ("icon_modern_preview.png", "modern", "dark"),
    ):
        s = SCHEMES[scheme][mode]
        put_png(
            f"assets/images/{name}",
            _opaque(_tile(256, s["background"], s["logo"], PREVIEW_LOGO_FRACTION)),
        )

    # --- iOS AppIcon（1024，不透明、无圆角，由系统裁切）
    for name, scheme, mode in (
        ("AppIcon-Light-1024x1024.png", "classic", "light"),
        ("AppIcon-Dark-1024x1024.png", "classic", "dark"),
    ):
        s = SCHEMES[scheme][mode]
        put_png(
            f"ios/Runner/Assets.xcassets/AppIcon.appiconset/{name}",
            _opaque(_tile(1024, s["background"], s["logo"], IOS_LOGO_FRACTION)),
        )
    for name, scheme, mode in (
        ("ModernIcon-Light-1024x1024.png", "modern", "light"),
        ("ModernIcon-Dark-1024x1024.png", "modern", "dark"),
    ):
        s = SCHEMES[scheme][mode]
        put_png(
            f"ios/Runner/Assets.xcassets/ModernIcon.appiconset/{name}",
            _opaque(_tile(1024, s["background"], s["logo"], IOS_LOGO_FRACTION)),
        )
    # iOS 备用/旧路径位图（120=2x、180=3x），同样不透明。
    for name, size, scheme, mode in (
        ("DefaultDarkIcon@2x.png", 120, "classic", "dark"),
        ("DefaultDarkIcon@3x.png", 180, "classic", "dark"),
        ("ModernIcon@2x.png", 120, "modern", "dark"),
        ("ModernIcon@3x.png", 180, "modern", "dark"),
        ("ModernLightIcon@2x.png", 120, "modern", "light"),
        ("ModernLightIcon@3x.png", 180, "modern", "light"),
    ):
        s = SCHEMES[scheme][mode]
        put_png(
            f"ios/Runner/{name}",
            _opaque(_tile(size, s["background"], s["logo"], IOS_LOGO_FRACTION)),
        )

    # --- macOS：圆角主体 + 外部透明（系统不加遮罩）
    for size in (16, 32, 64, 128, 256, 512, 1024):
        s = SCHEMES["classic"]["light"]
        put_png(
            f"macos/Runner/Assets.xcassets/AppIcon.appiconset/app_icon_{size}.png",
            _tile(
                size,
                s["background"],
                s["logo"],
                MACOS_LOGO_FRACTION,
                corner_fraction=MACOS_CORNER_FRACTION,
                body_fraction=MACOS_BODY_FRACTION,
            ),
        )

    # --- Windows ICO（多尺寸，圆角主体 + 外部透明）
    import io

    frames = []
    for size in ICO_SIZES:
        s = SCHEMES["classic"]["light"]
        frames.append(
            (
                size,
                _tile(
                    size,
                    s["background"],
                    s["logo"],
                    DESKTOP_LOGO_FRACTION,
                    corner_fraction=DESKTOP_CORNER_FRACTION,
                ),
            )
        )
    ico_buf = io.BytesIO()
    largest = max(frames, key=lambda f: f[0])
    others = [img for sz, img in frames if sz != largest[0]]
    largest[1].save(
        ico_buf,
        format="ICO",
        sizes=[(sz, sz) for sz, _ in frames],
        append_images=others,
    )
    out["windows/runner/resources/app_icon.ico"] = ico_buf.getvalue()

    # --- Linux 桌面图标（256，圆角主体 + 外部透明）
    s = SCHEMES["classic"]["light"]
    put_png(
        "linux/runner/qingju.png",
        _tile(
            256,
            s["background"],
            s["logo"],
            DESKTOP_LOGO_FRACTION,
            corner_fraction=DESKTOP_CORNER_FRACTION,
        ),
    )

    # --- Web：favicon、PWA 图标、maskable 图标（均强制不透明底色）
    s = SCHEMES["classic"]["light"]
    put_png(
        "web/favicon.png",
        _opaque(_tile(32, s["background"], s["logo"], WEB_ICON_LOGO_FRACTION)),
    )
    for size in (192, 512):
        put_png(
            f"web/icons/Icon-{size}.png",
            _opaque(
                _tile(size, s["background"], s["logo"], WEB_ICON_LOGO_FRACTION)
            ),
        )
        put_png(
            f"web/icons/Icon-maskable-{size}.png",
            _opaque(
                _tile(
                    size,
                    s["background"],
                    s["logo"],
                    1.0,
                    safe_circle_fraction=WEB_MASKABLE_SAFE_DIAMETER,
                )
            ),
        )
    return out


def generate() -> dict[str, bytes]:
    outputs: dict[str, bytes] = {}
    outputs.update(_android_vectors())
    outputs.update(_bitmaps())
    return outputs


def main() -> int:
    parser = argparse.ArgumentParser(description="生成青橘图标资产")
    parser.add_argument(
        "--check",
        action="store_true",
        help="只比对生成结果是否最新，不写文件",
    )
    args = parser.parse_args()

    try:
        import PIL  # noqa: F401
        import pymupdf  # noqa: F401
    except ImportError as exc:  # pragma: no cover - 依赖缺失提示
        print(f"缺少依赖：{exc}（需要 Pillow 与 PyMuPDF）", file=sys.stderr)
        return 2

    outputs = generate()
    stale: list[str] = []
    for rel, data in sorted(outputs.items()):
        path = ROOT / rel
        current = path.read_bytes() if path.exists() else None
        if current == data:
            continue
        if args.check:
            stale.append(rel)
            print(f"过期: {rel}", file=sys.stderr)
        else:
            path.parent.mkdir(parents=True, exist_ok=True)
            path.write_bytes(data)
            print(f"已生成 {rel}")
    if args.check:
        if stale:
            print("图标资产过期，请执行 python tool/generate_qingju_icons.py", file=sys.stderr)
            return 1
        print(f"图标资产为最新（{len(outputs)} 个文件）")
        return 0
    print(f"已生成 {len(outputs)} 个图标资产")
    return 0


if __name__ == "__main__":
    sys.exit(main())
