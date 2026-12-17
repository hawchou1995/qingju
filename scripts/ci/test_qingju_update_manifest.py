"""青橘静态更新清单（qingju-update.json）的行为测试。

覆盖：真实 0.2.36 正式版回执样例（数值取自已发布 Release 的 REST JSON）、字段白名单、
仓库/标签/正式版/五包/摘要/URL 校验反例、重复生成字节一致与上传幂等，以及工作流文件的
静态安全约束。真实回执文件可通过环境变量 QINGJU_UPDATE_REAL_RECEIPT 指向只读副本追加验证。
"""

import ast
import copy
import hashlib
import json
import os
from pathlib import Path
import subprocess
import sys
import tempfile
import unittest
from unittest.mock import patch

sys.path.insert(0, str(Path(__file__).resolve().parent))
import qingju_update_manifest as manifest_module  # noqa: E402


# 测试夹具仓库与真实仓库解耦，真实仓库名只在运行时由 --repo / GITHUB_REPOSITORY 传入。
REPO = "example/qingju"
TAG = "qingju-v0.2.36"
VERSION = "0.2.36"

SCRIPT = Path(__file__).resolve().parent / "qingju_update_manifest.py"
WORKFLOW = Path(__file__).resolve().parents[2] / ".github" / "workflows" / "qingju-update-manifest.yml"

# 0.2.36 正式版五平台安装包的固定平台顺序与真实回执数值（大小、摘要）。
REAL_PACKAGES = (
    ("android", "android-arm64-debug.apk", 190412627, "sha256:4b5cf6a8d73890ddad6717cf1558676ec1374b72951f33108963b60ec9497f0d"),
    ("ios", "ios-arm64-unsigned.ipa", 51130536, "sha256:587cd0f70752c691d462fbd651f26582b3759d93912fc82212be930acc5a461f"),
    ("macos", "macos-arm64-adhoc.zip", 50717096, "sha256:52d1cec1d41dba0634d1faaac8039c323095176220c5397ea1651cfe9c5ad423"),
    ("windows", "windows-x64.zip", 105483293, "sha256:f0d8c82242288e8229aa8926da4e04cef5b939bedb4f1465adb4169c8d9901e5"),
    ("linux", "linux-x64.tar.gz", 226883062, "sha256:7fd1652ddd2bba15b86946def0eb86033c37dab9dc8c242e0f14f27c082e6c51"),
)

# 0.2.36 正式版另外十件辅助资产（真实回执数值），必须被清单忽略。
REAL_AUXILIARY = (
    ("BUILD-android.txt", 81, "sha256:227f8e60273ccb51484217e9c8e4e99446c199dc02af58cc3009d4b49f1281cf"),
    ("BUILD-ios.txt", 77, "sha256:34acf8f976d0d0b20c9b55e0a947f5cfbc920ae994940f182d432f223dd0fb2d"),
    ("BUILD-linux.txt", 83, "sha256:31ad128eae851dee03853cdc304ca0c9a8669bad9d6fe1c96b7b1cf1b3a49bdf"),
    ("BUILD-macos.txt", 79, "sha256:015ae51b2126bdcf4b6f67b66fac701717e7095c1ac528cecc3ff437dd404546"),
    ("BUILD-windows.txt", 82, "sha256:a580217147212a7aed0263417adb742dc9de6bd760463e5c2d66aa307ed4a6f1"),
    ("SHA256SUMS-android.txt", 104, "sha256:03b0096b69536d76a0006d1ce8952e37064c6a5c3e312681d8a29dbed1e781db"),
    ("SHA256SUMS-ios.txt", 103, "sha256:7d53adc8e3d2d60ab3856aa60d651ab0e76eb752d834cd58d7583afafdd3cbc0"),
    ("SHA256SUMS-linux.txt", 102, "sha256:7a8cbcc0b68d1544fb213570fc07055d055f6c7f4af5835d471c1585d1f79313"),
    ("SHA256SUMS-macos.txt", 102, "sha256:524af2255c631153a5096e4ae3a0e8412669d85ff8e6654491987e5053d288bf"),
    ("SHA256SUMS-windows.txt", 97, "sha256:52660d63a284979b28bc0c3cea4b0dbad2b036e3bd6c9c65481328e14e6723ba"),
)

# 带引号、反引号、美元符和 GitHub 表达式字样的正文，验证正文原样进入清单且不会被求值。
BODY = (
    "# 青橘 0.2.36\n\n"
    "正文含引号 \"、反引号 `、美元 $、$(id) 与 ${{ github.event.release.body }}，"
    "还有模板字样 {{ inputs.tag }} 与换行。\n\n"
    "- 平台说明\n- 安装说明\n"
)

_DELETE = object()
PACKAGE_NAMES = [f"qingju-{VERSION}-{suffix}" for _, suffix, _, _ in REAL_PACKAGES]


def package_names(tag):
    version = tag[len("qingju-v"):]
    return [f"qingju-{version}-{suffix}" for _, suffix, _, _ in REAL_PACKAGES]


def make_asset(repo, tag, index, name, size, digest, **overrides):
    asset = {
        "url": f"https://api.github.com/repos/{repo}/releases/assets/{7000 + index}",
        "id": 7000 + index,
        "node_id": f"RA_fixture_{index}",
        "name": name,
        "label": "",
        "uploader": {
            "login": "fixture-uploader",
            "id": 2,
            "avatar_url": "https://avatars.githubusercontent.com/u/2?v=4",
        },
        "content_type": "application/octet-stream",
        "state": "uploaded",
        "size": size,
        "digest": digest,
        "download_count": 0,
        "browser_download_url": f"https://github.com/{repo}/releases/download/{tag}/{name}",
    }
    asset.update(overrides)
    return asset


