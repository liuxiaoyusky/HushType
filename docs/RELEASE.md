# 轻声 1.1.0

## Mac

Apple 芯片，macOS 14 或更新版本。正式安装包内置 Python 和语音识别引擎。打开 DMG，将「轻声」拖到「应用程序」。从菜单栏打开设置，选择「本机听写模型 → 下载」。首次从 Hugging Face 获取约 240 MB 的 SenseVoiceSmall 文件，下载会校验 SHA-256。网络中断后点「重试」即可续传。准备完成后可断网听写。

授权麦克风，在试音中说一句，再点「完成试音」。需要写回原输入框时，请授予辅助功能权限。点入输入框，轻按 Fn 开始，再按一次完成。Esc 可取消。请检查文字后自行发送。

## iPhone 测试版

iOS 18 或更新版本。公开测试开放后，用 TestFlight 加入。请先准备提供成员登录的[自建服务](ACCESS.md)，或向机主索取服务域名和一次性好友邀请，也可以使用已配置的企业飞书登录。公开版不含私人服务器证书，不能使用源码定制版的八位配对码。手机端需要联网，项目不提供公共听写服务。

1. 打开「连接听写服务」，核对域名，接受邀请或登录企业账号。测试连接后，在主 App 内试音。
2. 在系统「设置 → 通用 → 键盘 → 键盘」添加轻声，按提示允许完全访问。麦克风由主 App 控制。
3. 在试用框切换到轻声键盘，点麦克风，按提示返回原输入框。点勾后只应填入一次。换框和取消后不应有文字写入。请使用虚构例句反馈问题。

## 本版变化

- Mac 增加首次使用引导、模型续传和校验。成功填入后收起录音条，无法确认时保留复制入口。
- iPhone 键盘预览临时字幕，完成后显示整理结果。支持在灵动岛查看状态和停止听写。
- 长段口述按意思分段，区分清单、改口、时间、金额和否定。逐字模式可以保留口头禅。

## 隐私与反馈

Mac 本地模式在设备上识别，可选用本机 Ollama。听写历史在 Mac 本机加密保存，可在菜单栏删除。模型下载不携带录音或听写内容。连接服务后，语音会加密传到你选择的主机，请先核对运营方和留存规则。飞书仅用于企业身份验证。键盘和主程序通过本机加密交接结果。灵动岛只显示阶段和时间。轻声不会替你发送文字。

