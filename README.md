<p align="center"><img src="Resources/Brand.xcassets/AppIcon.appiconset/Mac-128@1x.png" width="88" alt="轻声"></p>
<h1 align="center">轻声 · HushType</h1>
<p align="center">说普通话、粤语或英语，在光标处得到一份可以检查的草稿。</p>
<p align="center">Private dictation for macOS and iPhone. Run on a Mac or connect to your own GPU server.</p>
<p align="center"><a href="#先在-mac-上用">Mac 入门</a> · <a href="docs/SELF_HOSTING.md">自建服务与 iPhone</a> · <a href="docs/ACCESS.md">飞书登录与家庭分享</a> · <a href="docs/TESTING.md">测试</a> · <a href="ROADMAP.md">路线图</a> · <a href="LICENSE">Apache 2.0</a></p>

| Mac 录音与回填 | iPhone 键盘 |
| :---: | :---: |
| <img src="docs/images/mac-recording.png" alt="正在听，已定位输入框并连接私有服务" width="325"><br><br><img src="docs/images/mac-result.png" alt="Mac 结果卡显示已填入及完整例句，提供展开和复制按钮" width="400"> | <img src="docs/images/iphone-keyboard.png" alt="轻声 iPhone 语音键盘，麦克风居中" width="295"> |

## 说完会得到什么

轻声会去掉口头禅，合并明显的重复，处理明确的改口，并给长句断句。普通话优先简体，粤语优先口语繁体，英文保留英文。以下是合成样例的目标效果。

| 说出来 | 填入输入框 |
| --- | --- |
| 嗯，那个，我们明天下午三点，不对，四点半见吧 | 我们明天下午四点半见吧。 |
| 今天就发给客户。预算还没确认。算了，先别发，等我确认。 | 预算还没确认，先别发给客户，等我确认。 |
| 明天记得买牛奶，取快递，还有给妈妈打电话。 | 明天记得：<br>1. 买牛奶。<br>2. 取快递。<br>3. 给妈妈打电话。 |
| 我聽日呢，應該係，呃，冇時間過嚟 | 我聽日應該冇時間過嚟。 |
| 这个 project 我还没确认，先不要发给客户 | 这个 project 我还没确认，先不要发给客户。 |
| Let's meet on Tuesday, sorry, Thursday | Let's meet on Thursday. |

识别出明确的改口时，轻声尽量保留最后的决定、对象、理由和条件。备选方案、转述和不同事项不能简单地只留最后一句。整理后会再检查时间、数字、否定词、专名和语气。校验未通过时退回基础整理结果。原始识别仍可能听错，发送前请检查。**轻声不会按下发送键。**

长篇普通话反馈和讨论默认按意思分段。问题、原因和例子一起讲清楚，同一件事的步骤和条件也会留在一起。明确说「第一、第二」，或提出多项彼此独立的建议时，轻声才会把对应部分编号。轻声先合并识别片段，再逐项核对整理稿。某项未通过时保留该项的基础整理结果。开头说「请逐字记录」，停顿后再说正文，可以保留口头禅、重复和改口，仍以语音模型实际识别出的文字为准。

一次说几件事时，可以直接说「第一、第二、第三」，也可以自然地列出几项待办。轻声会尽量把理由和条件留在对应事项里，按顺序编号，生成一条多行草稿。分不清时保留原段落。若编辑器不支持自动填入多行草稿，可从结果卡复制全文。

## 选择连接方式

- **Mac 单机** · 不用账号，拔掉网线也可以听写。
- **个人私网** · Mac 为 iPhone 生成 8 位临时配对码，沿用固定证书的私人连接。
- **家庭分享** · 家中常开的 Mac 或 GPU 主机可以邀请自己其他设备和好友，每人单独授权和撤销。
- **企业使用** · 登录专用飞书应用，只允许设定的企业。通过自己控制的 HTTPS 网关访问内网模型，同事无需安装 Tailscale。

成员在 Mac 菜单栏或 iPhone 主 App 打开「账号与连接」，选择「飞书登录」或「好友邀请」。管理员先按[部署说明](docs/ACCESS.md)配置域名、授权和转发。两种模式相互独立，代码仓库不提供公共听写服务。

## 先在 Mac 上用

这是源码版，需要自行构建。只用 Mac 可完全在本机识别，不需要账号、远程 GPU 或配对。iPhone 版需要已配置的个人或成员服务。

准备 Apple 芯片 Mac、macOS 14 或更新系统、完整 Xcode、XcodeGen、uv 和 Python 3.11+。首次安装需要联网下载依赖及模型。以下命令从项目根目录执行。

```sh
git clone https://github.com/liuxiaoyusky/HushType.git
cd HushType
sh scripts/install_local.sh
python3 -m venv .build/test
.build/test/bin/python -m pip install -r requirements-dev.txt
.build/test/bin/python -m pip install --no-compile --target .build/vendor opencc-python-reimplemented==0.1.7
```