def make_receipt(repo=REPO, tag=TAG, *, body=BODY, packages=None, auxiliary=None):
    """按真实 0.2.36 回执的结构与数值构造 Release REST JSON。"""
    version = tag[len("qingju-v"):]
    package_rows = REAL_PACKAGES if packages is None else packages
    auxiliary_rows = REAL_AUXILIARY if auxiliary is None else auxiliary
    assets = []
    index = 0
    for _, suffix, size, digest in package_rows:
        assets.append(make_asset(repo, tag, index, f"qingju-{version}-{suffix}", size, digest))
        index += 1
    for name, size, digest in auxiliary_rows:
        assets.append(make_asset(repo, tag, index, name, size, digest))
        index += 1
    return {
        "url": f"https://api.github.com/repos/{repo}/releases/485782561",
        "assets_url": f"https://api.github.com/repos/{repo}/releases/485782561/assets",
        "html_url": f"https://github.com/{repo}/releases/tag/{tag}",
        "id": 485782561,
        "author": {
            "login": "fixture-author",
            "id": 1,
            "avatar_url": "https://avatars.githubusercontent.com/u/1?v=4",
        },
        "node_id": "RE_fixture",
        "tag_name": tag,
        "target_commitish": "fixture-commit-sha",
        "name": f"青橘 {tag}",
        "draft": False,
        "prerelease": False,
        "created_at": "2026-12-17T01:59:10Z",
        "updated_at": "2026-12-17T03:35:41Z",
        "published_at": "2026-12-17T03:35:41Z",
        "assets": assets,
        "tarball_url": f"https://api.github.com/repos/{repo}/tarball/{tag}",
        "zipball_url": f"https://api.github.com/repos/{repo}/zipball/{tag}",
        "body": body,
    }


def expected_manifest(repo=REPO, tag=TAG, body=BODY):
    version = tag[len("qingju-v"):]
    assets = []
    for _, suffix, size, digest in REAL_PACKAGES:
        name = f"qingju-{version}-{suffix}"
        assets.append({
            "name": name,
            "size": size,
            "digest": digest,
            "browser_download_url": f"https://github.com/{repo}/releases/download/{tag}/{name}",
        })
    return {
        "schema_version": 1,
        "draft": False,
        "prerelease": False,
        "tag_name": tag,
        "html_url": f"https://github.com/{repo}/releases/tag/{tag}",
        "body": body,
        "assets": assets,
    }


def asset_named(receipt, name):
    return next(asset for asset in receipt["assets"] if asset["name"] == name)


def changed(receipt, name, **changes):
    """返回修改了指定安装包资产字段的回执副本；值为 _DELETE 时删除该字段。"""
    result = copy.deepcopy(receipt)
    asset = asset_named(result, name)
    for key, value in changes.items():
        if value is _DELETE:
            asset.pop(key, None)
        else:
            asset[key] = value
    return result


def render_text(receipt, repo=REPO, tag=TAG):
    return manifest_module.generate(json.dumps(receipt, ensure_ascii=False), repo, tag)


class GenerateRealReceiptTest(unittest.TestCase):
    """真实 0.2.36 正式版回执样例与字段白名单。"""

    def test_real_receipt_produces_exact_whitelist_manifest(self):
        manifest = json.loads(render_text(make_receipt()))
        # 与真实 0.2.36 回执数值（REAL_PACKAGES）逐字段相等，键顺序固定。
        self.assertEqual(manifest, expected_manifest())
        self.assertEqual(
            list(manifest),
            ["schema_version", "draft", "prerelease", "tag_name", "html_url", "body", "assets"],
        )
        self.assertIs(manifest["draft"], False)
        self.assertIs(manifest["prerelease"], False)
        self.assertEqual([asset["name"] for asset in manifest["assets"]], package_names(TAG))
        for asset in manifest["assets"]:
            self.assertEqual(list(asset), ["name", "size", "digest", "browser_download_url"])

    def test_auxiliary_and_unknown_assets_are_excluded(self):
        receipt = make_receipt()
        text = render_text(receipt)
        for name, _, _ in REAL_AUXILIARY:
            self.assertNotIn(name, text)
        # 已挂上的清单本身、其他版本包和任意附加文件都不进入清单。
        receipt["assets"].append(make_asset(
            REPO, TAG, 90, "qingju-update.json", 2048,
            "sha256:" + "1" * 64,
        ))
        receipt["assets"].append(make_asset(
            REPO, TAG, 91, "qingju-0.2.35-android-arm64-debug.apk", 1,
            "sha256:" + "2" * 64,
        ))
        receipt["assets"].append(make_asset(REPO, TAG, 92, "notes.txt", 3, "sha256:" + "3" * 64))
        self.assertEqual(render_text(receipt), text)

    def test_no_user_identity_or_api_fields_leak_into_manifest(self):
        text = render_text(make_receipt())
        for forbidden in (
            "fixture-author",
            "fixture-uploader",
            "author",
            "uploader",
            "avatars.githubusercontent.com",
            "api.github.com",
            "fixture-commit-sha",
            "RE_fixture",
            "target_commitish",
            "tarball_url",
            "node_id",
            "download_count",
            "content_type",
            "label",
        ):
            self.assertNotIn(forbidden, text)

    def test_body_is_kept_verbatim_as_string(self):
        manifest = json.loads(render_text(make_receipt()))
        self.assertEqual(manifest["body"], BODY)
        self.assertIsInstance(manifest["body"], str)

    def test_empty_body_is_allowed(self):
        manifest = json.loads(render_text(make_receipt(body="")))
        self.assertEqual(manifest["body"], "")

    def test_output_is_utf8_json_with_trailing_newline(self):
        output = render_text(make_receipt())
        self.assertTrue(output.endswith("\n"))
        self.assertNotIn("\r", output)
        self.assertIn("青橘 0.2.36", output)
        self.assertEqual(json.loads(output), expected_manifest())


