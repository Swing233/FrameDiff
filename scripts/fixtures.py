#!/usr/bin/env python3
"""Create deterministic 24 fps H.264 picture-review fixtures using Pillow and ffmpeg."""
import argparse
import math
import random
import subprocess
from pathlib import Path

from PIL import Image, ImageDraw, ImageFont

W, H, FPS, COUNT = 640, 360, 24, 168
FONT_DIR = Path("/System/Library/Fonts/Supplemental")


def font(name, size):
    return ImageFont.truetype(str(FONT_DIR / name), size)


TITLE = font("Arial Bold.ttf", 44)
LABEL = font("Arial Bold.ttf", 19)
SMALL = font("Arial.ttf", 13)
PALETTES = [
    ((17, 28, 48), (40, 64, 125), (101, 229, 233)),
    ((27, 21, 50), (85, 47, 137), (214, 164, 255)),
    ((13, 45, 46), (37, 89, 76), (172, 235, 165)),
    ((53, 24, 39), (129, 49, 63), (255, 182, 147)),
]


def shot(index, revised=False, flash=False, slate=False):
    scene = 3 if slate else index // 42
    dark, light, accent = PALETTES[scene]
    frame = Image.new("RGB", (W, H), dark)
    d = ImageDraw.Draw(frame)
    for y in range(H):
        mix = y / H
        d.line((0, y, W, y), fill=tuple(round(a * (1 - mix) + b * mix) for a, b in zip(dark, light)))
    for x in range(25, W - 16, 26):
        d.line((x, 22, x, H - 22), fill=tuple(min(255, c + 12) for c in light))
    rng = random.Random(24 + scene)
    for _ in range(85):
        x, y = rng.randrange(22, W - 22), rng.randrange(25, H - 25)
        d.ellipse((x, y, x + 2, y + 2), fill=tuple((a + b) // 2 for a, b in zip(light, accent)))
    mid = (420 + 55 * math.sin(index * 0.103), 172 + 60 * math.sin(index * 0.187))
    for radius in (30, 48, 69, 89, 107):
        d.ellipse((mid[0] - radius, mid[1] - radius, mid[0] + radius, mid[1] + radius), outline=accent, width=2)
    d.line((mid[0] - 110, mid[1], mid[0] + 110, mid[1]), fill=accent, width=1)
    d.line((mid[0], mid[1] - 105, mid[0], mid[1] + 105), fill=accent, width=1)
    d.rounded_rectangle((28, 104, 252, 258), radius=15, fill=dark, outline=accent, width=2)
    d.text((46, 123), "LEADER" if slate else "ORBIT STUDIES", fill=accent, font=SMALL)
    d.text((43, 145), f"{scene + 1:02d}", fill=(241, 242, 246), font=TITLE)
    d.text((46, 217), "Sector Delta" if revised else "Sector Alpha", fill=(237, 238, 243), font=LABEL)
    d.text((32, 29), "FRAMEDIFF / VALIDATION", fill=(219, 225, 240), font=SMALL)
    d.line((28, 318, W - 28, 318), fill=accent, width=1)
    d.text((32, 328), f"{index:04d}   /   24 FPS", fill=(219, 225, 240), font=SMALL)
    if flash:
        d.rectangle((466, 46, 534, 103), fill=(253, 250, 241))
    return frame


def scope_shot(index, lower_graphic=False):
    frame = shot(index, flash=index == 117)
    d = ImageDraw.Draw(frame)
    d.rectangle((0, 332, W, H), fill=(10, 10, 16))
    d.text((198, 337), "SUBTITLE REVIEW BAND", fill="white", font=SMALL)
    if lower_graphic and index == 90:
        d.rectangle((44, 294, 182, 306), fill=(249, 248, 240))
    return frame


def two_frame_flash(index):
    frame = shot(index)
    if 117 <= index <= 118:
        colors = [(253, 250, 241), (253, 221, 124)]
        ImageDraw.Draw(frame).rectangle((438, 24, 568, 133), fill=colors[index - 117])
    return frame


def repeated_flashes():
    normal = shot(20)
    flash = two_frame_flash(117)
    # The first three span exactly five seconds, with a fourth in an overlapping window.
    flashes = {12, 72, 132, 180, 300, 370, 500}
    return (flash if index in flashes else normal for index in range(528))


def encode(target, frames, crf=16):
    args = ["ffmpeg", "-hide_banner", "-loglevel", "error", "-y", "-f", "rawvideo",
            "-pixel_format", "rgb24", "-video_size", f"{W}x{H}", "-framerate", str(FPS),
            "-i", "-", "-an", "-c:v", "libx264", "-preset", "fast", "-crf", str(crf),
            "-pix_fmt", "yuv420p", "-colorspace", "bt709", "-color_trc", "bt709",
            "-color_primaries", "bt709", "-movflags", "+faststart", str(target)]
    with subprocess.Popen(args, stdin=subprocess.PIPE) as process:
        with process.stdin as stream:
            for frame in frames:
                stream.write(frame.tobytes())
        if process.wait():
            raise RuntimeError(f"ffmpeg failed while writing {target}")


def attach_audio(source, output, expression):
    subprocess.run(["ffmpeg", "-hide_banner", "-loglevel", "error", "-y", "-i", str(source),
                    "-f", "lavfi", "-i", f"aevalsrc={expression}:s=48000",
                    "-map", "0:v:0", "-map", "1:a:0", "-c:v", "copy",
                    "-c:a", "aac", "-b:a", "160k", "-shortest", str(output)], check=True)


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("directory", type=Path)
    destination = parser.parse_args().directory
    destination.mkdir(parents=True, exist_ok=True)
    a = destination / "A-reference.mp4"
    encode(a, (shot(i) for i in range(COUNT)))
    subprocess.run(["ffmpeg", "-hide_banner", "-loglevel", "error", "-y", "-i", str(a),
                    "-an", "-c:v", "libx264", "-preset", "fast", "-crf", "25",
                    str(destination / "B-reencode.mp4")], check=True)
    encode(destination / "B-head-added.mp4",
           (shot(i, slate=i < 0) for i in range(-31, COUNT)))
    encode(destination / "B-head-removed.mp4", (shot(i) for i in range(23, COUNT)))
    encode(destination / "B-text.mp4", (shot(i, revised=71 <= i < 93) for i in range(COUNT)))
    encode(destination / "B-flash.mp4", (shot(i, flash=i == 117) for i in range(COUNT)))
    encode(destination / "B-flash-two.mp4", (two_frame_flash(i) for i in range(COUNT)))
    encode(destination / "B-flash-repeated.mp4", repeated_flashes())
    composite = [*range(-31, 63), *range(75, COUNT)]
    encode(destination / "B-combined.mp4",
           (shot(i, revised=90 <= i < 103, flash=i == 122, slate=i < 0) for i in composite))

    encode(destination / "A-scope.mp4",
           (shot(i, slate=True) if i < 0 else shot(i) if i < COUNT else Image.new("RGB", (W, H))
            for i in range(-1, COUNT + 25)))
    encode(destination / "B-scope.mp4",
           (scope_shot(i) if i < COUNT else Image.new("RGB", (W, H)) for i in range(COUNT + 1)))
    encode(destination / "B-lower-graphic.mp4",
           (scope_shot(i, lower_graphic=True) if i < COUNT else Image.new("RGB", (W, H))
            for i in range(COUNT + 1)))

    attach_audio(a, destination / "A-audio.mp4", "0.18*sin(2*PI*440*t)")
    attach_audio(a, destination / "B-audio.mp4",
                 r"if(between(t\,2\,3)\,0.02\,if(between(t\,6\,6.5)\,0\,0.18))"
                 r"*sin(2*PI*if(between(t\,4\,5)\,2200\,440)*t)")


if __name__ == "__main__":
    main()
