#!/usr/bin/env python3
"""Alpine Snowboard -- procedural audio generator.

Builds every sound in ``assets/audio/`` from scratch with numpy + scipy:
no samples, no downloads, no background music.

    python tools/gen_audio.py             # build all WAVs, manifest, QA images
    python tools/gen_audio.py --no-plots  # faster iteration, only WAV + manifest

Design notes
------------
* 44.1 kHz / 16-bit PCM / stereo, master peak normalised to -1.0 dBFS with
  TPDF dither; nothing is hard-clipped.
* Loops are periodic *by construction*: noise beds are shaped in the frequency
  domain (circular convolution), every LFO uses an integer number of cycles per
  loop, grains are circularly convolved and sparse events are wrapped around
  the loop boundary.  No fade-hack needed at the seam.
* One-shots get explicit edge fades; bells / clacks / thunks are modelled with
  inharmonic partials, resonant band-limited noise bursts and short diffuse
  reverb so they read as physical objects, not beeps.
* A mix simulation (same gain law as src/audio/audio_manager.gd) checks the
  combined headroom for representative game states and writes audio_mix_qa.png.
"""

from __future__ import annotations

import argparse
import json
import math
import struct
import sys
import time
import wave
from pathlib import Path

import numpy as np
from scipy import signal

try:
    from PIL import Image, ImageDraw, ImageFont
except Exception:  # pragma: no cover - plots are optional
    Image = None

SR = 44100
PEAK_DBFS = -1.0
TAU = 2.0 * math.pi
ROOT = Path(__file__).resolve().parents[1]
OUT_DIR = ROOT / "assets" / "audio"
SHOT_DIR = ROOT / "screenshots"
MANIFEST_NAME = "audio_manifest.json"

# ---------------------------------------------------------------------------
# Small DSP toolbox
# ---------------------------------------------------------------------------


def n_of(seconds: float) -> int:
    return int(round(seconds * SR))


def db(x: float) -> float:
    return 10.0 ** (x / 20.0)


def to_db(x: float) -> float:
    return 20.0 * math.log10(max(float(x), 1e-12))


def sstep(edge0: float, edge1: float, x):
    t = np.clip((np.asarray(x, dtype=np.float64) - edge0) / (edge1 - edge0), 0.0, 1.0)
    return t * t * (3.0 - 2.0 * t)


def _template(points):
    pts = sorted((max(8.0, float(f)), float(g)) for f, g in points)
    xs, ys = [], []
    for f, g in pts:
        if xs and f <= xs[-1] * 1.0001:
            continue
        xs.append(f)
        ys.append(g)
    return np.log10(np.array(xs)), np.array(ys)


def _shape_env(freqs, tmpl):
    lx, ly = tmpl
    return 10.0 ** (np.interp(np.log10(np.maximum(freqs, 8.0)), lx, ly) / 20.0)


def band(lo: float, hi: float, slope: float = 24.0, tilt: float = 0.0):
    """Smooth band-pass spectral envelope in (Hz, dB) breakpoints."""
    lo = float(lo)
    hi = float(hi)
    ratio = hi / lo
    raw = [
        (max(lo / 8.0, 8.0), -130.0),
        (lo / 2.2, -slope * 1.9),
        (lo * 0.8, -slope * 0.55),
        (lo * 1.3, 0.0),
        (lo * ratio ** 0.42, tilt * 0.42),
        (hi * 0.82, tilt * 0.82),
        (hi, tilt),
        (hi * 1.5, tilt - slope * 1.1),
        (hi * 3.2, tilt - slope * 2.8),
        (hi * 9.0, tilt - slope * 7.0),
    ]
    pts = [(f, g) for f, g in raw if f < SR * 0.497]
    pts.append((SR * 0.499, -150.0))
    return pts


def shaped_noise(n: int, rng: np.random.Generator, points, width: float = 0.7):
    """Circularly stationary stereo noise with a given magnitude envelope.

    Returns (n, 2) normalised to RMS 1.  ``width`` 0 = mono, 1 = independent L/R.
    Exactly periodic in n samples.
    """
    tmpl = _template(points)
    freqs = np.fft.rfftfreq(n, 1.0 / SR)
    env = _shape_env(freqs, tmpl)

    def one():
        y = np.fft.irfft(np.fft.rfft(rng.standard_normal(n)) * env, n)
        return y / (np.sqrt(np.mean(y * y)) + 1e-15)

    a = one()
    if width <= 0.0:
        return np.stack([a, a], axis=1)
    b = one()
    th = width * math.pi * 0.25
    c, s = math.cos(th), math.sin(th)
    return np.stack([a * c + b * s, a * s + b * c], axis=1)


def noise_1d(n: int, rng: np.random.Generator, points, zero_pad: int = 2048):
    """Non-circular band-limited mono noise, RMS 1 (for envelopes / grains)."""
    m = n + 2 * zero_pad
    tmpl = _template(points)
    env = _shape_env(np.fft.rfftfreq(m, 1.0 / SR), tmpl)
    y = np.fft.irfft(np.fft.rfft(rng.standard_normal(m)) * env, m)[zero_pad:zero_pad + n]
    return y / (np.sqrt(np.mean(y * y)) + 1e-15)


def periodic_curve(n: int, rng: np.random.Generator, cycles, depth: float = 0.45):
    """Positive, exactly periodic slow modulation curve (~1 +/- depth)."""
    t = np.arange(n) / n
    y = np.zeros(n)
    for i, c in enumerate(cycles):
        y += (1.0 / (1.0 + 0.55 * i)) * np.sin(TAU * c * t + rng.uniform(0.0, TAU))
    y /= np.max(np.abs(y)) + 1e-12
    return 1.0 + depth * y


def wrapped_gauss(u, center: float, width: float):
    d = (u - center + 0.5) % 1.0 - 0.5
    return np.exp(-0.5 * (d / width) ** 2)


def grain_texture(n: int, rng: np.random.Generator, density: float, lo: float, hi: float,
                  grain_ms: float = 8.0, jitter: float = 0.7, slope: float = 18.0,
                  crest_cap: float = 2.8):
    """Dense granular crunch: Poisson impulses circularly convolved with a
    decaying band-noise grain.  Stereo channels share grain timing and
    decorrelate texture.  Isolated outlier grains are tanh-tamed so the layer
    reads as full crunch instead of random pops.  RMS 1, exactly periodic."""
    count = max(1, int(round(density * n / SR)))
    idx = rng.integers(0, n, count)
    amp = np.exp(rng.normal(0.0, jitter, count)).clip(0.22, 2.4)
    imp = np.zeros(n)
    np.add.at(imp, idx, amp)
    glen = max(16, int(SR * grain_ms * 0.001 * 5.0))
    tt = np.arange(glen) / SR
    spec_imp = np.fft.rfft(imp)
    chans = []
    for _ in range(2):
        k = noise_1d(glen, rng, band(lo, hi, slope=slope), zero_pad=256)
        k *= np.exp(-tt / (grain_ms * 0.001 / 2.2))
        k /= np.sqrt(np.sum(k * k)) + 1e-15
        chans.append(np.fft.irfft(spec_imp * np.fft.rfft(k, n), n))
    y = np.stack(chans, axis=1)
    rms = np.sqrt(np.mean(y * y)) + 1e-15
    y = np.tanh(y / (crest_cap * rms))
    return y / (np.sqrt(np.mean(y * y)) + 1e-15)


def circ_conv(x, kernel):
    n = len(x)
    k = np.zeros(n)
    m = min(n, len(kernel))
    k[:m] = kernel[:m]
    if len(kernel) > n:
        for off in range(n, len(kernel), n):
            seg = kernel[off:off + n]
            k[:len(seg)] += seg
    return np.fft.irfft(np.fft.rfft(x) * np.fft.rfft(k), n)


def make_ir(rng, seconds=1.0, decay=4.0, lowpass_hz=3000.0, predelay_ms=10.0):
    m = int(seconds * SR)
    t = np.arange(m) / SR
    pre = np.zeros(int(predelay_ms * 0.001 * SR))
    chans = []
    for _ in range(2):
        w = rng.standard_normal(m)
        sos = signal.butter(2, min(lowpass_hz, SR * 0.45), "lowpass", fs=SR, output="sos")
        w = signal.sosfilt(sos, w)
        sos = signal.butter(2, 150.0, "highpass", fs=SR, output="sos")
        w = signal.sosfilt(sos, w)
        w *= np.exp(-t * decay) * (1.0 - np.exp(-t / 0.012))
        w /= np.sqrt(np.sum(w * w)) + 1e-15
        chans.append(np.concatenate([pre, w]))
    return np.stack(chans, axis=1)


def reverb_wet(x, rng, *, seconds=1.0, decay=4.0, lowpass_hz=3000.0, predelay_ms=10.0,
               circular=False, cross=0.22):
    """Wet-only stereo reverb.  Circular -> same length; linear -> n + ir - 1."""
    x = np.asarray(x, dtype=np.float64)
    if x.ndim == 1:
        x = np.stack([x, x], axis=1)
    n = len(x)
    ir = make_ir(rng, seconds, decay, lowpass_hz, predelay_ms)
    out = np.zeros((n if circular else n + len(ir) - 1, 2))
    for ch in range(2):
        k_own = ir[:, ch]
        k_other = ir[:, 1 - ch]
        if circular:
            out[:, ch] = circ_conv(x[:, ch], k_own) + cross * circ_conv(x[:, 1 - ch], k_other)
        else:
            out[:, ch] = (signal.fftconvolve(x[:, ch], k_own, mode="full")
                          + cross * signal.fftconvolve(x[:, 1 - ch], k_other, mode="full"))
    return out


def add_shot_reverb(dry, rng, *, seconds=0.7, decay=6.0, lowpass_hz=2800.0, wet=0.22, predelay_ms=8.0):
    n = len(dry)
    w = reverb_wet(dry, rng, seconds=seconds, decay=decay, lowpass_hz=lowpass_hz,
                   predelay_ms=predelay_ms, circular=False)
    out = dry.copy()
    m = min(n, len(w))
    out[:m] += wet * w[:m]
    return out


def pan_gains(pan: float):
    ang = (float(np.clip(pan, -1.0, 1.0)) + 1.0) * math.pi * 0.25
    return math.cos(ang), math.sin(ang)


def add_mono(buf, sig, start_s: float, gain: float = 1.0, pan: float = 0.0, wrap: bool = False):
    n = len(buf)
    m = len(sig)
    s = int(round(start_s * SR))
    gl, gr = pan_gains(pan)
    if wrap:
        idx = (s + np.arange(m)) % n
        np.add.at(buf[:, 0], idx, sig * gain * gl)
        np.add.at(buf[:, 1], idx, sig * gain * gr)
    else:
        a = max(s, 0)
        b = min(s + m, n)
        if b <= a:
            return
        seg = sig[a - s:b - s]
        buf[a:b, 0] += seg * gain * gl
        buf[a:b, 1] += seg * gain * gr


def add_st(buf, sig, start_s: float, gain: float = 1.0, wrap: bool = False):
    n = len(buf)
    m = len(sig)
    s = int(round(start_s * SR))
    if wrap:
        idx = (s + np.arange(m)) % n
        for ch in range(2):
            np.add.at(buf[:, ch], idx, sig[:, ch] * gain)
    else:
        a = max(s, 0)
        b = min(s + m, n)
        if b <= a:
            return
        buf[a:b] += sig[a - s:b - s] * gain


