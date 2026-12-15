# 自建服务与 iPhone

这页介绍个人配对。Mac 可独立离线使用。iPhone 通过个人配对使用私网 GPU 服务器，首次需要 Mac 生成配对码。不要把个人网关开放到公网。只有家用 Mac、需要邀请好友或使用企业飞书时，请看[飞书登录与家庭分享](ACCESS.md)。

```text
Mac / iPhone ── HTTPS 或 WSS ── 私网入口 ── SSH 转发 ── GPU 主机上的内部网关
                                                        ├─ Qwen3-ASR-1.7B
                                                        └─ Qwen3-4B-Instruct-2507
```

只有网关持有服务私钥。中继转发加密流量，无需访问音频、模型或服务端私钥。客户端按主机名和固定证书校验。证书更换后，旧客户端会拒绝连接。

## 1. 准备 GPU 主机

这些步骤在 Linux x86_64 的源码根目录执行。需要 NVIDIA GPU、可用的 NVIDIA 容器运行环境、Docker Compose、OpenSSL、curl、Python 3.11+ 和 pip。示例使用高显存 GPU。两个常驻推理进程的显存比例默认分别为 0.14 和 0.17，启动前请按设备容量与其他负载核对模型、缓存和余量。容器默认以 UID/GID 1000 运行，应与部署账户和挂载目录权限匹配。

选择一个只经受信任私网解析的 DNS 名称，下面的域名是示例。先准备依赖再启动离线容器。下载脚本核对了模型版本和文件摘要，不把权重放进 Git。

```sh
export HUSH_HOST=voice.your-private-network.test
export HUSH_GPU=0
python3 scripts/fetch_models.py
mkdir -p vendor vendor-asr
python3 -m pip install --no-compile --target vendor opencc-python-reimplemented==0.1.7
docker run --rm --user 1000:1000 -e HOME=/tmp -v "$PWD/vendor-asr:/vendor" \
  --entrypoint pip vllm/vllm-openai:v0.23.0 install --no-cache-dir --no-compile \
  --target /vendor --only-binary=:all: --no-deps soundfile==0.13.1
sh server/init.sh
docker compose -f server/compose.yaml config --quiet
docker compose -f server/compose.yaml up -d
docker compose -f server/compose.yaml ps
```

如果系统单独安装了 `docker-compose`，可用它代替 `docker compose`。镜像内含网关需要的 aiohttp。模型在本地目录只读挂载，不自动下载。推理容器关闭请求日志，网关仅记录操作状态、耗时或错误类型。网关预热后才接受听写。

## 2. 只在私网转发

Compose 使用独立的内部网络，不发布宿主机端口。默认网关地址为 `172.29.244.10:47351`。若示例网段与已有网络重叠，修改 Compose 中的子网和网关地址，同时更新下方命令。

可以在一台常开的私网中继机器上运行 SSH 转发。请先核对 GPU 主机的 SSH 指纹，配置好受信任的登录方式。将 `RELAY_IP` 改为中继自己的 Tailscale 地址，将示例 DNS 名指向它。限制私网访问策略，只允许你的设备加入。不要监听所有网卡，不要打开公网转发。若私网 DNS 同时返回 IPv4 和 IPv6，需要为两种私网地址分别建立转发，或仅发布实际监听的地址。

```sh
export RELAY_IP=100.64.0.42
ssh -NT -o ExitOnForwardFailure=yes -o StrictHostKeyChecking=yes \
  -o ServerAliveInterval=30 -o ServerAliveCountMax=3 \
  -L "$RELAY_IP:47351:172.29.244.10:47351" user@gpu-host
```

此命令需保持运行。可从 Mac 上用 `openssl s_client` 验证最终证书。不要使用忽略证书检查的连接方式。

## 3. 安装证书和首次配对

在 GPU 主机上对 `server/public.cer` 计算 SHA-256 摘要。把这个公钥证书通过已验证的加密通道复制到 Mac 源码目录的 `Resources/public.cer`，在 Mac 核对相同摘要。**请勿复制 `private/server.key`。** 私钥与设备摘要均留在服务器。

在 Mac 上按 [README](../README.md) 准备依赖，使用自己的标识与服务域名生成工程，并运行 HushMac。保持团队、应用标识和服务域名稳定。

```sh
export HUSH_HOST=voice.your-private-network.test
export BUNDLE_ID=org.yourname.hushtype
python3 scripts/configure.py --team ABCD123456 --bundle-id "$BUNDLE_ID" --host "$HUSH_HOST"
xcodegen generate --spec project.local.yml
open HushType.xcodeproj
```

服务器首次初始化生成 `private/mac.onetime`，文件内是管理员凭据。只将它经已核实的 SSH 连接直接保存到 Mac 对应目录。不要在终端显示内容。下面的命令需替换示例用户名和路径，不会覆盖已有导入文件。

```sh
(
  set -eu
  umask 077
  folder="$HOME/Library/Application Support/$BUNDLE_ID.mac"
  install -d -m 700 "$folder"
  incoming=$(mktemp "$folder/import.XXXXXXXX")
  trap 'rm -f "$incoming"' EXIT
  scp -o StrictHostKeyChecking=yes user@gpu-host:/path/to/HushType/private/mac.onetime "$incoming"
  chmod 600 "$incoming"
  test "$(wc -c < "$incoming" | tr -d ' ')" = 64
  ln "$incoming" "$folder/device.onetime"
)
```

下次读取配对状态时，Mac 将凭据写入本机钥匙串，成功后移除导入文件。在「账号与连接 → 个人配对」中点「测试连接」。确认服务已就绪，再安全移除服务器上的明文引导副本。管理员凭据不能给其他用户使用。若钥匙串里已有该服务的凭据，客户端会优先使用它。