用自己的 Apple 开发团队 ID 和反向域名应用标识替换示例值。配置只写入本地忽略的文件。想先检查能否编译，可以跳过签名配置，按[构建测试](docs/TESTING.md)操作。

```sh
python3 scripts/configure.py --team ABCD123456 --bundle-id org.yourname.hushtype
xcodegen generate --spec project.local.yml
open HushType.xcodeproj
```

1. 在 Xcode 选择 **HushMac → My Mac**，使用自己的 Apple Development 身份运行。
2. 在菜单栏波形图标打开「设置与使用说明」，授权麦克风。需要自动填入时，再为轻声开启辅助功能。可以先用「开始试音」检查文字。
3. 点进输入框，轻按一次 **Fn / 🌐** 开始，看到录音条再说话。看到「请点选输入框」时，结束前点进原窗口的输入框。再按一次结束，**Esc** 取消。快捷键冲突时可用 **Control + Option + 空格**。按键由其他软件占用时请在对应软件里自行调整。
4. 想让长句整理更自然，可在本机 Ollama 准备 `qwen3.5:9b`。仅访问 `127.0.0.1:11434`，模型不可用时保留基础整理。Mac 本地识别使用 SenseVoiceSmall。

Mac 一次最多 5 分钟。录音中弹窗出现时可以继续说，结束前回到原位置。若开始时没有输入框，结束前可以在原窗口点选一个。无法确认写入时，浮窗保留全文和复制按钮。先看一眼光标处，避免重复粘贴。

- **补填上一句** · 先检查原位置是否已有文字，点选想填入的输入框，再按 **Control + Option + V**。也可点菜单栏「补填上一句」。只能取本次运行中最近一条完成并成功保存的听写。开始新录音、取消、删除、切账号或休眠后不能补填旧句。
- **预览和粘贴** · 在设置里分别开关。GPU 服务约每 3 秒返回一段可修正的草稿，仅显示在浮窗。剩余 30 秒会有提示。本机或家用 CPU 只提供最终稿。关闭临时粘贴后，只支持粘贴的应用需使用结果卡复制。

## iPhone 如何使用

支持 iOS 18 及以上。先构建主程序和键盘，在「账号与连接」登录或配对，添加「轻声」键盘并开启「允许完全访问」。键盘负责发起与回填，主 App 负责录音和连接服务。跨 App 使用时需要打开主 App 再返回，系统重建输入框时可能需要点「填入这里」。单次上限 90 秒，断线后不会保存录音等待重传。详见[安装与配对](docs/SELF_HOSTING.md)。

## 音频和文字去了哪里

| 所在位置 | 处理方式 |
| --- | --- |
| Mac | 没配对或连接失败时在本机识别。完成的听写文字在本机用 AES-GCM 加密保留，密钥在钥匙串中。菜单栏「听写历史」可搜索、复制、删除。试音和取消不入库 |
| 自建服务 | 可选的 Qwen3-ASR 和 Qwen3 文本整理。个人配对固定证书，成员入口使用系统信任的 HTTPS / WSS 和自管网关。服务不建录音库或听写历史 |
| iPhone | 仅将当前任务通过共享钥匙串短时交接，返回文字加密，原键盘取走一次后移除。键盘扩展自身不录音、不联网 |
| 目标应用 | 只检查输入控件属性和光标位置，不读取聊天正文。原生输入优先直接写入。部分聊天软件会使用临时粘贴并尝试恢复原剪贴板，期间新复制的内容优先。第三方剪贴板工具仍可能保留副本，聊天软件也可能同步草稿 |

不要让多人共用管理员凭据。Mac 为每个服务和账号分开加密历史。服务端只保留必要的授权状态，不集中保存听写内容。飞书仅参与企业登录。成员入口的 HTTPS 网关可以看到解密后的流量，应由自己控制并禁用内容日志。

## 开发与贡献

- [验证改动](docs/TESTING.md) · 单元测试、独立输入框和合成语音。
- [下一步](ROADMAP.md) · 输入兼容性、长句处理、键盘交接和本机词典。
- [报告问题](https://github.com/liuxiaoyusky/HushType/issues) · 请用虚构例句复现，附上系统与应用版本。不要公开令牌、内部地址、真实聊天或录音。

相关的开源实现有 [Handy](https://github.com/cjpais/Handy)、[swift-system-input](https://github.com/arraypress/swift-system-input) 和 [VoiceInk](https://github.com/Beingpax/VoiceInk)。轻声的回填实现在 [InputTarget.swift](Mac/InputTarget.swift) 与 [TemporaryPaste.swift](Mac/TemporaryPaste.swift)，不依赖上述项目的代码。

项目源码使用 [Apache License 2.0](LICENSE)。模型权重、推理引擎和其他第三方依赖另行下载，按各自的许可证使用。