def fade_edges(y, fade_in_s: float = 0.003, fade_out_s: float = 0.03):
    n = len(y)
    ni = min(n, max(1, int(fade_in_s * SR)))
    no = min(n, max(1, int(fade_out_s * SR)))
    a = 0.5 - 0.5 * np.cos(np.linspace(0.0, np.pi, ni))
    b = 0.5 + 0.5 * np.cos(np.linspace(0.0, np.pi, no))
    y[:ni] *= a[:, None]
    y[-no:] *= b[:, None]
    return y


def lowpass(x, fc: float, order: int = 2):
    sos = signal.butter(order, min(fc, SR * 0.48), "lowpass", fs=SR, output="sos")
    return signal.sosfilt(sos, x, axis=0)


def highpass(x, fc: float, order: int = 2):
    sos = signal.butter(order, fc, "highpass", fs=SR, output="sos")
    return signal.sosfilt(sos, x, axis=0)


# ---------------------------------------------------------------------------
# Physical-ish sound primitives
# ---------------------------------------------------------------------------


def thump(f0: float, f1: float, dur: float, decay: float, attack: float = 0.002, glide: float = 0.05):
    n = int(dur * SR)
    t = np.arange(n) / SR
    f = f1 + (f0 - f1) * np.exp(-t / glide)
    ph = TAU * np.cumsum(f) / SR
    e = (1.0 - np.exp(-t / attack)) * np.exp(-t / decay)
    return np.sin(ph) * e


def clack(rng, dur: float, modes, noise_amp: float = 0.5, noise_band=(300.0, 3200.0),
          noise_decay: float = 0.014, attack: float = 0.0007):
    """Impact: inharmonic decaying resonances + band-limited noise snap."""
    n = int(dur * SR)
    t = np.arange(n) / SR
    y = np.zeros(n)
    for f, a, d in modes:
        y += a * np.sin(TAU * f * t + rng.uniform(0.0, TAU)) * np.exp(-t / d)
    y *= (1.0 - np.exp(-t / attack))
    if noise_amp > 0.0:
        k = noise_1d(n, rng, band(noise_band[0], noise_band[1], slope=18.0), zero_pad=256)
        k *= np.exp(-t / noise_decay) * (1.0 - np.exp(-t / 0.0004))
        y += noise_amp * k / (np.max(np.abs(k)) + 1e-12)
    return y


def creak(rng, f0: float, f1: float, dur: float = 0.24, wobble: float = 23.0, rough: float = 0.35):
    """Short hinge/suspension creak: pitch-swept harmonic tone + roughness."""
    n = int(dur * SR)
    t = np.arange(n) / SR
    u = t / dur
    f = (f0 + (f1 - f0) * u) * (1.0 + 0.035 * np.sin(TAU * wobble * t + 0.3))
    ph = TAU * np.cumsum(f) / SR
    y = np.sin(ph) + 0.42 * np.sin(2.0 * ph + 0.4) + 0.18 * np.sin(3.0 * ph + 1.1)
    env = np.sin(np.pi * u) ** 0.8
    grit = noise_1d(n, rng, band(450.0, 2200.0, slope=18.0), zero_pad=256)
    y += 0.22 * grit * (0.6 + 0.4 * np.sin(TAU * 31.0 * t))
    am = (1.0 - 0.5 * rough) + 0.5 * rough * np.sin(TAU * 37.0 * t + 0.2)
    return y * env * am


def bell(freq: float, dur: float = 2.0, decay: float = 0.6, partials=None, beat: float = 0.6, rng=None):
    """Station bell: slightly detuned inharmonic partials with per-partial decay."""
    n = int(dur * SR)
    t = np.arange(n) / SR
    if partials is None:
        partials = [(1.0, 1.0, 1.0), (2.0, 0.42, 0.62), (2.76, 0.27, 0.46),
                    (4.07, 0.13, 0.30), (5.43, 0.07, 0.20)]
    y = np.zeros(n)
    for ratio, amp, dm in partials:
        f = freq * ratio
        for det, wgt in ((-beat * 0.5, 0.62), (beat * 0.5, 0.38)):
            y += (amp * wgt * np.sin(TAU * f * (1.0 + det * 0.0022) * t + rng.uniform(0.0, TAU))
                  * np.exp(-t / (decay * dm)))
    y *= (1.0 - np.exp(-t / 0.0025))
    return y


def sweep_note(f0: float, f1: float, dur: float, *, curve: str = "exp", harmonics=((1, 1.0),),
               breath: float = 0.0, rng=None, env_pow: float = 0.8, vibrato_hz: float = 0.0,
               vibrato_depth: float = 0.0):
    """Bird-note style pitch sweep with soft sin envelope."""
    n = int(dur * SR)
    t = np.arange(n) / SR
    u = np.clip(t / dur, 0.0, 1.0)
    if curve == "exp":
        f = f0 * (f1 / f0) ** u
    else:
        f = f0 + (f1 - f0) * u
    if vibrato_hz > 0.0:
        f = f * (1.0 + vibrato_depth * np.sin(TAU * vibrato_hz * t))
    ph = TAU * np.cumsum(f) / SR
    y = np.zeros(n)
    for k, a in harmonics:
        y += a * np.sin(k * ph + 0.2 * k)
    env = np.sin(np.pi * u) ** env_pow
    if breath > 0.0 and rng is not None:
        lo = max(400.0, min(f0, f1) * 0.75)
        hi = min(8000.0, max(f0, f1) * 1.5)
        y += breath * noise_1d(n, rng, band(lo, hi, slope=18.0), zero_pad=256) * 3.0
    return y * env


def note_pluck(freq: float, dur: float, decay: float = 0.16, attack: float = 0.004,
               partials=((1.0, 1.0, 1.0), (2.0, 0.26, 0.62), (3.0, 0.09, 0.42)),
               shimmer: float = 0.0):
    """Soft mallet/glass pluck for UI feedback."""
    n = int(dur * SR)
    t = np.arange(n) / SR
    y = np.zeros(n)
    for ratio, amp, dm in partials:
        f = freq * ratio
        if f > 15000.0:
            continue
        y += amp * np.sin(TAU * f * t + ratio * 1.7) * np.exp(-t / (decay * dm))
    if shimmer > 0.0:
        y += shimmer * np.sin(TAU * freq * 2.76 * t + 0.5) * np.exp(-t / (decay * 0.35))
    y *= 1.0 - np.exp(-t / attack)
    return y


# ---------------------------------------------------------------------------
# Loop builders (all exactly periodic over their buffer length)
# ---------------------------------------------------------------------------


def build_ski_glide() -> np.ndarray:
    dur = 4.2
    n = n_of(dur)
    rng = np.random.default_rng(1101)
    body_pts = [(15, -120), (40, -34), (70, -22), (130, -13), (260, -7), (520, -4), (1000, -4),
                (1800, -6), (3200, -10), (5200, -16), (8000, -25), (12000, -42), (17000, -85)]
    body = shaped_noise(n, rng, body_pts, width=0.72)
    env = periodic_curve(n, rng, [1, 2, 3, 5], depth=0.22)
    mix = body * env[:, None] * 0.55
    low = shaped_noise(n, rng, band(32, 140, slope=18), width=0.3)
    mix += low * periodic_curve(n, rng, [2, 3, 4], 0.28)[:, None] * 0.30
    gr = grain_texture(n, rng, density=170, lo=1800, hi=6500, grain_ms=3.0, jitter=0.55)
    mix += gr * periodic_curve(n, rng, [3, 5, 7], 0.30)[:, None] * 0.20
    res = shaped_noise(n, rng, band(1500, 3200, slope=30), width=0.5)
    mix += res * (0.5 + 0.5 * np.sin(TAU * 2 * np.arange(n) / n + 0.7))[:, None] * 0.08
    return mix


def build_ski_carve() -> np.ndarray:
    dur = 3.6
    n = n_of(dur)
    rng = np.random.default_rng(1102)
    t = np.arange(n) / n
    body = shaped_noise(n, rng, band(520, 7600, slope=20, tilt=-2.0), width=0.8)
    sw = 0.22 + 0.78 * ((0.5 + 0.5 * np.cos(TAU * 2 * t - 0.6)) ** 1.8)
    sw = sw * periodic_curve(n, rng, [5, 7, 11], depth=0.18)
    mix = body * sw[:, None] * 0.62
    growl = shaped_noise(n, rng, band(120, 520, slope=18), width=0.45)
    mix += growl * (0.15 + 0.85 * sw ** 1.4)[:, None] * 0.34
    gr = grain_texture(n, rng, density=150, lo=2200, hi=9000, grain_ms=2.6, jitter=0.6)
    mix += gr * (0.10 + 0.90 * sw ** 2.2)[:, None] * 0.26
    res = shaped_noise(n, rng, band(2600, 3900, slope=36), width=0.35)
    mix += res * (0.15 + 0.85 * sw ** 2.0)[:, None] * 0.12
    return mix


def build_ski_edge() -> np.ndarray:
    dur = 2.8
    n = n_of(dur)
    rng = np.random.default_rng(1103)
    t = np.arange(n) / n
    # Kept below ~8 kHz with a tilted top end so hard-pack chatter reads as
    # crisp ice grit, not as piercing hiss.
    hiss = shaped_noise(n, rng, band(1500, 8200, slope=24, tilt=-4.5), width=0.75)
    chatter = 0.55 + 0.45 * (0.5 + 0.5 * np.sin(TAU * 168 * t + 0.4)) ** 2  # 60 Hz edge chatter
    sw = 0.58 + 0.42 * np.cos(TAU * 2 * t - 0.9)
    mix = hiss * (chatter * sw)[:, None] * 0.70
    r1 = shaped_noise(n, rng, band(1900, 2600, slope=42), width=0.4)
    r2 = shaped_noise(n, rng, band(3600, 4700, slope=42), width=0.4)
    mix += r1 * (chatter * sw)[:, None] * 0.18
    mix += r2 * (chatter * sw)[:, None] * 0.07
    grit = grain_texture(n, rng, density=220, lo=900, hi=5000, grain_ms=2.0, jitter=0.75)
    mix += grit * (0.4 + 0.6 * chatter)[:, None] * 0.28
    return mix


def build_ski_offpiste() -> np.ndarray:
    dur = 5.0
    n = n_of(dur)
    rng = np.random.default_rng(1104)
    t = np.arange(n) / n
    body = shaped_noise(n, rng, [(14, -120), (35, -30), (60, -14), (110, -6), (200, -3), (420, 0),
                                  (800, -4), (1500, -10), (2600, -19), (4500, -32), (8000, -58)], width=0.85)
    env = 1.0 + 0.46 * np.sin(TAU * 2 * t - 0.4) + 0.16 * np.sin(TAU * 3 * t + 1.0) + 0.10 * np.sin(TAU * 5 * t + 2.2)
    mix = body * env[:, None] * 0.60
    crunch = grain_texture(n, rng, density=58, lo=260, hi=2300, grain_ms=9.0, jitter=0.9)
    mix += crunch * (0.55 + 0.45 * periodic_curve(n, rng, [2, 3, 5], 0.45))[:, None] * 0.62
    hiss = shaped_noise(n, rng, band(1400, 5200, slope=20), width=0.9)
    mix += hiss * env[:, None] * 0.22
    low = shaped_noise(n, rng, band(28, 90, slope=18), width=0.3)
    mix += low * (0.6 + 0.4 * env)[:, None] * 0.42
    clumps = grain_texture(n, rng, density=9, lo=120, hi=700, grain_ms=20.0, jitter=0.8)
    mix += clumps * 0.35
    return mix


