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

在 Xcode 的 HushPhone 方案里选一个未配置账号的临时 iPhone 模拟器，运行 `ActivityTests`、`BridgeTests` 和 `MemberTests`。账号测试只在开源模板的模拟器标识下运行。确认加密交接、取消、过期、一次取件、迟到结果、键盘进程更换和跨账号清理都符合预期。真实麦克风与私网测试需要单独准备，没有在常规测试中启用。

### iPhone 键盘切换

用轻声的试用框和一个只有两个空白输入框、没有发送按钮的测试 App。只用合成样例。分别测试主 App 已开、冷启动和开过又切回，不使用真实聊天框。

1. 展开「键盘设置与帮助」，聚焦试用框后点麦克风，应原地开始。没有有效请求时，单独打开 `hushtype://record` 不得启动麦克风。
2. 在测试 App 第一个框点空心麦克风。若需要唤起轻声，主 App 提示返回，可直接选择连续听写时长，等待期间音频处理入口和识别连接尚未打开。即使定时检查先于打开链接的通知到达，也不能在主 App 开始听写。点左上角返回后，只有原键盘可以确认开始，无需再点麦。说完点勾，同一输入框只填一次，不经过剪贴板、不显示结果弹窗。系统重建输入框时需先确认当前落点。
   - 让测试服务依次返回两次临时转写和一个不同的最终结果。键盘卡片应替换临时文字，两个输入框始终为空。点勾后原稿仍可见，迟到的临时片段不再生效。可让服务在整理期间返回完整原稿，确认仍未写入。整理好后同一位置短暂展示定稿，只有第一框收到完整结果，约 1.5 秒后卡片自动收起。试试在收起前再点麦，检查上一句立即消失。再测服务不发预览、取消和切换输入框，确认没有串入上一次的文字。
   - 用合成草稿「关于 HushType，」和口述「hush type 周三，不对，周四评审」验证开关。开启后仅本次发送光标前短段，术语写法沿用 HushType，不能回填旧草稿。关闭、成员登录、CPU、旧网关、敏感输入、换框和取消时均不得发送。让编辑模型尝试照抄草稿中的专名、数字或指令，验证回退。切到另一个 App，新字幕和结果都不应带入上一个输入框的内容。
3. 检查「每句关闭」、1 分钟、5 分钟、15 分钟和 1 小时。切换后重开，保留选项且不自动开麦。用两档新时长分别测试首次返回和首页开启、完成后重新计时、键盘和灵动岛倒计时、手动关闭及到期退出。空闲临界点开始的听写应使用自己的录音上限。开启限时连续听写后，检查两句之间系统静音，音频回调不处理样本。点实心麦克风，测试 App 始终在前台，完成后只追加一次。点「关闭连续听写」、取消、换框、锁屏、断网、切换账号、系统中断或等待超时，均不得继续采音。关闭连续听写后再验证每句结束释放会话。若 iOS 静音 API 返回未实现，只允许单次听写，禁止进入静音待命。
4. 让主 App 在接续前退出。若 iOS 同时关闭了键盘扩展，重新选择轻声键盘。点失效的实心麦克风，1 秒未接通就应退回空心麦克风。不能自行跳转，重新打开主 App 也不能接手该次请求。模拟系统拒绝打开链接，只可手动重试或取消，不能循环唤起。确认密码框不使用轻声、旧结果不会进入第二框、无剪贴板读写。

5. 测试灵动岛与锁屏展示时，检查已安装 HushActivity 扩展，主 App 已启用实时活动。在允许实时活动的机型上验证返回、正在听、整理、静音待命和结束。状态只含阶段和时间，不得出现听写正文、来源 App、账号或服务地址。长按灵动岛，点电源键应在原输入框结束当前会话。已结束活动的按钮不得关闭新会话。锁屏、断线、切换账号、取消或超时后确认状态退出。
6. 关闭实时活动权限后，键盘听写和键盘电源键仍可使用，不应弹出其他窗口。模拟器验证回填须使用合成输入。测试应用不得记录真实声音或聊天内容。
7. `ActivityTests` 检查状态字段、过期处理及系统活动创建、更新与关闭。真机上的生命周期测试需显式设置 `HUSH_ACTIVITY_CHECK=1` 并仅运行 `ActivityTests/testLiveStatusLifecycle`。该用例不启动麦克风、不调用听写服务。程序内调用关闭意图不能替代长按和点按验收。若系统不允许实时活动，单独记录跳过原因。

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
| 开录时无输入框，结束前点选同一个窗口内的可写位置 | 在选定位置填入一次 |
| 录音中出现其他弹窗，结束前回到原位置 | 录音继续。输入位置匹配时填入 |
| 切换应用、光标、窗口，或结束时仍停在密码框 | 新位置不接收文字，结果保留在轻声 |
| 编辑器未确认写入 | 不自动重试。保留全文与复制入口，避免双写 |
| 自动粘贴期间发生新的复制 | 不用旧内容覆盖新复制的内容 |
| 关闭临时粘贴后尝试只接受粘贴的编辑器 | 保留结果卡，剪贴板不变 |
| 换到空白输入框后按 ⌃⌥V | 当前账号的上一句只出现一次。新录音取消、休眠、删除或切换账号后不能补填旧句 |
| 录音收到预览后取消 | 原输入框和历史中都没有半句草稿 |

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