class DeterminismTest(unittest.TestCase):
    """重复生成字节一致，输入资产顺序不影响结果。"""

    def test_repeated_generation_is_byte_identical(self):
        receipt = make_receipt()
        first = render_text(receipt)
        second = render_text(copy.deepcopy(receipt))
        self.assertEqual(first, second)

    def test_asset_order_in_receipt_does_not_change_output(self):
        receipt = make_receipt()
        shuffled = copy.deepcopy(receipt)
        shuffled["assets"] = list(reversed(shuffled["assets"]))
        self.assertEqual(render_text(receipt), render_text(shuffled))

    def test_generation_after_manifest_uploaded_is_stable(self):
        receipt = make_receipt()
        first = render_text(receipt)
        receipt = copy.deepcopy(receipt)
        receipt["assets"].append(make_asset(REPO, TAG, 99, "qingju-update.json", len(first.encode("utf-8")), "sha256:" + "4" * 64))
        self.assertEqual(render_text(receipt), first)


class TagValidationTest(unittest.TestCase):
    """标签只接受 qingju-v 加三或四段数字版本。"""

    def test_three_and_four_segment_versions_are_accepted(self):
        for tag in ("qingju-v0.2.36", "qingju-v0.2.28.2", "qingju-v1.0.0", "qingju-v10.20.30.40", "qingju-v0.0.0"):
            with self.subTest(tag=tag):
                manifest = json.loads(render_text(make_receipt(tag=tag), tag=tag))
                self.assertEqual(manifest["tag_name"], tag)
                self.assertEqual([asset["name"] for asset in manifest["assets"]], package_names(tag))

    def test_invalid_tags_are_rejected(self):
        for tag in (
            "",
            "0.2.36",
            "v0.2.36",
            "qingju-0.2.36",
            "qingju-v0.2",
            "qingju-v0.2.36.1.2",
            "qingju-v0.2.36-beta.1",
            "qingju-v0.2.36+build.1",
            "qingju-v0.2.36 ",
            " qingju-v0.2.36",
            "qingju-v0.2.36\n",
            "qingju-v0.2.36;id",
            "qingju-v0.2.36/../x",
            "QINGJU-v0.2.36",
            "qingju-v0.2.x",
            "qingju-v",
            "qingju-v.0.2.36",
            "qingju-v0..2.36",
            "release-v0.2.36",
        ):
            with self.subTest(tag=tag):
                with self.assertRaises(manifest_module.ManifestError):
                    manifest_module.generate(json.dumps(make_receipt(tag=tag)), REPO, tag)

    def test_tag_mismatch_with_receipt_is_rejected(self):
        receipt = make_receipt()
        with self.assertRaisesRegex(manifest_module.ManifestError, "标签"):
            manifest_module.generate(json.dumps(receipt), REPO, "qingju-v0.2.37")


