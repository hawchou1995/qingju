#!/usr/bin/env python3
"""从已发布 GitHub Release 的 REST JSON 生成并附加青橘静态更新清单 qingju-update.json。

清单只含 GitHub 单个 Release 的字段白名单：schema_version、draft、prerelease、tag_name、
html_url、body，以及五个平台安装包的 name、size、digest、browser_download_url。
只读取已发布的 REST JSON，只新增 qingju-update.json 一个资产：已有相同内容跳过，内容不同拒绝覆盖。
仅依赖 Python 标准库与 gh CLI。
"""

import argparse
import hashlib
import json
from pathlib import Path
import re
import subprocess
import sys

SCHEMA_VERSION = 1
MANIFEST_ASSET_NAME = "qingju-update.json"

# 标签固定为 qingju-v 加三或四段数字版本，与发布流水线的版本格式一致。
TAG_PATTERN = re.compile(r"^qingju-v([0-9]+\.[0-9]+\.[0-9]+(?:\.[0-9]+)?)$")
# 仓库固定为 OWNER/NAME；拒绝空白、多余斜杠、查询串、片段、百分号编码等异常字符。
REPO_PATTERN = re.compile(
    r"^[A-Za-z0-9](?:[A-Za-z0-9-]{0,37}[A-Za-z0-9])?/[A-Za-z0-9_-]+(?:\.[A-Za-z0-9_-]+)*$"
)
# GitHub Release 资产摘要固定为 sha256:<64 位小写十六进制>。
DIGEST_PATTERN = re.compile(r"^sha256:[0-9a-f]{64}$")

# 五个平台安装包的固定顺序与文件名后缀；文件名带与标签一致的版本号。
PLATFORM_PACKAGES = (
    ("android", "android-arm64-debug.apk"),
    ("ios", "ios-arm64-unsigned.ipa"),
    ("macos", "macos-arm64-adhoc.zip"),
    ("windows", "windows-x64.zip"),
    ("linux", "linux-x64.tar.gz"),
)


class ManifestError(ValueError):
    """清单输入或上传校验失败。"""


def validate_tag(tag):
    """校验精确标签并返回版本号。"""
    match = TAG_PATTERN.fullmatch(tag) if isinstance(tag, str) else None
    if match is None:
        raise ManifestError(f"标签格式非法（需要 qingju-v<三或四段数字版本>）：{tag!r}")
    return match.group(1)


def validate_repo(repo):
    """校验 OWNER/NAME 形式的仓库名。"""
    if not isinstance(repo, str) or REPO_PATTERN.fullmatch(repo) is None:
        raise ManifestError(f"仓库名非法（需要 OWNER/NAME）：{repo!r}")
    if len(repo.split("/", 1)[1]) > 100:
        raise ManifestError(f"仓库名过长：{repo!r}")


def expected_asset_names(tag):
    """返回标签对应版本的五个安装包文件名（固定平台顺序）。"""
    version = validate_tag(tag)
    return [f"qingju-{version}-{suffix}" for _, suffix in PLATFORM_PACKAGES]


def _is_positive_int(value):
    return isinstance(value, int) and not isinstance(value, bool) and value > 0


def validate_release(release, repo, tag):
    """核对 Release 属于目标仓库的精确标签且已正式发布，返回其 assets 列表。"""
    if not isinstance(release, dict):
        raise ManifestError("Release REST JSON 顶层必须是对象")
    release_id = release.get("id")
    if not _is_positive_int(release_id):
        raise ManifestError("Release id 非法")
    if release.get("url") != f"https://api.github.com/repos/{repo}/releases/{release_id}":
        raise ManifestError("Release url 与目标仓库或 Release id 不一致")
    if release.get("html_url") != f"https://github.com/{repo}/releases/tag/{tag}":
        raise ManifestError("Release html_url 与目标仓库或标签不一致")
    if release.get("tag_name") != tag:
        raise ManifestError(f"Release 标签不一致：期望 {tag}，实际 {release.get('tag_name')!r}")
    for field in ("draft", "prerelease"):
        if release.get(field) is not False:
            raise ManifestError(f"只接受正式版：{field} 必须为 false")
    assets = release.get("assets")
    if not isinstance(assets, list):
        raise ManifestError("Release assets 必须是数组")
    return assets


