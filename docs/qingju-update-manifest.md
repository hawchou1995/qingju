# 青橘静态更新清单（qingju-update.json）

稳定正式版发布后，在同一条 GitHub Release 上额外附带 `qingju-update.json`，客户端通过固定地址读取最新正式版信息：

- `https://github.com/<repo>/releases/latest/download/qingju-update.json`

历史版本 `qingju-v0.2.36` 已有的 15 件资产保持不变，不回填、不修改。清单只服务于后续正式版。

## 仓库内文件

| 路径 | 说明 |
|---|---|
| `scripts/ci/qingju_update_manifest.py` | 生成与上传清单的标准库脚本（只依赖 `gh` CLI） |
| `scripts/ci/test_qingju_update_manifest.py` | 行为测试，含真实 0.2.36 回执数值、反例、幂等与工作流静态约束 |
| `.github/workflows/qingju-update-manifest.yml` | 可复用工作流，支持 `release: published`、`workflow_call`、`workflow_dispatch` |
| `docs/qingju-update-manifest.md` | 本说明 |

## 清单字段白名单

顶层只有 7 个字段，`assets` 只有 4 个字段，顺序固定。

| 字段 | 约束 |
|---|---|
| `schema_version` | 固定整数 `1` |
| `draft` | 固定 `false` |
| `prerelease` | 固定 `false` |
| `tag_name` | `qingju-v<三或四段数字版本>`，如 `qingju-v0.2.36` 或 `qingju-v0.2.28.2` |
| `html_url` | 必须等于 `https://github.com/<repo>/releases/tag/<tag>` |
| `body` | Release 正文原样字符串，不做改写、不做模板求值 |
| `assets` | 恰五个平台安装包，固定顺序 android、ios、macos、windows、linux |
| `assets[].name` | `qingju-<版本>-<平台后缀>`，版本必须与标签一致 |
| `assets[].size` | 正整数，来自 REST JSON 的 `size` |
| `assets[].digest` | 必须匹配 `^sha256:[0-9a-f]{64}$`，来自 REST JSON 的 `digest` |
| `assets[].browser_download_url` | 必须等于 `https://github.com/<repo>/releases/download/<tag>/<name>` |

五平台文件名后缀固定为：

- android：`android-arm64-debug.apk`
- ios：`ios-arm64-unsigned.ipa`
- macos：`macos-arm64-adhoc.zip`
- windows：`windows-x64.zip`
- linux：`linux-x64.tar.gz`

不进清单的内容：Release 的 `name`、`author`、`uploader`、`node_id`、`target_commitish`、`created_at` 等其它字段，`BUILD-*.txt`、`SHA256SUMS-*.txt`、已附加的 `qingju-update.json` 以及任意其它资产，API 地址、签名 CDN 地址、令牌或任何秘钥。脚本输出只由白名单字段重新组装，不复制 REST JSON 里的其它内容。

## 生成与校验规则

`generate` 子命令只读取已发布 Release 的 REST JSON，校验全部通过才写出清单：

- 仓库名必须是 `OWNER/NAME`，拒绝空白、多余斜杠、查询串、片段、百分号编码
- 标签必须匹配 `^qingju-v[0-9]+\.[0-9]+\.[0-9]+(\.[0-9]+)?$`
- REST JSON 顶层 `url` 必须等于 `https://api.github.com/repos/<repo>/releases/<id>`，`id` 为正整数
- `html_url` 必须等于 `https://github.com/<repo>/releases/tag/<tag>`，`tag_name` 必须等于标签
- `draft` 与 `prerelease` 必须严格为布尔 `false`，字符串、数字、缺省一律拒绝
- `body` 必须是字符串，空字符串允许
- `assets` 必须是数组，每个条目必须是对象
- 五个安装包必须齐全且各出现一次，重复即拒绝，版本号或平台后缀不符视为缺失
- 每个安装包 `state` 必须为 `uploaded`，`size` 为正整数，`digest` 必须为 `sha256:` 加 64 位小写十六进制
- `browser_download_url` 必须与 `https://github.com/<repo>/releases/download/<tag>/<name>` 完全相等，`http`、其它仓库、其它标签、其它文件名、查询串、片段、路径穿越、签名 CDN 一律拒绝
- REST JSON 文本中的重复键直接拒绝

输出为 UTF-8、LF 换行、缩进 2、末尾换行的 JSON，键顺序固定，重复生成字节一致。

## 触发入口

`.github/workflows/qingju-update-manifest.yml` 三种入口共用同一实现：