class RepositoryValidationTest(unittest.TestCase):
    """仓库身份：目标仓库、REST url、html_url、下载地址必须一致。"""

    def test_invalid_repository_names_are_rejected(self):
        for repo in (
            "",
            "example",
            "example/qingju/extra",
            "https://github.com/example/qingju",
            "exa mple/qingju",
            "example/qingju?x=1",
            "example/qingju#frag",
            "example/qingju\n",
            "-example/qingju",
            "example/qingju.",
            "example/..",
            "example/qingju%2e",
            "example/qing ju",
        ):
            with self.subTest(repo=repo):
                with self.assertRaises(manifest_module.ManifestError):
                    manifest_module.generate(json.dumps(make_receipt()), repo, TAG)

    def test_receipt_from_another_repository_is_rejected(self):
        for other in ("other/qingju", "example/qingju-fork", "example/qingjU"):
            with self.subTest(other=other):
                with self.assertRaises(manifest_module.ManifestError):
                    manifest_module.generate(json.dumps(make_receipt(repo=other)), REPO, TAG)

    def test_api_url_must_match_repository_and_id(self):
        receipt = make_receipt()
        cases = {
            "other-repo": {"url": "https://api.github.com/repos/other/qingju/releases/485782561"},
            "other-id": {"url": "https://api.github.com/repos/example/qingju/releases/1"},
            "http": {"url": "http://api.github.com/repos/example/qingju/releases/485782561"},
            "html-instead": {"url": f"https://github.com/{REPO}/releases/tag/{TAG}"},
            "missing": {"url": _DELETE},
            "id-string": {"id": "485782561"},
            "id-bool": {"id": True},
            "id-zero": {"id": 0},
            "id-negative": {"id": -1},
            "id-missing": {"id": _DELETE},
        }
        for label, changes in cases.items():
            with self.subTest(case=label):
                mutated = copy.deepcopy(receipt)
                for key, value in changes.items():
                    if value is _DELETE:
                        mutated.pop(key, None)
                    else:
                        mutated[key] = value
                with self.assertRaises(manifest_module.ManifestError):
                    render_text(mutated)

    def test_html_url_must_be_exact_release_url(self):
        for html_url in (
            f"https://github.com/other/qingju/releases/tag/{TAG}",
            f"http://github.com/{REPO}/releases/tag/{TAG}",
            f"https://github.com/{REPO}/releases/tag/qingju-v0.2.35",
            f"https://github.com/{REPO}/releases/tag/{TAG}?x=1",
            f"https://github.com/{REPO}/releases/tag/{TAG}/",
            f"https://github.com/{REPO}/releases/tag/{TAG}#top",
            f"https://github.com/{REPO}/releases/latest",
            f"https://GitHub.com/{REPO}/releases/tag/{TAG}",
            "",
            None,
        ):
            with self.subTest(html_url=html_url):
                receipt = make_receipt()
                receipt["html_url"] = html_url
                with self.assertRaises(manifest_module.ManifestError):
                    render_text(receipt)

    def test_download_url_must_match_repository_tag_and_name(self):
        name = "qingju-0.2.36-android-arm64-debug.apk"
        for url in (
            f"https://github.com/other/qingju/releases/download/{TAG}/{name}",
            f"https://github.com/{REPO}/releases/download/qingju-v0.2.35/{name}",
            f"https://github.com/{REPO}/releases/download/{TAG}/qingju-0.2.36-windows-x64.zip",
            f"https://github.com/{REPO}/releases/download/{TAG}/../{TAG}/{name}",
            f"https://github.com/{REPO}/releases/download/{TAG}/{name}/",
            f"https://github.com/{REPO}/releases/download/{TAG}/{name}?token=abc",
            f"https://github.com/{REPO}/releases/download/{TAG}/{name}#frag",
            f"http://github.com/{REPO}/releases/download/{TAG}/{name}",
            f"https://objects.githubusercontent.com/github-production-release-asset/{name}?X-Amz-Signature=abc",
            f"https://github.com/{REPO}/releases/download/{TAG}/{name}?X-Amz-Credential=abc",
            f"https://api.github.com/repos/{REPO}/releases/assets/7000",
            f"https://github.com/{REPO}/releases/download/{TAG}/./{name}",
            f"https://github.com/{REPO}/releases/download/{TAG}/{name} ",
            f" https://github.com/{REPO}/releases/download/{TAG}/{name}",
            f"https://github.com/{REPO}/releases/download/{TAG}/%2e%2e/{name}",
            f"https://github.com/{REPO}/releases/download/{TAG}//{name}",
            "javascript:alert(1)",
            "",
            None,
        ):
            with self.subTest(url=url):
                receipt = changed(make_receipt(), name, browser_download_url=url)
                with self.assertRaises(manifest_module.ManifestError):
                    render_text(receipt)


class ReleaseStateValidationTest(unittest.TestCase):
    """只接受正式版：draft=false、prerelease=false、body 为字符串、assets 为数组。"""

    def test_draft_and_prerelease_are_rejected(self):
        for field, value in (
            ("draft", True),
            ("draft", "false"),
            ("draft", 0),
            ("draft", None),
            ("draft", _DELETE),
            ("prerelease", True),
            ("prerelease", "false"),
            ("prerelease", 0),
            ("prerelease", None),
            ("prerelease", _DELETE),
        ):
            with self.subTest(field=field, value=value):
                receipt = make_receipt()
                if value is _DELETE:
                    receipt.pop(field)
                else:
                    receipt[field] = value
                with self.assertRaises(manifest_module.ManifestError):
                    render_text(receipt)

    def test_body_must_be_string(self):
        for body in (None, 1, ["x"], {"text": "x"}):
            with self.subTest(body=body):
                receipt = make_receipt()
                receipt["body"] = body
                with self.assertRaises(manifest_module.ManifestError):
                    render_text(receipt)
        receipt = make_receipt()
        receipt.pop("body")
        with self.assertRaises(manifest_module.ManifestError):
            render_text(receipt)

    def test_assets_must_be_list(self):
        for assets in (None, {}, "assets", 3):
            with self.subTest(assets=assets):
                receipt = make_receipt()
                receipt["assets"] = assets
                with self.assertRaises(manifest_module.ManifestError):
                    render_text(receipt)

    def test_malformed_input_is_rejected(self):
        for text in ("", "not json", "[]", "null", "{}", '{"tag_name": "qingju-v0.2.36"}'):
            with self.subTest(text=text[:20]):
                with self.assertRaises(manifest_module.ManifestError):
                    manifest_module.generate(text, REPO, TAG)

    def test_duplicate_json_keys_are_rejected(self):
        text = json.dumps(make_receipt(), ensure_ascii=False)
        duplicated = text[:-1] + ', "tag_name": "qingju-v0.2.36"}'
        with self.assertRaises(manifest_module.ManifestError):
            manifest_module.generate(duplicated, REPO, TAG)

    def test_non_object_asset_entry_is_rejected(self):
        receipt = make_receipt()
        receipt["assets"].append("qingju-update.json")
        with self.assertRaises(manifest_module.ManifestError):
            render_text(receipt)