def validate_asset(asset, repo, tag, name):
    """校验单个安装包资产并返回清单条目。"""
    if asset.get("state") != "uploaded":
        raise ManifestError(f"安装包资产未上传完成：{name}")
    size = asset.get("size")
    if not _is_positive_int(size):
        raise ManifestError(f"安装包资产大小非法（需要正整数）：{name}")
    digest = asset.get("digest")
    if not isinstance(digest, str) or DIGEST_PATTERN.fullmatch(digest) is None:
        raise ManifestError(f"安装包资产摘要非法（需要 sha256:<64 位小写十六进制>）：{name}")
    expected_url = f"https://github.com/{repo}/releases/download/{tag}/{name}"
    if asset.get("browser_download_url") != expected_url:
        raise ManifestError(f"安装包资产下载地址非法（必须与仓库、标签、文件名完全一致）：{name}")
    return {
        "name": name,
        "size": size,
        "digest": digest,
        "browser_download_url": expected_url,
    }


def build_manifest(release, repo, tag):
    """按字段白名单从 Release REST JSON 构建清单对象。"""
    validate_repo(repo)
    expected_names = expected_asset_names(tag)
    assets = validate_release(release, repo, tag)
    body = release.get("body")
    if not isinstance(body, str):
        raise ManifestError("Release body 必须是字符串")

    expected = set(expected_names)
    found = {}
    for index, asset in enumerate(assets):
        if not isinstance(asset, dict):
            raise ManifestError(f"assets[{index}] 必须是对象")
        name = asset.get("name")
        # BUILD-*、SHA256SUMS-*、已附加的 qingju-update.json 等其它资产不进入清单。
        if not isinstance(name, str) or name not in expected:
            continue
        if name in found:
            raise ManifestError(f"安装包资产重复：{name}")
        found[name] = asset
    missing = [name for name in expected_names if name not in found]
    if missing:
        raise ManifestError("缺少安装包资产：" + "、".join(missing))

    return {
        "schema_version": SCHEMA_VERSION,
        "draft": False,
        "prerelease": False,
        "tag_name": tag,
        "html_url": f"https://github.com/{repo}/releases/tag/{tag}",
        "body": body,
        "assets": [validate_asset(found[name], repo, tag, name) for name in expected_names],
    }


def render_manifest(manifest):
    """固定键顺序、UTF-8、LF 与末尾换行，保证重复生成字节一致。"""
    return json.dumps(manifest, ensure_ascii=False, indent=2) + "\n"


def _reject_duplicate_keys(pairs):
    result = {}
    for key, value in pairs:
        if key in result:
            raise ManifestError(f"JSON 存在重复键：{key}")
        result[key] = value
    return result


def generate(release_text, repo, tag):
    """从 Release REST JSON 文本生成清单文本；任何校验失败都抛出 ManifestError。"""
    validate_repo(repo)
    validate_tag(tag)
    if not isinstance(release_text, str):
        raise ManifestError("Release REST JSON 必须是文本")
    try:
        release = json.loads(release_text, object_pairs_hook=_reject_duplicate_keys)
    except json.JSONDecodeError as error:
        raise ManifestError(f"Release REST JSON 解析失败：{error}") from error
    return render_manifest(build_manifest(release, repo, tag))


def run_gh(arguments):
    """执行 gh 命令并返回标准输出；失败时抛出 CalledProcessError。"""
    result = subprocess.run(
        arguments,
        stdout=subprocess.PIPE,
        check=True,
        encoding="utf-8",
    )
    return result.stdout


def fetch_release(repo, tag):
    """按仓库与精确标签读取已发布 Release 的 REST JSON。"""
    output = run_gh(["gh", "api", f"repos/{repo}/releases/tags/{tag}"])
    try:
        return json.loads(output, object_pairs_hook=_reject_duplicate_keys)
    except json.JSONDecodeError as error:
        raise ManifestError(f"gh api 返回的 Release JSON 解析失败：{error}") from error


def download_asset(repo, asset_id):
    """读取已有资产内容，用于判断是否可以跳过上传。"""
    return run_gh([
        "gh", "api", f"repos/{repo}/releases/assets/{asset_id}",
        "-H", "Accept: application/octet-stream",
    ])


def upload_asset(repo, tag, manifest_path):
    """把清单附加到已发布 Release；不带 --clobber，资产已存在时 gh 直接失败，绝不覆盖。"""
    run_gh(["gh", "release", "upload", tag, str(manifest_path), "--repo", repo])


