# 轻声部署指南

**只在 Mac 上说话，先选 A。想让 iPhone 或朋友也能用，选 B。已有独立 GPU 服务器，选 C。** A 和 B 都能用 [FunASR](https://github.com/modelscope/FunASR) 识别语音，再用 [Ollama](https://ollama.com/) 整理文字。两者可以独立选择。

| 方案 | 录音交给谁 | 语音识别 | 文字整理 | 入口 |
| --- | --- | --- | --- | --- |
| [A · Mac 本机](#local) | 当前 Mac | sherpa-onnx 或 FunASR | 基础规则，可选本机 Ollama | 无需账号和域名 |
| [B · 远程 CPU](#remote) | 自己常开的 Mac 或 Linux 主机 | sherpa-onnx 或 FunASR | 基础规则，可选该主机上的 Ollama | HTTPS / WSS，逐人邀请 |
| [C · 远程 GPU](#gpu) | 自管 Linux GPU 主机 | Qwen3-ASR | Qwen3，两个模型由 vLLM 提供 | 个人私网、好友邀请或企业飞书 |

```text
A   Mac 麦克风 ── 本机识别 ── 文字整理 ── 原输入框

B   Mac / iPhone ── HTTPS / WSS 443 ── 自管网关 ── 轻声家庭服务
                                                   ├─ SenseVoiceSmall
                                                   └─ 本机 Ollama（可选）
```

**远程使用时，客户端只连接轻声。** Ollama 留在处理录音的主机上，只接收需要整理的文字。不要把 `11434`、模型端口或管理接口开放给客户端。iPhone 自身不运行这两个模型。

## 准备推理主机

以下命令适用于 A 和 B。请在将要运行轻声的同一系统账号下，从仓库根目录执行。初次下载需要联网。准备 Git、curl、Python 3.11+（带 venv 和 pip）以及新版 [uv](https://docs.astral.sh/uv/getting-started/installation/)。Mac 客户端还需要 Apple 芯片、macOS 14+、Xcode 和 XcodeGen。远程 CPU 主机可以用 Linux x86_64，无需安装 Xcode 或 Docker。

### 1. 安装识别引擎

只选一个。两条路径都使用 SenseVoiceSmall，支持普通话、粤语、英文和混说。

| 选择 | 安装命令 | 适合场景 |
| --- | --- | --- |
| 轻量版，默认 | `sh scripts/install_local.sh --sherpa` | 想快速启动或内存有限，使用约 239 MB 的量化 ONNX 权重 |
| FunASR | `sh scripts/install_local.sh --funasr` | 想使用原生 FunASR 推理，使用约 936 MB 的 PyTorch 权重，首次加载较慢 |

以 FunASR 为例，下面同时准备 Mac 打包或家庭服务需要的 OpenCC 简繁转换库。已有源码请跳过前两行。如果主分支还没有本指南，在 `cd HushType` 后先运行 `git switch feat/ollama-funasr-deployment`，再继续安装。

```sh
git clone https://github.com/liuxiaoyusky/HushType.git
cd HushType
sh scripts/install_local.sh --funasr
python3 -m venv .build/test
.build/test/bin/python -m pip install -r requirements-dev.txt
.build/test/bin/python -m pip install --no-compile --target .build/vendor opencc-python-reimplemented==0.1.7
```

安装器用 uv 单独准备 Python 3.10。Linux 上的 FunASR 选择 [PyTorch CPU 包](https://docs.astral.sh/uv/guides/integration/pytorch/)。下载脚本只取固定版本的[识别权重和配置](https://huggingface.co/FunAudioLLM/SenseVoiceSmall/tree/3847d57b6bdf2dd8875cb1508d2af43d80a16bf7)，校验 SHA-256，不执行模型仓库里的 Python 脚本。模型和依赖的许可证与轻声源码分开。

### 2. 选择是否使用 Ollama

**只需要识别和基础整理**，运行这一条即可跳到第 3 步。关闭后，轻声不会连接 Ollama。

```sh
python3 -B -m processing.runtime --ollama-model off
```

**需要模型整理**，在推理主机[安装 Ollama](https://ollama.com/download)，让服务仅监听 `127.0.0.1:11434`。按[官方本地模式说明](https://docs.ollama.com/faq#how-can-i-disable-ollamas-cloud-features)关闭云功能。手动启动可在单独的终端使用下面的命令。

```sh
OLLAMA_HOST=127.0.0.1:11434 OLLAMA_NO_CLOUD=1 ollama serve
```

若已有桌面版或系统服务在运行，不要再启动一个。将 `"disable_ollama_cloud": true` 合并进运行 Ollama 的用户的 `~/.ollama/server.json` 并重启 Ollama，或将 `OLLAMA_NO_CLOUD=1` 写入该服务的启动环境。只在运行轻声的终端设置这个变量不会改变已经启动的 Ollama。

在另一个终端下载并选择[本地模型](https://ollama.com/library/qwen3.5)。已下载时可跳过 `pull`。

```sh
ollama pull qwen3.5:9b
ollama list
python3 -B -m processing.runtime --ollama-model qwen3.5:9b
```

如果选择更小的 `qwen3.5:4b`，下载和配置两处都要换成同一名称。配置接受本地的 `名称[:标签]`，不接受 URL、云模型名或远程服务地址。模型应支持非流式对话和关闭思考。轻声先用 `/api/show` 核对模型信息，发现远程别名、查不到本地模型或请求失败时保留基础整理。通过检查后才向本机 [`/api/chat`](https://docs.ollama.com/api/chat) 发送待整理文字。轻声不会替你下载缺失的文字模型。

### 3. 检查安装

```sh
python3 -B -m processing.runtime
sh scripts/install_local.sh --check
```

第一条显示当前选择，第二条实际加载识别模型并检查 Ollama 元数据，不开麦、不提交听写。看到 `ASR ready` 表示识别模型已加载。`Ollama: local` 表示找到了本地模型，`off` 表示主动关闭，`unavailable (basic cleanup only)` 表示暂时只做基础整理。模型冷启动、整理超时或原意检查失败时也可能保留基础稿。

<a id="local"></a>
## A · Mac 本机

只用本机时，到这里无需启动 `server.home`、配置成员服务或开端口。首次使用要把本版的识别脚本编进 App。请替换下面的团队 ID 和应用标识，已有个人工程保留自己的 `project.local.yml`，跳过第一行。

```sh
python3 scripts/configure.py --team ABCD123456 --bundle-id org.yourname.hushtype
xcodegen generate --spec project.local.yml
open HushType.xcodeproj
```

选 **HushMac → My Mac**，使用 Apple Development 运行。按 [Mac 入门](../README.md#先在-mac-上用)授权麦克风和辅助功能。用未配对、未登录的 Mac 在测试输入框试说「这个 project 还没确认，先不要发给客户」。断网再试一次，确认仍有文字、英文和否定词都在，且没有自动发送。已有远程连接的 Mac 在服务可用时优先使用远程，失联时才尝试本机识别。

<a id="remote"></a>
## B · 远程 CPU

在常开的推理主机完成上面的准备。提前选好你控制的独立域名和受信任的 HTTPS 证书。将下文的 `voice.example.org` 换成实际域名，不带路径、额外端口或末尾的斜线。CPU 服务只接受好友邀请，同一时间处理一段录音，只返回最终稿。

### 1. 启动和自检

```sh
.build/test/bin/python -B -m server.access init https://voice.example.org --mode invite
.build/test/bin/python -B -m server.home
```

第一条只执行一次。以后直接运行第二条，保留原来的 `access-data/`。服务加载好识别模型后才开始监听。请保持该终端运行，另开终端在同一台主机检查。

```sh
curl -sS -o /dev/null -w '%{http_code}\n' http://127.0.0.1:47352/v1/status
```

预期为 **401**，表示听写服务已经启动，并拒绝未登录请求。`47352` 处理听写，`47353` 处理身份，两者只监听本机。请勿在路由器上直接转发这两个端口。

### 2. 接入自己的 HTTPS 网关

- 如果域名直接指向推理主机，在同机 Nginx 的 `http {}` 中引入[成员网关模板](../server/member.nginx.conf)，替换域名和证书路径，保留两个回环上游。运行 `nginx -t` 后按现有方式加载。对客户端只开放 TCP 443。
- 如果主机在内网，可让公网入口[只转发密文](ACCESS.md#relay)，在内网终止 TLS。也可以使用[自管 HTTPS 网关和两条 SSH 转发](ACCESS.md#cpu-host)。跨主机连接必须加密。TLS 终止点能看到文字、音频和凭据，应由自己控制并禁用内容日志。

从客户端网络验证以下两条命令，应依次得到 **401** 和 **404**。不要用 `curl -k` 跳过证书验证。

```sh
curl -sS -o /dev/null -w '%{http_code}\n' https://voice.example.org/v1/status
curl -sS -o /dev/null -w '%{http_code}\n' https://voice.example.org/api/chat
```

### 3. 邀请、验收和停用

在推理主机的项目目录中给一位用户创建一次性邀请。

```sh
.build/test/bin/python -B -m server.access invite friend-a
```

将 `access-data/invitation.onetime` 通过可信的私密渠道交付，交付后移除这份一次性文件。邀请 15 分钟内仅可兑换一次。不同用户分开取名，每台设备单独领取。不要把邀请、私钥、数据库或真实录音放进 Git、工单或截图。

在 Mac 或 iPhone 主 App 打开 **账号与连接 → 好友邀请**，输入域名和邀请，点 **测试连接**。iPhone 还需要[安装主程序和键盘](SELF_HOSTING.md#4-安装手机与键盘)，邀请方式跳过个人配对码。分别测试一次完成、一次取消和一次断线。Mac 提前安装本地模型才有离线备用，iPhone 断线时提示不可用，不缓存录音待重传。

需要撤销时再执行以下命令。该代号的所有设备和待领取邀请都会失效，其他人不受影响。

```sh
.build/test/bin/python -B -m server.access revoke friend-a
```

停止共享时先撤下外部入口、关闭隧道，再在家庭服务终端按 Ctrl-C。长期运行时使用现有服务管理器，保持相同用户、工作目录和 Python 路径。主机休眠后，远程设备将无法访问。

<a id="gpu"></a>
## C · 远程 GPU

- 只给自己的设备使用，按[个人私网和固定证书配对](SELF_HOSTING.md)配置。个人网关仅走私网。
- 给好友或同事使用，按[内网 GPU 和成员入口](ACCESS.md#gpu-host)选择一次性邀请或企业飞书。两种身份方式分开部署。

GPU 方案沿用原来的 Docker Compose 和 vLLM。`processing.runtime` 只管理 A 和 B，不会改变 GPU 容器里的模型。只需要远程 FunASR 和 Ollama 时，选择 B 即可。

## 切换、回退与排查

配置文件 `speech.json` 和语音模型在同一目录。macOS 的目录为 `~/Library/Application Support/HushType/SenseVoiceSmall/`，Linux 为 `~/.local/share/hushtype/SenseVoiceSmall/`。同一系统用户运行的 Mac App 与家庭服务共享这份设置。没有配置文件的旧安装默认使用 sherpa-onnx 和 `qwen3.5:9b`。

切换前等听写结束，完全退出轻声或停止家庭服务。两种引擎都安装过时，以下命令可切回轻量识别并关闭模型整理。缺少对应文件就先运行第 1 步的安装命令。切换后重启原来的 App 或服务，保留原账号、授权和历史目录。

```sh
python3 -B -m processing.runtime --asr sherpa --ollama-model off
sh scripts/install_local.sh --check
```

| 现象 | 优先检查 |
| --- | --- |
| `Missing ... files` 或加载失败 | 是否用同一系统账号安装和运行。核对剩余磁盘空间，重跑对应引擎安装，勿跳过摘要校验 |
| 只做基础整理 | 检查 `ollama list`、模型标签和 `--check`。简短且已清楚的句子会直接返回。换用合成的长句验证 |
| 返回 503 或短暂未就绪 | 家庭服务正在处理其他录音，或取消后正重新加载模型。等就绪后再说。若提示 worker 不可用，运行 `--check` 并重启服务 |
| 本机 401，外部连不上 | 核对 DNS、证书、转发和 [WebSocket 升级](https://nginx.org/en/docs/http/websocket.html)。检查网关是否区分听写、身份和禁止转发的路径 |
| 切换后仍走旧引擎 | 核对 `python3 -B -m processing.runtime`，确认 App 已从本版源码构建，完全退出再打开 |

更多验证方法见[测试说明](TESTING.md)。服务端保留授权状态，不建立录音或听写历史库。Mac 会将完成的听写加密保存在本机，第三方输入框仍可能同步草稿。