class PackageSetValidationTest(unittest.TestCase):
    """五平台安装包必须齐全、无重复、名称与标签版本一致。"""

    def test_missing_each_package_is_rejected(self):
        for name in PACKAGE_NAMES:
            with self.subTest(name=name):
                receipt = make_receipt()
                receipt["assets"] = [asset for asset in receipt["assets"] if asset["name"] != name]
                with self.assertRaisesRegex(manifest_module.ManifestError, name.replace(".", r"\.")):
                    render_text(receipt)

    def test_duplicate_package_asset_is_rejected(self):
        for name in PACKAGE_NAMES:
            with self.subTest(name=name):
                receipt = make_receipt()
                duplicate = copy.deepcopy(asset_named(receipt, name))
                duplicate["id"] = 8000
                duplicate["url"] = f"https://api.github.com/repos/{REPO}/releases/assets/8000"
                receipt["assets"].append(duplicate)
                with self.assertRaisesRegex(manifest_module.ManifestError, "重复"):
                    render_text(receipt)

    def test_wrong_version_or_suffix_in_package_name_is_rejected(self):
        for old, new in (
            ("qingju-0.2.36-android-arm64-debug.apk", "qingju-0.2.35-android-arm64-debug.apk"),
            ("qingju-0.2.36-android-arm64-debug.apk", "qingju-android-arm64-debug.apk"),
            ("qingju-0.2.36-ios-arm64-unsigned.ipa", "qingju-0.2.36-ios-arm64.ipa"),
            ("qingju-0.2.36-macos-arm64-adhoc.zip", "qingju-0.2.36-macos-arm64.zip"),
            ("qingju-0.2.36-windows-x64.zip", "qingju-0.2.36-windows-x64.tar.gz"),
            ("qingju-0.2.36-linux-x64.tar.gz", "qingju-0.2.36-linux-x64.zip"),
            ("qingju-0.2.36-linux-x64.tar.gz", "qingju-0.2.36-linux-arm64.tar.gz"),
        ):
            with self.subTest(new=new):
                receipt = make_receipt()
                asset = asset_named(receipt, old)
                asset["name"] = new
                asset["browser_download_url"] = f"https://github.com/{REPO}/releases/download/{TAG}/{new}"
                with self.assertRaises(manifest_module.ManifestError):
                    render_text(receipt)


class AssetFieldValidationTest(unittest.TestCase):
    """单个安装包资产的大小、摘要、状态与下载地址。"""

    def test_invalid_size_is_rejected(self):
        name = "qingju-0.2.36-macos-arm64-adhoc.zip"
        for size in (0, -1, 1.5, True, False, "50717096", None, _DELETE, [1]):
            with self.subTest(size=size):
                receipt = changed(make_receipt(), name, size=size)
                with self.assertRaises(manifest_module.ManifestError):
                    render_text(receipt)

    def test_invalid_digest_is_rejected(self):
        name = "qingju-0.2.36-ios-arm64-unsigned.ipa"
        valid = "sha256:" + "a" * 64
        for digest in (
            None,
            _DELETE,
            "",
            "sha256:",
            "sha256:" + "a" * 63,
            "sha256:" + "a" * 65,
            "sha256:" + "A" * 64,
            "sha256:" + "g" * 64,
            "sha512:" + "a" * 64,
            "sha256" + "a" * 64,
            "md5:" + "a" * 32,
            "a" * 64,
            123,
            valid + " ",
            " " + valid,
        ):
            with self.subTest(digest=digest):
                receipt = changed(make_receipt(), name, digest=digest)
                with self.assertRaises(manifest_module.ManifestError):
                    render_text(receipt)

    def test_asset_must_be_uploaded(self):
        name = "qingju-0.2.36-windows-x64.zip"
        for state in ("starter", "pending", "", None, _DELETE, "uploaded "):
            with self.subTest(state=state):
                receipt = changed(make_receipt(), name, state=state)
                with self.assertRaises(manifest_module.ManifestError):
                    render_text(receipt)


class CliTest(unittest.TestCase):
    """命令行行为：文件、标准输入输出、错误码与失败时不写出清单。"""

    def setUp(self):
        directory = tempfile.TemporaryDirectory()
        self.addCleanup(directory.cleanup)
        self.root = Path(directory.name)
        self.receipt_path = self.root / "release.json"
        self.receipt_path.write_bytes(json.dumps(make_receipt(), ensure_ascii=False).encode("utf-8"))
        self.output_path = self.root / "out" / "qingju-update.json"

    def run_script(self, *arguments, input_text=None):
        return subprocess.run(
            [sys.executable, str(SCRIPT), *arguments],
            input=input_text,
            stdout=subprocess.PIPE,
            stderr=subprocess.PIPE,
            encoding="utf-8",
            cwd=str(self.root),
            env={**os.environ, "PYTHONIOENCODING": "utf-8"},
            check=False,
        )

    def test_generate_writes_file_with_lf_bytes(self):
        self.output_path.parent.mkdir()
        result = self.run_script(
            "generate", "--repo", REPO, "--tag", TAG,
            "--input", str(self.receipt_path), "--output", str(self.output_path),
        )
        self.assertEqual(result.returncode, 0, result.stderr)
        data = self.output_path.read_bytes()
        self.assertEqual(data, render_text(make_receipt()).encode("utf-8"))
        self.assertNotIn(b"\r", data)
        self.assertTrue(data.endswith(b"\n"))

    def test_generate_writes_stdout_by_default(self):
        result = self.run_script(
            "generate", "--repo", REPO, "--tag", TAG, "--input", str(self.receipt_path),
        )
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(result.stdout, render_text(make_receipt()))

    def test_generate_reads_stdin(self):
        result = self.run_script(
            "generate", "--repo", REPO, "--tag", TAG, "--input", "-", "--output", "-",
            input_text=json.dumps(make_receipt(), ensure_ascii=False),
        )
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(result.stdout, render_text(make_receipt()))

    def test_generate_failure_returns_2_and_writes_no_file(self):
        bad = make_receipt()
        bad["assets"] = [asset for asset in bad["assets"] if asset["name"] != "qingju-0.2.36-linux-x64.tar.gz"]
        self.receipt_path.write_bytes(json.dumps(bad, ensure_ascii=False).encode("utf-8"))
        result = self.run_script(
            "generate", "--repo", REPO, "--tag", TAG,
            "--input", str(self.receipt_path), "--output", str(self.output_path),
        )
        self.assertEqual(result.returncode, 2)
        self.assertIn("缺少安装包资产", result.stderr)
        self.assertFalse(self.output_path.exists())
        self.assertEqual(result.stdout, "")

    def test_generate_rejects_bad_tag_before_reading_input(self):
        result = self.run_script(
            "generate", "--repo", REPO, "--tag", "v0.2.36",
            "--input", str(self.receipt_path), "--output", str(self.output_path),
        )
        self.assertEqual(result.returncode, 2)
        self.assertIn("标签", result.stderr)
        self.assertFalse(self.output_path.exists())

    def test_upload_rejects_bad_tag_without_calling_gh(self):
        manifest_path = self.root / "qingju-update.json"
        manifest_path.write_bytes(render_text(make_receipt()).encode("utf-8"))
        result = self.run_script(
            "upload", "--repo", REPO, "--tag", "qingju-v0.2.36;id",
            "--manifest", str(manifest_path),
        )
        self.assertEqual(result.returncode, 2)
        self.assertIn("标签", result.stderr)

    def test_upload_rejects_invalid_manifest_file_without_calling_gh(self):
        manifest_path = self.root / "qingju-update.json"
        manifest_path.write_bytes(b"not json")
        result = self.run_script(
            "upload", "--repo", REPO, "--tag", TAG, "--manifest", str(manifest_path),
        )
        self.assertEqual(result.returncode, 2)
        self.assertIn("JSON", result.stderr)

    def test_missing_subcommand_is_usage_error(self):
        result = self.run_script()
        self.assertNotEqual(result.returncode, 0)


