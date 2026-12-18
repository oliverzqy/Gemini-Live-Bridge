# Gemini Live 本机语音适配器

**[查看主程序 bridge.py](./bridge.py)** · [纯文本源码](https://raw.githubusercontent.com/oliverzqy/Gemini-Live-Bridge/main/bridge.py) · [下载全部源码 ZIP](https://codeload.github.com/oliverzqy/Gemini-Live-Bridge/zip/refs/heads/main)

[语音文件测试 wav_check.py](./wav_check.py) · [离线测试 test_bridge.py](./test_bridge.py) · [依赖清单](./requirements.txt)

这份原型将 Realtime 客户端的语音消息转换为 Google Gemini Live 1 的 WebSocket 消息。它只监听本机。默认不开机自启，不读取麦克风，不保存密钥。

## 能力和边界

- 对照 [MeowRay 的模型客户端 a2505b4](https://github.com/MeowRay/tesla-voice-assistant/blob/a2505b4/quic-gateway/cmd/server/realtime.go) 实现会话握手、音频输入、转写、语音流返回和回合结束。客户端固定为 24 kHz、单声道、16 位小端 PCM。Google 侧按实际采样率标注音频，重采样交给 [Gemini Live](https://aistudio.google.com/docs/live-api/capabilities)。
- 客户端提示词、工具定义、车辆上下文不转交 Google。独立的中文提示词说明助手没有车辆、设备或摄像头权限。在线使用会向 Google 发送语音，语音本身可能包含个人信息。本地调用方也可能记录转写。
- 每条连接最多 4 轮或 120 秒，先到即断开。连续音频使用 Google 的自动语音活动检测。客户端主动结束音频时支持提交消息。中断时发送取消状态，已在客户端排队的声音需要播放器自行处理。清空消息仅确认本地无缓存，不撤回已发送的音频。
- 该原型只覆盖语音事件。尚未在 MeowRay 进程、真实 Google 服务或车辆上联调。不提供让原车语音流接入第三方的功能。仅用合成音频在回环网络验证协议。
- 未集成原车方向盘、车载麦克风、控车、联网搜索、智能家居或摄像头。未改动 P4 固件。

## 离线测试

进入本目录后运行以下命令。测试使用两个本机 WebSocket 端点，不需要密钥，不访问 Google。

```sh
python3 -B -m unittest -v
```

此 Mac 已有 Python 3.9 和 websockets 15.0.1。如需在其他 Mac 安装依赖，可在本目录使用虚拟环境。

```sh
python3 -m venv .venv
source .venv/bin/activate
python3 -m pip install -r requirements.txt
```

## 单轮在线验证

先核对 [Google 的服务地区](https://aistudio.google.com/docs/available-regions) 和 [API 用途条款](https://aistudio.google.com/docs/terms)。中国大陆未列入该服务地区，条款要求用于专业或商业开发。只有满足条件时再使用在线功能。

如需抵扣费用，在[开发者福利页](https://me.developers.google.com/benefits)将赠金关联到 API 项目使用的 Cloud Billing 账号。预付费方案可能需要先充值且保持预付余额为正。可在 [AI Studio](https://aistudio.google.com/spend) 设置独立项目的月消费上限。账单更新可能延迟，项目限额和本程序的连接时长限制都不能保证零自费。[赠金说明](https://developers.google.com/profile/help/faq) · [计费说明](https://aistudio.google.com/docs/billing#project-spend-caps)

使用一段不含隐私的短问句，保存为 question.wav。文件必须是 24 kHz 单声道 PCM16，时长不超过 12 秒。运行下列命令会把该文件中的音频传给 Google，可能产生费用。密钥在终端隐藏输入，不要将其写进源码或发到聊天。程序只写入一个新的输出文件，结束后关闭临时服务。

```sh
python3 -B wav_check.py --send-to-google question.wav answer.wav
```

## 本机应用对接

需要长期开着本机测试端点时，给 bridge.py 进程设置 GEMINI_API_KEY 和独立的 BRIDGE_TOKEN。后者使用至少 24 个随机 ASCII 字符，且与 Google 密钥不同。启动命令为 `python3 -B bridge.py`。本机应用只需使用后者作为 Bearer 凭据访问 `ws://127.0.0.1:18781/v1/realtime`。拒绝浏览器 Origin 和无凭据连接。请求中的模型名不会改变上游，模型固定为 gemini-live-1。

服务端处理流程见 [bridge.py](bridge.py)。客户端消息参考 [wav_check.py](wav_check.py) 和 [test_bridge.py](test_bridge.py)。Google 侧遵循 [BidiGenerateContent](https://aistudio.google.com/docs/live-api/get-started-websocket)。常驻进程并不限制连接总数或每月消费。停止测试后用 Ctrl+C 退出。

按 [Google 价格表](https://aistudio.google.com/docs/pricing#gemini-live-1) 的音频等效单价，单独一轮上传 10 秒、回复 10 秒约 0.00383 美元。每天 10 轮按 30 天算，新增音频约 1.15 美元。此例不含转写、指令、推理、静音及多轮上下文等费用，长对话会[重复计算历史上下文](https://aistudio.google.com/docs/live-api/best-practices#pricing-billing)。
