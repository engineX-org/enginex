#!/usr/bin/env python3
"""Writes the OGG and MP3 test files in src/testdata/audio/: one second of a 440 Hz sine, mono, at 22.05 kHz and 48 kHz.

Needs oggenc and lame on the path: nix shell nixpkgs#vorbis-tools nixpkgs#lame -c python3 tools/make_audio_fixtures.py
The files are generated from the sine, so they are CC0.
"""
import math
import pathlib
import struct
import subprocess
import tempfile
import wave

out = pathlib.Path(__file__).resolve().parent.parent / "src" / "testdata" / "audio"
out.mkdir(parents=True, exist_ok=True)

for rate in (22050, 48000):
    pcm = b"".join(struct.pack("<h", int(16000 * math.sin(2 * math.pi * 440 * i / rate))) for i in range(rate))
    with tempfile.TemporaryDirectory() as tmp:
        src = pathlib.Path(tmp) / "tone.wav"
        with wave.open(str(src), "wb") as w:
            w.setnchannels(1)
            w.setsampwidth(2)
            w.setframerate(rate)
            w.writeframes(pcm)
        subprocess.run(["oggenc", "-q", "2", "-Q", "-o", str(out / f"tone_{rate}.ogg"), str(src)], check=True)
        subprocess.run(["lame", "--quiet", "-b", "64", "-m", "m", str(src), str(out / f"tone_{rate}.mp3")], check=True)