class FakeGitHub:
    """模拟 gh CLI：按仓库与标签返回 Release REST JSON，并记录所有调用。"""

    def __init__(self, release):
        self.release = release
        self.requests = []
        self.upload_calls = []
        self.upload_error = None
        self.after_upload_state = "uploaded"
        self.after_upload_digest = None
        self.after_upload_size = None

    def run(self, arguments, **kwargs):
        self.requests.append(list(arguments))
        if arguments[:2] == ["gh", "api"]:
            endpoint = arguments[2]
            if arguments[3:] == ["-H", "Accept: application/octet-stream"]:
                asset_id = int(endpoint.rsplit("/", 1)[1])
                asset = next(item for item in self.release["assets"] if item["id"] == asset_id)
                return subprocess.CompletedProcess(arguments, 0, stdout=asset["_content"])
            if endpoint == f"repos/{REPO}/releases/tags/{TAG}":
                payload = {key: value for key, value in self.release.items()}
                payload["assets"] = [
                    {key: value for key, value in asset.items() if not key.startswith("_")}
                    for asset in self.release["assets"]
                ]
                return subprocess.CompletedProcess(arguments, 0, stdout=json.dumps(payload, ensure_ascii=False))
            raise AssertionError(f"意外的 API 请求：{endpoint}")
        if arguments[:3] == ["gh", "release", "upload"]:
            self.upload_calls.append(list(arguments))
            if self.upload_error is not None:
                raise self.upload_error
            if "--clobber" in arguments:
                raise AssertionError("不得使用 --clobber 覆盖已有资产")
            if arguments[5:7] != ["--repo", REPO] or arguments[3] != TAG:
                raise AssertionError(f"上传参数不符合预期：{arguments}")
            path = Path(arguments[4])
            if any(asset["name"] == path.name for asset in self.release["assets"]):
                raise subprocess.CalledProcessError(1, arguments)
            data = path.read_bytes()
            self.release["assets"].append({
                "id": 9000 + len(self.release["assets"]),
                "name": path.name,
                "state": self.after_upload_state,
                "size": len(data) if self.after_upload_size is None else self.after_upload_size,
                "digest": self.after_upload_digest or "sha256:" + hashlib.sha256(data).hexdigest(),
                "browser_download_url": f"https://github.com/{REPO}/releases/download/{TAG}/{path.name}",
                "_content": data.decode("utf-8"),
            })
            return subprocess.CompletedProcess(arguments, 0, stdout="")
        raise AssertionError(f"意外的命令：{arguments}")


