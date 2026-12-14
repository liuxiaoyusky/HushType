# 轻声 HushType

- 只编辑 CLAUDE.md。AGENTS.md 始终是指向同目录 CLAUDE.md 的软链接。
- Mac 和 iPhone 使用 Swift 5 模式与 XcodeGen。Shared/ 是客户端共有协议，PhoneBridge/ 用于键盘与主程序交接，processing/ 是服务与 Mac 离线模式共用的文字规则。
- 只连接已配对的自建服务或本机模型。禁止自动发送、持续监听、采集聊天上下文、记录音频或正文日志。禁止提交个人配置、私钥、证书、录音和历史。
- 使用合成样例与隔离输入框测试。涉及回填的改动须验证密码框、焦点变化、取消、重复插入与剪贴板恢复。不要用真实聊天做实验。
- 修改前核对现有规则和测试。保持改动小而可验证，按 README.md 和 docs/TESTING.md 复验相关路径。
