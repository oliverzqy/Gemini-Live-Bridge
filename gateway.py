"""Local one-shot QUIC client and gateway. Use --check without an API key."""
import argparse
import asyncio
import base64
from contextlib import asynccontextmanager
from getpass import getpass
import json
import math
import os
from pathlib import Path
import secrets
import shutil
import signal
import struct
import subprocess
from tempfile import TemporaryDirectory
import wave

from websockets.asyncio.client import connect
from websockets.asyncio.server import serve

import bridge

ROOT = Path(__file__).resolve().parent
GO = ROOT / "build" / "voice-gateway"


async def echo(socket):
    setup = json.loads(await socket.recv())
    assert setup["setup"]["model"] == "models/gemini-live-1"
    await bridge.send(socket, {"setupComplete": {}})
    chunks = []
    async for packet in socket:
        data = json.loads(packet)["realtimeInput"]
        if "audio" in data:
            chunks.append(data["audio"]["data"])
        elif data.get("audioStreamEnd"):
            assert chunks and any(base64.b64decode(chunks[0]))
            for item in chunks:
                part = {"inlineData": {"data": item, "mimeType": "audio/pcm;rate=24000"}}
                await bridge.send(socket, {"serverContent":{"modelTurn":{"parts":[part]}}})
            await bridge.send(socket, {"serverContent":{"turnComplete":True}})


@asynccontextmanager
async def upstream(offline):
    if offline:
        async with serve(echo, "127.0.0.1", 0) as server:
            port = server.sockets[0].getsockname()[1]
            yield lambda: connect(f"ws://127.0.0.1:{port}", proxy=None)
    else:
        secret = getpass("Gemini API Key（仅本次使用） ").strip()
        if not secret:
            raise SystemExit("未提供密钥，已取消。")
        yield lambda: bridge.google_connection(secret)


def chirp(path):
    with wave.open(str(path), "wb") as w:
        w.setparams((1, 2, 24000, 0, "NONE", ""))
        w.writeframes(b"".join(struct.pack("<h", int(8500*math.sin(i*math.pi/25))) for i in range(9600)))


async def stop(proc):
    if proc.returncode is None:
        proc.send_signal(signal.SIGINT)
        try:
            await asyncio.wait_for(proc.wait(), 2)
        except asyncio.TimeoutError:
            proc.kill()
            await proc.wait()


async def exchange(args, folder, inputs, outputs):
    token = secrets.token_urlsafe(32)
    path = folder / "local.json"
    async with upstream(args.check) as remote, bridge.local_server(token, remote, 0) as local:
        port = local.sockets[0].getsockname()[1]
        env = {"PATH": os.environ["PATH"], "BRIDGE_TOKEN": token}
        server = await asyncio.create_subprocess_exec(
            GO, "-session", path, "-bridge", str(port), env=env)
        try:
            for _ in range(200):
                if path.is_file():
                    break
                if server.returncode is not None:
                    raise SystemExit("网关启动失败。")
                await asyncio.sleep(0.025)
            else:
                raise SystemExit("等待网关超时。")
            client = await asyncio.create_subprocess_exec(
                GO, "-session", path, "-in", inputs, "-out", outputs,
                env={"PATH":os.environ["PATH"]})
            try:
                if await asyncio.wait_for(client.wait(), 80):
                    raise SystemExit("请检查音频格式、模型权限和网络。")
            finally:
                await stop(client)
        finally:
            await stop(server)


async def main():
    parser = argparse.ArgumentParser()
    options = parser.add_mutually_exclusive_group(required=True)
    options.add_argument("--check", action="store_true", help="运行离线 QUIC 音频往返")
    options.add_argument("--send-to-google", nargs=2, metavar=("QUESTION.wav", "ANSWER.wav"),
                         type=Path, help="向 Gemini 发送最长 12 秒 WAV，可能计费")
    args = parser.parse_args()
    if not shutil.which("ffmpeg"):
        raise SystemExit("请先安装支持 libopus 的 FFmpeg。")
    if not GO.is_file():
        if not shutil.which("go"):
            raise SystemExit("首次构建需要 Go 1.26 或更新版本。")
        GO.parent.mkdir(exist_ok=True)
        subprocess.run(["go", "build", "-trimpath", "-o", GO, "."], cwd=ROOT / "quic-gateway", check=True)
    with TemporaryDirectory() as tmp:
        folder = Path(tmp)
        if args.check:
            inputs,outputs = folder / "question.wav", folder / "answer.wav"
            chirp(inputs)
        else:
            inputs,outputs = args.send_to_google
            if not inputs.is_file() or outputs.exists():
                raise SystemExit("输入必须存在，输出不能覆盖已有文件。")
            with wave.open(str(inputs), "rb") as f:
                if not 0 < f.getnframes() <= 12*f.getframerate():
                    raise SystemExit("录音应在 12 秒内。")
        await exchange(args, folder, inputs, outputs)
        if args.check:
            with wave.open(str(outputs), "rb") as f:
                assert f.getframerate()==24000 and f.getsampwidth()==2 and f.getnchannels()==1
                result = f.readframes(48000)
                samples = [v[0] for v in struct.iter_unpack("<h",result)]
                assert 9000 <= len(samples) <= 11000 and max(samples) > 1000
                zeroes = sum(a<0<=b for a,b in zip(samples,samples[1:]))
                assert 175 < zeroes < 215
                print("本机 QUIC / Ogg Opus / WebSocket 音频往返通过", len(samples), "个采样点")
        else:
            print("语音已保存", outputs)


if __name__ == "__main__":
    asyncio.run(main())
