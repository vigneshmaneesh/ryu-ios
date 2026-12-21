"""Generate the app's original menu sounds before signing. Standard library only.

v9 "console" set: crisp, dry, tactile UI sounds in the style of a home console menu. Every
cue is built from three original synthesized parts and nothing is sampled:
  - click: a 1-2 ms noise tick through a resonant filter (the "plastic switch" attack);
  - pop:   a short rounded tone whose pitch settles within a few milliseconds, which is heard as
           a soft bubble-like pop rather than as a pitch bend;
  - swish: filtered noise whose centre slides up or down, for pages and panels.
A tiny two-tap early reflection gives the sounds body without an audible echo.
Frequent cursor sounds stay under 60 ms so held navigation stays clean.
"""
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
CURSOR = ("move", "tab", "adjust", "tile", "dock", "avatar")

# Notes (Hz).
C5, D5, E5, G5, A5 = 523.25, 587.33, 659.26, 783.99, 880.00
C6, D6, E6, F6, G6, A6, B6 = 1046.5, 1174.7, 1318.5, 1396.9, 1568.0, 1760.0, 1975.5
C7, D7, E7 = 2093.0, 2349.3, 2637.0
G4, B4 = 392.00, 493.88


def frames(ms):
    return round(ms * RATE / 1000)


def fade(x):
    return .5 - .5 * math.cos(math.pi * min(1, x))


def _resonator(hz, width):
    radius = math.exp(-math.pi * width / RATE)
    return radius, 2 * radius * math.cos(TAU * hz / RATE), math.sqrt(1 - radius ** 2)


def click(start, hz, gain, *, width=900, ms=9, tail=1.6):
    """A dry tick: a very short noise burst rung through one resonant band."""
    rng = random.Random(round(start * 37 + hz * 3 + width))
    radius, feedback, norm = _resonator(hz, width)
    burst = frames(1.3)
    state = [0., 0.]
    count = [0]

    def sample(t, u):
        n = count[0]
        count[0] += 1
        drive = rng.uniform(-1, 1) * (1 - n / burst) if n < burst else 0.
        value = norm * drive + feedback * state[0] - radius ** 2 * state[1]
        state[1], state[0] = state[0], value
        return 3.2 * value * math.exp(-t / (tail / 1000))
    return start, ms, gain, .25, sample


def pop(start, hz, gain, *, ms=40, decay=9, lift=.10, settle=3.5, round_=.22):
    """A rounded tone that starts a little sharp and settles almost at once."""
    tau = settle / 1000

    def sample(t, u):
        phase = TAU * hz * (t + lift * tau * (1 - math.exp(-t / tau)))
        body = math.sin(phase) + round_ * math.exp(-t / .006) * math.sin(2 * phase)
        return body * math.exp(-t / (decay / 1000))
    return start, ms, gain, .7, sample


def chime(start, hz, gain, *, ms=260, decay=75):
    """A soft bell-like note for notifications and launches (stretched partials, no wood)."""
    def sample(t, u):
        p = TAU * hz * t
        return (math.sin(p) + .28 * math.exp(-t / .03) * math.sin(2.76 * p)
                + .12 * math.exp(-t / .015) * math.sin(5.4 * p)) * math.exp(-t / (decay / 1000))
    return start, ms, gain, 1.5, sample


def swish(start, ms, low, high, gain, *, width=700, attack=None):
    """Filtered noise sliding from low to high Hz (or high to low) with a smooth swell."""
    rng = random.Random(round(start * 13 + low + high * 7 + ms))
    state = [0., 0.]

    def sample(t, u):
        hz = low * (high / low) ** u
        radius, feedback, norm = _resonator(hz, width)
        value = norm * rng.uniform(-1, 1) + feedback * state[0] - radius ** 2 * state[1]
        state[1], state[0] = state[0], value
        return value * math.sin(math.pi * u) ** 1.4
    return start, ms, gain, attack if attack is not None else ms * .3, sample


def tap(start, hz, gain, *, click_hz=3400, click_gain=.75, **pop_args):
    """The basic console tap: a click with a pop under it."""
    return [click(start, click_hz, gain * click_gain), pop(start + .4, hz, gain, **pop_args)]


