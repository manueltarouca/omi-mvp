"""
Simple MVP backend for Omi transcription.
Receives Opus audio via WebSocket, decodes to PCM, streams to Deepgram.

Usage:
    pip install fastapi uvicorn websockets deepgram-sdk opuslib
    DEEPGRAM_API_KEY=xxx uvicorn main:app --reload --host 0.0.0.0 --port 8000
"""

import asyncio
import json
import os
from typing import Optional

import opuslib
from fastapi import FastAPI, WebSocket, WebSocketDisconnect
from fastapi.middleware.cors import CORSMiddleware

app = FastAPI(title="Omi MVP Backend")

app.add_middleware(
    CORSMiddleware,
    allow_origins=["*"],
    allow_methods=["*"],
    allow_headers=["*"],
)

DEEPGRAM_API_KEY = os.getenv("DEEPGRAM_API_KEY", "")
SAMPLE_RATE = 16000


class OpusDecoder:
    def __init__(self, sample_rate: int = 16000, channels: int = 1):
        self.decoder = opuslib.Decoder(sample_rate, channels)
        self.frame_size = 160  # 10ms at 16kHz

    def decode(self, opus_data: bytes) -> bytes:
        try:
            pcm = self.decoder.decode(opus_data, self.frame_size)
            return pcm
        except Exception as e:
            print(f"[Opus] Decode error: {e}")
            return b""


@app.get("/")
async def root():
    return {"status": "ok", "message": "Omi MVP Backend"}


@app.websocket("/listen")
async def listen_websocket(
    websocket: WebSocket,
    language: str = "en",
    sample_rate: int = 16000,
    codec: str = "opus",
):
    """
    WebSocket endpoint for audio streaming.
    Receives raw audio bytes, decodes if Opus, streams to Deepgram.
    """
    await websocket.accept()
    print(f"[WS] Client connected: language={language}, sample_rate={sample_rate}, codec={codec}")

    decoder = OpusDecoder(sample_rate=sample_rate) if codec == "opus" else None
    deepgram_ws: Optional[asyncio.Task] = None
    deepgram_queue: asyncio.Queue = asyncio.Queue()

    async def stream_to_deepgram():
        """Connect to Deepgram and stream audio."""
        import websockets

        uri = (
            f"wss://api.deepgram.com/v1/listen"
            f"?model=nova-2"
            f"&language={language}"
            f"&sample_rate={sample_rate}"
            f"&encoding=linear16"
            f"&channels=1"
            f"&punctuate=true"
        )

        try:
            async with websockets.connect(
                uri,
                extra_headers={"Authorization": f"Token {DEEPGRAM_API_KEY}"},
            ) as dg_ws:
                print("[Deepgram] Connected")

                async def send_audio():
                    while True:
                        pcm_data = await deepgram_queue.get()
                        if pcm_data is None:
                            break
                        await dg_ws.send(pcm_data)

                async def receive_transcripts():
                    async for message in dg_ws:
                        data = json.loads(message)
                        if data.get("type") == "Results":
                            channel = data.get("channel", {})
                            alternatives = channel.get("alternatives", [])
                            if alternatives:
                                transcript = alternatives[0].get("transcript", "")
                                is_final = data.get("is_final", False)
                                if transcript:
                                    print(f"[Transcript] {'FINAL' if is_final else 'interim'}: {transcript}")
                                    # Send back to client
                                    await websocket.send_json({
                                        "type": "transcript",
                                        "text": transcript,
                                        "is_final": is_final,
                                    })

                await asyncio.gather(send_audio(), receive_transcripts())

        except Exception as e:
            print(f"[Deepgram] Error: {e}")

    # Start Deepgram streaming task
    if DEEPGRAM_API_KEY:
        deepgram_ws = asyncio.create_task(stream_to_deepgram())
    else:
        print("[Warning] DEEPGRAM_API_KEY not set - transcription disabled")

    try:
        while True:
            # Receive audio bytes from client
            data = await websocket.receive_bytes()

            if len(data) <= 3:
                continue

            # Strip 3-byte Omi header
            audio_data = data[3:]

            # Decode Opus to PCM if needed
            if decoder:
                pcm_data = decoder.decode(audio_data)
            else:
                pcm_data = audio_data

            if pcm_data and DEEPGRAM_API_KEY:
                await deepgram_queue.put(pcm_data)

    except WebSocketDisconnect:
        print("[WS] Client disconnected")
    except Exception as e:
        print(f"[WS] Error: {e}")
    finally:
        # Signal Deepgram task to stop
        await deepgram_queue.put(None)
        if deepgram_ws:
            deepgram_ws.cancel()


if __name__ == "__main__":
    import uvicorn
    uvicorn.run(app, host="0.0.0.0", port=8000)
