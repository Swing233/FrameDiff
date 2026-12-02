#!/usr/bin/env python3
"""Run the application analyzer end to end against the generated fixtures."""
import argparse
import json
import shutil
import subprocess
import tempfile
import time
from pathlib import Path


EXPECTED = {
    "reencode": [],
    "head-added": [("added", 0, 31, None, 0)],
    "head-removed": [("removed", 0, 23, 0, None)],
    "text": [("visual", 71, 93, 71, 71)],
    "flash": [("visual", 117, 118, 117, 117)],
    "combined": [
        ("added", 0, 31, None, 0),
        ("removed", 94, 106, 63, None),
        ("visual", 121, 134, 90, 109),
        ("visual", 153, 154, 122, 141),
    ],
}


def run(executable, a, b, *args):
    return subprocess.check_output([executable, a, b, *args], text=True).strip()


def spans(result):
    return [tuple(span[key] for key in ("kind", "first", "end", "a", "b"))
            for span in result["changes"]]


def check_cells(span, x_bounds, y_bounds):
    points = [(cell % 64, cell // 64) for cell in span["cells"]]
    assert points
    assert all(x_bounds[0] <= x <= x_bounds[1] and y_bounds[0] <= y <= y_bounds[1]
               for x, y in points), points


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("executable", type=Path)
    parser.add_argument("fixtures", type=Path)
    args = parser.parse_args()
    executable = args.executable.resolve()
    fixtures = args.fixtures.resolve()
    reference = fixtures / "A-reference.mp4"
    for variant, expected in EXPECTED.items():
        started = time.monotonic()
        result = json.loads(run(executable, reference, fixtures / f"B-{variant}.mp4"))
        assert spans(result) == expected, (variant, spans(result), expected)
        if variant in ("text", "combined"):
            check_cells(result["changes"][-2 if variant == "combined" else 0], (3, 20), (20, 25))
        if variant in ("flash", "combined"):
            check_cells(result["changes"][-1], (45, 55), (3, 12))
        print(f"PASS {variant:12} {time.monotonic() - started:.2f}s {expected}")

    with tempfile.TemporaryDirectory(prefix="framediff-scope-") as temp:
        a = fixtures / "A-scope.mp4"
        b = fixtures / "B-scope.mp4"
        full = json.loads(run(executable, a, b, temp))
        assert full["blackTailFrames"] == 24, full["blackTailFrames"]
        full_spans = spans(full)
        assert full_spans[:2] == [
            ("removed", 0, 1, 0, None),
            ("visual", 1, 169, 1, 0),
        ], full_spans
        tail = full_spans[2:]
        assert sum(end - start for kind, start, end, _, _ in tail
                   if kind == "removed" and start >= 169) == 24, tail
        assert all(kind == "removed" for kind, *_ in tail), tail
        picture = json.loads(run(executable, a, b, temp, "--ignore-bottom=15", "--ignore-black-tail"))
        assert picture["cached"]
        assert spans(picture) == [("removed", 0, 1, 0, None), ("visual", 118, 119, 118, 117)], spans(picture)
        check_cells(picture["changes"][-1], (45, 55), (3, 12))
        picture_track = json.loads(run(executable, a, b, temp, "--track=picture", "--ignore-black-tail"))
        assert spans(picture_track) == spans(picture), spans(picture_track)
        subtitles = json.loads(run(executable, a, b, temp, "--track=subtitles"))
        assert spans(subtitles) == [("subtitle", 1, 169, 1, 0)], spans(subtitles)
        check_cells(subtitles["changes"][0], (0, 63), (31, 35))
        masked = json.loads(run(executable, a, b, temp, "--track=picture", "--ignore-black-tail",
                                "--ignore-rect=0.69,0.07,0.22,0.28"))
        assert spans(masked) == [("removed", 0, 1, 0, None)], spans(masked)
        sub_masked = json.loads(run(executable, a, b, temp, "--track=subtitles",
                                    "--ignore-rect=0,0.82,0.51,0.18", "--ignore-rect=0.50,0.82,0.50,0.18"))
        assert not spans(sub_masked), spans(sub_masked)
        assert all(item["cached"] for item in (picture_track, subtitles, masked, sub_masked))
    print("PASS one-frame head edit, subtitle mask, isolated flash, 24 black tail frames, independent tracks and multiple masks")

    with tempfile.TemporaryDirectory(prefix="framediff-subtitle-zone-") as temp:
        a = fixtures / "A-scope.mp4"
        b = fixtures / "B-lower-graphic.mp4"
        picture = json.loads(run(executable, a, b, temp, "--track=picture", "--ignore-black-tail"))
        assert spans(picture) == [
            ("removed", 0, 1, 0, None), ("visual", 91, 92, 91, 90), ("visual", 118, 119, 118, 117)
        ], spans(picture)
        check_cells(picture["changes"][1], (3, 20), (28, 30))
        expanded = json.loads(run(executable, a, b, temp, "--track=picture", "--ignore-black-tail", "--subtitle-bottom=20"))
        assert expanded["cached"]
        assert spans(expanded) == [("removed", 0, 1, 0, None), ("visual", 118, 119, 118, 117)], spans(expanded)
    print("PASS lower graphic stays in the picture track at 13%, with instant subtitle range adjustment")

    for movie, expected, preview_ranges in [
        ("A-reference.mp4", [], []),
        ("B-head-added.mp4", [], []),
        ("A-scope.mp4", [("opening", [1])], [(0, 2 + 1 / 24)]),
        ("B-flash.mp4", [("flash", [118])], [(117 / 24 - 2, 118 / 24 + 2)]),
        ("B-flash-two.mp4", [("flash", [118, 119])], [(117 / 24 - 2, 119 / 24 + 2)]),
        ("B-flash-repeated.mp4", [("flash", [301]), ("flash", [371]), ("flash", [501])],
         [(300 / 24 - 2, 301 / 24 + 2), (370 / 24 - 2, 371 / 24 + 2), (500 / 24 - 2, 528 / 24)]),
        ("B-combined.mp4", [("flash", [142])], [(141 / 24 - 2, 187 / 24)]),
    ]:
        candidates = json.loads(run(executable, "--detect-flashes", fixtures / movie, "--preview"))
        actual = [(item["kind"], [frame["number"] for frame in item["frames"]]) for item in candidates]
        assert actual == expected, (movie, actual, expected)
        for item, (start, end) in zip(candidates, preview_ranges):
            assert abs(item["previewStart"] - start) < 1e-6, item
            assert abs(item["previewEnd"] - end) < 1e-6, item
            for frame in item["frames"]:
                assert abs(frame["time"] - (frame["number"] - 1) / 24) < 1e-6, frame
    print("PASS independent detection, 5s repeat suppression, candidate and neighboring frames, clamped playback ranges")

    original_audio, revised_audio = fixtures / "A-audio.mp4", fixtures / "B-audio.mp4"
    audio = json.loads(run(executable, original_audio, revised_audio, "--track=audio"))
    assert audio["audioStatus"] == "analyzed"
    assert spans(audio) == [
        ("audio", 48, 72, 48, 48), ("audio", 96, 120, 96, 96), ("audio", 144, 156, 144, 144)
    ], spans(audio)
    assert not spans(json.loads(run(executable, original_audio, original_audio, "--track=audio")))
    assert json.loads(run(executable, reference, reference, "--track=audio"))["audioStatus"] == "noAudio"
    print("PASS audio level, frequency, quiet segment, identical audio and missing audio")

    with tempfile.TemporaryDirectory(prefix="framediff-test-") as temp:
        tmp = Path(temp)
        source = tmp / "editable.mp4"
        cache = tmp / "cache"
        shutil.copy2(fixtures / "B-combined.mp4", source)
        assert run(executable, reference, source, cache, "--cancel") == "cancelled"
        assert not list(cache.glob("*.plist"))
        first = json.loads(run(executable, reference, source, cache))
        second = json.loads(run(executable, reference, source, cache))
        assert first.pop("cached") is False and second.pop("cached") is True
        assert first == second
        shutil.copy2(fixtures / "B-flash.mp4", source)
        changed = json.loads(run(executable, reference, source, cache))
        assert changed["cached"] is False and spans(changed) == EXPECTED["flash"]
    print("PASS mid-analysis cancellation, cache hit and source replacement")


if __name__ == "__main__":
    main()