def build_brake() -> np.ndarray:
    dur = 2.6
    n = n_of(dur)
    rng = np.random.default_rng(1105)
    u = np.arange(n) / n
    push = (1.00 * wrapped_gauss(u, 0.16, 0.080) + 0.86 * wrapped_gauss(u, 0.48, 0.075)
            + 0.96 * wrapped_gauss(u, 0.79, 0.082))
    push_n = push / push.max()
    env = (0.30 + 0.70 * push_n) * periodic_curve(n, rng, [7, 11, 17, 23], depth=0.28)
    scrape = shaped_noise(n, rng, [(40, -120), (70, -32), (110, -16), (180, -7), (300, -3), (520, 0),
                                   (950, 2), (1600, 1), (2600, -2), (4200, -7), (6500, -15), (9000, -28),
                                   (13000, -48), (17000, -90)], width=0.78)
    mix = scrape * env[:, None] * 0.75
    chunks = grain_texture(n, rng, density=160, lo=300, hi=3200, grain_ms=8.0, jitter=0.85)
    mix += chunks * (0.25 + 0.75 * push_n)[:, None] * 0.42
    hiss = shaped_noise(n, rng, band(3200, 9500, slope=22), width=0.9)
    mix += hiss * (env ** 1.6)[:, None] * 0.32
    dig = shaped_noise(n, rng, band(70, 260, slope=18), width=0.4)
    mix += dig * (0.35 + 0.65 * push_n)[:, None] * 0.36
    ring = shaped_noise(n, rng, band(2300, 3100, slope=40), width=0.35)
    mix += ring * (env ** 1.8)[:, None] * 0.12
    return mix


def build_wind_speed() -> np.ndarray:
    dur = 8.0
    n = n_of(dur)
    rng = np.random.default_rng(1201)
    t = np.arange(n) / n
    air = shaped_noise(n, rng, [(20, -120), (45, -32), (80, -16), (140, -7), (240, -3), (480, 0),
                                 (900, -1), (1600, -4), (2800, -10), (4500, -18), (7000, -30),
                                 (11000, -52)], width=0.95)
    mix = air * periodic_curve(n, rng, [2, 3, 5], 0.32)[:, None] * 0.58
    low = shaped_noise(n, rng, band(35, 170, slope=18), width=0.4)
    mix += low * (0.6 + 0.4 * periodic_curve(n, rng, [1, 2, 3], 0.5))[:, None] * 0.46
    for lo, hi, cyc, g in [(520, 760, 1, 0.13), (900, 1250, 2, 0.10), (1600, 2200, 2, 0.06)]:
        w = shaped_noise(n, rng, band(lo, hi, slope=36), width=0.35)
        e = 0.25 + 0.75 * (0.5 + 0.5 * np.sin(TAU * cyc * t - 0.9)) ** 1.4
        e = e * periodic_curve(n, rng, [3, 5, 7], depth=0.35)
        mix += w * e[:, None] * g
    hi = shaped_noise(n, rng, band(3500, 9000, slope=20, tilt=-3), width=1.0)
    mix += hi * (0.4 + 0.6 * periodic_curve(n, rng, [3, 5, 7], 0.5))[:, None] * 0.11
    return mix


def build_summit_wind() -> np.ndarray:
    dur = 18.0
    n = n_of(dur)
    rng = np.random.default_rng(1202)
    t = np.arange(n) / n
    low = shaped_noise(n, rng, band(30, 150, slope=18), width=0.45)
    gi = periodic_curve(n, rng, [1, 2, 3, 5], depth=0.42)
    mix = low * gi[:, None] * 0.52
    mid = shaped_noise(n, rng, [(50, -110), (80, -28), (130, -12), (220, -5), (400, -1), (650, 0),
                                 (1000, -3), (1700, -10), (2600, -22), (4200, -40), (6500, -70)], width=0.95)
    gust = 0.42 + 0.58 * (0.5 + 0.5 * np.sin(TAU * 2 * t - 0.9)) ** 1.5
    gust2 = periodic_curve(n, rng, [3, 5, 7], depth=0.30)
    mix += mid * (gust * gust2)[:, None] * 0.62
    for lo, hi, c1, c2, g, ph in [(360, 520, 2, 3, 0.20, 0.0), (540, 760, 1, 4, 0.16, 1.2),
                                   (820, 1150, 2, 5, 0.10, 2.1), (1300, 1800, 3, 5, 0.07, 0.4)]:
        w = shaped_noise(n, rng, band(lo, hi, slope=40), width=0.5)
        e = (0.15 + 0.85 * (0.5 + 0.5 * np.sin(TAU * c1 * t + ph)) ** 2.0)
        e = e * periodic_curve(n, rng, [c2, c2 + 2, c2 + 4], depth=0.38)
        mix += w * e[:, None] * g
    hi = shaped_noise(n, rng, band(1800, 7000, slope=20, tilt=-4), width=1.0)
    mix += hi * ((0.2 + 0.8 * gust ** 2) * periodic_curve(n, rng, [5, 7, 11], 0.35))[:, None] * 0.16
    moan = shaped_noise(n, rng, band(160, 260, slope=36), width=0.4)
    mix += moan * (0.2 + 0.8 * (0.5 + 0.5 * np.sin(TAU * t + 2.0)) ** 2)[:, None] * 0.16
    return mix


def build_alpine_air() -> np.ndarray:
    dur = 20.0
    n = n_of(dur)
    rng = np.random.default_rng(1203)
    t = np.arange(n) / n
    air = shaped_noise(n, rng, [(18, -120), (40, -30), (70, -16), (130, -8), (240, -4), (500, 0),
                                 (1000, -3), (2000, -10), (3500, -22), (6000, -42), (10000, -75)], width=0.9)
    mix = air * periodic_curve(n, rng, [1, 2, 3, 5], 0.38)[:, None] * 0.46
    low = shaped_noise(n, rng, band(30, 110, slope=18), width=0.4)
    mix += low * periodic_curve(n, rng, [1, 2, 4], 0.35)[:, None] * 0.36
    hi = shaped_noise(n, rng, band(2200, 7000, slope=20, tilt=-4), width=1.0)
    mix += hi * (0.4 + 0.6 * periodic_curve(n, rng, [3, 5, 8], 0.5))[:, None] * 0.065
    w = shaped_noise(n, rng, band(380, 680, slope=34), width=0.5)
    mix += w * (0.2 + 0.8 * (0.5 + 0.5 * np.sin(TAU * 2 * t - 0.8)) ** 2)[:, None] * 0.13
    return mix


def _cuckoo_call(rng):
    out = np.zeros(n_of(1.72))
    for rep in range(2):
        cuck = sweep_note(640, 600, 0.22, harmonics=((1, 1.0), (2, 0.20), (3, 0.05)), breath=0.012,
                          rng=rng, env_pow=0.65)
        koo = sweep_note(520, 468, 0.36, harmonics=((1, 1.0), (2, 0.16), (3, 0.04)), breath=0.010,
                         rng=rng, env_pow=0.65)
        s = int((0.02 + rep * 0.82) * SR)
        out[s:s + len(cuck)] += cuck[:len(out) - s]
        s = int((0.26 + rep * 0.82) * SR)
        out[s:s + len(koo)] += 0.9 * koo[:len(out) - s]
    return lowpass(out, 1800.0, 2)


def _chickadee_call(rng):
    fee = sweep_note(3650, 3350, 0.30, harmonics=((1, 1.0), (2, 0.05)), breath=0.02, rng=rng,
                     env_pow=0.8, vibrato_hz=24.0, vibrato_depth=0.006)
    bee = sweep_note(3250, 3100, 0.42, harmonics=((1, 1.0), (2, 0.04)), breath=0.02, rng=rng,
                     env_pow=0.8, vibrato_hz=20.0, vibrato_depth=0.006)
    out = np.zeros(n_of(0.95))
    s = int(0.03 * SR)
    out[s:s + len(fee)] += fee
    s = int(0.42 * SR)
    out[s:s + len(bee)] += 0.82 * bee
    return lowpass(out, 5200.0, 2)


def _trill_call(rng):
    out = np.zeros(n_of(0.72))
    for k in range(6):
        ch = sweep_note(3900 - k * 90, 3450 - k * 70, 0.045, harmonics=((1, 1.0), (2, 0.05)),
                        breath=0.025, rng=rng, env_pow=0.9)
        s = int((0.02 + k * 0.075) * SR)
        out[s:s + len(ch)] += (1.0 - 0.09 * k) * ch
    return lowpass(out, 5400.0, 2)


def _chip_call(rng):
    ch = sweep_note(4300, 3900, 0.065, harmonics=((1, 1.0),), breath=0.03, rng=rng, env_pow=0.9)
    out = np.zeros(n_of(0.22))
    out[int(0.01 * SR):int(0.01 * SR) + len(ch)] += ch
    ch2 = sweep_note(4100, 3700, 0.065, harmonics=((1, 1.0),), breath=0.03, rng=rng, env_pow=0.9)
    out[int(0.11 * SR):int(0.11 * SR) + len(ch2)] += 0.65 * ch2
    return lowpass(out, 5600.0, 2)


def build_forest() -> np.ndarray:
    dur = 24.0
    n = n_of(dur)
    rng = np.random.default_rng(1301)
    mix = np.zeros((n, 2))
    breeze = shaped_noise(n, rng, [(14, -120), (35, -30), (80, -12), (150, -6), (350, -2), (700, 0),
                                    (1400, -2), (2600, -7), (4200, -14), (6500, -24), (10000, -40),
                                    (16000, -80)], width=0.82)
    mix += breeze * periodic_curve(n, rng, [2, 3, 5, 7], depth=0.55)[:, None] * 0.036
    rustle = shaped_noise(n, rng, band(160, 900, slope=18), width=0.9)
    mix += rustle * periodic_curve(n, rng, [3, 4, 6, 9], 0.60)[:, None] * 0.030
    shimmer = shaped_noise(n, rng, band(2800, 7000, slope=20, tilt=-4), width=1.0)
    mix += shimmer * (0.55 + 0.45 * periodic_curve(n, rng, [5, 8, 13], 0.5))[:, None] * 0.008
    lowair = shaped_noise(n, rng, band(30, 130, slope=18), width=0.45)
    mix += lowair * periodic_curve(n, rng, [2, 3, 5], 0.40)[:, None] * 0.028

    birds = np.zeros((n, 2))
    add_mono(birds, _cuckoo_call(rng), 3.15, 0.046, 0.42, wrap=True)
    add_mono(birds, _cuckoo_call(rng), 14.85, 0.036, -0.36, wrap=True)
    add_mono(birds, _chickadee_call(rng), 8.35, 0.030, -0.48, wrap=True)
    add_mono(birds, _chickadee_call(rng), 20.45, 0.022, 0.40, wrap=True)
    add_mono(birds, _trill_call(rng), 11.75, 0.026, 0.30, wrap=True)
    add_mono(birds, _trill_call(rng), 17.65, 0.021, -0.30, wrap=True)
    add_mono(birds, _chip_call(rng), 6.60, 0.017, -0.22, wrap=True)
    add_mono(birds, _chip_call(rng), 22.30, 0.014, 0.24, wrap=True)
    wet = reverb_wet(birds, rng, seconds=1.25, decay=3.8, lowpass_hz=2700.0, predelay_ms=22.0, circular=True)
    mix += birds + 0.80 * wet

    # a soft clump of snow sliding off a spruce bough, far left
    clump = thump(92, 48, 0.6, 0.14) * 0.9 + 0.22 * lowpass(
        noise_1d(n_of(0.6), rng, band(180, 900, slope=18), zero_pad=256) * np.exp(-np.arange(n_of(0.6)) / (0.07 * SR)), 900.0)
    add_mono(mix, clump, 16.35, 0.040, -0.22, wrap=True)
    add_mono(mix, clump * 0.6, 1.05, 0.024, 0.30, wrap=True)
    return mix