- `release: types: [published]`：人工用 `gh` 命令行等方式发布正式版（创建者不是 `GITHUB_TOKEN`）时自动触发。预发布跳过。该事件只运行默认分支上的工作流文件。
- `workflow_call`：供 `qingju-release.yml` 的 `publish` 作业显式调用。`publish` 作业由 `GITHUB_TOKEN` 创建 Release，GitHub 不会为此触发 `release: published` 事件，所以需要这个调用入口。
- `workflow_dispatch`：按精确标签手动补生成。适合资产补齐后重跑或为已发布正式版补挂。

每个入口都只做四件事：校验标签，按仓库和精确标签重新读取 REST JSON，生成清单，附加或跳过。工作流不创建 Release、不改标签、不改正文、不删除任何资产。

## 与 qingju-release.yml 的衔接

`.github/workflows/qingju-release.yml` 末尾的 `update-manifest` 作业调用本可复用工作流：

```yaml
  update-manifest:
    name: 附加静态更新清单
    needs: [version, publish]
    if: github.event_name == 'workflow_dispatch' && inputs.mode == 'publish' && !inputs.prerelease
    uses: ./.github/workflows/qingju-update-manifest.yml
    with:
      tag: ${{ needs.version.outputs.tag }}
    permissions:
      contents: write
```

- `publish` 作业用 `GITHUB_TOKEN` 创建 Release，不会触发 `release: published` 事件，因此正式版发布成功后由该作业显式调用。
- `qingju-release.yml` 顶层权限保持 `contents: read`，只有 `update-manifest` 与 `publish` 作业各自声明 `contents: write`。
- 调用条件要求手动 `workflow_dispatch`、`mode == publish` 且 `prerelease == false`，并依赖 `version` 与 `publish` 成功；`build-only` 标签 push 与预发布都不会执行该作业。
- 五个安装包未齐全时，生成步骤直接失败，不会上传任何资产。
- 人工 `gh release create` 草稿转正发布时不经过该作业，`release: published` 会自动触发；不经过 `qingju-release.yml` 时，也可以在 Actions 页面手动运行「青橘静态更新清单」并填入精确标签。
- 合并到默认分支后 `release: published` 才会生效；用 `workflow_dispatch` 发布时，所在分支也需要包含工作流与脚本文件。

## 幂等与不覆盖

- 清单未挂载时上传一次，上传后回读 REST JSON，核对 `state`、`size` 与 `digest` 与本地字节一致。
- 已挂载且内容逐字节相同时跳过上传，直接成功。
- 已挂载但内容不同时拒绝覆盖并报错，需要人工判断是否需要删除旧资产后重跑。
- `gh release upload` 不带 `--clobber`，即使绕过脚本也不会覆盖已有资产。
- 已挂载的 `qingju-update.json` 不参与生成校验，重复运行生成结果不变。

## 安全边界

- 顶层权限 `contents: read`，仅 `manifest` 作业提权到 `contents: write`，不使用任何 PAT 或额外 secret，只用 `github.token`
- 检出固定为默认分支并关闭凭据持久化，不检出 Release 标签指向的代码
- 事件中的标签只通过环境变量传入并先用正则校验，不把事件正文、标题或资产字段拼进任何命令
- 所有网络读写只走 `gh api` 与 `gh release upload`，下载地址只做字符串比对，不访问清单里的任何 URL
- 日志只输出标签与结果，不输出正文与用户信息

## 本地验证

```sh
python3 -m unittest discover -s scripts/ci -p 'test_qingju_update_manifest.py' -v
```

测试默认离线运行，使用内置的 0.2.36 回执样例。追加真实回执校验时，把环境变量 `QINGJU_UPDATE_REAL_RECEIPT` 指向已发布 Release 的 REST JSON 只读副本再运行同一命令；回执文件不写入仓库。

从已发布 REST JSON 生成清单到本地临时文件：

```sh
gh api "repos/${GITHUB_REPOSITORY}/releases/tags/qingju-v0.2.37" > release.json
python3 scripts/ci/qingju_update_manifest.py generate \
  --repo "${GITHUB_REPOSITORY}" --tag qingju-v0.2.37 \
  --input release.json --output qingju-update.json
```

## 限制与注意

- `release: published` 触发时若五个安装包尚未全部上传完成，生成步骤会因缺包失败。补齐资产后用 `workflow_dispatch` 填精确标签重跑即可，重复运行安全。
- `releases/latest` 指向最新正式版，预发布不生成清单，因此预发布不会影响该地址。
- 0.2.28.2 等历史版本使用不带版本号的安装包文件名，不在本次回填范围。
- 工作流尚未在真实 GitHub Actions 上运行，已完成的验证是本地离线行为测试、工作流 YAML 解析与 shell 语法检查。
