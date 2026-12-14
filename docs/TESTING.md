# 在没有私人数据的环境里验证轻声

常规测试只用合成文本和测试控件，不需要真实聊天、用户录音或生产设备凭据。先在项目根目录准备环境。macOS 上的输入、录音测试与 Python 单元测试分开运行。

## 文字处理和网关

```sh
python3 -m venv .build/test
.build/test/bin/python -m pip install -r requirements-dev.txt
.build/test/bin/python -B -m unittest discover -s tests -p 'test_*.py'
```

覆盖普通话改口、粤语日期、英文、中英混说、人名、否定、金额、模型超时、提示词注入、配对码过期、取消及分段合并。网关测试在回环地址使用模拟推理，不会联系真实模型。可另外运行 `docker compose -f server/compose.yaml config --quiet` 检查部署模板，无需启动容器。

## 可选成员入口

以下测试在本机回环地址启动临时服务。第一条仅校验 Compose 配置。第二条需要 Nginx 和 OpenSSL，使用临时证书和模拟的飞书服务，验证授权码换取、TLS 1.3、WSS、管理路径隔离和登出撤销，不需要真实应用密钥。

```sh
docker compose -f server/compose.yaml -f server/compose.access.yaml config --quiet
PYTHONPATH=. .build/test/bin/python -B tests/smoke_access.py
PYTHONPATH=. .build/test/bin/python -B tests/smoke_access.py --passthrough
```

最后一条增加仅转发密文的 TCP 层，需要 Nginx 的 stream 和 http_realip 模块。两种测试都只监听本机，不会更改系统证书信任或关联真实域名。

单元测试覆盖了错误企业、无身份、过期和重复回调、错误的 PKCE 验证串、邀请并发兑换、账号隔离、同账号重复连接、双账号并发、推理中撤销和慢预览。按下文生成合成样本并配置本机模型后，再运行 `PYTHONPATH=. .build/test/bin/python -B tests/smoke_home.py` 验证家庭 CPU 听写。在有真实模型且能解析 `asr` 和 `editor` 的隔离容器内，可用 `PYTHONPATH=.:vendor python3 -B tests/smoke_member_models.py` 验证成员登录、预览、最终稿和取消。只挂载测试代码、OpenCC 和合成样本，不需要用户凭据。

## 编译模板

这些命令不安装应用。模板使用保留域名，不带任何服务证书。已生成个人配置时请将 `xcodegen generate` 换成 `xcodegen generate --spec project.local.yml`，避免本地工程恢复为模板。

```sh
.build/test/bin/python -m pip install --no-compile --target .build/vendor opencc-python-reimplemented==0.1.7
xcodegen generate
xcodebuild -project HushType.xcodeproj -scheme HushMac -configuration Release \
  -destination 'platform=macOS,arch=arm64' -derivedDataPath .build/Xcode CODE_SIGNING_ALLOWED=NO build
xcodebuild -project HushType.xcodeproj -scheme HushPhone -configuration Debug \
  -destination 'generic/platform=iOS Simulator' -derivedDataPath .build/Xcode build
```

在 Xcode 的 HushPhone 方案里选一个未配置账号的临时 iPhone 模拟器，运行 `BridgeTests` 和 `MemberTests`。后者只在开源模板的模拟器标识下运行。确认加密交接、取消、过期、一次取件、迟到结果、键盘进程更换和跨账号清理都符合预期。真实麦克风与私网测试需要单独准备，没有在常规测试中启用。

## Mac 控件

```sh
sh tests/check_mac.sh shortcuts
sh tests/check_mac.sh access
sh tests/check_mac.sh stream
sh tests/check_mac.sh history
sh tests/check_mac.sh paste
sh tests/check_mac.sh hud --snapshots
sh tests/check_mac.sh input
```

回填测试需要测试宿主已经有辅助功能权限，且运行时处于解锁的桌面会话。测试会短暂聚焦一个独立窗口，请勿在测试过程中切换到其他应用。失去焦点时报错退出是预期行为。它会核对原生单行和多行框、深层 WebKit 编辑框、密码框、选区变化、无效写入、取消和只接受粘贴的控件。粘贴探针使用单独命名的测试剪贴板，不使用日常剪贴板。悬浮卡片快照只在 `.build/` 中生成。