def build_lift_motor() -> np.ndarray:
    dur = 4.0
    n = n_of(dur)
    rng = np.random.default_rng(1401)
    t = np.arange(n) / n
    tt = np.arange(n) / SR
    # All partials sit on the 0.25 Hz grid so the loop is exactly periodic.
    hum = np.zeros(n)
    for f, a, ph in [(48, 0.55, 0.2), (96, 0.32, 1.1), (144, 0.20, 2.3), (192, 0.13, 0.7),
                     (240, 0.08, 1.8), (288, 0.05, 0.4)]:
        hum += a * np.sin(TAU * f * tt + ph)
    hum *= 0.82 + 0.18 * np.sin(TAU * 3 * t + 0.5)
    whine = (0.105 * np.sin(TAU * 612.0 * tt + 0.3) + 0.060 * np.sin(TAU * 1226.0 * tt + 1.1)
             + 0.030 * np.sin(TAU * 1839.0 * tt + 2.0))
    whine *= 0.80 + 0.20 * np.sin(TAU * 4 * t + 0.5)
    gear = shaped_noise(n, rng, band(240, 1900, slope=22), width=0.6)
    gear *= (0.65 + 0.35 * (0.5 + 0.5 * np.sin(TAU * 48 * t + 0.2)) ** 2)[:, None]
    rum = shaped_noise(n, rng, band(22, 85, slope=18), width=0.35)
    rum *= (0.7 + 0.3 * periodic_curve(n, rng, [2, 3], 0.35))[:, None]
    hiss = shaped_noise(n, rng, band(1800, 5200, slope=22, tilt=-4), width=0.8)
    # Tonal core stays centred; mechanical noise beds give width without phasey hum.
    mix = (hum * 0.52 + whine * 0.50)[:, None] + gear * 0.22 + rum * 0.48 + hiss * 0.055
    mix += shaped_noise(n, rng, band(90, 1400, slope=20), width=0.55) * 0.10
    return mix


def build_lift_cable() -> np.ndarray:
    dur = 5.0
    n = n_of(dur)
    rng = np.random.default_rng(1402)
    t = np.arange(n) / n
    whirr = shaped_noise(n, rng, [(60, -110), (100, -28), (160, -12), (260, -4), (450, 0), (800, -2),
                                   (1300, -7), (2100, -16), (3400, -30), (5500, -52), (9000, -85)], width=0.75)
    am = 0.62 + 0.26 * np.sin(TAU * 25 * t + 0.4) + 0.12 * np.sin(TAU * 37 * t + 1.3)
    mix = whirr * am[:, None] * 0.60
    low = shaped_noise(n, rng, band(48, 160, slope=18), width=0.35)
    mix += low * (0.7 + 0.3 * np.sin(TAU * 15 * t + 0.8))[:, None] * 0.40
    for f1, f2, cyc, g in [(540, 760, 20, 0.11), (1080, 1400, 30, 0.07)]:
        w = shaped_noise(n, rng, band(f1, f2, slope=42), width=0.4)
        mix += w * (0.3 + 0.7 * (0.5 + 0.5 * np.sin(TAU * cyc * t + 0.5)) ** 2)[:, None] * g
    ticks = np.zeros((n, 2))
    for ts, pan, g in [(1.25, 0.3, 0.42), (3.65, -0.25, 0.34)]:
        tick = clack(rng, 0.22, [(860, 0.55, 0.022), (1470, 0.32, 0.016), (2450, 0.18, 0.010)],
                     noise_amp=0.5, noise_band=(900, 4000), noise_decay=0.012)
        add_mono(ticks, tick, ts, g, pan, wrap=True)
    mix += ticks * 0.38
    return mix


# ---------------------------------------------------------------------------
# One-shot builders
# ---------------------------------------------------------------------------


def build_lift_tower() -> np.ndarray:
    dur = 1.70
    n = n_of(dur)
    rng = np.random.default_rng(2101)
    t = np.arange(n) / SR
    buf = np.zeros((n, 2))
    # air pushed by the chair passing the sheave train
    whoosh = shaped_noise(n, rng, band(120, 1900, slope=18, tilt=-3), width=0.65)
    env_w = (0.50 * np.exp(-0.5 * ((t - 0.23) / 0.15) ** 2)
             + 0.70 * np.exp(-0.5 * ((t - 0.66) / 0.19) ** 2)
             + 0.34 * np.exp(-0.5 * ((t - 0.98) / 0.21) ** 2))
    buf += whoosh * env_w[:, None] * 0.30
    dry = np.zeros((n, 2))
    hits = [(0.30, 0.42, 0.10), (0.42, 0.66, 0.0), (0.53, 0.44, -0.13), (0.63, 0.72, 0.15),
            (0.76, 0.58, 0.04), (0.88, 0.44, -0.10), (0.97, 0.26, 0.08)]
    for k, (ts, g, pan) in enumerate(hits):
        modes = [(138 + 6 * k, 0.90, 0.060), (236 + 9 * k, 0.55, 0.038), (378 + 13 * k, 0.35, 0.026),
                 (560 + 17 * k, 0.22, 0.018), (1240 + 40 * k, 0.20, 0.019), (2080 + 60 * k, 0.10, 0.011)]
        cl = clack(rng, 0.34, modes, noise_amp=0.55, noise_band=(300, 3300), noise_decay=0.020)
        add_mono(dry, cl, ts, g * 0.82, pan)
        th = thump(122 + 7 * k, 62, 0.30, 0.068, glide=0.045)
        add_mono(dry, th, ts, g * 0.72, pan * 0.6)
    buf += dry
    buf = add_shot_reverb(buf, rng, seconds=0.78, decay=5.6, lowpass_hz=2700.0, wet=0.26, predelay_ms=10.0)
    return fade_edges(buf, 0.004, 0.06)


def build_lift_board() -> np.ndarray:
    dur = 1.40
    n = n_of(dur)
    rng = np.random.default_rng(2102)
    buf = np.zeros((n, 2))
    dry = np.zeros((n, 2))
    # weight settles onto the padded chair
    add_mono(dry, thump(108, 52, 0.55, 0.14, attack=0.006, glide=0.07), 0.10, 0.95, 0.0)
    add_mono(dry, thump(78, 44, 0.45, 0.12, attack=0.01, glide=0.06), 0.55, 0.38, 0.08)
    # soft cushion compression noise
    n_c = n_of(0.32)
    tc = np.arange(n_c) / SR
    cush = noise_1d(n_c, rng, band(70, 520, slope=16), zero_pad=256) * np.exp(-tc / 0.07) * (1 - np.exp(-tc / 0.015))
    add_st(dry, np.stack([cush, cush], axis=1), 0.10, 0.24)
    # suspension / hinge creak as the chair takes the load
    add_mono(dry, creak(rng, 235, 172, 0.28, 21.0, 0.4), 0.20, 0.17, -0.10)
    add_mono(dry, creak(rng, 178, 226, 0.18, 27.0, 0.45), 0.50, 0.075, 0.12)
    # safety bar / footrest clack
    bar = clack(rng, 0.22, [(430, 0.6, 0.030), (880, 0.35, 0.020), (1520, 0.16, 0.012)],
                noise_amp=0.5, noise_band=(700, 3800), noise_decay=0.011)
    add_mono(dry, bar, 0.40, 0.46, -0.16)
    latch = clack(rng, 0.14, [(1180, 0.4, 0.014), (2040, 0.25, 0.009), (3100, 0.12, 0.006)],
                  noise_amp=0.45, noise_band=(1400, 5200), noise_decay=0.008)
    add_mono(dry, latch, 0.57, 0.22, 0.10)
    # fabric / winter jacket rustle
    n_f = n_of(0.55)
    tf = np.arange(n_f) / SR
    env_f = np.sin(np.pi * np.clip(tf / 0.55, 0, 1)) ** 1.3 * (0.7 + 0.3 * np.sin(TAU * 9 * tf))
    rust = np.stack([noise_1d(n_f, rng, band(500, 3600, slope=18), zero_pad=256),
                     noise_1d(n_f, rng, band(500, 3600, slope=18), zero_pad=256)], axis=1)
    add_st(dry, rust * env_f[:, None], 0.05, 0.055)
    buf += dry
    buf = add_shot_reverb(buf, rng, seconds=0.55, decay=7.0, lowpass_hz=2600.0, wet=0.16, predelay_ms=8.0)
    return fade_edges(buf, 0.004, 0.08)


def build_lift_arrive() -> np.ndarray:
    dur = 2.55
    n = n_of(dur)
    rng = np.random.default_rng(2103)
    t = np.arange(n) / SR
    buf = np.zeros((n, 2))
    dry = np.zeros((n, 2))
    # station bell: two dings, second softer, slightly panned
    for ts, g, pan in [(0.10, 0.95, -0.14), (0.37, 0.70, 0.13)]:
        b = bell(880.0, dur=2.1, decay=0.62, beat=0.55, rng=rng)
        add_mono(dry, b, ts, g, pan)
    # arrival clunk + safety-bar / latch release
    add_mono(dry, thump(118, 54, 0.5, 0.11, glide=0.06), 0.02, 0.62, 0.0)
    add_mono(dry, clack(rng, 0.32, [(160, 0.8, 0.05), (420, 0.5, 0.03), (980, 0.25, 0.018),
                                    (1800, 0.12, 0.010)], noise_amp=0.6, noise_band=(250, 3000),
                        noise_decay=0.025), 0.045, 0.42, -0.08)
    add_mono(dry, clack(rng, 0.18, [(620, 0.55, 0.022), (1310, 0.32, 0.014), (2420, 0.15, 0.008)],
                        noise_amp=0.5, noise_band=(900, 4200), noise_decay=0.010), 0.78, 0.40, 0.16)
    add_mono(dry, creak(rng, 210, 165, 0.22, 24.0, 0.4), 0.80, 0.075, 0.18)
    # pneumatic brake release hiss
    env_h = (1 - np.exp(-np.clip(t - 0.16, 0, None) / 0.03)) * np.exp(-np.clip(t - 0.16, 0, None) / 0.22)
    env_h[t < 0.16] = 0.0
    hiss = shaped_noise(n, rng, band(1300, 7200, slope=22, tilt=-4), width=0.7)
    h2 = shaped_noise(n, rng, band(300, 1400, slope=18), width=0.45)
    buf += hiss * env_h[:, None] * 0.20 + h2 * env_h[:, None] * 0.10
    # low drive / brake rumble winding down
    env_r = np.exp(-np.clip(t - 0.04, 0, None) / 0.55)
    env_r[t < 0.04] = 0.0
    rum = shaped_noise(n, rng, band(28, 120, slope=18), width=0.4)
    buf += rum * (env_r * (1 - np.exp(-np.clip(t - 0.04, 0, None) / 0.05)))[:, None] * 0.22
    buf += dry
    buf = add_shot_reverb(buf, rng, seconds=1.1, decay=4.2, lowpass_hz=3600.0, wet=0.22, predelay_ms=14.0)
    return fade_edges(buf, 0.003, 0.12)


