"""Generate the app's original menu sounds before signing. Standard library only."""
import math
import random
import re
import struct
import sys
import wave
from pathlib import Path

RATE = 44100
SOURCE = Path(__file__).parent / "overlay/src/MeloNX/MeloNX/UI/Main/GamesList/ConsoleHome/ConsoleSounds.swift"
TAU = 2 * math.pi


def pluck(start, ms, hz, level, bend=0, shine=0.2):
    """A pitched, damped membrane. Bend falls away at the start of the note."""
    def voice(t, u):
        phase = TAU * hz * (t + .62 * bend * .012 * (1 - math.exp(-t / .012)))
        body = math.sin(phase + shine * math.exp(-8*u) * math.sin(phase * 2.01))
        overtone = math.sin(phase * 2.71) + .44 * math.sin(phase * 4.15)
        # Keep a low, slightly inharmonic after-ring on the longer gestures.
        if ms > 100:
            body = .76 * body + .21 * math.sin(phase * .501) + .11 * math.sin(phase * 1.504)
            body += .12 * math.sin(phase * 2.017) * math.exp(-3*u)
        return math.exp(-4.1*u) * (body + shine * .65 * math.exp(-9*u) * overtone)
    return start, ms, level, voice


def brush(start, ms, hz, level, rise=0):
    """A small band of moving noise for key contact and sliding panels."""
    noise = random.Random(1103 + start + ms + hz)
    low = band = 0.0

    def voice(t, u):
        nonlocal low, band
        cutoff = 2 * math.sin(math.pi * hz * (1 + rise*u) / RATE)
        low += cutoff * band
        band += cutoff * (noise.uniform(-1, 1) - low - .65 * band)
        return band * math.exp(-4*u) * min(1, t / (.009 if ms > 50 else .001))
    return start, ms, level, voice


def key(hz, gain=1):
    # A short, soft contact with two small resonances. No sustained chord.
    return [brush(0, 38, 1720, .115*gain), brush(3, 58, 940, .12*gain),
            pluck(1, 60, hz, .095*gain, .52, .27),
            pluck(2, 36, hz*1.72, .049*gain, .1, .3)]


def glide(up):
    return brush(0, 152, 860 if up else 1900, .094, 1.5 if up else -.68)


def recipes():
    p = pluck
    return {
        "move": key(690, .83),
        "tab": [brush(0, 89, 1500, .135, -.52), p(3, 68, 580, .135, .44), p(21, 61, 865, .07, -.24)],
        "adjust": key(910, .64),
        "tile": key(635) + [p(9, 83, 805, .061, -.43, .16)],
        "dock": key(515, .92) + [brush(5, 67, 1200, .068, .28)],
        "avatar": key(757, .82) + [p(14, 100, 987, .1, -.38)],
        "select": key(720) + [p(9, 129, 659, .143, -.24), p(63, 178, 988, .177, -.085, .31)],
        "back": [brush(0, 85, 1800, .18, -.6), p(1, 105, 740, .142, .18), p(46, 144, 494, .17, .28, .13)],
        "toggleOn": key(570) + [p(31, 123, 1047, .145, -.56, .23)],
        "toggleOff": key(780) + [p(31, 103, 523, .157, .58, .19)],
        "open": [glide(True), p(0, 125, 440, .136, -.22), p(48, 204, 880, .148, -.19)],
        "close": [glide(False), p(0, 128, 659, .13, .12), p(43, 142, 440, .149, .2)],
        "library": [glide(True), p(1, 125, 523, .135), p(42, 147, 659, .14), p(100, 214, 988, .16)],
        "profiles": [glide(True), p(0, 168, 587, .137, -.4), p(86, 222, 880, .158, -.28, .36)],
        "settings": key(610) + [p(35, 119, 784, .135, -.12), p(95, 187, 659, .163, .06, .39)],
        "controllers": key(625) + key_echo() + [p(98, 160, 784, .154, -.24)],
        "bump": [brush(0, 61, 920, .137), p(1, 78, 348, .18, .63, .14)],
        "error": [brush(0, 55, 1200, .2), p(1, 133, 466, .173, .22), p(105, 160, 349, .183, .16)],
        "notify": [p(0, 225, 784, .146, -.05, .44), p(101, 302, 1175, .14, -.035, .38),
                   p(114, 272, 988, .085)],
        "launch": [glide(True), p(0, 185, 392, .165, -.15), p(61, 205, 587, .138),
                   p(126, 244, 740, .137), p(207, 344, 988, .146, -.07, .35),
                   p(216, 328, 1175, .092), p(230, 315, 587, .093)]
    }


def key_echo():
    return [(start + 46, length, gain, voice) for start, length, gain, voice in key(850, .87)]


def frames(ms):
    return round(ms * RATE / 1000)


def render(parts):
    end = max(frames(start) + frames(length) for start, length, _, _ in parts)
    mix = [0.0] * (end + frames(4))
    for start, length, level, voice in parts:
        offset, count = frames(start), frames(length)
        attack = frames(1.6 if length < 80 else 3.6)
        for i in range(count):
            envelope = min(1, i / attack) * min(1, (count-1-i) / frames(6))
            mix[offset+i] += level * envelope * voice(i/RATE, i/count)
    # Small diffuse reflections for the longer, less frequent cues.
    if end > frames(120):
        dry = mix[:]
        mix.extend([0.0] * frames(40))
        for delay, gain in [(13, .072), (23, -.048), (39, .043)]:
            n = frames(delay)
            for i, sample in enumerate(dry):
                mix[i+n] += gain * sample
    return [round(32767 * v) for v in mix]


def bank():
    source = SOURCE.read_text(encoding="utf-8").split("enum ConsoleSound:")[1].split("var isCursor")[0]
    names = {name.strip() for line in re.findall(r"^    case (.+)$", source, re.M) for name in line.split(",")}
    clips = {name: render(parts) for name, parts in recipes().items()}
    if set(clips) != names:
        raise ValueError(f"Unmatched console cues: {names ^ set(clips)}")
    for name, clip in clips.items():
        limit = 160 if name in ("move", "tab", "adjust", "tile", "dock", "avatar") else 610
        if len(clip) >= frames(limit) or clip[0] or clip[-1] or not 900 < max(map(abs, clip)) < 29500:
            raise ValueError(f"Check length, peak or endpoints for {name}")
    return clips


def save(path, samples):
    with wave.open(str(path), "wb") as w:
        w.setparams((1, 2, RATE, 0, "NONE", "not compressed"))
        w.writeframes(struct.pack(f"<{len(samples)}h", *samples))


if __name__ == "__main__":
    folder = Path(sys.argv[1])
    folder.mkdir(parents=True, exist_ok=True)
    clips = bank()
    for name, clip in clips.items():
        save(folder / f"{name}.wav", clip)
    print(f"PASS rendered {len(clips)} original console sounds at {RATE} Hz")