手工做兼容性检查时，用专用测试账号和无真实内容的草稿，关闭自动发送。每项都核对目标输入框中的实际结果，不用「已填入」提示代替验证。

| 操作 | 预期 |
| --- | --- |
| 光标放在两段文字之间，或只选中中间几个字 | 保留两端，替换选区一次，不发送 |
| 说「第一，整理合同。第二，确认预算。」 | 在同一条草稿里得到两行编号文字。网页编辑器只粘贴一次，不模拟回车。复制、历史和补填保留换行 |
| 开录时无输入框，结束前点选同一个窗口内的可写位置 | 在选定位置填入一次 |
| 录音中出现其他弹窗，结束前回到原位置 | 录音继续。输入位置匹配时填入 |
| 切换应用、光标、窗口，或结束时仍停在密码框 | 新位置不接收文字，结果保留在轻声 |
| 正常填入或补填 | 输入框出现一次文字，浮窗立即收起，无复制卡 |
| 编辑器已接收粘贴但不提供光标位置 | 不宣称成功、不重试、不显示复制卡。用测试框自身的内容检查只写入一次 |
| 没有输入框、写入被拒绝或光标明确未动 | 文字与复制键显示 5 秒，复制成功立即关闭。自然消失后可在出字起 1 分钟内通过菜单栏查看 |
| 结果卡消失前开始新听写 | 原卡片的计时器不会关闭新录音条 |
| 自动粘贴期间发生新的复制 | 不用旧内容覆盖新复制的内容 |
| 关闭临时粘贴后尝试只接受粘贴的编辑器 | 短暂显示结果卡，剪贴板不变 |
| 仅支持粘贴且不报告光标的编辑器延迟 520 毫秒取件 | 收到一次本次听写。恢复原剪贴板，不提示再次复制。不读取草稿核实 |
| 剪贴板包含 PNG 和文件链接，或粘贴期间复制了新内容 | 前者按原顺序恢复图片和链接，后者保留新内容。若源应用仅承诺稍后提供文件，跳过自动粘贴 |
| 换到空白输入框后按 ⌃⌥V | 当前账号的上一句只出现一次。新录音取消、休眠、删除或切换账号后不能补填旧句 |
| 录音收到预览后取消 | 原输入框和历史中都没有半句草稿 |

临时粘贴会等光标变化，确认后立即尝试恢复剪贴板。看不到光标时约等 770 毫秒，超时也会恢复。极慢的编辑器仍可能拿到旧内容。遇到这种情况，可在设置中关闭临时粘贴。

## Mac 本机识别

先按 [README](../README.md) 安装本机模型。语音合成使用 macOS 的 Tingting、Sinji 和 Samantha。`say` 只朗读仓库内的虚构例句并将合成文件写入忽略目录。完整长句验收需要本机 Ollama 已加载可用的 `qwen3.5:9b`，模型冷启动或超时会使文字退回基础整理。

```sh
python3 -B scripts/make_samples.py
export HUSH_APP="$PWD/.build/Xcode/Build/Products/Release/HushMac.app"
sh tests/check_mac.sh offline
python3 -B tests/smoke_offline.py
```

`offline` 测试还模拟连接迟迟没有应答的回环服务器、44.1/48 kHz 输入转换和取消。`smoke_offline.py` 会检查合成短句、静音、长段落、重复和否定。两者都不打开麦克风。

## 可选的私网验证

只在自己维护的测试服务运行。先按[自建说明](SELF_HOSTING.md)核对公钥证书，准备临时的管理员导入文件 `.secrets/mac.onetime`，权限 0600。请勿复制生产用户的设备凭据来运行测试。

```sh
export HUSH_HOST=voice.your-private-network.test
.build/test/bin/python -B scripts/provision.py .secrets/test-device
.build/test/bin/python -B tests/smoke_private.py
```

测试只取 `.build/samples/` 的合成语音，检查无凭据请求被拒绝、取消不返回文字、最终结果和结束到返回耗时。测试后按自己的设备记录撤销测试授权并清理临时凭据。不要把测试录音或私有配置附在公开问题里。
