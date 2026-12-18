"""An explicit, single-turn WAV test for the local adapter. No mic access."""
import argparse
import asyncio
import base64
from getpass import getpass
import json
import os
from pathlib import Path
import secrets
import wave

from websockets.asyncio.client import connect
from bridge import LOCAL, google_connection, local_server, send


def session():
    fmt = {"format": {"type": "audio/pcm", "rate": 24000}}
    return {"type": "session.update", "session": {
        "type": "realtime", "audio": {"input": fmt, "output": fmt}}}


async def one_turn(uri, token, pcm):
    async with connect(uri, additional_headers={"Authorization": "Bearer " + token},
                       proxy=None, close_timeout=2) as ws:
        if json.loads(await ws.recv()).get("type") != "session.created":
            raise ValueError("unexpected handshake")
        await send(ws, session())
        if json.loads(await ws.recv()).get("type") != "session.updated":
            raise ValueError("unexpected setup")
        for i in range(0, len(pcm), 960):
            data = base64.b64encode(pcm[i:i+960]).decode()
            await send(ws, {"type": "input_audio_buffer.append", "audio": data})
            await asyncio.sleep(0.020)
        await send(ws, {"type": "input_audio_buffer.commit"})
        response = bytearray()
        async for raw in ws:
            ev = json.loads(raw)
            if ev["type"] == "response.output_audio.delta":
                response.extend(base64.b64decode(ev["delta"], validate=True))
            elif ev["type"] == "response.done":
                if response and ev["response"]["status"] == "completed":
                    return bytes(response)
                break
    raise ValueError("no complete audio response")


def read_wav(path):
    with wave.open(str(path), "rb") as f:
        if (f.getnchannels(), f.getsampwidth(), f.getframerate()) != (1, 2, 24000):
            raise ValueError("需要 24 kHz 单声道 PCM16 WAV")
        if not 0 < f.getnframes() <= 24000 * 12:
            raise ValueError("音频长度需在 0 至 12 秒之间")
        return f.readframes(f.getnframes())


def save_wav(path, data):
    with path.open("xb") as output:
        with wave.open(output, "wb") as f:
            f.setparams((1, 2, 24000, 0, "NONE", "not compressed"))
            f.writeframes(data)


async def standalone(data, upstream):
    token = secrets.token_urlsafe(32)
    async with local_server(token, upstream, 0) as server:
        port = server.sockets[0].getsockname()[1]
        uri = f"ws://127.0.0.1:{port}/v1/realtime"
        return await asyncio.wait_for(one_turn(uri, token, data), 45)


async def main():
    parser = argparse.ArgumentParser(description="将一段短语音交给本机适配器并保存回答")
    parser.add_argument("--send-to-google", action="store_true", required=True,
                        help="允许发送指定 WAV 到 Gemini Live，可能计费")
    parser.add_argument("--use-running-bridge", action="store_true",
                        help="连接已启动的本机服务，默认单独启动临时服务")
    parser.add_argument("source", type=Path)
    parser.add_argument("target", type=Path)
    args = parser.parse_args()
    if args.target.exists():
        raise SystemExit("输出文件已存在。")
    data = read_wav(args.source)
    if args.use_running_bridge:
        token = os.environ.get("BRIDGE_TOKEN", "")
        if not token:
            raise SystemExit("需要设置 BRIDGE_TOKEN。")
        answer = await asyncio.wait_for(one_turn(LOCAL, token, data), 45)
    else:
        key = getpass("本次使用的 Gemini API Key（隐藏输入） ").strip()
        if not key:
            raise SystemExit("未提供密钥，已取消。")
        answer = await standalone(data, lambda: google_connection(key))
    save_wav(args.target, answer)
    print("已保存语音回答", args.target)


if __name__ == "__main__":
    try:
        asyncio.run(main())
    except Exception as error:
        raise SystemExit(f"测试未完成（{type(error).__name__}）。请检查音频格式、网络、项目权限和额度。")