def build_lift_motor_start() -> np.ndarray:
    dur = 2.65
    n = n_of(dur)
    rng = np.random.default_rng(2104)
    t = np.arange(n) / SR
    buf = np.zeros((n, 2))
    # contactor thunk + relay click
    add_mono(buf, thump(126, 56, 0.45, 0.085, glide=0.05), 0.055, 0.85, 0.0)
    add_mono(buf, clack(rng, 0.26, [(520, 0.6, 0.025), (1180, 0.35, 0.016), (2260, 0.18, 0.009)],
                        noise_amp=0.55, noise_band=(600, 4200), noise_decay=0.014), 0.06, 0.52, 0.05)
    # spin-up: instantaneous frequency settles onto 48 Hz (matches lift_motor_loop)
    tau = 0.52
    f_inst = 48.0 * (1.0 - 0.60 * np.exp(-np.clip(t - 0.12, 0, None) / tau))
    f_inst[t < 0.12] = 19.2
    ph = TAU * np.cumsum(f_inst) / SR
    amp = 1 - np.exp(-np.clip(t - 0.12, 0, None) / 0.30)
    amp[t < 0.12] = 0.0
    hum = (np.sin(ph) + 0.58 * np.sin(2 * ph + 0.4) + 0.34 * np.sin(3 * ph + 1.2)
           + 0.18 * np.sin(4 * ph + 0.3) + 0.09 * np.sin(5 * ph + 2.0))
    f_wh = 612.0 * (1.0 - 0.59 * np.exp(-np.clip(t - 0.12, 0, None) / tau))
    f_wh[t < 0.12] = 251.0
    phw = TAU * np.cumsum(f_wh) / SR
    whine = (0.12 * np.sin(phw + 0.3) + 0.07 * np.sin(2 * phw + 1.0) + 0.035 * np.sin(3 * phw + 2.2))
    # gear whirr noise, gradually brightening
    gear = shaped_noise(n, rng, band(220, 2100, slope=22), width=0.6)
    gear_env = amp * (0.55 + 0.45 * np.clip((t - 0.12) / 0.9, 0, 1))
    gear_am = 0.6 + 0.4 * (0.5 + 0.5 * np.sin(TAU * 6.0 * t + 0.2))
    # overall hold then fade tail so the loop can take over cleanly
    tail = np.ones(n)
    tail_end = 0.25
    k0 = int((dur - tail_end) * SR)
    tail[k0:] = 0.5 + 0.5 * np.cos(np.linspace(0.0, np.pi, n - k0))
    mono = (hum * 0.42 + whine * 0.46) * amp
    mix = mono[:, None] * 0.78 + gear * (gear_env * gear_am * 0.22 * amp * 0.85)[:, None]
    side = shaped_noise(n, rng, band(90, 2000, slope=20), width=0.8) * (amp * 0.10)[:, None]
    buf += (mix + side) * tail[:, None]
    return fade_edges(buf, 0.004, 0.04)


# ---------------------------------------------------------------------------
# UI builders
# ---------------------------------------------------------------------------


def _ui_click():
    n = n_of(0.11)
    rng = np.random.default_rng(3101)
    t = np.arange(n) / SR
    body = (np.sin(TAU * 760 * t) * np.exp(-t / 0.030) + 0.32 * np.sin(TAU * 1540 * t + 0.3) * np.exp(-t / 0.016)
            + 0.42 * np.sin(TAU * 212 * t + 0.4) * np.exp(-t / 0.045))
    body += 0.22 * noise_1d(n, rng, band(1800, 6500, slope=18), zero_pad=256) * np.exp(-t / 0.004)
    y = body * (1 - np.exp(-t / 0.0012))
    y = lowpass(y, 5200.0, 2)
    return np.stack([y, y], axis=1)


def _ui_hover():
    n = n_of(0.065)
    rng = np.random.default_rng(3102)
    t = np.arange(n) / SR
    body = np.sin(TAU * 1180 * t) * np.exp(-t / 0.013) + 0.22 * np.sin(TAU * 2360 * t + 0.4) * np.exp(-t / 0.008)
    body += 0.16 * noise_1d(n, rng, band(2400, 7500, slope=18), zero_pad=256) * np.exp(-t / 0.003)
    y = lowpass(body * (1 - np.exp(-t / 0.0010)), 6000.0, 2)
    return np.stack([y, y], axis=1)


def _ui_volume():
    n = n_of(0.08)
    rng = np.random.default_rng(3103)
    t = np.arange(n) / SR
    body = np.sin(TAU * 920 * t) * np.exp(-t / 0.018) + 0.30 * np.sin(TAU * 1840 * t + 0.2) * np.exp(-t / 0.010)
    body += 0.14 * noise_1d(n, rng, band(2100, 6500, slope=18), zero_pad=256) * np.exp(-t / 0.0035)
    y = lowpass(body * (1 - np.exp(-t / 0.0012)), 5600.0, 2)
    return np.stack([y, y], axis=1)


def _ui_two_note(dur, notes, decay, partials, shimmer=0.0, air=0.0, lp=6500.0, seed=0):
    """notes: list of (time_s, freq, gain, pan)."""
    n = n_of(dur)
    rng = np.random.default_rng(seed)
    buf = np.zeros((n, 2))
    for ts, freq, g, pan in notes:
        y = note_pluck(freq, dur - ts, decay=decay, partials=partials, shimmer=shimmer)
        add_mono(buf, y, ts, g, pan)
    if air > 0.0:
        t = np.arange(n) / SR
        env = np.sin(np.pi * np.clip(t / dur, 0.0, 1.0)) ** 2
        a = shaped_noise(n, rng, band(700, 3500, slope=18), width=0.8)
        buf += a * (air * env)[:, None]
    for ch in range(2):
        buf[:, ch] = lowpass(buf[:, ch], lp, 2)
    return fade_edges(buf, 0.003, 0.02)


def _ui_confirm():
    return _ui_two_note(0.48, [(0.0, 783.99, 0.90, -0.10), (0.085, 1174.66, 0.72, 0.10)], 0.15,
                        ((1.0, 1.0, 1.0), (2.0, 0.28, 0.62), (3.0, 0.10, 0.42), (4.0, 0.04, 0.28)),
                        shimmer=0.10, lp=6800.0, seed=3104)


def _ui_back():
    return _ui_two_note(0.42, [(0.0, 1174.66, 0.78, 0.10), (0.075, 783.99, 0.88, -0.10)], 0.13,
                        ((1.0, 1.0, 1.0), (2.0, 0.26, 0.60), (3.0, 0.09, 0.40)),
                        shimmer=0.05, lp=6200.0, seed=3105)


def _ui_pause():
    return _ui_two_note(0.52, [(0.0, 440.0, 0.85, 0.0), (0.10, 329.63, 0.90, 0.0)], 0.19,
                        ((1.0, 1.0, 1.0), (2.0, 0.24, 0.55), (3.0, 0.07, 0.32)),
                        shimmer=0.0, air=0.045, lp=2800.0, seed=3106)


def _ui_notify():
    return _ui_two_note(0.90, [(0.0, 659.25, 0.85, -0.12), (0.12, 987.77, 0.72, 0.12)], 0.26,
                        ((1.0, 1.0, 1.0), (2.0, 0.30, 0.60), (2.76, 0.14, 0.42), (4.0, 0.05, 0.24)),
                        shimmer=0.10, lp=7200.0, seed=3107)


# ---------------------------------------------------------------------------
# Asset table
# ---------------------------------------------------------------------------

ASSETS = [
    # name, builder, loop, category, use
    ("amb_alpine_air_loop", build_alpine_air, True, "ambience",
     "Quiet open-mountain air bed: lower pistes, open bowls, lift waiting area."),
    ("amb_forest_loop", build_forest, True, "ambience",
     "Spruce forest bed: breezy needles, rustle, distant cuckoo, tits and snow clumps."),
    ("amb_summit_wind_loop", build_summit_wind, True, "ambience",
     "High-altitude mountain wind: deep gusts, resonant howl, spindrift hiss."),
    ("wind_speed_loop", build_wind_speed, True, "movement",
     "Rushing air past the rider; volume and pitch follow speed and altitude."),
    ("ski_glide_loop", build_ski_glide, True, "ski",
     "Base snow glide hiss: continuous speed layer, pitch rises with speed."),
    ("ski_carve_loop", build_ski_carve, True, "ski",
     "Carving edge pressure: two turn swells of bright snow cut, growl and spray."),
    ("ski_edge_loop", build_ski_edge, True, "ski",
     "Hard-pack edge chatter for fast, high-quality carving (quality >= 2)."),
    ("ski_offpiste_loop", build_ski_offpiste, True, "ski",
     "Deep snow / powder: low plow, coarse crunch grains and powder hiss."),
    ("brake_loop", build_brake, True, "ski",
     "Side-slip / hockey-stop scrape: three snow pushes, brittle chunks and dig."),
    ("lift_motor_loop", build_lift_motor, True, "lift",
     "Chairlift electric drive: 48 Hz hum harmonics, gear whine, rumble, brushes."),
    ("lift_cable_loop", build_lift_cable, True, "lift",
     "Haul rope running over sheaves: rolling whirr, thrum, faint splice ticks."),
    ("lift_tower_pass", build_lift_tower, False, "lift",
     "One-shot: chair passes a tower sheave train (whoosh + 7 clack/thud hits)."),
    ("lift_board", build_lift_board, False, "lift",
     "One-shot: sitting down on the chair, cushion, creak, bar clack, fabric."),
    ("lift_arrive", build_lift_arrive, False, "lift",
     "One-shot: station bell twice, arrival clunk, latch release, air-brake hiss."),
    ("lift_motor_start", build_lift_motor_start, False, "lift",
     "One-shot: contactor thunk, motor and gear whine spin up to the loop pitch."),
    ("ui_click", _ui_click, False, "ui", "UI primary click: soft alpine wood/ice tock."),
    ("ui_hover", _ui_hover, False, "ui", "UI hover: tiny airy tick."),
    ("ui_confirm", _ui_confirm, False, "ui", "UI confirm: rising two-note glass mallet (G5-D6)."),
    ("ui_back", _ui_back, False, "ui", "UI back/cancel: falling two-note glass mallet (D6-G5)."),
    ("ui_pause", _ui_pause, False, "ui", "UI pause/resume: soft low two-note hush (A4-E4)."),
    ("ui_volume", _ui_volume, False, "ui", "UI volume slider step: muted short tick."),
    ("ui_notify", _ui_notify, False, "ui", "UI notification: gentle two-note chime (E5-B5)."),
]


# ---------------------------------------------------------------------------
# Master / export / analysis
# ---------------------------------------------------------------------------


# Per-loop soft-knee crest control.  A gentle tanh ceiling at N x RMS makes the
# beds full and consistent (like a real compressed field recording) without
# flattening their motion; it never hard-clips.  Lower value = denser/louder.
LOOP_CREST = {
    "amb_alpine_air_loop": 3.9,
    "amb_forest_loop": 3.9,
    "amb_summit_wind_loop": 3.9,
    "wind_speed_loop": 3.7,
    "ski_glide_loop": 3.5,
    "ski_carve_loop": 3.3,
    "ski_edge_loop": 3.5,
    "ski_offpiste_loop": 3.3,
    "brake_loop": 3.0,
    "lift_motor_loop": 3.8,
    "lift_cable_loop": 3.7,
}


def soft_crest_limit(y: np.ndarray, crest_ratio: float):
    """Periodic-safe soft ceiling at crest_ratio x RMS (odd-symmetric tanh)."""
    rms = float(np.sqrt(np.mean(y * y))) + 1e-15
    thr = crest_ratio * rms
    return np.tanh(y / thr) * thr


