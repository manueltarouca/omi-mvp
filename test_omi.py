#!/usr/bin/env python3
"""
Test script to verify Omi device connection and audio streaming.

Usage with uv:
    cd ~/Code/projects/flutter/test_app
    uv run test_omi.py                    # Scan for devices
    uv run test_omi.py XX:XX:XX:XX:XX:XX  # Connect to device
"""
# /// script
# requires-python = ">=3.10"
# dependencies = [
#     "bleak>=0.21.0",
#     "opuslib>=3.0.1",
#     "deepgram-sdk>=3.0.0",
# ]
# ///

import asyncio
import os
import sys
from typing import Callable, Any, Union

from bleak import BleakScanner, BleakClient
from opuslib import Decoder


OMI_CHAR_UUID = "19B10001-E8F2-537E-4F6C-D104768A1214"
DEEPGRAM_API_KEY = os.getenv("DEEPGRAM_API_KEY", "")


class OmiOpusDecoder:
    """Opus audio decoder for Omi device audio packets."""

    def __init__(self) -> None:
        self.decoder = Decoder(16000, 1)  # 16kHz mono

    def decode_packet(self, data: Union[bytes, bytearray]) -> bytes:
        if len(data) <= 3:
            return b""

        # Remove 3-byte header
        clean_data = bytes(data[3:])

        try:
            pcm: bytes = self.decoder.decode(clean_data, 960, decode_fec=False)
            return pcm
        except Exception as e:
            print(f"Opus decode error: {e}")
            return b""


async def scan_devices() -> None:
    """Scan for and print all nearby Bluetooth devices."""
    print("Scanning for Bluetooth devices...")
    devices = await BleakScanner.discover(timeout=5.0)
    print(f"\nFound {len(devices)} devices:\n")
    for i, d in enumerate(devices):
        name = d.name or "Unknown"
        print(f"  {i}. {name} [{d.address}]")
    print("\nLook for 'Omi' or 'Friend' device and use its address.")


async def listen_to_omi(
    mac_address: str,
    char_uuid: str,
    data_handler: Callable[[Any, bytes], None],
) -> None:
    """Connect to Omi device and listen for audio data."""
    print(f"Connecting to {mac_address}...")
    async with BleakClient(mac_address) as client:
        print(f"Connected!")
        print(f"Subscribing to audio characteristic: {char_uuid}")
        await client.start_notify(char_uuid, data_handler)
        print("Listening for audio... Press Ctrl+C to stop\n")
        await asyncio.sleep(99999)


async def transcribe_with_deepgram(audio_queue: asyncio.Queue) -> None:
    """Stream audio to Deepgram for transcription."""
    import websockets
    import json

    uri = (
        "wss://api.deepgram.com/v1/listen"
        "?model=nova-2"
        "&language=en"
        "&sample_rate=16000"
        "&encoding=linear16"
        "&channels=1"
        "&punctuate=true"
    )

    async with websockets.connect(
        uri,
        additional_headers={"Authorization": f"Token {DEEPGRAM_API_KEY}"},
    ) as ws:
        print("[Deepgram] Connected\n")

        async def send_audio():
            while True:
                pcm_data = await audio_queue.get()
                if pcm_data:
                    await ws.send(pcm_data)

        async def receive_transcripts():
            async for message in ws:
                data = json.loads(message)
                if data.get("type") == "Results":
                    channel = data.get("channel", {})
                    alternatives = channel.get("alternatives", [])
                    if alternatives:
                        transcript = alternatives[0].get("transcript", "")
                        is_final = data.get("is_final", False)
                        if transcript:
                            marker = ">>>" if is_final else "..."
                            print(f"{marker} {transcript}")

        await asyncio.gather(send_audio(), receive_transcripts())


async def main(omi_mac: str) -> None:
    audio_queue: asyncio.Queue = asyncio.Queue()
    decoder = OmiOpusDecoder()
    packet_count = 0

    def handle_audio(sender: Any, data: bytes) -> None:
        nonlocal packet_count
        packet_count += 1

        # Debug first few packets
        if packet_count <= 3:
            print(f"[Packet {packet_count}] {len(data)} bytes, header: {data[:3].hex()}")

        pcm_data = decoder.decode_packet(data)
        if pcm_data:
            if packet_count <= 3:
                print(f"  -> Decoded to {len(pcm_data)} bytes PCM")
            audio_queue.put_nowait(pcm_data)

        # Progress indicator
        if packet_count % 100 == 0:
            print(f"[{packet_count} packets received]")

    tasks = [listen_to_omi(omi_mac, OMI_CHAR_UUID, handle_audio)]

    if DEEPGRAM_API_KEY:
        print(f"Deepgram API key found - transcription enabled")
        tasks.append(transcribe_with_deepgram(audio_queue))
    else:
        print("No DEEPGRAM_API_KEY - audio capture only (no transcription)")

    print("-" * 50)
    await asyncio.gather(*tasks)


if __name__ == "__main__":
    if len(sys.argv) < 2:
        # No MAC provided - scan for devices
        asyncio.run(scan_devices())
    else:
        omi_mac = sys.argv[1]
        try:
            asyncio.run(main(omi_mac))
        except KeyboardInterrupt:
            print("\nStopped")
