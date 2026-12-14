# 飞书登录与家庭分享

只有机主或公司管理员需要部署。Mac 单机听写不需要账号。已经用私网配对的设备可以继续按原方式使用。成员入口是单独启用的服务，首次安装不会打开任何公网端口。

| 想做什么 | 身份方式 | 运行语音模型的地方 |
| --- | --- | --- |
| 自己用 Mac | 不登录 | 这台 Mac |
| 自己通过私网用 iPhone | [原有个人配对](SELF_HOSTING.md) | 自己的 GPU 主机 |
| 用家里的电脑给手机和朋友提供听写 | 机主签发的一次性邀请 | 常开的 Mac 或 Linux 主机，用 CPU 识别 |
| 公司同事从外网使用 | 飞书企业自建应用 | 内网 GPU 主机 |
| 自己有 GPU，想邀请朋友 | 机主签发的一次性邀请 | 家中 GPU 主机 |

每套成员部署只选择一种方式。企业模式不会接受好友邀请，家庭模式没有飞书授权接口。两种模式都不接受个人设备的 8 位配对码和管理令牌。

## 先给使用者看的三步

<img src="images/mac-members.png" alt="轻声 Mac 账号与连接页面，个人配对、飞书登录和好友邀请并列" width="460">

1. 向管理员核对服务域名，例如 `voice.example.org`。这是将会收到录音的服务，不能只看登录页有无飞书图标。
2. 打开轻声的 **账号与连接**。选择 **飞书登录**，填写域名，在系统浏览器中完成企业授权。或者选择 **好友邀请**，填写域名，粘贴机主私下发来的一次性邀请。
3. 点 **测试连接**，就绪后点 **完成**。Mac 可以用 Fn，iPhone 在主 App 试音后再切换到轻声键盘。通过这里的 HTTPS 入口无需安装 Tailscale。

退出后，应用清除本机登录凭据，并向服务端请求撤销本次会话。若网络不通，界面会提示联系管理员。应用不会自动改用之前的私人服务器。要回到私人配对，选择 **个人配对 → 切换到个人模式**。Mac 单机用户也可这样恢复本机模式。

## 管理员先决定信任范围

```text
Mac / iPhone ── HTTPS / WSS ── 自己控制的网关（TLS 1.3）
                                 ├─ SSH 转发 47353 → 登录服务 → 飞书（仅企业模式）
                                 └─ SSH 转发 47352 → 成员听写 → 内网模型
```

公网只需要独立域名、受信任的证书和 TCP 443。TLS 终止处能看到音频、文字和会话凭据，必须与模型主机同样可信。公网机房与内网之间通过 SSH 加密，不跨机器裸传 HTTP。不要接入会记录请求体、查询串或授权头的 CDN、WAF、日志平台和调试代理。

有独立公网 IP 或能做四层转发时，优先采用下方的**密文转发**，把 HTTPS 网关放在内网。现有公司网关只支持 HTTPS 时，可以采用后文的**自管网关解密**，由公司网关终止 TLS。两种接法选一种，不要在同一地址同时监听两个 443。

在 GPU 部署中，模型和听写进程仅加入内部网络。登录进程单独联网，挂载应用配置，不加入模型网络。它只为获取用户身份调用飞书。可在出口进一步仅放行 `accounts.feishu.cn` 和 `open.feishu.cn` 的 HTTPS。家庭邀请不需要访问飞书。个人网关、设备管理、模型 API 和 SSH 管理权限都不交给成员。

<a id="relay"></a>
## 推荐的外网接法 · 密文转发

先选择下方的 CPU 或 GPU 方案并启动内网服务。这一接法替代下面两条 47352 和 47353 的 SSH 转发。公网机器只转发 TCP，TLS 私钥留在内网。公网机器仍能看到源地址、域名等连接元数据。应保护 DNS 和证书签发权限，建议通过受控的 DNS 验证续期。

