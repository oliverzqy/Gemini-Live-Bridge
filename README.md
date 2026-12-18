# 声途 · Gemini Live 语音助手

**[下载 Mac 版](https://github.com/oliverzqy/Gemini-Live-Bridge/releases/download/v0.2.0/Shengtu-macOS-arm64.zip)** · **[下载 iPhone 未签名 IPA](https://github.com/oliverzqy/Gemini-Live-Bridge/releases/download/v0.2.0/Shengtu-iOS-unsigned.ipa)** · [本版源码 ZIP](https://github.com/oliverzqy/Gemini-Live-Bridge/archive/refs/tags/v0.2.0.zip) · [查看校验值与发布说明](https://github.com/oliverzqy/Gemini-Live-Bridge/releases/tag/v0.2.0)

[Apple 客户端源码](apple/) · [Gemini 连接与音频协议](apple/LiveProtocol.swift) · [会话管理](apple/Conversation.swift) · [QUIC 网关与客户端](quic-gateway/main.go) · [Python 适配器](bridge.py)

<img align="right" width="225" alt="声途 Mac 启动界面，提供配置密钥和本机试听" src="docs/macos.png">

在 Mac 或 iPhone 上用普通话与 Gemini 进行语音对话，实时查看转写、静音或打断播报。应用直接连接 Google，无需部署服务器。首次启动可点「本机试听」，用系统语音检查输出，无需密钥。

iPhone 支持请求蓝牙通话音频和「开始语音对话」快捷指令。**当前入口在手机上。** 本版没有接管特斯拉原车麦克风、语音界面、方向盘按键或豆包服务，也没有控车、CAN 写入或摄像头功能。无需改动车辆或刷写固件。

## 开始使用

1. **Mac** 需要 Apple Silicon 和 macOS 14 以上。解压后打开 Shengtu.app。发布包为本机临时签名，未经 Apple 公证。若系统阻止运行，可按下文从源码构建。
2. **iPhone** 需要 iOS 17 以上。下载 IPA 后用自己的证书签名安装，或用 Xcode 选择个人开发团队构建。安装后首次在前台打开应用。
3. 点「配置密钥」，填入自己在 [Google AI Studio](https://aistudio.google.com/apikey) 创建的 Gemini API Key。默认只在内存中保留。可选「保存在本机钥匙串」，后续可以在设置中移除。
4. 点「开始对话」并允许麦克风权限。「我在听」出现后再说话。需要停止播报时点「打断」。完成后点「结束」。iPhone 进入后台时会结束会话。

<br clear="all">

## 在已配对的车辆上尝试

请在驻车状态下操作。开启「优先使用蓝牙通话设备」，开始对话后看应用显示的实际输入和输出。若系统未提供蓝牙 HFP 路由，声音可能仍走手机。更换设备后请重新开始。

首次手动完成配置并授权后，在 iPhone「快捷指令」里搜索「声途」的「开始语音对话」。可把这个动作放进个人快捷指令，再将该指令分配给支持的 iPhone 操作按钮。此动作要求设备认证，并会打开应用。侧载签名能否正常注册快捷指令以及实车蓝牙效果仍待真机测试。

## 隐私与费用

- 只有在线通话会将麦克风音频发送到 Google。应用不保存对话文件，关闭会话后本轮文字可手动清除。不要在 GitHub、日志或聊天中粘贴 API Key。
- 模型固定为 [gemini-live-1](https://aistudio.google.com/docs/models/gemini-live-1)。每次连接最长 120 秒或 4 轮。历史上下文、转写和静音可能产生费用。此限制不能阻止多次连接产生额外费用。
- Google AI Pro 用户可在[开发者福利页](https://me.developers.google.com/benefits)确认赠金已绑定 API 项目使用的 Cloud Billing 账号。请查看[赠金规则](https://developers.google.com/profile/help/faq)与[计费设置](https://aistudio.google.com/docs/billing#project-spend-caps)。
- 请先确认 [API 使用条款](https://aistudio.google.com/docs/terms)与[可用地区](https://aistudio.google.com/docs/available-regions)。Google 限定专业或商业开发用途。发布时该地区列表未列入中国大陆。

## 从源码构建

使用安装了完整 Xcode 和 iOS SDK 的 Apple Silicon Mac。在根目录运行以下命令，或打开 [Shengtu.xcodeproj](Shengtu.xcodeproj) 选择目标设备。本版构建环境为 Xcode 27.2。

```sh
./scripts/build-apple.sh
open build/Shengtu.app
```

脚本在 build 目录生成 Mac 应用、压缩包、未签名 IPA 和 SHA256SUMS。下载发布包后，在两个文件和校验清单所在目录运行 `shasum -a 256 -c SHA256SUMS` 即可验包。自行编译的文件可能因工具链和签名时间而产生不同哈希。

## 开发者验证

Swift 客户端直接使用 Gemini Live WebSocket。另提供两套本地开发工具，安装 Apple 客户端不需要运行它们。

| 部分 | 功能 |
|---|---|
| [Apple 客户端](apple/) | 采集、16 kHz 上行、24 kHz 回放、实时转写、会话限制与本机试听 |
| [Python 协议适配器](docs/bridge.md) | 在本机将部分 Realtime 语音事件映射至 Gemini Live，支持单轮 WAV 测试 |
| [QUIC 音频网关](quic-gateway/) | 独立的本机客户端与服务端，支持单轮 WAV、Ogg Opus 和 Python 适配器联调 |

建议使用 Python 3.11。最后一项测试还需要 Go 1.26 以上和带 libopus 的 FFmpeg。首次安装依赖需要网络，以下测试不调用 Google、不采集真实语音。

```sh
python3 -m venv .venv
source .venv/bin/activate
python3 -m pip install -r requirements.txt
python3 -B -m unittest -v
python3 -B tests/apple_smoke.py
python3 -B gateway.py --check
```

Apple 测试在 Mac 上运行，使用合成音频和本地 WebSocket 模拟服务，并将界面预览写入 build/preview.png。QUIC 测试在本机校验往返采样数和音调。若更新了 Go 文件，请删除自己生成的 build/voice-gateway 后重新运行，或在 quic-gateway 下执行 `go build -trimpath -o ../build/voice-gateway .`。

单独验证网关在线对话时，可运行下面的命令。请准备不含隐私、最长 12 秒且不超过 4 MiB 的 PCM WAV。程序会请求输入密钥，将语音发给 Google，可能产生费用。默认拒绝覆盖已有的回答文件。

```sh
python3 gateway.py --send-to-google question.wav answer.wav
```

本机网关只在 127.0.0.1 上监听，使用临时证书和一次运行内的配对文件，客户端与服务端随测试结束而退出。该路径用于本地协议验证，不能直接将量产车机连接到它。

## 已验证的范围

已在 Apple Silicon Mac 上构建并启动应用，检查了 iPhone 安装包和快捷指令元数据。9 项 Python 测试、Swift 模拟服务音频往返、五种输入采样率和本机 QUIC 音频往返通过。真实 Google API、手机安装、硬件麦克风、车载蓝牙和快捷指令唤起仍需设备及凭据验证。

## 上游与署名

网关沿用 [MeowRay/tesla-voice-assistant 的 a2505b4 版本](https://github.com/MeowRay/tesla-voice-assistant/tree/a2505b47d7a30c96cc13f437d0b523db0fcccb33) 的控制帧格式和部分音频处理思路，调整了消息大小、会话认证和端点，保留[原作者的 MIT 许可](quic-gateway/LICENSE)。Apple 客户端独立实现。仓库不包含第三方生产服务配置、私钥或原厂证书。本项目与 Tesla 和 Google 无隶属或授权关系。