class UploadTest(unittest.TestCase):
    """上传幂等：缺失则上传，相同则跳过，不同则拒绝覆盖，上传后回读校验。"""

    def setUp(self):
        directory = tempfile.TemporaryDirectory()
        self.addCleanup(directory.cleanup)
        self.root = Path(directory.name)
        self.manifest_path = self.root / "qingju-update.json"
        self.manifest_text = render_text(make_receipt())
        self.manifest_path.write_bytes(self.manifest_text.encode("utf-8"))
        self.receipt = make_receipt()
        self.github = FakeGitHub(self.receipt)
        mock = patch("qingju_update_manifest.subprocess.run", self.github.run)
        mock.start()
        self.addCleanup(mock.stop)

    def publish(self, repo=REPO, tag=TAG):
        return manifest_module.publish_manifest(repo, tag, self.manifest_path)

    def test_absent_manifest_is_uploaded_once(self):
        self.assertEqual(self.publish(), "uploaded")
        self.assertEqual(len(self.github.upload_calls), 1)
        self.assertEqual(
            self.github.upload_calls[0],
            ["gh", "release", "upload", TAG, str(self.manifest_path), "--repo", REPO],
        )
        self.assertNotIn("--clobber", self.github.upload_calls[0])
        uploaded = asset_named(self.receipt, "qingju-update.json")
        self.assertEqual(uploaded["size"], len(self.manifest_text.encode("utf-8")))
        self.assertEqual(uploaded["digest"], "sha256:" + hashlib.sha256(self.manifest_text.encode("utf-8")).hexdigest())
        self.assertEqual(uploaded["state"], "uploaded")

    def test_rerun_after_upload_is_noop(self):
        self.assertEqual(self.publish(), "uploaded")
        self.github.upload_calls.clear()
        self.github.requests.clear()
        self.assertEqual(self.publish(), "unchanged")
        self.assertEqual(self.github.upload_calls, [])
        names = [asset["name"] for asset in self.receipt["assets"]]
        self.assertEqual(names.count("qingju-update.json"), 1)
        self.assertTrue(all(request[:2] == ["gh", "api"] for request in self.github.requests))

    def add_existing_manifest(self, asset_id, content=None, *, state="uploaded"):
        """追加一个已挂载的 qingju-update.json 资产；content 缺省为当前清单文本。"""
        text = self.manifest_text if content is None else content
        data = text.encode("utf-8")
        self.receipt["assets"].append({
            "id": asset_id,
            "name": "qingju-update.json",
            "state": state,
            "size": len(data),
            "digest": "sha256:" + hashlib.sha256(data).hexdigest() if state == "uploaded" else None,
            "browser_download_url": f"https://github.com/{REPO}/releases/download/{TAG}/qingju-update.json",
            "_content": text,
        })

    def test_existing_identical_manifest_is_skipped(self):
        self.add_existing_manifest(9100)
        self.assertEqual(self.publish(), "unchanged")
        self.assertEqual(self.github.upload_calls, [])
        self.assertEqual(
            [request[2] for request in self.github.requests],
            [f"repos/{REPO}/releases/tags/{TAG}", f"repos/{REPO}/releases/assets/9100"],
        )

    def test_existing_different_manifest_is_never_overwritten(self):
        self.add_existing_manifest(9101, "{}\n")
        with self.assertRaisesRegex(manifest_module.ManifestError, "拒绝覆盖"):
            self.publish()
        self.assertEqual(self.github.upload_calls, [])
        self.assertEqual(asset_named(self.receipt, "qingju-update.json")["_content"], "{}\n")

    def test_existing_manifest_not_uploaded_is_rejected(self):
        self.add_existing_manifest(9102, "", state="starter")
        with self.assertRaises(manifest_module.ManifestError):
            self.publish()
        self.assertEqual(self.github.upload_calls, [])

    def test_duplicate_existing_manifest_assets_are_rejected(self):
        for asset_id in (9103, 9104):
            self.add_existing_manifest(asset_id)
        with self.assertRaises(manifest_module.ManifestError):
            self.publish()
        self.assertEqual(self.github.upload_calls, [])

    def test_upload_failure_propagates(self):
        self.github.upload_error = subprocess.CalledProcessError(1, ["gh", "release", "upload"])
        with self.assertRaises(subprocess.CalledProcessError):
            self.publish()

    def test_post_upload_verification_failure_is_reported(self):
        for changes in (
            {"after_upload_digest": "sha256:" + "0" * 64},
            {"after_upload_size": 1},
            {"after_upload_state": "starter"},
        ):
            with self.subTest(changes=changes):
                self.receipt["assets"] = [
                    asset for asset in self.receipt["assets"] if asset["name"] != "qingju-update.json"
                ]
                self.github.upload_calls.clear()
                self.github.after_upload_state = "uploaded"
                self.github.after_upload_digest = None
                self.github.after_upload_size = None
                for key, value in changes.items():
                    setattr(self.github, key, value)
                with self.assertRaises(manifest_module.ManifestError):
                    self.publish()
                self.assertEqual(len(self.github.upload_calls), 1)

    def test_prerelease_or_draft_release_is_rejected_before_upload(self):
        for field in ("draft", "prerelease"):
            with self.subTest(field=field):
                receipt = make_receipt()
                receipt[field] = True
                self.github.release = receipt
                with self.assertRaises(manifest_module.ManifestError):
                    self.publish()
                self.assertEqual(self.github.upload_calls, [])

    def test_wrong_repository_or_tag_is_rejected_before_network(self):
        for repo, tag in ((REPO, "v0.2.36"), ("bad repo", TAG), (REPO, "qingju-v0.2.36-beta.1")):
            with self.subTest(repo=repo, tag=tag):
                self.github.requests.clear()
                with self.assertRaises(manifest_module.ManifestError):
                    self.publish(repo=repo, tag=tag)
                self.assertEqual(self.github.requests, [])

    def test_invalid_manifest_file_is_rejected_before_network(self):
        for payload in (b"\xff\xfe not utf8", b"not json"):
            with self.subTest(payload=payload):
                self.manifest_path.write_bytes(payload)
                with self.assertRaises(manifest_module.ManifestError):
                    self.publish()
                self.assertEqual(self.github.requests, [])