def recipes():
    return {
        # Cursor movement: the most frequent sounds, so the shortest and simplest.
        "move": tap(0, G6, .15, ms=34, decay=7),
        "tile": tap(0, E6, .17, click_hz=3000, ms=40, decay=8.5),
        "dock": tap(0, D6, .16, click_hz=2800, ms=38, decay=8),
        "avatar": tap(0, A6, .15, ms=34, decay=7) + [pop(16, E7, .045, ms=30, decay=6)],
        "tab": tap(0, B6, .14, click_hz=4200, ms=32, decay=6.5) + [swish(2, 42, 2600, 5200, .025, width=1400)],
        "adjust": tap(0, C7, .11, click_hz=4600, click_gain=.6, ms=26, decay=5),

        # Confirm rises a fifth, back falls a fourth; both crisp and quick.
        "select": tap(0, E6, .17, click_hz=3600) + [pop(38, B6, .15, ms=110, decay=24, lift=.06)],
        "back": tap(0, G6, .13, click_hz=2600, click_gain=.6) + [pop(40, D6, .12, ms=100, decay=20, lift=.04)],

        # Toggles: a two-part switch click, landing high for on and low for off.
        "toggleOn": [click(0, 2400, .10)] + tap(30, A6, .15, click_hz=4400, ms=60, decay=13),
        "toggleOff": [click(0, 4000, .10)] + tap(30, D6, .14, click_hz=2400, ms=60, decay=12),

        # Panels slide in and out.
        "open": [swish(0, 95, 900, 3200, .035)] + tap(70, A6, .14, ms=80, decay=16),
        "close": [swish(0, 95, 3200, 900, .035)] + tap(70, D6, .13, click_hz=2600, ms=80, decay=15),

        # Page entries: same swell, each page with its own small motif.
        "library": [swish(0, 120, 800, 3400, .035)] + tap(85, E6, .14) + [
            pop(125, G6, .11, ms=70, decay=15), pop(165, C7, .10, ms=130, decay=30)],
        "profiles": [swish(0, 120, 800, 3000, .035)] + tap(85, D6, .14) + [
            pop(130, A6, .12, ms=140, decay=32)],
        "settings": [swish(0, 110, 1000, 3800, .035)] + tap(80, G6, .13, click_hz=4200) + [
            click(118, 4200, .09), pop(118.4, C7, .11, ms=120, decay=26)],
        "controllers": [click(0, 2300, .13, ms=12, tail=2.4), click(55, 2900, .15, ms=12, tail=2.4)] + tap(
            56, E6, .14, click_hz=3400) + [pop(100, B6, .12, ms=130, decay=30)],

        # Edge of a list: a soft, low, muted thump.
        "bump": [click(0, 1500, .06, width=600), pop(.3, G4, .21, ms=70, decay=16, lift=.05, round_=.35)],
        # Error: two low, soft notes.
        "error": [pop(0, B4, .19, ms=90, decay=22, round_=.3), pop(95, G4, .2, ms=130, decay=34, round_=.3)],

        # Notification: a gentle two-note chime.
        "notify": [chime(0, E6, .11, ms=200, decay=60), chime(95, A6, .12, ms=300, decay=95)],

        # Launch: a tap, a rising swell and a bright three-note arpeggio.
        "launch": tap(0, E6, .16) + [swish(10, 300, 500, 4200, .035, width=900)] + [
            chime(250, E6, .10, ms=300, decay=90), chime(295, B6, .09, ms=290, decay=85),
            chime(340, E7, .06, ms=250, decay=70)],
    }


def room(mix):
    """Two very quiet early reflections (8 and 13 ms) so the cues are not dry 'test tones'."""
    first, second = frames(8), frames(13)
    out = mix + [0.] * second
    for i, v in enumerate(mix):
        out[i + first] += .10 * v
        out[i + second] += .06 * v
    return out


def render(parts):
    end = max(frames(start) + frames(length) for start, length, *_ in parts)
    mix = [0.] * (end + 1)
    for start, ms, level, attack, sample in parts:
        offset, count = frames(start), frames(ms)
        rise = max(1, frames(attack))
        release = max(1, frames(min(ms / 3, 12)))
        for i in range(count):
            envelope = fade(i / rise) * fade((count - 1 - i) / release)
            mix[offset + i] += level * envelope * sample(i / RATE, i / count)
    mix = room(mix) + [0.] * frames(3)
    return [round(32767 * max(-1., min(1., v))) for v in mix]


# Loudness of each cue: the loudest 30 ms RMS at full volume, matched to the previous (v8) set so
# the owner's tuned Menu Volume keeps the same meaning.
TARGET = {
    "move": 715, "tile": 914, "dock": 947, "avatar": 842, "tab": 804, "adjust": 562,
    "select": 2036, "back": 1510, "toggleOn": 1501, "toggleOff": 1287, "open": 2055, "close": 1588,
    "library": 2676, "profiles": 2662, "settings": 2393, "controllers": 1736, "bump": 944,
    "error": 2327, "notify": 2600, "launch": 3465,
}


def loudness(clip, window=frames(30)):
    best = 0.
    for i in range(0, max(1, len(clip) - window), 64):
        part = clip[i:i + window]
        best = max(best, math.sqrt(sum(v * v for v in part) / len(part)))
    return best


def bank():
    source = SOURCE.read_text(encoding="utf-8").split("enum ConsoleSound:")[1].split("var isCursor")[0]
    names = {name.strip() for line in re.findall(r"^    case (.+)$", source, re.M) for name in line.split(",")}
    clips = {}
    for name, parts in recipes().items():
        clip = render(parts)
        scale = TARGET[name] / loudness(clip)
        clips[name] = [round(v * scale) for v in clip]
    if set(clips) != names:
        raise ValueError(f"Unmatched console cues: {names ^ set(clips)}")
    for name, clip in clips.items():
        limit = 160 if name in CURSOR else 610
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