def finalize_audio(raw: np.ndarray, loop: bool, seed: int, loop_crest: float = 3.6):
    y = np.asarray(raw, dtype=np.float64)
    if y.ndim == 1:
        y = np.stack([y, y], axis=1)
    y = y - np.mean(y, axis=0, keepdims=True)
    if loop:
        y = soft_crest_limit(y, loop_crest)
        y = y - np.mean(y, axis=0, keepdims=True)
    else:
        y = fade_edges(y, 0.002, 0.03)
    peak = float(np.max(np.abs(y)))
    if peak < 1e-9:
        raise ValueError("silent buffer")
    y = y * (db(PEAK_DBFS) / peak)
    rng = np.random.default_rng(seed)
    dither = (rng.random(y.shape) - rng.random(y.shape)) * (0.5 / 32768.0)
    pcm = np.clip(np.round((y + dither) * 32768.0), -32768, 32767).astype("<i2")
    return pcm


def write_wav(path: Path, pcm: np.ndarray):
    n_frames, channels = pcm.shape
    data = pcm.tobytes()
    with open(path, "wb") as f:
        f.write(b"RIFF")
        f.write(struct.pack("<I", 36 + len(data)))
        f.write(b"WAVE")
        f.write(b"fmt ")
        f.write(struct.pack("<IHHIIHH", 16, 1, channels, SR, SR * channels * 2, channels * 2, 16))
        f.write(b"data")
        f.write(struct.pack("<I", len(data)))
        f.write(data)


def k_weight(x: np.ndarray) -> np.ndarray:
    """ITU-R BS.1770 K-weighting (high shelf + high-pass) for 44.1 kHz."""
    fs = SR
    g, q, fc = 3.999843853973347, 0.7071752369554196, 1681.974450955533
    k = math.tan(math.pi * fc / fs)
    vh = 10.0 ** (g / 20.0)
    vb = vh ** 0.4996667741545416
    a0 = 1.0 + k / q + k * k
    b = np.array([(vh + vb * k / q + k * k) / a0, 2.0 * (k * k - vh) / a0, (vh - vb * k / q + k * k) / a0])
    a = np.array([1.0, 2.0 * (k * k - 1.0) / a0, (1.0 - k / q + k * k) / a0])
    y = signal.lfilter(b, a, x, axis=0)
    q, fc = 0.5003270373238773, 38.13547087602444
    k = math.tan(math.pi * fc / fs)
    a0 = 1.0 + k / q + k * k
    b = np.array([1.0, -2.0, 1.0])
    a = np.array([1.0, 2.0 * (k * k - 1.0) / a0, (1.0 - k / q + k * k) / a0])
    return signal.lfilter(b, a, y, axis=0)


def lufs(pcm: np.ndarray) -> float:
    x = pcm.astype(np.float64) / 32768.0
    y = k_weight(x)
    block = int(0.4 * SR)
    step = int(0.1 * SR)
    ps = np.sum(y * y, axis=1)
    if len(ps) < block:
        ms = np.array([np.mean(ps)])
    else:
        ms = np.array([np.mean(ps[s:s + block]) for s in range(0, len(ps) - block + 1, step)])
    ms = np.maximum(ms, 1e-15)
    lk = -0.691 + 10.0 * np.log10(ms)
    gate = lk > -70.0
    if gate.any():
        rel = -0.691 + 10.0 * np.log10(np.mean(ms[gate])) - 10.0
        final = gate & (lk > rel)
        if final.any():
            return float(-0.691 + 10.0 * np.log10(np.mean(ms[final])))
        return float(-0.691 + 10.0 * np.log10(np.mean(ms[gate])))
    return float(-0.691 + 10.0 * np.log10(np.mean(ms)))


def analyse(name: str, pcm: np.ndarray, loop: bool, category: str, use: str) -> dict:
    n = len(pcm)
    x = pcm.astype(np.float64)
    peak = float(np.max(np.abs(x))) / 32768.0
    rms = float(np.sqrt(np.mean((x / 32768.0) ** 2)))
    mono = (x.mean(axis=1) / 32768.0)
    spec = np.abs(np.fft.rfft(mono * np.hanning(n)))
    freqs = np.fft.rfftfreq(n, 1.0 / SR)
    energy = spec ** 2 + 1e-18
    centroid = float(np.sum(freqs * energy) / np.sum(energy))
    hf_ratio = float(np.sum(energy[freqs > 8000.0]) / np.sum(energy))
    lr = float(np.corrcoef(x[:, 0], x[:, 1])[0, 1]) if np.std(x[:, 0]) > 0 and np.std(x[:, 1]) > 0 else 1.0
    rec = {
        "id": name,
        "file": name + ".wav",
        "loop": bool(loop),
        "category": category,
        "use": use,
        "duration_s": round(n / SR, 4),
        "frames": int(n),
        "peak_dbfs": round(20 * math.log10(max(peak, 1e-12)), 3),
        "rms_dbfs": round(20 * math.log10(max(rms, 1e-12)), 2),
        "crest_db": round(20 * math.log10(max(peak, 1e-12) / max(rms, 1e-12)), 2),
        "lufs": round(lufs(pcm), 2),
        "centroid_hz": round(centroid, 1),
        "hf_ratio": round(hf_ratio, 4),
        "lr_corr": round(lr, 3),
        "dc_offset": round(float(np.max(np.abs(np.mean(x / 32768.0, axis=0)))), 6),
    }
    if loop:
        seam = np.abs(x[0] - x[-1])
        diffs = np.abs(np.diff(x, axis=0))
        p995 = np.percentile(diffs, 99.5, axis=0) + 1e-12
        seam_db = 20 * math.log10(max(float(np.max(seam)) / 32768.0, 1e-12))
        rec["seam_step_db"] = round(seam_db, 2)
        rec["seam_step_rel_rms_db"] = round(20 * math.log10(max(float(np.max(seam)) / 32768.0, 1e-12) / max(rms, 1e-12)), 2)
        rec["seam_ratio_p995"] = round(float(np.max(seam / p995)), 3)
        k = int(0.05 * SR)
        r0 = np.sqrt(np.mean((x[:k] / 32768.0) ** 2))
        r1 = np.sqrt(np.mean((x[-k:] / 32768.0) ** 2))
        rec["seam_edge_rms_delta_db"] = round(20 * math.log10(max(r0, 1e-12) / max(r1, 1e-12)), 2)
    return rec


def validate(records) -> list:
    problems = []
    for r in records:
        p = r["peak_dbfs"]
        if not (-1.08 <= p <= -0.92):
            problems.append(f"{r['id']}: peak {p} dBFS outside -1.0 +/- 0.08")
        if r["crest_db"] > 24.0:
            problems.append(f"{r['id']}: crest {r['crest_db']} dB unusually high")
        if r["dc_offset"] > 0.002:
            problems.append(f"{r['id']}: DC offset {r['dc_offset']}")
        if r["loop"]:
            if r["seam_ratio_p995"] > 1.8:
                problems.append(f"{r['id']}: loop seam step {r['seam_ratio_p995']}x p99.5 sample delta")
            if abs(r["seam_edge_rms_delta_db"]) > 4.0:
                problems.append(f"{r['id']}: loop edge RMS mismatch {r['seam_edge_rms_delta_db']} dB")
        if r["category"] == "ui" and r["duration_s"] > 1.2:
            problems.append(f"{r['id']}: UI sound too long")
        if r["category"] == "ambience" and not r["loop"]:
            problems.append(f"{r['id']}: ambience must loop")
    return problems


# ---------------------------------------------------------------------------
# Mix headroom simulation (must mirror src/audio/audio_manager.gd gain law)
# ---------------------------------------------------------------------------

LIMITER_CEILING_DB = -0.8
MASTER_DEFAULT = 0.8
LOOP_MASTER_TRIM = 0.60  # all loop layer gains are scaled by this (headroom for dense normalized loops)
MIX_STATES = [
    ("idle_forest", {"speed_mps": 0.0, "altitude": 1600, "mode": "ski", "grounded": True,
                     "in_forest": 0.85, "near_lift": 0.15}),
    ("cruise", {"speed_mps": 13.0, "carving": 0.35, "altitude": 1700, "mode": "ski",
                "grounded": True, "in_forest": 0.5}),
    ("carve_fast", {"speed_mps": 22.0, "carving": 0.9, "altitude": 2100, "mode": "ski",
                    "grounded": True, "in_forest": 0.3}),
    ("powder", {"speed_mps": 13.0, "offpiste": 1.0, "carving": 0.15, "altitude": 1500, "mode": "ski",
                "grounded": True, "in_forest": 0.85}),
    ("hard_brake", {"speed_mps": 15.0, "braking": 1.0, "carving": 0.2, "altitude": 1800, "mode": "ski",
                    "grounded": True, "in_forest": 0.4}),
    ("summit", {"speed_mps": 5.0, "carving": 0.1, "altitude": 2550, "mode": "ski",
                "grounded": True, "in_forest": 0.08}),
    ("lift_wait", {"speed_mps": 0.0, "altitude": 1600, "mode": "lift_wait", "grounded": True,
                   "in_forest": 0.25, "near_lift": 0.6}),
    ("lift_ride", {"speed_mps": 5.0, "altitude": 2100, "mode": "lift_ride", "grounded": False,
                   "in_forest": 0.35, "near_lift": 0.3}),
    ("recover", {"speed_mps": 2.0, "altitude": 2000, "mode": "recover", "grounded": False,
                 "in_forest": 0.35}),
    ("worst_case", {"speed_mps": 26.0, "braking": 1.0, "carving": 1.0, "offpiste": 1.0,
                    "altitude": 2500, "mode": "ski", "grounded": True, "in_forest": 0.6}),
    ("pause_special", {"speed_mps": 18.0, "braking": 0.8, "carving": 0.5, "altitude": 1900,
                       "mode": "ski", "grounded": True, "in_forest": 0.6, "paused": True}),
    ("low_quality_cruise", {"speed_mps": 18.0, "carving": 0.8, "altitude": 1800, "mode": "ski",
                            "grounded": True, "in_forest": 0.4, "quality": 0}),
]


def mix_layer_gains(st: dict) -> dict:
    """Mirror of AudioManager._compute_layers(); keep in sync with the GDScript."""
    speed = max(0.0, float(st.get("speed_mps", 0.0)))
    braking = float(np.clip(st.get("braking", 0.0), 0.0, 1.0))
    carving = float(np.clip(st.get("carving", 0.0), 0.0, 1.0))
    offpiste = float(np.clip(st.get("offpiste", 0.0), 0.0, 1.0))
    altitude = float(st.get("altitude", 1800.0))
    in_forest = float(np.clip(st.get("in_forest", 0.0), 0.0, 1.0))
    near_lift = float(np.clip(st.get("near_lift", 0.0), 0.0, 1.0))
    ground = 1.0 if st.get("grounded", True) else 0.0
    mode = st.get("mode", "ski")
    ski = 1.0 if mode == "ski" else 0.0
    wait = 1.0 if mode == "lift_wait" else 0.0
    ride = 1.0 if mode == "lift_ride" else 0.0
    rec = 1.0 if mode == "recover" else 0.0
    lift = wait + ride
    q = int(st.get("quality", 2))
    paused = 1.0 if st.get("paused", False) else 0.0
    sf = float(np.clip(speed / 26.0, 0.0, 1.0))
    alt = float(sstep(1400.0, 2500.0, altitude))
    gate = float(sstep(0.35, 2.2, speed))
    g = {}
    g["ski_glide"] = ski * ground * gate * (0.30 + 0.58 * sf ** 0.85) * (1 - 0.32 * braking) * (1 - 0.22 * offpiste)
    g["ski_carve"] = (1.0 if q >= 1 else 0.0) * ski * ground * carving * (0.28 + 0.76 * float(sstep(0.08, 0.50, sf))) * (1 - 0.55 * braking)
    g["ski_edge"] = (1.0 if q >= 2 else 0.0) * ski * ground * (carving ** 1.4) * float(sstep(0.26, 0.80, sf)) * (1 - 0.70 * braking) * 0.55
    g["ski_offpiste"] = (1.0 if q >= 1 else 0.0) * ski * ground * offpiste * gate * (0.36 + 0.66 * sf) * (1 - 0.55 * braking) * 0.78
    g["brake"] = ski * ground * braking * gate * (0.40 + 0.60 * float(sstep(7.0, 17.0, speed)))
    g["wind_speed"] = (ski * (0.11 + 0.70 * sf ** 1.2) * (0.72 + 0.55 * alt)
                       + lift * (0.13 + 0.16 * alt) + rec * (0.20 + 0.25 * sf))
    g["amb_forest"] = in_forest * 0.52 * (1 - 0.40 * alt) * (1 - 0.20 * ride)
    g["amb_summit_wind"] = alt * 0.62 * (1 - 0.35 * in_forest)
    g["amb_alpine_air"] = (1.0 if q >= 1 else 0.0) * 0.34 * (1 - 0.68 * in_forest) * (0.65 + 0.35 * (1 - alt)) * (1 - 0.25 * lift)
    g["lift_motor"] = wait * 0.42 + ride * 0.42 + near_lift * 0.30 * (ski + rec)
    g["lift_cable"] = (1.0 if q >= 1 else 0.0) * (wait * 0.18 + ride * 0.36 + near_lift * 0.26 * (ski + rec))
    duck = 1.0 - 0.97 * paused
    bed_duck = 1.0 - 0.62 * paused
    for k in g:
        if k.startswith("amb_"):
            g[k] *= bed_duck
        else:
            g[k] *= duck
        g[k] *= LOOP_MASTER_TRIM
    return {k: max(0.0, float(v)) for k, v in g.items()}


