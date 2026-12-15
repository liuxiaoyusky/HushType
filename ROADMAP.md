# 轻声的下一步

最重要的体验是说完后，光标处出现一份能直接检查的草稿。下一步先把回填做稳，再缩短长句的等待，最后让常用词更准确。这里列的是开发方向，时间和顺序可能调整。

优先级参考了[闪电说的最新反馈](https://shandianshuo.featurebase.app/)和[高票建议](https://shandianshuo.featurebase.app/?sortBy=upvotes%3Adesc)，并结合轻声的隐私边界取舍。链接指向其他产品的公开讨论，便于理解使用场景。两项目相互独立。

## 接入方式

保留单机和私人配对。已提供[独立成员入口](docs/ACCESS.md)，企业用飞书登录，家庭用机主邀请。外出只需连接自己的 HTTPS/WSS 域名，管理员接口和模型留在内网。模拟授权覆盖跨企业拒绝、单次兑换、撤销、账号切换和历史隔离。正式部署还需要真实飞书企业和外网验收。

## 先做 · 说完就能用

| 场景与反馈 | 已有能力 | 下一步怎样算做好 |
| --- | --- | --- |
| [有转写却没填到光标处](https://shandianshuo.featurebase.app/p/yi-jing-shi-bie-wen-ben-bu-xian-shi) | 原生控件直接写入，网页编辑器定向输入，部分聊天软件临时粘贴。未确认时保留结果 | 在微信、飞书、Paseo、浏览器和原生编辑器逐一验证空框、替换选区、长句和中文输入法。每次恰好写入一份，界面与应用草稿一致 |
| [换回输入框后补填上一句](https://shandianshuo.featurebase.app/p/zhi-chi-zi-ding-yi-kuai-jie-jianjiang-zui-jin) | 可按 ⌃⌥V 或从菜单栏把上一句补入当前光标。取消、删除、切换账号和休眠后旧句失效 | 验证更多聊天编辑器的空框、选区和输入法组合状态 |
| [听写覆盖了自己的剪贴板](https://shandianshuo.featurebase.app/p/yong-liao-shan-dian-shuoshuo-de-nei-rong-jiu-hui) | 临时粘贴后尝试恢复原有多项和多种格式，用户新复制的内容优先。可在设置中禁用自动临时粘贴 | 对延迟取件、图片和文件逐项测试。无法完整恢复时保留结果卡 |
| [开头容易丢字](https://shandianshuo.featurebase.app/p/060-macban-ben-you-ming-xian-chi-shou-zi-wen) | 启动和录音都有状态提示 | 分开测按键到收音、停止到出字、出字到填入。冷启动、切耳机和网络重连时也要检查第一个词 |

## 接着做 · 说的时候也有反馈

- **实时预览**。参考[录音时看见文字](https://shandianshuo.featurebase.app/p/shi-fou-ke-yi-kao-lu-jia-rushi-shi-wen)和[流式上屏](https://shandianshuo.featurebase.app/p/xi-wangzhi-jie-shuo-zhi-chi-zhen-zheng-de-zhu)。Mac 在浮窗预览。iPhone 在键盘内显示实时字幕，点勾后用定稿替换原稿，仅写入一次。个人配对可单独开启光标前草稿参考。下一步测长段衔接和多人并发时的延迟。
- **长段落**。参考[五分钟上限](https://shandianshuo.featurebase.app/p/zhi-jie-shuo-de-dan-ci-lu-yin-bei-ying)。Mac 已在剩余 30 秒时提醒。下一步验证分段衔接、跨段改口和掉线恢复。端到端测试通过后再调整上限。
- **键盘交接**。参考[移动端需求](https://shandianshuo.featurebase.app/p/hui-you-yi-dong-duan-de-kai-fa-ji-hua)。在 iPhone 上减少来回切换，明确区分「请打开主 App」「正在录音」「请确认填入位置」。键盘重建、锁屏、超时和撤销时不交给新输入框。

## 持续改进 · 少改专有名词，少打扰

- **本机词典**。参考[本地用户词典](https://shandianshuo.featurebase.app/p/ben-di-yong-hu-ci-dian)与[词典未生效](https://shandianshuo.featurebase.app/p/yong-hu-ci-dian-bu-qi-zuo-yong)。先支持手动维护人名、产品名和大小写。词条可删除、可测试，不自动抓取通讯录或聊天记录。
- **三语混说**。参考[中英混说](https://shandianshuo.featurebase.app/p/neng-fou-zhi-chi-zhong-ying-wen-hun-he-shu)与[繁体输出](https://shandianshuo.featurebase.app/p/ke-yi-zhi-yuan-fan-ti-zhong-wen-shu-chu)。持续补充句内换语、粤语日期、货币、缩写和专名回归样例。记录误改率，避免把「聽日」改成「今日」。
- **资源与留存**。参考[录音留存选择](https://shandianshuo.featurebase.app/p/xi-wang-neng-zeng-jia-xuan-xiangrang-yong-hu-xuan)、[存储增长](https://shandianshuo.featurebase.app/p/macos-cun-chu-zhan-yong-lei-ji)和[麦克风空闲开销](https://shandianshuo.featurebase.app/p/hou-tai-kong-xian-shi-mei-ban-miao-cha-xun)。保留默认不存音频的做法，增加历史空间统计、保留时长选择和空闲功耗测试。

## 一直保留的边界

不自动发送，不读取其他窗口或聊天记录。iPhone 草稿参考默认关闭，仅在明确开启后使用当前输入框光标前本行最多 80 个字符。不把音频或草稿转交公共 AI 服务。成员入口已有独立授权，Mac 按服务和账号加密隔离。服务端不集中保存听写历史。若后续增加团队历史，先完成逐用户加密、数据用途授权、访问审计和两账号交叉验收。

提交兼容性反馈时，请提供系统版本、应用版本、输入框类型、复现步骤与合成例句。请不要上传真实聊天、密钥或录音。
