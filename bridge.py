"""Local, audio-only subset of Realtime, backed by Gemini Live."""
import asyncio
import base64
import hmac
import json
import os
from urllib.parse import urlsplit

from websockets.asyncio.client import connect
from websockets.asyncio.server import serve
from websockets.exceptions import ConnectionClosed

GOOGLE = ("wss://generativelanguage.googleapis.com/ws/"
          "google.ai.generativelanguage.v1beta.GenerativeService.BidiGenerateContent")
MODEL = "gemini-live-1"
LOCAL = "ws://127.0.0.1:18781/v1/realtime"
LIMIT_SECONDS = 120
MAX_TURNS = 4
PROMPT = ("你是 Gemini 中文语音助手。用普通话回答，通常一两句。"
          "没有设备、车辆、位置、摄像头或联网工具权限，不能声称已执行操作或看到了环境。")


async def send(socket, event):
    await socket.send(json.dumps(event, ensure_ascii=False))


def check_audio(data):
    if not isinstance(data, str):
        raise ValueError("expected base64")
    pcm = base64.b64decode(data, validate=True)
    if not pcm or len(pcm) % 2:
        raise ValueError("expected PCM16")


def setup(event):
    if event.get("type") != "session.update":
        raise ValueError("expected session.update")
    session = event["session"]
    for direction in ("input", "output"):
        fmt = session["audio"][direction]["format"]
        if fmt.get("type") != "audio/pcm" or fmt.get("rate") != 24000:
            raise ValueError("only 24 kHz PCM16")
    # Never forward upstream instructions, context, credentials, or tool schemas.
    return {"setup": {
        "model": "models/" + MODEL,
        "generationConfig": {"responseModalities": ["AUDIO"]},
        "systemInstruction": {"parts": [{"text": PROMPT}]},
        "inputAudioTranscription": {},
        "outputAudioTranscription": {},
    }}


async def upload(client, google):
    async for raw in client:
        event = json.loads(raw)
        kind = event["type"]
        if kind == "input_audio_buffer.append":
            data = event["audio"]
            check_audio(data)
            # BidiGenerateContent resamples a correctly labelled PCM stream.
            await send(google, {"realtimeInput": {"audio": {
                "data": data, "mimeType": "audio/pcm;rate=24000"}}})
        elif kind == "input_audio_buffer.clear":
            # There is no local queue. Do not commit a new turn on echo reset.
            await send(client, {"type": "input_audio_buffer.cleared"})
        elif kind == "input_audio_buffer.commit":
            await send(google, {"realtimeInput": {"audioStreamEnd": True}})
        else:
            raise ValueError("unsupported event")


class Output:
    def __init__(self):
        self.active = False
        self.heard = ""
        self.turns = 0
        self.has_audio = False

    def events(self, msg):
        if any(k in msg for k in ("error", "toolCall", "goAway")):
            raise ValueError("upstream stopped")
        c = msg.get("serverContent", {})
        interrupted = c.get("interrupted", False)
        finished = c.get("turnComplete", False)
        self.heard += c.get("inputTranscription", {}).get("text", "")
        if len(self.heard) > 16000:
            raise ValueError("transcript too long")
        parts = c.get("modelTurn", {}).get("parts", [])
        text = c.get("outputTranscription", {}).get("text", "")
        if not interrupted and (parts or text) and not self.active:
            self.active = True
            yield {"type": "input_audio_buffer.speech_stopped"}
            yield {"type": "response.created"}
        if not interrupted:
            for part in parts:
                blob = part.get("inlineData")
                if not blob:
                    continue
                mime = blob.get("mimeType", "").lower().replace(" ", "")
                if mime not in ("audio/pcm", "audio/pcm;rate=24000"):
                    raise ValueError("unexpected response format")
                check_audio(blob["data"])
                self.has_audio = True
                yield {"type": "response.output_audio.delta", "delta": blob["data"]}
            if text:
                yield {"type": "response.output_audio_transcript.delta", "delta": text}
        if finished or interrupted:
            if self.heard.strip():
                yield {"type": "conversation.item.input_audio_transcription.completed",
                       "transcript": self.heard.strip()}
            if self.active:
                if self.has_audio:
                    yield {"type": "response.output_audio.done"}
                yield {"type": "response.done",
                       "response": {"status": "cancelled" if interrupted else "completed"}}
            if self.active or self.heard:
                self.turns += 1
            self.heard = ""
            self.has_audio = self.active = False


async def download(client, google):
    output = Output()
    async for raw in google:
        for event in output.events(json.loads(raw)):
            await send(client, event)
        if output.turns >= MAX_TURNS:
            # Allow playback to finish while preventing additional billed input.
            await google.close()
            await client.close(1000, "short session limit")
            return


async def exchange(client, google, config):
    await send(google, config)
    initial = json.loads(await asyncio.wait_for(google.recv(), 8))
    if "setupComplete" not in initial:
        raise ValueError("setup failed")
    await send(client, {"type": "session.updated", "session": {"type": "realtime", "model": MODEL}})
    tasks = [asyncio.create_task(f(client, google)) for f in (upload, download)]
    try:
        done, _ = await asyncio.wait(tasks, return_when=asyncio.FIRST_COMPLETED)
        for task in done:
            task.result()
    finally:
        for task in tasks:
            task.cancel()
        await asyncio.gather(*tasks, return_exceptions=True)


def handler(token, upstream):
    async def handle(client):
        try:
            auth = client.request.headers.get_all("Authorization")
            if (urlsplit(client.request.path).path != "/v1/realtime"
                    or len(auth) != 1 or not hmac.compare_digest(
                        auth[0].encode(), ("Bearer " + token).encode())):
                await client.close(1008, "unauthorized")
                return
            await send(client, {"type": "session.created", "session": {"type": "realtime"}})
            config = setup(json.loads(await asyncio.wait_for(client.recv(), 8)))
            async with upstream() as google:
                await asyncio.wait_for(exchange(client, google, config), LIMIT_SECONDS)
        except ConnectionClosed:
            await client.close(1011, "connection ended")
        except asyncio.TimeoutError:
            await client.close(1000, "time limit")
        except Exception as exc:
            # Avoid logging client data, server bodies, credentials, or URLs.
            print("会话中止", type(exc).__name__, flush=True)
            await client.close(1011, "invalid input or upstream failure")
    return handle


def local_server(token, upstream, port=18781):
    return serve(handler(token, upstream), "127.0.0.1", port, origins=[None],
                 max_size=1024 * 1024, compression=None, close_timeout=2)


def google_connection(key):
    return connect(GOOGLE, additional_headers={"x-goog-api-key": key},
                   open_timeout=8, close_timeout=2, max_size=8 * 1024 * 1024)


async def main():
    token = os.environ.get("BRIDGE_TOKEN", "").strip()
    key = os.environ.get("GEMINI_API_KEY", "").strip()
    if not key or len(token) < 24 or token == key or not token.isascii():
        raise SystemExit("需要 GEMINI_API_KEY 和独立的本机 BRIDGE_TOKEN（至少 24 个 ASCII 字符）。")

    async with local_server(token, lambda: google_connection(key)):
        print("仅限本机语音测试", LOCAL, flush=True)
        await asyncio.Future()


if __name__ == "__main__":
    try:
        asyncio.run(main())
    except KeyboardInterrupt:
        pass
