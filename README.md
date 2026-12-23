# jarvis-watch

JARVIS 手表版（华为 WATCH 6 / HarmonyOS 7.0，ArkTS Stage，API 26）。手表作为**薄客户端**：负责抬手即用的界面、表情动画、麦克风采集与 Wear Engine P2P 通信；ASR / TTS / 模型推理与 Hub 连接由手机端 [jarvis-phone](https://github.com/stunfollow/jarvis-phone) 完成。

相关仓库：[jarvis-phone](https://github.com/stunfollow/jarvis-phone)（手机端 App）· [jarvis-backend](https://github.com/stunfollow/jarvis-backend)（电脑 / 服务器端 Hub 网关）· [Jarvis-mac](https://github.com/stunfollow/Jarvis-mac)（macOS 桌面版）

- bundleName：`com.ronnie.jarviswatch`
- 当前版本：0.1.0
- 形态：wearable 应用（466×466 圆屏），另含桌面服务卡片

## 功能

- **表情主界面**：纯黑背景上的眼睛与嘴，随状态切换待机/聆听/思考/说话/出错表情与眨眼动画
- **语音交互**：点脸开关连续对话；手表麦克风采集 16k 单声道 PCM，经 P2P 实时发到手机做流式 ASR，手机 TTS 播报并回显文字
- **连接与同步**：Wear Engine P2P 连接手机桥接服务，同步当前 Agent、话题、最近消息与流式回复；断线自动重连
- **ESC 与指令**：点文字区发送 ESC（单击/双击）；语音指令与手机共用同一套解析（新话题、话题列表、重命名、压缩等）
- **Agent 选择**：点击顶部 Agent 行进入选择页，表冠滚动切换手机端 pinned Agent
- **服务卡片**：2×3 卡片展示 Agent 名、表情、状态与最近回复，点击跳转 App

完整需求与交互细节见 [SPEC.md](SPEC.md)，机器可读摘要见 [SPEC.json](SPEC.json)。

## 架构

```
手表 App（本仓库）
  ├─ 表情/文字界面与状态机
  ├─ 手表麦克风 AudioCapturer
  └─ Wear Engine P2P 客户端
        ⇅ 消息（≤4KB，音频分片 + JSON 事件）
手机端 jarvis-phone · WatchBridge（P2P 服务端）
  ├─ 手表音频 → ASR（本地或云端）→ Agent → TTS
  └─ 状态/识别/回复实时推回手表
        ⇅
手机本地 Agent / 远端 Hub（另见 jarvis-backend）
```

## 准备与构建

环境要求：

- DevEco Studio 或 HarmonyOS 命令行工具（API 26 SDK、hvigor、Node、JAVA_HOME）
- WATCH 6 开启开发者模式；真机调试需在 AGC 注册调试设备并申请 Wear Engine 相关能力

签名（**不要提交到仓库**）：

1. 用 DevEco Studio 打开 `src/`，为 `com.ronnie.jarviswatch` 配置独立的自动签名/调试签名（不要复用 jarvis-phone 的证书）
2. 执行 `node tools/signing.mjs extract` 生成根目录 `signing.local.json`（已 gitignore）
3. `./build.sh` 会临时注入签名并在结束后自动还原 `src/build-profile.json5`

```bash
./build.sh                         # 生成 debug HAP
WATCH_SERIAL=<hdc 目标> ./build.sh install   # 安装到手表
```

产物：`src/entry/build/default/outputs/default/entry-default-signed.hap`

### Wear Engine 对端标识（仅配对需要）

`WatchBridge.ets` 里的两个常量是签名 profile 的 `app-identifier`（不是 AGC 控制台那串 APP ID）：

- `PHONE_APP_ID`：手机 `jarvis-phone` 的签名 profile `app-identifier`（仓库中为占位符）
- `WATCH_APP_ID`：手表 `jarvis-watch` 自己的签名 profile `app-identifier`（仓库中为占位符）

本地构建时在根目录创建 `wear.local.json`（已 gitignore）：

```json
{ "phoneAppId": "<手机签名 profile app-identifier>", "watchAppId": "<手表签名 profile app-identifier>" }
```

`./build.sh` 会自动临时注入并在构建后还原；也可以按提示手动替换两个占位符。

手机端 `jarvis-phone` 的 `module.json5` 需填写 AGC Client ID，其 `WatchBridge.ets` 的 `WATCH_APP_ID` 对应手表签名 profile 的 `app-identifier`；配对还要求：手机与手表应用来自同一 AGC 项目、Wear Engine 权限已开通、AGC 应用已配置签名证书 SHA256 指纹、HC 侧 profile 中 app-identifier 匹配。

> 注：Wear Engine 能力需要华为审核，通常 **1–2 周**，提交时需附用途说明、界面截图、授权路径（详见 [SPEC.md](SPEC.md)）。建议先在手机上装好 `jarvis-phone` 并跑通，再加手表。

## 许可

MIT，见 [LICENSE](LICENSE)。