class WorkflowInvariantTest(unittest.TestCase):
    """工作流文件的静态安全约束：触发面、最小权限、不覆盖、不插事件正文、不检出标签代码。"""

    @classmethod
    def setUpClass(cls):
        cls.text = WORKFLOW.read_text(encoding="utf-8")

    def test_triggers_cover_release_dispatch_and_call(self):
        self.assertIn("release:", self.text)
        self.assertIn("types: [published]", self.text)
        self.assertIn("workflow_dispatch:", self.text)
        self.assertIn("workflow_call:", self.text)

    def test_least_privilege_permissions(self):
        self.assertIn("\npermissions:\n  contents: read\n", self.text)
        self.assertIn("    permissions:\n      contents: write\n", self.text)
        self.assertNotIn("write-all", self.text)
        self.assertNotIn("secrets.", self.text)
        self.assertNotIn("persist-credentials: true", self.text)
        self.assertIn("persist-credentials: false", self.text)

    def test_checkout_pins_default_branch_not_release_tag(self):
        self.assertIn("ref: ${{ github.event.repository.default_branch }}", self.text)
        self.assertNotIn("github.event.release.target_commitish", self.text)
        self.assertNotIn("github.ref", self.text)

    def test_never_overwrites_release_assets(self):
        self.assertNotIn("--clobber", self.text)
        self.assertNotIn("gh release create", self.text)
        self.assertNotIn("gh release edit", self.text)
        self.assertNotIn("gh release delete", self.text)
        self.assertNotIn("--method PATCH", self.text)
        self.assertNotIn("--method DELETE", self.text)

    def test_event_payload_is_not_interpolated_into_scripts(self):
        self.assertNotIn("github.event.release.body", self.text)
        self.assertNotIn("github.event.release.name", self.text)
        self.assertNotIn("github.event.release.assets", self.text)
        self.assertNotIn("${{ inputs.tag }}", self.text.split("run:", 1)[1])

    def test_prerelease_release_event_is_skipped(self):
        self.assertIn("github.event.release.prerelease == false", self.text)
        self.assertIn("github.event.release.draft == false", self.text)

    def test_runs_stdlib_script_and_reads_rest_by_exact_tag(self):
        self.assertIn("scripts/ci/qingju_update_manifest.py generate", self.text)
        self.assertIn("scripts/ci/qingju_update_manifest.py upload", self.text)
        self.assertIn('gh api "repos/${REPO}/releases/tags/${TAG}"', self.text)

    def test_script_imports_stdlib_only(self):
        tree = ast.parse(SCRIPT.read_text(encoding="utf-8"))
        modules = set()
        for node in ast.walk(tree):
            if isinstance(node, ast.Import):
                modules.update(alias.name.split(".")[0] for alias in node.names)
            elif isinstance(node, ast.ImportFrom) and node.module:
                modules.add(node.module.split(".")[0])
        self.assertLessEqual(modules, {"argparse", "hashlib", "json", "pathlib", "re", "subprocess", "sys"})


class ReleaseWorkflowCallerTest(unittest.TestCase):
    """qingju-release.yml 的 update-manifest 作业：只在正式 publish 后调用可复用工作流，写权限只给该作业。"""

    @classmethod
    def setUpClass(cls):
        path = Path(__file__).resolve().parents[2] / ".github" / "workflows" / "qingju-release.yml"
        cls.text = path.read_text(encoding="utf-8")

    def test_update_manifest_job_calls_reusable_workflow_for_formal_publish_only(self):
        job = self.text.split("\n  update-manifest:\n", 1)[1]
        self.assertIn("needs: [version, publish]", job)
        self.assertIn(
            "if: github.event_name == 'workflow_dispatch' && inputs.mode == 'publish' && !inputs.prerelease",
            job,
        )
        self.assertIn("uses: ./.github/workflows/qingju-update-manifest.yml", job)
        self.assertIn("tag: ${{ needs.version.outputs.tag }}", job)
        self.assertIn("permissions:\n      contents: write", job)
        self.assertNotIn("runs-on:", job)
        self.assertNotIn("steps:", job)

    def test_release_workflow_keeps_read_only_top_level_permissions(self):
        self.assertIn("\npermissions:\n  contents: read\n", self.text)
        self.assertNotIn("write-all", self.text)


class RealReceiptFileTest(unittest.TestCase):
    """可选：用环境变量指向真实已发布 Release 的 REST JSON 只读副本追加验证。"""

    def test_real_published_rest_receipt(self):
        path = os.environ.get("QINGJU_UPDATE_REAL_RECEIPT")
        if not path:
            self.skipTest("未设置 QINGJU_UPDATE_REAL_RECEIPT，跳过真实回执文件校验")
        text = Path(path).read_bytes().decode("utf-8")
        receipt = json.loads(text)
        prefix = "https://github.com/"
        self.assertTrue(receipt["html_url"].startswith(prefix))
        repo = receipt["html_url"][len(prefix):].split("/releases/tag/", 1)[0]
        tag = receipt["tag_name"]
        manifest = json.loads(manifest_module.generate(text, repo, tag))
        self.assertEqual(manifest["tag_name"], "qingju-v0.2.36")
        self.assertEqual(manifest["html_url"], receipt["html_url"])
        self.assertEqual(manifest["body"], receipt["body"])
        self.assertEqual(
            [asset["name"] for asset in manifest["assets"]],
            package_names(tag),
        )
        for asset in manifest["assets"]:
            source = next(item for item in receipt["assets"] if item["name"] == asset["name"])
            self.assertEqual(asset["size"], source["size"])
            self.assertEqual(asset["digest"], source["digest"])
            self.assertEqual(asset["browser_download_url"], source["browser_download_url"])
        rendered = json.dumps(manifest, ensure_ascii=False)
        # 真实回执的 author.login 与仓库属主同名，合法出现在 URL 中；这里只断言不泄漏头像、
        # 上传者、API 地址与节点 id 等非白名单信息。
        self.assertNotIn(receipt["author"]["avatar_url"], rendered)
        for forbidden in ("uploader", "avatar", "api.github.com", "node_id", "target_commitish"):
            self.assertNotIn(forbidden, rendered)
        self.assertEqual(
            list(manifest),
            ["schema_version", "draft", "prerelease", "tag_name", "html_url", "body", "assets"],
        )


if __name__ == "__main__":
    unittest.main()