def publish_manifest(repo, tag, manifest_path):
    """把清单附加到已发布 Release，返回 uploaded 或 unchanged。"""
    validate_repo(repo)
    validate_tag(tag)
    manifest_path = Path(manifest_path)
    try:
        data = manifest_path.read_bytes()
    except OSError as error:
        raise ManifestError(f"无法读取清单文件：{error}") from error
    try:
        json.loads(data.decode("utf-8"))
    except (UnicodeDecodeError, json.JSONDecodeError) as error:
        raise ManifestError(f"清单文件不是合法的 UTF-8 JSON：{error}") from error

    assets = validate_release(fetch_release(repo, tag), repo, tag)
    existing = [
        asset for asset in assets
        if isinstance(asset, dict) and asset.get("name") == MANIFEST_ASSET_NAME
    ]
    if len(existing) > 1:
        raise ManifestError(f"Release 中存在多个 {MANIFEST_ASSET_NAME} 资产，拒绝处理")
    if existing:
        asset = existing[0]
        if asset.get("state") != "uploaded":
            raise ManifestError(f"已存在的 {MANIFEST_ASSET_NAME} 尚未上传完成，拒绝处理")
        asset_id = asset.get("id")
        if not _is_positive_int(asset_id):
            raise ManifestError(f"已存在的 {MANIFEST_ASSET_NAME} 资产 id 非法")
        current = download_asset(repo, asset_id)
        if current.encode("utf-8") == data:
            return "unchanged"
        raise ManifestError(f"Release 已存在内容不同的 {MANIFEST_ASSET_NAME}，拒绝覆盖")

    upload_asset(repo, tag, manifest_path)
    uploaded = [
        asset for asset in validate_release(fetch_release(repo, tag), repo, tag)
        if isinstance(asset, dict) and asset.get("name") == MANIFEST_ASSET_NAME
    ]
    if len(uploaded) != 1:
        raise ManifestError(f"上传后未能确认唯一的 {MANIFEST_ASSET_NAME} 资产")
    asset = uploaded[0]
    expected_digest = "sha256:" + hashlib.sha256(data).hexdigest()
    if (
        asset.get("state") != "uploaded"
        or asset.get("size") != len(data)
        or asset.get("digest") != expected_digest
    ):
        raise ManifestError(f"上传后的 {MANIFEST_ASSET_NAME} 与本地内容不一致")
    return "uploaded"


def _read_text(path):
    if path == "-":
        return sys.stdin.buffer.read().decode("utf-8")
    return Path(path).read_bytes().decode("utf-8")


def _write_text(path, text):
    data = text.encode("utf-8")
    if path == "-":
        sys.stdout.buffer.write(data)
        sys.stdout.buffer.flush()
    else:
        Path(path).write_bytes(data)


def main(argv=None):
    parser = argparse.ArgumentParser(
        description=__doc__,
        formatter_class=argparse.RawDescriptionHelpFormatter,
    )
    commands = parser.add_subparsers(dest="command", required=True)

    generate_parser = commands.add_parser(
        "generate", help="从已发布 Release 的 REST JSON 生成静态更新清单"
    )
    generate_parser.add_argument("--repo", required=True, help="OWNER/NAME，必须与 REST JSON 一致")
    generate_parser.add_argument("--tag", required=True, help="精确标签，如 qingju-v0.2.36")
    generate_parser.add_argument("--input", required=True, help="Release REST JSON 路径，- 表示标准输入")
    generate_parser.add_argument("--output", default="-", help="清单输出路径，- 表示标准输出（默认）")

    upload_parser = commands.add_parser(
        "upload", help="把清单附加到已发布 Release：缺失上传、相同跳过、不同拒绝覆盖"
    )
    upload_parser.add_argument("--repo", required=True, help="OWNER/NAME")
    upload_parser.add_argument("--tag", required=True, help="精确标签，如 qingju-v0.2.36")
    upload_parser.add_argument("--manifest", required=True, help="本地 qingju-update.json 路径")

    args = parser.parse_args(argv)
    try:
        if args.command == "generate":
            # 先校验仓库与标签，再读取输入，避免对非法参数做任何 I/O。
            validate_repo(args.repo)
            validate_tag(args.tag)
            try:
                raw = _read_text(args.input)
            except (OSError, UnicodeDecodeError) as error:
                raise ManifestError(f"无法读取 Release REST JSON：{error}") from error
            text = generate(raw, args.repo, args.tag)
            _write_text(args.output, text)
            if args.output != "-":
                print(f"已生成静态更新清单：{args.tag}")
        else:
            result = publish_manifest(args.repo, args.tag, args.manifest)
            if result == "uploaded":
                print(f"已附加 {MANIFEST_ASSET_NAME}：{args.tag}")
            else:
                print(f"{MANIFEST_ASSET_NAME} 已存在且内容一致，跳过上传：{args.tag}")
    except ManifestError as error:
        print(f"错误：{error}", file=sys.stderr)
        return 2
    return 0


if __name__ == "__main__":
    sys.exit(main())
