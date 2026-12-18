"""Run the Apple client's audio codec and wire format against an offline peer."""
import asyncio
import base64
import json
from pathlib import Path
from websockets.asyncio.server import serve

async def peer(ws):
    setup = json.loads(await ws.recv())["setup"]
    assert setup["model"] == "models/gemini-live-1"
    await ws.send('{"setupComplete": {}}')
    sound = json.loads(await ws.recv())["realtimeInput"]["audio"]
    assert sound["mimeType"] == "audio/pcm;rate=16000"
    assert any(base64.b64decode(sound["data"], validate=True))
    blob = {"mimeType":"audio/pcm;rate=24000", "data":base64.b64encode(b'\x00\x40\x00\xc0'*1200).decode()}
    await ws.send(json.dumps({"serverContent":{"inputTranscription":{"text":"测试"},
        "outputTranscription":{"text":"你好"},"modelTurn":{"parts":[{"inlineData":blob}]},
        "turnComplete":True}}).encode())
    await ws.send('{"serverContent":{"interrupted":true}}')

async def main():
    Path("build").mkdir(exist_ok=True)
    swift = await asyncio.create_subprocess_exec("xcrun","swiftc","-swift-version","5","-DAPP_TEST","-target","arm64-apple-macosx14.0",
        "-parse-as-library",*sorted(Path("apple").glob("*.swift")),"tests/AppleSmoke.swift","-o","build/check")
    if await swift.wait():
        raise SystemExit("build failed")
    async with serve(peer,"127.0.0.1",0) as server:
        proc = await asyncio.create_subprocess_exec("build/check",str(server.sockets[0].getsockname()[1]),"build/preview.png")
        try:
            if await asyncio.wait_for(proc.wait(),20):
                raise SystemExit("smoke test failed")
        finally:
            if proc.returncode is None:
                proc.kill()
                await proc.wait()

if __name__ == "__main__":
    asyncio.run(main())