## 4. 安装手机与键盘

1. 在 Xcode 选择 HushPhone。主 App、键盘扩展 HushKeyboard 和实时活动扩展 HushActivity 使用同一开发团队。扩展标识分别在主 App 标识后加 `.keyboard` 和 `.activity`。只有主 App 和键盘共用交接钥匙串，实时活动扩展不需要钥匙串、麦克风、推送或额外账号。运行到自己的 iPhone。
2. 让手机接入私网。Mac 菜单栏「账号与连接 → 个人配对」生成 8 位限时码，在手机主 App 输入。有效期 180 秒，最多尝试 5 次，成功或重新生成后旧码失效。
3. 在 iOS「设置 → 通用 → 键盘 → 键盘 → 添加新键盘」添加轻声，为它开启「允许完全访问」。平时从聊天框开始。需要检查时，可在轻声的「键盘设置与帮助」中试填或试音。若系统尚未刷新状态，在键盘点重试或切走再切回。
4. 打开其他应用的输入框，切到轻声键盘。实心麦克风可以原地开始，空心麦克风可能短暂打开轻声。看到「返回聊天框再说」后点左上角，25 秒内切回原输入框。主 App 等待期间不读取或上传音频。键盘显示「正在听」就直接说，无需再点一次。新版 GPU 服务先显示实时字幕。点勾后原稿留在卡片里，定稿在原位短暂显示并自动填回全文。只有定稿进入聊天框。若输入框标识变化，核对光标后点「填入这里」即可完成。右上角的叉号可取消。不要在密码框中使用。
5. 在轻声首页点「连续听写」旁的选项，选择空闲多久后关闭（1 分钟、5 分钟、15 分钟或 1 小时），点「开启键盘听写」。首次唤起轻声时也能直接选择待命时长。默认每句关闭。升级保留原选项，长时待命由你主动选择。每句话结束后重新计时，时长不改变单次录音上限。等待时保留麦克风会话，由 iOS 静音，轻声断开音频处理入口，不识别、不上传，橙点可能保留。若系统无法静音，则每句完成即释放麦克风。
6. 允许轻声使用实时活动后，在支持的 iPhone 上，灵动岛显示听写状态和时间。长按展开，点电源键可以直接结束本次会话。锁屏卡片只显示状态与时间，不展示正文。系统禁用实时活动时，键盘仍可使用，点键盘电源键或轻声的「关闭连续听写」即可结束。实时活动只负责展示和结束操作，不启动麦克风。手机锁定、断线、切换账号或超时后退出待命。
7. 系统没能打开主 App 时可手动点「打开轻声」，或用「打开轻声听写」快捷指令。打开链接本身不启动录音。「开始试音」仅用于 App 内检查，与键盘回填无关。

**草稿参考默认关闭。** 在轻声首页打开「参考光标前的草稿」后，个人 GPU 网关可在本次录音中请求一次光标前的短段草稿。仅限原输入框本行末尾最多 80 个字符，系统可能只提供更少的文字。密码框、部分敏感输入、系统重建后需要重新确认的输入框、成员账号、旧版网关与仅输出定稿的 CPU 服务都跳过。只读当前片段，不移动光标，不读选区或消息列表。键盘与主 App 通过单次公钥加密交接，主 App 通过同一个 WSS 会话发送，服务端只在内存中使用。不要在代理、模型或调试工具中开启正文日志。

**升级顺序**。同时更新 `server/gateway.py`、`server/engine.py`、`server/draft_context.py`。等当前听写结束，按你的部署方式重启网关，确认模型就绪后再更新 iPhone 主 App 和键盘。旧客户端仍走原协议。键盘发送 `preview=true` 和 `captions=true`，约 0.7 秒音频后首次尝试识别，此后约每 0.8 秒尝试一次，同时只跑一次临时识别。实际延迟取决于设备和网络。只有个人 GPU 网关会在 `ready` 声明 `draftContext=true`，客户端才可在录音初期发送单次 `context`。录音中 `partial` 可更新，点勾后 `transcript` 可补齐最后一句，最终只交付一次 `final`。字幕不是逐字承诺，短句可能直接完成。

这套跨应用切换用于自行安装的开发版。若计划上架，先核对 [Apple 对键盘扩展的审核要求](https://developer.apple.com/app-store/review/guidelines/#extensions)，不要直接沿用自用版的唤起方式。

键盘与主 App 交接的是一次性任务。结果通过 Curve25519、HKDF 与 AES-GCM 加密，只有发起请求且仍保有临时私钥的键盘能解密。取件期为 12 秒，过期后不能再读取。断线、键盘被系统回收或错过时限时可能需要重新说。

## 5. 日常维护

- 服务证书默认有效期 365 天。可用 `openssl x509 -in private/server.crt -noout -enddate` 查看。轮换时安全保管原密钥，生成新证书并同步更新所有客户端。切勿为了接入临时关闭证书校验。
- 每台手机在 `private/` 有独立的 `device-<SHA-256>` 文件。逐台配对并私下记录新增文件与设备对应关系。撤销时只移除对应设备的摘要文件，再重启网关使活动连接失效。不要公开摘要列表。
- `private/`、`.secrets/`、`project.local.yml`、生成的 `Config/` 和证书均不进入版本控制。首次发布或提交前用 `git diff --cached` 核对暂存内容。
- 若联通失败，先查私网 DNS、SSH 转发、网关证书和模型状态。重新运行 `xcodegen generate` 时记得带上 `--spec project.local.yml`，否则会恢复未配对的默认模板。