请在 [GitHub Issues](https://github.com/liuxiaoyusky/HushType/issues) 提交系统版本、操作步骤和合成示例。不要附上真实录音、聊天内容、服务地址、账号或邀请。

## 通用配置、脱敏门禁、发布清单与官网自动更新

### 生成配置

从仓库根目录运行。用环境变量传入本次目标的 Bundle ID 和团队号。传入 `--version X.Y.Z` 与 `--build N` 时，Mac、iPhone、键盘和实时活动共用这一组版本和构建号。默认输出 `project.local.yml`。用 `--output` 可以把配置生成到独立目录供检查。

| 配置 | 追加参数 | 用途 |
| --- | --- | --- |
| `source` | 无 | 默认源码构建，模板使用保留域名 |
| `public` | `--public-release` | 公开 Mac 或 iPhone 构建 |
| `enterprise` | `--enterprise-host "$HUSH_ENTERPRISE_HOST"` | 锁定企业飞书登录的 HTTPS 主机 |
| `personal-bridge` | `--host "$HUSH_HOST"` | 个人配对，由主 App 收音 |
| `personal-direct` | `--host "$HUSH_HOST" --enable-direct` | 为私有直听源码提供编译条件、键盘 ATS 和麦克风说明 |

个人配置需要事先在本地安装核验过的配对证书。公开和企业配置从干净检出生成。用 `check_release.py --forbid-host "$HUSH_HOST" --forbid-team "$HUSH_PRIVATE_TEAM"` 可加查本地已知的私人域名和团队号，按实际掌握的值追加相应参数。门禁报告给出规则和位置。源码里的固定 Compose 示例、本机 Ollama 以及测试自身的回环连接按用途放行。

### 构建 Mac、生成清单并预演发布

使用目标版本已提交的源码。先按[编译模板](TESTING.md#编译模板)准备本机工具、项目已有的 OpenCC 运行依赖和测试环境。设置 `HUSH_BUNDLE_ID`、`APPLE_TEAM_ID`、`DEVELOPER_ID_APPLICATION`、`HUSH_NOTARY_PROFILE`，在团队临时签名会话中执行以下命令。目录必须是新的，发布日期使用实际计划公开的日期。只做本地演练时，可对测试 DMG 用 `manifest --allow-unnotarized` 生成清单。

```sh
set -eu
version=1.1.0
build=2
release_date="$(date +%F)"
commit="$(git rev-parse HEAD)"
out="$PWD/.build/release-$version-$build"
repo=liuxiaoyusky/HushType
test ! -e "$out"
python3 -B scripts/configure.py --bundle-id "$HUSH_BUNDLE_ID" --team "$APPLE_TEAM_ID" \
  --public-release --version "$version" --build "$build"
python3 -B scripts/check_release.py --version "$version" --json
.build/test/bin/python -B -m unittest discover -s tests -p 'test_*.py'
git diff --check
xcodegen generate --spec project.local.yml
xcodebuild -project HushType.xcodeproj -scheme HushMac -configuration Release \
  -destination 'platform=macOS,arch=arm64' -derivedDataPath .build/Xcode CODE_SIGNING_ALLOWED=NO build
app="$PWD/.build/Xcode/Build/Products/Release/HushMac.app"
sh scripts/bundle_runtime.sh "$app"
python3 -B scripts/check_release.py --version "$version" --app "$app" --json
sh scripts/package_mac.sh "$app" "$out" --keychain-profile "$HUSH_NOTARY_PROFILE"
dmg="$out/HushType-$version.dmg"
python3 -B scripts/check_release.py --version "$version" --dmg "$dmg" --json
python3 -B scripts/release.py manifest --version "$version" --commit "$commit" \
  --dmg "$dmg" --notary "$out/notary.json" --iphone-status preparing --repo "$repo" \
  --date "$release_date" --out "$out/release-manifest.json" --status-md "$out/STATUS.md"
python3 -B scripts/release.py verify-manifest --manifest "$out/release-manifest.json" --dmg "$dmg"
python3 -B scripts/release.py publish-plan --manifest "$out/release-manifest.json" --dmg "$dmg" --dry-run
```

公证回执由打包脚本生成。正式清单要求回执状态为 `Accepted` 且带有提交 ID，并对最终 DMG 验证签名、装订票据和 Gatekeeper 评估。清单从同一个 DMG 计算字节数、SHA-256 和四舍五入后的十进制 MB。保留各版本的最终 DMG、清单、回执和发布记录。发布计划会重新核对 DMG 哈希和公证，拒绝已有本地标签和保留的 `v1.0.0`，通过后打印命令。经单独授权时，先刷新并核对目标仓库的远端标签，再按计划准备 GitHub 草稿、重新下载核验哈希。确认公开的 Mac 下载已可用后再更新正式站点。

### 在官网副本上更新、检查、回滚

以通过发布门禁的 Mac 清单作为下载链接和隐私页版本的来源。更新器默认要求清单标记为已公证，写入和 `--check` 都执行此校验。用未公证的本地演练清单时，只在隔离副本上运行，在更新和 `--check` 命令中都加上 `--allow-unnotarized`。更新器只写 `index.html` 和 `privacy.html`。用下列命令预览，同一清单再跑一次时，两份页面的字节保持一致。将上一版留存清单传给同一脚本可回滚版本、日期、链接、安装包体积和 iPhone 状态。

```sh
set -eu
site_checkout="$PWD/../HushType-Site"
site_copy="$(mktemp -d "$PWD/.build/site-preview.XXXXXX")"
rsync -a --exclude='.git/' "$site_checkout/" "$site_copy/"
manifest="$out/release-manifest.json"
python3 -B scripts/update_site.py --manifest "$manifest" --site-dir "$site_copy"
python3 -B scripts/update_site.py --manifest "$manifest" --site-dir "$site_copy" --check
diff -qr -x .git "$site_checkout" "$site_copy" || test "$?" -eq 1
```

回滚时将 `manifest` 设为上一版已保存的清单，重新运行更新和检查命令。正式网站更新需单独授权。审核预览后，只将两份 HTML 同步到网站分支，保持 CNAME、样式、脚本和媒体文件原样。

### iPhone 独立推进

Mac 可以先以 `preparing` 状态发布。iPhone 的公开配置单独归档，在加入团队签名和预置描述文件之前，对待发布的 App 或归档运行相同门禁。用 `--app` 或 `--archive` 检查主 App、键盘和实时活动的版本、构建号及标识。授权签名后，由原团队使用 Apple Distribution 导出并提交 TestFlight。收到有效邀请链接后，以同一 Mac DMG 和日期重新生成清单，改用 `--iphone-status testflight --testflight-url "$HUSH_TESTFLIGHT_URL"`，再更新并检查官网副本。
