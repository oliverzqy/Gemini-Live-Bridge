"""Tests use synthetic PCM and two loopback sockets only."""
import asyncio
import base64
import json
from pathlib import Path
import tempfile
import unittest
from unittest.mock import patch

from websockets.asyncio.client import connect
from websockets.asyncio.server import serve
from websockets.exceptions import ConnectionClosed

import bridge as b
from wav_check import one_turn, session, read_wav, save_wav, standalone

PCM = b'\x19\x00\xe7\xff' * 240
AUDIO = base64.b64encode(PCM).decode()
TOKEN = "synthetic-token-1234567890"
HEADERS = {"Authorization": "Bearer " + TOKEN}


def voice():
    part = {"inlineData": {"data": AUDIO, "mimeType": "audio/pcm;rate=24000"}}
    return {"serverContent": {"modelTurn": {"parts": [part]},
                              "outputTranscription": {"text": "收到"}}}


class Offline(unittest.IsolatedAsyncioTestCase):
    async def asyncSetUp(self):
        self.received = []
        self.mock_vad = False
        self.mock = await serve(self.google, "127.0.0.1", 0)
        mock_port = self.mock.sockets[0].getsockname()[1]
        self.upstream = lambda: connect(f"ws://127.0.0.1:{mock_port}", proxy=None, close_timeout=1)
        self.proxy = await b.local_server(TOKEN, self.upstream, 0)
        port = self.proxy.sockets[0].getsockname()[1]
        self.url = f"ws://127.0.0.1:{port}/v1/realtime?model=local"

    async def asyncTearDown(self):
        for server in (self.proxy, self.mock):
            server.close()
            await server.wait_closed()

    async def google(self, ws):
        self.received.append(json.loads(await ws.recv()))
        await b.send(ws, {"setupComplete": {}})
        async for raw in ws:
            data = json.loads(raw)
            self.received.append(data)
            if self.mock_vad or data["realtimeInput"].get("audioStreamEnd"):
                await b.send(ws, {"serverContent": {"inputTranscription": {"text": "你好"}}})
                await b.send(ws, voice())
                await b.send(ws, {"serverContent": {"turnComplete": True}})

    async def test_continuous_audio_without_commit(self):
        self.mock_vad = True
        async with connect(self.url, additional_headers=HEADERS, proxy=None) as ws:
            await ws.recv()
            await b.send(ws, session())
            await ws.recv()
            for _ in range(2):
                await b.send(ws, {"type": "input_audio_buffer.append", "audio": AUDIO})
                while True:
                    event = json.loads(await asyncio.wait_for(ws.recv(), 2))
                    if event["type"] == "response.done":
                        break
                await b.send(ws, {"type": "input_audio_buffer.clear"})
                self.assertEqual(json.loads(await ws.recv())["type"], "input_audio_buffer.cleared")
            self.assertEqual(len(self.received), 3)
            self.assertNotIn("audioStreamEnd", str(self.received))

    async def test_session_timeout(self):
        with patch.object(b, "LIMIT_SECONDS", .15):
            async with connect(self.url, additional_headers=HEADERS, proxy=None) as ws:
                await ws.recv()
                await b.send(ws, session())
                await ws.recv()
                await asyncio.wait_for(ws.wait_closed(), 2)
                self.assertEqual(ws.close_reason, "time limit")

    async def test_one_shot(self):
        self.assertEqual(await standalone(PCM, self.upstream), PCM)

    async def test_file_round_trip(self):
        with tempfile.TemporaryDirectory() as directory:
            path = Path(directory) / "demo.wav"
            save_wav(path, PCM)
            response = await asyncio.wait_for(one_turn(self.url, TOKEN, read_wav(path)), 3)
            self.assertEqual(PCM, response)
            self.assertEqual(self.received[1]["realtimeInput"]["audio"],
                             {"mimeType": "audio/pcm;rate=24000", "data": AUDIO})
            self.assertEqual(self.received[0]["setup"]["model"], "models/gemini-live-1")
            with self.assertRaises(FileExistsError):
                save_wav(path, response)

    async def test_multiturn_privacy_and_limit(self):
        async with connect(self.url, additional_headers=HEADERS, proxy=None) as ws:
            self.assertEqual(json.loads(await ws.recv())["type"], "session.created")
            config = session()
            config["session"].update(instructions="private", tools=[{"name": "private_tool"}])
            await b.send(ws, config)
            self.assertEqual(json.loads(await ws.recv())["type"], "session.updated")
            for _ in range(b.MAX_TURNS):
                await b.send(ws, {"type": "input_audio_buffer.append", "audio": AUDIO})
                await b.send(ws, {"type": "input_audio_buffer.commit"})
                events = []
                while not events or events[-1]["type"] != "response.done":
                    events.append(json.loads(await asyncio.wait_for(ws.recv(), 2)))
                self.assertEqual([e["type"] for e in events], [
                    "input_audio_buffer.speech_stopped", "response.created",
                    "response.output_audio.delta", "response.output_audio_transcript.delta",
                    "conversation.item.input_audio_transcription.completed",
                    "response.output_audio.done", "response.done"])
                self.assertEqual(events[4]["transcript"], "你好")
            await asyncio.wait_for(ws.wait_closed(), 3)
            self.assertEqual(ws.close_code, 1000)
            self.assertNotIn("private", str(self.received))
            self.assertNotIn(TOKEN, str(self.received))

    async def test_wrong_local_token(self):
        async with connect(self.url, proxy=None) as ws:
            with self.assertRaises(ConnectionClosed):
                await ws.recv()
            self.assertEqual(ws.close_code, 1008)
            self.assertFalse(self.received)

    async def test_client_disconnect(self):
        async with connect(self.url, additional_headers=HEADERS, proxy=None) as ws:
            await ws.recv()
            await b.send(ws, session())
            await ws.recv()
        for _ in range(100):
            if not self.mock.connections:
                break
            await asyncio.sleep(.01)
        self.assertFalse(self.mock.connections)

    def test_interruption(self):
        output = b.Output()
        list(output.events(voice()))
        cancelled = list(output.events({"serverContent": {"interrupted": True}}))
        self.assertEqual(cancelled[-1]["response"]["status"], "cancelled")
        self.assertEqual(list(output.events({"serverContent": {"turnComplete": True}})), [])
        self.assertEqual(output.turns, 1)
        self.assertEqual(list(output.events(voice()))[1]["type"], "response.created")

    def test_reject_unsafe_or_corrupt(self):
        config = session()
        config["session"]["audio"]["input"]["format"]["rate"] = 48000
        with self.assertRaises(ValueError):
            b.setup(config)
        for payload in ("", "==!", "AA=="):
            with self.assertRaises(ValueError):
                b.check_audio(payload)
        with self.assertRaises(ValueError):
            list(b.Output().events({"toolCall": {}}))


if __name__ == "__main__":
    unittest.main()
