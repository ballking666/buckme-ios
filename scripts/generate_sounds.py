"""Rebuild buckme's 48 kHz one-shots and its opaque iOS app icon."""

from pathlib import Path
import wave

import numpy as np
from PIL import Image, ImageDraw


APP = Path(__file__).resolve().parents[1] / "ios" / "BuckMeApp"
RATE = 48_000
TAU = 2 * np.pi


def bell(t, hz, decay, onset=0.0, bend=0.0, attack=0.001):
    """Damped partial with a smooth strike and an optional linear pitch sweep."""
    u = np.maximum(0, t - onset)
    phase = TAU * (hz * u + 0.5 * bend * u**2)
    return np.sin(phase) * (-np.expm1(-u / attack)) * np.exp(-u / decay)


def glass(t, hz, onset, decay):
    return (bell(t, hz, decay, onset)
            + 0.28 * bell(t, hz * 2.01, decay * 0.56, onset)
            + 0.12 * bell(t, hz * 3.87, decay * 0.24, onset))


def render_sounds():
    output = APP / "Resources" / "Sounds"
    output.mkdir(parents=True, exist_ok=True)
    rng = np.random.default_rng(6228)

    def key(t):
        contact = np.convolve(rng.normal(size=t.size), [0.22, 0.56, 0.22], mode="same")
        return (bell(t, 1450, 0.0032) + 0.36 * bell(t, 2830, 0.0019)
                + 0.14 * contact * np.exp(-t / 0.0016))

    def charge(t):
        body = bell(t, 205, 0.65, bend=820, attack=0.069)
        overtone = bell(t, 410, 0.38, bend=1640, attack=0.095)
        bubbles = sum(0.23 * bell(t, f, 0.026, start, bend=2100)
                      for start, f in [(0.075, 460), (0.19, 575), (0.31, 720)])
        return body + 0.30 * overtone + bubbles

    # Peak dBFS and decay are voiced individually so the smallest detent stays quiet.
    cues = [
        ("keypad_tick", 12, -18.5, key),
        ("keypad_back", 18, -18, lambda t: bell(t, 420, 0.0065) + 0.28 * bell(t, 1070, 0.004)),
        ("detent_tick", 8, -20, lambda t: bell(t, 2230, 0.0015) + 0.38 * bell(t, 3420, 0.001, 0.0025)),
        ("buckme_chime", 145, -16, lambda t: glass(t, 659.255, 0, 0.040)
         + 0.82 * glass(t, 987.767, 0.042, 0.035) + 0.08 * bell(t, 2637, 0.029, 0.058)),
        ("cash_in", 185, -15.5, lambda t: 0.52 * glass(t, 1840, 0, 0.019)
         + sum(0.72 * glass(t, f, s, 0.046) for f, s in [(659.255, 0.014), (830.609, 0.053), (987.767, 0.089)])),
        ("vault_pour", 450, -18, charge),
        ("vault_lock", 95, -15, lambda t: bell(t, 246, 0.016, bend=-870)
         + 0.48 * glass(t, 1380, 0.003, 0.012) + 0.55 * bell(t, 740, 0.016, 0.025)),
        ("budget_bonk", 130, -17, lambda t: bell(t, 345, 0.024, bend=-1900)
         + 0.72 * bell(t, 261, 0.021, 0.060, bend=-1310)),
        ("lock_warn", 80, -17, lambda t: bell(t, 310, 0.015) + 0.45 * glass(t, 920, 0.002, 0.014)
         + 0.40 * bell(t, 650, 0.009, 0.029)),
        ("undo_whoosh", 65, -18, lambda t: bell(t, 1240, 0.016, bend=-13800, attack=0.005)
         + 0.48 * bell(t, 630, 0.014, 0.021, bend=6500)),
        ("milestone_fanfare", 550, -14.5, lambda t: sum(
            glass(t, f, s, 0.080) + 0.22 * bell(t, f * 0.502, 0.12, s, attack=0.016)
            for f, s in [(493.883, 0), (622.254, 0.087), (739.989, 0.174), (987.767, 0.269)])),
    ]
    for name, ms, peak_db, voice in cues:
        t = np.arange(RATE * ms // 1000) / RATE
        signal = voice(t)
        attack = np.minimum(1, t / min(0.001, ms / 8000))
        release = np.minimum(1, (t[-1] - t) / min(0.032, ms / 4000))
        signal *= np.sin(attack * np.pi / 2)**2 * np.sin(release * np.pi / 2)**2
        pcm = np.rint(signal / np.max(np.abs(signal)) * 32767 * 10**(peak_db / 20)).astype("<i2")
        with wave.open(str(output / f"{name}.wav"), "wb") as wav:
            wav.setparams((1, 2, RATE, len(pcm), "NONE", "not compressed"))
            wav.writeframes(pcm.tobytes())


def render_icon():
    # Original Vessel 64-unit logo contours. Supersample the same cubic curves used in SwiftUI.
    outer = [(23, 11), (25, 8, 30, 9, 29, 14), (25, 32), (28, 28, 33, 26, 39, 27),
             (47, 29, 51, 37, 49, 45), (47, 53, 39, 58, 30, 56), (21, 54, 16, 46, 18, 37), (23, 11)]
    inner = [(34, 36), (30, 35, 27, 38, 26, 42), (25, 46, 28, 49, 32, 50),
             (36, 51, 40, 48, 41, 44), (42, 40, 39, 37, 34, 36)]
    mask = Image.new("L", (3072, 3072))
    draw = ImageDraw.Draw(mask)
    for contour, fill in [(outer, 255), (inner, 0)]:
        points = [np.array(contour[0])]
        for segment in contour[1:]:
            if len(segment) == 2:
                points.append(np.array(segment))
                continue
            a = points[-1]
            b, c, d = np.array(segment).reshape(3, 2)
            points.extend((1-u)**3*a + 3*(1-u)**2*u*b + 3*(1-u)*u*u*c + u**3*d
                          for u in np.linspace(0, 1, 65)[1:])
        draw.polygon([tuple((p - (33.5, 33)) * 46 + 1536) for p in points], fill=fill)
    mask = mask.resize((1024, 1024), Image.Resampling.LANCZOS)

    def gradient(top, bottom):
        rows = np.linspace(top, bottom, 1024).round().astype("uint8").reshape(1024, 1, 3)
        return Image.fromarray(rows).resize((1024, 1024))

    icon = Image.composite(gradient((98, 40, 186), (91, 40, 181)),
                           gradient((250, 249, 247), (233, 223, 246)), mask)
    path = APP / "Assets.xcassets" / "AppIcon.appiconset" / "AppIcon.png"
    path.parent.mkdir(parents=True, exist_ok=True)
    icon.save(path, optimize=True)


if __name__ == "__main__":
    render_sounds()
    render_icon()