1. 公网网关使用 [stream 模板](../server/member.stream.conf)，引入 Nginx 顶层 `stream {}`，不配置 HTTPS 证书。需要支持 [TCP 代理](https://nginx.org/en/docs/stream/ngx_stream_proxy_module.html)。为此服务分配独立的 443 监听地址，或由已有的四层分流器路由该域名。
2. 在内网主机的 Nginx 上使用 [HTTPS 模板](../server/member.nginx.conf)。修改域名与证书路径，将 `listen 443 ssl;` 换成下面三行。仅信任本机隧道提供的 [PROXY 协议](https://nginx.org/en/docs/http/ngx_http_realip_module.html#real_ip_header)来源。家用 CPU 部署保留两个原始回环上游。Linux GPU 部署把所有 `127.0.0.1:47352` 改为 `172.29.245.10:8080`，把 `127.0.0.1:47353` 改为 `172.29.246.10:8080`。

```nginx
listen 127.0.0.1:8443 ssl proxy_protocol;
set_real_ip_from 127.0.0.1;
real_ip_header proxy_protocol;
```

3. 按下文的 SSH 限制建立专用转发账号。这条隧道只允许远端的 `127.0.0.1:47354` 监听。先分别用 `nginx -t` 校验配置，再从内网主机发起连接。

```sh
ssh -NT -o BatchMode=yes -o StrictHostKeyChecking=yes -o ExitOnForwardFailure=yes \
  -o ServerAliveInterval=15 -o ServerAliveCountMax=3 -o ForwardAgent=no \
  -R 127.0.0.1:47354:127.0.0.1:8443 hush-tunnel@edge.example.org
```

客户端看到的域名、HTTPS 回调 URL、飞书登录和邀请流程均保持一致。

<a id="cpu-host"></a>
## 方案一 · 用常开的 Mac 或 Linux 主机

适合一台 Apple 芯片 Mac 或 Linux x86_64 主机、自己几台设备和少量好友。无需 Docker 或独显。家用服务一次处理一段音频，忙时拒绝新连接，不排队保存录音。仅返回最终稿。主机关机或合盖休眠后，其他设备将无法使用。建议先用短句试音。

在仓库根目录按[部署指南](DEPLOYMENT.md)安装 sherpa-onnx 或 FunASR、可选的 Ollama、`.build/test` 和 `.build/vendor`。先用 `sh scripts/install_local.sh --check` 检查，再运行下面两条命令。初始化只需要一次。

```sh
.build/test/bin/python -B -m server.access init https://voice.example.org --mode invite
.build/test/bin/python -B -m server.home
```

将示例域名换成自己的域名。第二条命令只在本机 `127.0.0.1:47352` 和 `127.0.0.1:47353` 提供服务，按 Ctrl-C 停止。密文转发请按上一节配置。若由外部自管网关解密，使用下面的反向 SSH 转发。不要在路由器上转发 47352、47353 或 Ollama 的 11434。

```sh
ssh -NT -o BatchMode=yes -o StrictHostKeyChecking=yes -o ExitOnForwardFailure=yes \
  -o ServerAliveInterval=15 -o ServerAliveCountMax=3 -o ForwardAgent=no \
  -R 127.0.0.1:47352:127.0.0.1:47352 \
  -R 127.0.0.1:47353:127.0.0.1:47353 hush-tunnel@edge.example.org
```

<a id="gpu-host"></a>
## 方案二 · 内网 GPU 主机

### 1. 准备独立身份

在 Linux 主机仓库根目录，用与容器 UID 对应的服务账号执行，默认 UID 1000。需要 Python 3.11+。使用专用域名，只填 `https://域名`，不含端口、路径、查询串或结尾斜线。配置只初始化一次。

**公司用飞书**

1. 在[飞书开发者后台](https://open.feishu.cn/app)创建轻声专用的企业自建应用。只让需要使用的企业内部成员可见，按企业流程发布。不要借用通讯录、文档或其他业务应用的密钥。
2. 在应用的安全设置中添加准确的重定向 URL `https://voice.example.org/v1/auth/feishu/callback`。使用自己的正式域名。不要登记手机或 Mac 的自定义回跳地址。
3. 取得此应用的 App ID、App Secret，以及管理员核实的本企业 `tenant_key`。只使用登录所需的基础身份，不申请通讯录、消息、云文档或离线刷新权限。应用可见范围和服务端企业标识检查同时生效。
4. 在受信任的服务器终端运行下面的命令，按提示输入。密钥不回显，不写在命令行或客户端代码里。

```sh
python3 -B -m server.access init https://voice.example.org --mode feishu
```

客户端生成一次性验证串，系统浏览器打开[飞书授权页](https://open.feishu.cn/document/authentication-management/access-token/obtain-oauth-code)。登录服务检查一次性 state，浏览器只把有效期 60 秒的随机票据带回轻声。客户端用本机持有的验证串兑换，登录服务再按 [OAuth v3](https://open.feishu.cn/document/uAjLw4CM/ukTMukTMukTM/authentication-management/access-token/get-user-access-token-v3) 和 S256 PKCE 交换授权码，并读取[当前用户信息](https://open.feishu.cn/document/server-docs/authentication-management/login-state-management/get)。只接受预设企业和非空 `open_id`。不会向客户端返回飞书令牌。授权状态保存在单个登录进程的内存里，重启后需要重新开始登录。请勿对登录端做无状态多副本负载均衡。

**家庭 GPU 用邀请**

```sh
python3 -B -m server.access init https://voice.example.org --mode invite
```

### 2. 启动语音和登录服务

已有 GPU 部署可复用现有模型与相同的 Compose 项目，保留原来的 `HUSH_GPU` 选择。首次部署先按[准备 GPU 主机](SELF_HOSTING.md#1-准备-gpu-主机)完成模型、`vendor` 和 `vendor-asr` 的准备。只用成员入口时无需执行 `server/init.sh` 或启动个人网关。

```sh
docker compose -f server/compose.yaml -f server/compose.access.yaml config --quiet
docker compose -f server/compose.yaml -f server/compose.access.yaml up -d asr editor member identity
docker compose -f server/compose.yaml -f server/compose.access.yaml ps
```

不发布 Docker 端口。Linux 宿主机通过内部桥接地址访问服务。先检查示例网段与现有网络是否冲突，如需调整，同步修改 Compose 和 SSH 目标。等待两个模型健康。可在内网主机测试未登录的 `http://172.29.245.10:8080/v1/status`，应返回 401。

### 3. 自管网关解密时，让内网主机主动连接公网网关

先在两端核对 SSH 主机指纹。使用专用的受限转发账号，只允许下面两个回环监听地址，关闭代理转发、交互式终端和一般 shell 访问。网关 sshd 配置保持 `GatewayPorts no`，限制 `AllowTcpForwarding remote` 和 `PermitListen`。确认转发端口只监听回环。公网机上的其他本地程序也可能访问这些回环端口，所以只选择可信机器。

```sh
ssh -NT -o BatchMode=yes -o StrictHostKeyChecking=yes -o ExitOnForwardFailure=yes \
  -o ServerAliveInterval=15 -o ServerAliveCountMax=3 -o ForwardAgent=no \
  -R 127.0.0.1:47352:172.29.245.10:8080 \
  -R 127.0.0.1:47353:172.29.246.10:8080 hush-tunnel@edge.example.org
```

[OpenSSH 反向转发](https://man.openbsd.org/ssh.1#R)只需模型主机主动拨出。长期使用时让已有服务管理器负责断线重启。已经有公司网关和可信私网链路的，也可把这两个上游接入等效的双向认证加密通道。不能直接指向个人配对端口或两个模型的端口。

## 配置 HTTPS 网关

使用 [Nginx 模板](../server/member.nginx.conf)，替换其中所有 `voice.example.org`、证书和私钥路径，在 `http {}` 中仅引入一次。使用独立的 TLS 1.3 监听配置。检查默认虚拟主机、入口日志、错误页和其他上游代理，确保均不保留回调查询串、请求体、Cookie、Authorization 或听写内容。先 `nginx -t` 验证，再按网关现有流程加载。已有网关按下表配置相同的路径、流量限制和 [WebSocket 升级](https://nginx.org/en/docs/http/websocket.html)。

| 方法与路径 | 使用两条隧道时的上游 | 用途 |
| --- | --- | --- |
| POST `/v1/auth/feishu/start` 和 `/v1/auth/feishu/complete` | 127.0.0.1:47353 | 仅企业模式 |
| GET `/v1/auth/feishu/callback` | 127.0.0.1:47353 | 仅企业模式，必须保留查询串 |
| POST `/v1/auth/invite` | 127.0.0.1:47353 | 仅家庭模式，兑换邀请 |
| POST `/v1/auth/logout` | 127.0.0.1:47353 | 撤销本次设备会话 |
| GET `/v1/status` 和 WSS `/v1/dictate` | 127.0.0.1:47352 | 需要登录，按账号限制并发 |
| 其他路径 | 不转发 | 尤其是 `/v1/pair`、`/v1/invite` 和模型接口 |

## 邀请、撤销和留存

在仓库根目录执行。`friend-a` 是自己约定的本地代号。不同人一定要用不同代号，同一人多设备可用同一个代号逐台签发。

```sh
python3 -B -m server.access invite friend-a
python3 -B -m server.access revoke friend-a
```

第一条命令创建 `access-data/invitation.onetime`，仅机主可读，15 分钟内单次有效。通过可信的私密渠道交付后移除这一份文件，再创建下一张邀请。重复签发同一代号会使未领取的旧邀请失效。第二条命令撤销这个人的全部活动会话和未使用邀请。邀请兑换后的会话最多 30 天。想再次加入需重新领取。

企业会话最多 8 小时。撤销时给 `revoke` 传入该应用下的飞书 `open_id`。撤销会话同时还要在飞书后台移除应用可见权限，防止再次登录。撤销不等于实时同步离职状态。服务在登录时验证企业身份，连接中定期检查会话，发最终稿前再检查一次。已有设备上保存的文字不会因为服务器撤销而被远程擦除。

`access-data/identity.json` 含密钥，仅供登录服务读取。`access-data/state/members.db` 含部署随机值、账号标识、令牌和邀请的摘要与到期时间。目录需仅服务用户可访问，文件权限 0600，禁止提交或打包分发。换域名、应用或企业时应使用新的数据目录，停止原部署并撤销旧会话。不要在运行中替换数据库。

服务端不存音频和听写历史。Mac 历史按服务和账号分目录、分钥匙串密钥加密，个人配对的历史独立保留。退出、切换账号或休眠会关闭可见结果并清除上一句的补填资格。iPhone 切换账号会清除待交付的键盘结果。共享电脑还应使用独立的操作系统账号，不能靠应用内切换保护同一个已解锁系统用户的所有本机数据。

## 客户端构建与上线验收

- 只用成员入口时不需要服务端私钥或 `Resources/public.cer`。用自己的 Apple 团队和 Bundle ID 运行 `python3 scripts/configure.py --team TEAM_ID --bundle-id org.example.myvoice`，然后 `xcodegen generate --spec project.local.yml`。保留现有个人配对时照旧配置 `--host` 和固定公钥证书。成员服务使用系统信任的公网证书，私人配对仍固定证书。
- [测试说明](TESTING.md)列出了本地模拟授权和合成样本测试。真实上线前再用本企业两个不同账号和一个外部账号验证。确认外部账号被拒绝、不同人看不到相互的历史、在途撤销后不返回文字、退出后旧凭据失效。
- 使用不连 Tailscale 的蜂窝网络验证登录、WSS、取消、一次回填。未登录 `/v1/status` 应返回 401，访问个人管理和模型路径应返回 404。断开隧道后，Mac 只可使用已准备的本机模型，iPhone 提示不可用。
- 停用时，先在网关撤下域名入口，关闭转发，再停止 `member` 和 `identity`，或退出 `server.home`。不要删除个人配对、模型或历史目录。