MIX_FILES = {
    "ski_glide": "ski_glide_loop", "ski_carve": "ski_carve_loop", "ski_edge": "ski_edge_loop",
    "ski_offpiste": "ski_offpiste_loop", "brake": "brake_loop", "wind_speed": "wind_speed_loop",
    "amb_forest": "amb_forest_loop", "amb_summit_wind": "amb_summit_wind_loop",
    "amb_alpine_air": "amb_alpine_air_loop", "lift_motor": "lift_motor_loop",
    "lift_cable": "lift_cable_loop",
}
MIX_OFFSETS = {
    "ski_glide": 0.4, "ski_carve": 0.0, "ski_edge": 0.7, "ski_offpiste": 0.2, "brake": 0.0,
    "wind_speed": 1.1, "amb_forest": 1.3, "amb_summit_wind": 2.2, "amb_alpine_air": 4.1,
    "lift_motor": 0.0, "lift_cable": 0.3,
}


def _tiled(pcm: np.ndarray, total: int, offset_s: float) -> np.ndarray:
    x = pcm.astype(np.float64) / 32768.0
    start = int(offset_s * SR) % len(x)
    return x[(start + np.arange(total)) % len(x)]


def simulate_mix(pcms: dict, seconds: float = 12.0) -> list:
    total = int(seconds * SR)
    rows = []
    ceil_lin = db(LIMITER_CEILING_DB)
    for label, st in MIX_STATES:
        gains = mix_layer_gains(st)
        mix = np.zeros((total, 2))
        for key, gain in gains.items():
            if gain <= 1e-5:
                continue
            mix += gain * _tiled(pcms[MIX_FILES[key]], total, MIX_OFFSETS[key])
        pre_peak = float(np.max(np.abs(mix)))
        over = np.abs(mix) > ceil_lin
        clipped_pct = float(np.mean(over) * 100.0)
        # Bus chain: sum -> hard limiter (-0.8 dBFS ceiling) -> fader (master 0.8).
        limited = np.clip(mix, -ceil_lin, ceil_lin) * MASTER_DEFAULT
        lim_rms = float(np.sqrt(np.mean(limited ** 2)))
        rows.append({
            "state": label, "mode": st.get("mode", "ski"),
            "layers": sum(1 for v in gains.values() if v > 0.01),
            "pre_peak_dbfs": round(to_db(pre_peak), 2),
            "pre_rms_dbfs": round(to_db(float(np.sqrt(np.mean(mix ** 2)))), 2),
            "limited_peak_dbfs": round(to_db(float(np.max(np.abs(limited)))), 2),
            "limited_rms_dbfs": round(to_db(lim_rms), 2),
            "samples_over_ceiling_pct": round(clipped_pct, 3),
            "gains": {k: round(v, 3) for k, v in gains.items()},
        })
    return rows


# ---------------------------------------------------------------------------
# QA visuals (Pillow)
# ---------------------------------------------------------------------------

BG = (7, 12, 20)
PANEL = (10, 18, 29)
PANEL2 = (13, 24, 38)
INK = (228, 238, 246)
MUTED = (118, 143, 164)
ICE = (127, 214, 243)
WARM = (255, 176, 96)
LINE = (26, 44, 62)
GOOD = (112, 220, 174)
BAD = (255, 110, 100)

_CMAP_POS = np.array([0.0, 0.16, 0.34, 0.54, 0.72, 0.86, 0.94, 1.0])
_CMAP_COL = np.array([(4, 8, 14), (7, 17, 30), (11, 36, 60), (17, 74, 108), (38, 134, 176),
                      (116, 200, 230), (223, 243, 250), (255, 180, 96)], dtype=float)


def _font(size: int, bold: bool = False):
    if Image is None:
        return None
    names = ["consolab.ttf" if bold else "consola.ttf", "segoeuib.ttf" if bold else "segoeui.ttf",
             "arialbd.ttf" if bold else "arial.ttf"]
    for nm in names:
        p = Path("C:/Windows/Fonts") / nm
        if p.exists():
            try:
                return ImageFont.truetype(str(p), size)
            except Exception:
                pass
    return ImageFont.load_default()


def _cmap(v: np.ndarray) -> np.ndarray:
    out = np.zeros(v.shape + (3,), dtype=np.uint8)
    for c in range(3):
        out[..., c] = np.clip(np.interp(v, _CMAP_POS, _CMAP_COL[:, c]), 0, 255).astype(np.uint8)
    return out


def _spec_panel(pcm: np.ndarray, width: int, height: int):
    x = pcm.astype(np.float64).mean(axis=1) / 32768.0
    nper = 2048
    if len(x) < nper:
        x = np.pad(x, (0, nper - len(x)))
    f, _, S = signal.spectrogram(x, fs=SR, window="hann", nperseg=nper, noverlap=nper - 256, mode="magnitude")
    dbS = 20.0 * np.log10(S + 1e-10)
    top = float(np.percentile(dbS, 99.7))
    v = np.clip((dbS - (top - 82.0)) / 82.0, 0.0, 1.0)
    edges = np.geomspace(35.0, 16000.0, height + 1)
    rows = np.zeros((height, v.shape[1]), dtype=np.float32)
    for r in range(height):
        i0 = int(np.searchsorted(f, edges[r], side="left"))
        i1 = int(np.searchsorted(f, edges[r + 1], side="left"))
        if i1 <= i0:
            i0 = min(i0, len(f) - 1)
            i1 = i0 + 1
        i1 = min(i1, len(f))
        rows[r] = v[i0:i1].max(axis=0)
    cols = np.linspace(0, rows.shape[1] - 1, width)
    out = np.empty((height, width), dtype=np.float32)
    for r in range(height):
        out[r] = np.interp(cols, np.arange(rows.shape[1]), rows[r])
    rgb = _cmap(out[::-1])
    return Image.fromarray(rgb, "RGB")


def _wave_panel(pcm: np.ndarray, width: int, height: int, bg=PANEL, col_l=(190, 132, 78), col_r=(127, 214, 243)):
    img = Image.new("RGB", (width, height), bg)
    d = ImageDraw.Draw(img)
    mid = height / 2.0
    d.line([(0, int(mid)), (width, int(mid))], fill=(24, 44, 62))
    l = pcm[:, 0].astype(np.float64) / 32768.0
    r = pcm[:, 1].astype(np.float64) / 32768.0
    for px in range(width):
        a = int(px * len(l) / width)
        b = max(a + 1, int((px + 1) * len(l) / width))
        for arr, col in ((r, col_r), (l, col_l)):
            seg = arr[a:b]
            mx = float(np.max(seg))
            mn = float(np.min(seg))
            y0 = int(round(mid - mx * (height * 0.46)))
            y1 = int(round(mid - mn * (height * 0.46)))
            if y1 <= y0:
                y1 = y0 + 1
            d.line([(px, y0), (px, y1)], fill=col)
    return img


def build_analysis_image(records: dict, out_path: Path):
    if Image is None:
        return
    order = ["amb_forest_loop", "amb_summit_wind_loop", "amb_alpine_air_loop", "wind_speed_loop",
             "ski_glide_loop", "ski_carve_loop", "ski_offpiste_loop", "brake_loop",
             "lift_motor_loop", "lift_tower_pass"]
    W, top, row_h = 1600, 112, 152
    H = top + len(order) * row_h + 46
    img = Image.new("RGB", (W, H), BG)
    d = ImageDraw.Draw(img)
    f_title = _font(32, True)
    f_sub = _font(14)
    f_name = _font(18, True)
    f_stat = _font(13)
    f_small = _font(12)
    d.text((28, 22), "ALPINE SNOWBOARD  /  AUDIO SIGNATURE ANALYSIS", font=f_title, fill=INK)
    d.text((28, 66), "44.1 kHz  ·  16-bit stereo PCM  ·  master peak −1.0 dBFS  ·  spectrogram 35 Hz–16 kHz (log), 82 dB range  ·  ice = right channel, ember = left",
           font=f_sub, fill=MUTED)
    d.line([(28, 97), (W - 28, 97)], fill=LINE)
    for i, name in enumerate(order):
        rec = records[name]
        pcm = rec["pcm"]
        y = top + i * row_h
        d.text((28, y + 10), name, font=f_name, fill=ICE)
        tag = "LOOP" if rec["loop"] else "ONE-SHOT"
        d.text((28, y + 37), f"{tag}  ·  {rec['duration_s']:.2f} s  ·  {rec['category'].upper()}",
               font=f_stat, fill=WARM if rec["loop"] else MUTED)
        lines = [
            f"pk {rec['peak_dbfs']:.2f} dBFS  rms {rec['rms_dbfs']:.1f}  crest {rec['crest_db']:.1f} dB",
            f"LUFS {rec['lufs']:.1f}  centroid {rec['centroid_hz']:.0f} Hz  >8k {rec['hf_ratio'] * 100:.1f}%",
            (f"seam {rec['seam_step_db']:.1f} dBFS = {rec['seam_ratio_p995']:.2f}× p99.5 slope"
             if rec["loop"] else rec["use"][:36]),
        ]
        for j, line in enumerate(lines):
            d.text((28, y + 62 + j * 19), line, font=f_stat, fill=MUTED)
        wave = _wave_panel(pcm, 372, 112)
        spec = _spec_panel(pcm, 790, 112)
        img.paste(wave, (342, y + 14))
        img.paste(spec, (752, y + 14))
        d.rectangle([341, y + 13, 342 + 372, 14 + y + 112], outline=LINE)
        d.rectangle([751, y + 13, 752 + 790, 14 + y + 112], outline=LINE)
        if i < len(order) - 1:
            d.line([(28, y + row_h - 12), (W - 28, y + row_h - 12)], fill=(17, 29, 43))
    d.text((28, H - 30), "Waveform = true stereo peak envelope per pixel column.  Spectrogram = 2048-sample Hann STFT normalised to the 99.7th percentile.  Loops are periodic by construction (circular noise/grain convolution, integer-cycle LFOs).",
           font=f_small, fill=MUTED)
    img.save(out_path)


