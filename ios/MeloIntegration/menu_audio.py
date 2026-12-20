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


def frames(ms):
    return round(ms * RATE / 1000)


def fade(x):
    return .5 - .5 * math.cos(math.pi * min(1, x))


def tone(start, ms, hz, gain, *, drift=0, colour=.13, attack=4, decay=3.4):
    """A clean tone with a brief change in colour and a stable release."""
    def sample(t, u):
        # Integrate the frequency offset so the phase stays continuous.
        phase = TAU * hz * (t + drift * .009 * (1 - math.exp(-t / .009)))
        light = colour * math.exp(-6*u)
        return (math.sin(phase) + light * (math.sin(2*phase) + .46 * math.sin(3*phase))
                + .06 * math.sin(1.003*phase)) * math.exp(-decay*u)
    return start, ms, gain, attack, sample


def mist(start, ms, hz, gain, *, width=850, attack=1.4, decay=4):
    """Band-limited noise with a short, soft onset."""
    rng = random.Random(round(start*31 + hz*11 + ms))
    radius = math.exp(-math.pi * width / RATE)
    feedback = 2 * radius * math.cos(TAU * hz / RATE)
    coefficient = math.sqrt(1 - radius**2)
    first = second = last = 0.

    def sample(t, u):
        nonlocal first, second, last
        current = rng.uniform(-1, 1)
        value = coefficient * (current - last) + feedback*first - radius**2*second
        second, first, last = first, value, current
        return value * math.exp(-decay*u)
    return start, ms, gain, attack, sample


def cursor(hz, gain=1, delay=0, edge=1):
    # Separate the brief click from the rounded tone behind it.
    # They decay independently so a held stick leaves silence between moves.
    return [
        mist(delay, 24, 5850, .145*gain*edge, width=1150, attack=.85),
        mist(delay+3, 24, 3750, .043*gain*edge, width=1150),
        tone(delay+2, 29, 6030, .047*gain*edge, drift=.042, colour=0, attack=1.2),
        tone(delay+6, 48, hz, .071*gain, drift=-.051, attack=3.1, decay=4.6),
        tone(delay+9, 52, hz*1.007, .019*gain, attack=5),
    ]


def glint(delay, hz, length, gain):
    """A light, consonant aftertone for infrequent actions."""
    return [
        tone(delay, length, hz, gain, drift=-.018, colour=.24, attack=4.5),
        tone(delay+5, length*.82, hz*1.5, gain*.33, colour=.07, attack=7),
        tone(delay+10, length*.88, hz*.5, gain*.30, attack=8),
        tone(delay+32, length*.75, hz*2.001, gain*.085, colour=0, attack=9),
    ]


def recipes():
    return {
        "move": cursor(1234, .81, edge=.86),
        "tab": cursor(1355, .87) + [mist(9, 68, 2350, .036, attack=8)],
        "adjust": cursor(1460, .62, edge=.82),
        "tile": cursor(1292) + [tone(12, 51, 1927, .011, attack=6)],
        "dock": cursor(1174, .92, edge=1.03),
        "avatar": cursor(1388, .85) + [tone(14, 75, 2082, .026, attack=5)],
        "select": cursor(1175, .81) + glint(36, 1397, 142, .115),
        "back": cursor(1320, .68, edge=.76) + [
            mist(24, 84, 2180, .062, attack=5), tone(26, 106, 932, .093, drift=.05), tone(32, 95, 1397, .029)],
        "toggleOn": cursor(1109, .74) + [tone(40, 86, 1480, .11, drift=-.028)],
        "toggleOff": cursor(1245, .68) + [tone(40, 79, 932, .098, drift=.023)],
        "open": [mist(0, 106, 1950, .063, attack=13), tone(2, 94, 784, .092)] + glint(49, 1175, 162, .111),
        "close": [mist(0, 120, 1640, .052, attack=9), tone(2, 95, 1047, .077), tone(46, 130, 698, .096)],
        "library": glint(0, 880, 162, .141) + glint(22, 1319, 174, .083) + [
            tone(106, 140, 1760, .049), tone(188, 147, 1319, .021)],
        "profiles": [tone(0, 113, 784, .146, drift=-.057, colour=.52), tone(4, 91, 988, .093)] + glint(99, 1175, 185, .127),
        "settings": [mist(0, 36, 3580, .087), tone(3, 72, 1760, .085, colour=.38),
                     tone(34, 61, 1319, .085, colour=.31), tone(76, 154, 1047, .12, colour=.36),
                     tone(80, 134, 1568, .064), tone(88, 108, 2093, .029)],
        "controllers": [mist(0, 78, 4200, .125, attack=7), tone(5, 72, 2150, .023, drift=.042),
                        mist(118, 45, 4090, .194, width=380), mist(120, 40, 6260, .097),
                        tone(120, 53, 3870, .098, attack=2), tone(124, 65, 1556, .043),
                        tone(125, 58, 1046, .035)],
        "bump": [mist(0, 72, 1600, .067, attack=4), tone(4, 74, 659, .067, colour=.075)],
        "error": [tone(0, 113, 784, .121), tone(6, 98, 988, .055), tone(99, 151, 622, .125), tone(105, 144, 831, .056)],
        "notify": glint(0, 988, 200, .10) + glint(82, 1480, 264, .125) + [tone(182, 204, 988, .036)],
        "launch": cursor(1319, .75) + [mist(30, 273, 1380, .044, attack=43, decay=2.6),
                                       tone(42, 306, 494, .083, attack=20),
                                       tone(63, 280, 740, .069, attack=16)] + glint(93, 988, 364, .138) + [
                                           tone(171, 297, 1480, .051, attack=12),
                                           tone(227, 334, 1976, .023, attack=21)]
    }


def render(parts):
    end = max(frames(start) + frames(length) for start, length, *_ in parts)
    mix = [0.] * (end + frames(4))
    for start, ms, level, attack, sample in parts:
        offset, count = frames(start), frames(ms)
        rise = frames(attack)
        release = frames(min(ms/3, 14))
        for i in range(count):
            envelope = fade(i/rise) * fade((count-1-i)/release)
            mix[offset+i] += level * envelope * sample(i/RATE, i/count)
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