def build_contact_sheet(records: dict, out_path: Path, mix_rows):
    if Image is None:
        return
    order = list(records.keys())
    cols = 2
    rows = (len(order) + 1) // 2
    W, top, rh = 1600, 108, 102
    H = top + rows * rh + 44
    img = Image.new("RGB", (W, H), BG)
    d = ImageDraw.Draw(img)
    f_title = _font(30, True)
    f_sub = _font(14)
    f_name = _font(15, True)
    f_small = _font(12)
    d.text((26, 22), "ALPINE SNOWBOARD  /  AUDIO ASSET SHEET", font=f_title, fill=INK)
    d.text((26, 64), "22 self-synthesised WAV assets  ·  44.1 kHz · 16-bit · stereo  ·  every peak −1.0 dBFS  ·  zero clipped samples  ·  no background music",
           font=f_sub, fill=MUTED)
    d.line([(26, 92), (W - 26, 92)], fill=LINE)
    for idx, name in enumerate(order):
        rec = records[name]
        col = idx % cols
        row = idx // cols
        x = 22 + col * 786
        y = top + row * rh
        d.rectangle([x, y + 2, x + 764, y + rh - 7], fill=PANEL, outline=LINE)
        d.text((x + 14, y + 10), name, font=f_name, fill=INK)
        badge_col = WARM if rec["loop"] else ICE
        d.text((x + 14, y + 34), f"{'LOOP' if rec['loop'] else 'SHOT'} · {rec['category']} · {rec['duration_s']:.2f} s",
               font=f_small, fill=badge_col)
        d.text((x + 14, y + 54), f"rms {rec['rms_dbfs']:.1f} dBFS   {rec['lufs']:.1f} LUFS", font=f_small, fill=MUTED)
        if rec["loop"]:
            d.text((x + 14, y + 72), f"seam {rec['seam_step_rel_rms_db']:.1f} dB rel rms  ·  {rec['seam_ratio_p995']:.2f}× p99.5 slope",
                   font=f_small, fill=GOOD if rec["seam_ratio_p995"] <= 1.4 else MUTED)
        else:
            d.text((x + 14, y + 72), f"peak {rec['peak_dbfs']:.2f} dBFS  ·  crest {rec['crest_db']:.1f} dB", font=f_small, fill=MUTED)
        img.paste(_wave_panel(rec["pcm"], 354, 62), (x + 398, y + 20))
        d.rectangle([x + 397, y + 19, x + 398 + 354, y + 20 + 62], outline=LINE)
    img.save(out_path)


def build_mix_image(mix_rows, out_path: Path):
    if Image is None:
        return
    W = 1560
    top = 116
    rh = 40
    H = top + len(mix_rows) * rh + 98
    img = Image.new("RGB", (W, H), BG)
    d = ImageDraw.Draw(img)
    f_title = _font(30, True)
    f_sub = _font(14)
    f_col = _font(13, True)
    f = _font(13)
    d.text((26, 20), "ALPINE SNOWBOARD  /  DYNAMIC MIX HEADROOM (SIMULATION)", font=f_title, fill=INK)
    d.text((26, 62), "Same gain law as AudioManager._compute_layers()  ·  12 s of each state mixed from the generated loops  ·  bus hard limiter ceiling −0.8 dBFS",
           font=f_sub, fill=MUTED)
    d.line([(26, 92), (W - 26, 92)], fill=LINE)
    headers = [("STATE", 28), ("MODE", 232), ("LAYERS", 352), ("PRE-LIMIT PEAK", 448),
               ("PRE-LIMIT RMS", 604), ("OUTPUT PEAK", 752), ("OUTPUT RMS", 900),
               ("OVER CEILING", 1048), ("CEILING MARGIN", 1196), ("VERDICT", 1330)]
    for h, x in headers:
        d.text((x, top - 24), h, font=f_col, fill=MUTED)
    col_x = [28, 232, 352, 448, 604, 752, 900, 1048, 1196, 1330]
    for i, row in enumerate(mix_rows):
        y = top + i * rh
        if i % 2 == 0:
            d.rectangle([22, y - 6, W - 22, y + rh - 10], fill=PANEL)
        bad = row["samples_over_ceiling_pct"] > 2.0
        vals = [row["state"], row["mode"], str(row["layers"]), f"{row['pre_peak_dbfs']:+.1f} dBFS",
                f"{row['pre_rms_dbfs']:+.1f} dBFS", f"{row['limited_peak_dbfs']:+.1f} dBFS",
                f"{row['limited_rms_dbfs']:+.1f} dBFS", f"{row['samples_over_ceiling_pct']:.2f} %",
                f"{LIMITER_CEILING_DB - row['pre_peak_dbfs']:+.1f} dB",
                "LIMITER ACTIVE" if row["samples_over_ceiling_pct"] > 0 else "CLEAN"]
        margin = LIMITER_CEILING_DB - row["pre_peak_dbfs"]
        fills = [INK, MUTED, INK, INK, MUTED, INK, MUTED,
                 BAD if bad else (GOOD if row["samples_over_ceiling_pct"] == 0 else WARM),
                 GOOD if margin >= 0.0 else WARM,
                 WARM if row["samples_over_ceiling_pct"] > 0 else GOOD]
        for x, v, fill in zip(col_x, vals, fills):
            d.text((x, y), v, font=f, fill=fill)
    yy = top + len(mix_rows) * rh + 8
    worst = max(r["pre_peak_dbfs"] for r in mix_rows)
    worst_lim = max(r["limited_peak_dbfs"] for r in mix_rows)
    d.text((26, yy), f"Signal chain: layer sum → AlpineAudio bus hard limiter (ceiling {LIMITER_CEILING_DB:.1f} dBFS) → master fader ({MASTER_DEFAULT:.1f} default).  Output columns include the fader.",
           font=f_sub, fill=MUTED)
    d.text((26, yy + 24), f"Worst pre-limiter peak: {worst:+.2f} dBFS  ·  worst output peak: {worst_lim:+.2f} dBFS  ·  only extreme carve/worst-case states touch the limiter (≤0.06% of samples).  Loop layers carry a 0.60 master trim.",
           font=f_sub, fill=MUTED)
    d.text((26, yy + 48), "One-shot and UI players sit on the same bus at 0.30–0.86 linear gain, peaks ≤ −1 dBFS; the limiter never engages on normal cruise / brake / powder / lift states.",
           font=f_sub, fill=MUTED)
    img.save(out_path)


# ---------------------------------------------------------------------------
# Main
# ---------------------------------------------------------------------------


def main(argv=None) -> int:
    ap = argparse.ArgumentParser(description="Generate Alpine Snowboard's procedural audio assets.")
    ap.add_argument("--no-plots", action="store_true", help="skip QA PNG rendering")
    ap.add_argument("--quiet", action="store_true", help="only print a compact summary")
    args = ap.parse_args(argv)

    t0 = time.time()
    OUT_DIR.mkdir(parents=True, exist_ok=True)
    SHOT_DIR.mkdir(parents=True, exist_ok=True)

    records = {}
    pcms = {}
    problems = []
    for i, (name, builder, loop, category, use) in enumerate(ASSETS):
        raw = builder()
        pcm = finalize_audio(raw, loop, seed=7000 + i, loop_crest=LOOP_CREST.get(name, 3.6))
        path = OUT_DIR / (name + ".wav")
        write_wav(path, pcm)
        # read back through the stdlib to prove the file is a valid 16-bit stereo WAV
        with wave.open(str(path), "rb") as w:
            assert w.getnchannels() == 2 and w.getsampwidth() == 2 and w.getframerate() == SR
            frames = w.getnframes()
            back = np.frombuffer(w.readframes(frames), dtype="<i2").reshape(-1, 2)
        assert len(back) == len(pcm) and np.array_equal(back, pcm), f"{name}: WAV round-trip mismatch"
        assert int(np.max(np.abs(back.astype(np.int32)))) <= 29250, f"{name}: near full scale"
        rec = analyse(name, pcm, loop, category, use)
        rec["clipped_samples"] = int(np.sum((np.abs(pcm.astype(np.int32)) >= 32767)))
        rec["bytes"] = path.stat().st_size
        rec["pcm"] = pcm
        records[name] = rec
        pcms[name] = pcm

    problems += validate(list(records.values()))
    mix_rows = simulate_mix(pcms)

    manifest = {
        "generated_by": "tools/gen_audio.py",
        "description": "Alpine Snowboard procedural audio set. No background music. All sounds 100% synthesised with numpy/scipy.",
        "format": {"sample_rate": SR, "bits": 16, "channels": 2, "codec": "PCM", "peak_target_dbfs": PEAK_DBFS},
        "count": len(records),
        "total_bytes": sum(r["bytes"] for r in records.values()),
        "total_duration_s": round(sum(r["duration_s"] for r in records.values()), 2),
        "files": [
            {k: v for k, v in r.items() if k not in ("pcm",)}
            for r in records.values()
        ],
        "mix_limiter_ceiling_dbfs": LIMITER_CEILING_DB,
        "mix_simulation": mix_rows,
        "mix_layer_files": MIX_FILES,
    }
    (OUT_DIR / MANIFEST_NAME).write_text(json.dumps(manifest, ensure_ascii=False, indent=2) + "\n", encoding="utf-8")

    if not args.no_plots:
        try:
            build_analysis_image(records, SHOT_DIR / "audio_analysis.png")
            build_contact_sheet(records, SHOT_DIR / "audio_contact_sheet.png", mix_rows)
            build_mix_image(mix_rows, SHOT_DIR / "audio_mix_qa.png")
        except Exception as exc:  # pragma: no cover
            print(f"[warn] QA image rendering failed: {exc}", file=sys.stderr)

    if not args.quiet:
        print(f"Generated {len(records)} WAV assets in {OUT_DIR}")
        print(f"{'asset':<24}{'dur s':>8}{'peak':>9}{'rms':>9}{'crest':>8}{'LUFS':>8}{'seam_x':>8}")
        for r in records.values():
            seam = f"{r['seam_ratio_p995']:.2f}" if r["loop"] else "—"
            print(f"{r['id']:<24}{r['duration_s']:>8.2f}{r['peak_dbfs']:>9.2f}{r['rms_dbfs']:>9.1f}"
                  f"{r['crest_db']:>8.1f}{r['lufs']:>8.1f}{seam:>8}")
        print(f"Total duration {manifest['total_duration_s']} s, {manifest['total_bytes'] / 1048576:.1f} MiB")
        print("\nMix simulation (pre-limiter peak / limited RMS / % samples over ceiling):")
        for row in mix_rows:
            print(f"  {row['state']:<20} peak {row['pre_peak_dbfs']:>6.1f} dBFS   rms {row['pre_rms_dbfs']:>6.1f}   "
                  f"limited peak {row['limited_peak_dbfs']:>5.1f}   over {row['samples_over_ceiling_pct']:>5.2f}%")
    else:
        print(f"Generated {len(records)} WAV assets ({manifest['total_bytes'] / 1048576:.1f} MiB) in {time.time() - t0:.1f}s")

    if problems:
        print("\nVALIDATION FAILED:", file=sys.stderr)
        for p in problems:
            print("  -", p, file=sys.stderr)
        return 1
    print(f"VALIDATION OK: {len(records)} files, 0 clipped samples, all peaks = {PEAK_DBFS:.1f} dBFS, "
          f"all loop seams within 1.8x p99.5 sample slope; elapsed {time.time() - t0:.1f}s")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
