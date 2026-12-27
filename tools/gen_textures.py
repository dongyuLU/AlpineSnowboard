#!/usr/bin/env python3
"""Procedural PBR texture generator for Alpine Snowboard.

All textures are 100% procedurally synthesised from deterministic seeds using
numpy / scipy / Pillow.  No external imagery is downloaded or used.

Outputs (1024 x 1024 PNG, seamless tiles) in assets/textures/:
  snow_*           natural wind-sifted snow            (albedo, normal, roughness)
  snow_groomed_*   snowcat corduroy                    (albedo, normal, roughness)
  rock_*           grey-blue alpine gneiss             (albedo, normal, roughness)
  bark_*           spruce bark                         (albedo, normal, roughness)
  wood_*           weathered larch chalet boards       (albedo, normal, roughness)
  plaster_*        warm lime plaster                   (albedo, normal, roughness)
  roof_*           dark wooden shakes with thin snow   (albedo, normal, roughness)
  gondola_metal_*  neutral painted steel (tintable)    (albedo, roughness)

Conventions:
  * albedo PNGs are sRGB colour, clipped to sensible albedo ranges
  * normal PNGs are tangent-space, OpenGL convention (+Y up / green up),
    R = -dh/du, G = +dh/dv(row down), B = up
  * roughness PNGs are linear greyscale (0..1 stored as 0..255)
  * every field is synthesised on a periodic torus -> seamless by construction

Usage:
  python tools/gen_textures.py                 # regenerate everything + sheets
  python tools/gen_textures.py --only rock,roof
  python tools/gen_textures.py --no-sheet
"""
from __future__ import annotations

import argparse
import math
import time
from pathlib import Path

import numpy as np
from PIL import Image, ImageDraw, ImageFont
from scipy import ndimage as ndi
from scipy.spatial import cKDTree
from scipy.special import ndtr

ROOT = Path(__file__).resolve().parents[1]
OUT = ROOT / "assets" / "textures"
SHOTS = ROOT / "screenshots"
SIZE = 1024
TWO_PI = 2.0 * np.pi

_Y, _X = np.mgrid[0:SIZE, 0:SIZE].astype(np.float32)
_FX = np.fft.rfftfreq(SIZE, d=1.0 / SIZE).astype(np.float32)[None, :]   # 0 .. 512 cycles / tile
_FY = np.fft.fftfreq(SIZE, d=1.0 / SIZE).astype(np.float32)[:, None]    # 0 .. 512 .. -511


# ---------------------------------------------------------------------------
#  Small maths helpers
# ---------------------------------------------------------------------------
def zscore(a: np.ndarray, eps: float = 1e-7) -> np.ndarray:
    a = a.astype(np.float32)
    return (a - a.mean()) / (a.std() + eps)


def C(z: np.ndarray) -> np.ndarray:
    """Gaussian CDF: maps a z-scored field to uniform 0..1 (percentile field)."""
    return ndtr(z).astype(np.float32)


def smoothstep(e0: float, e1: float, x: np.ndarray) -> np.ndarray:
    t = np.clip((x - e0) / (e1 - e0), 0.0, 1.0)
    return (t * t * (3.0 - 2.0 * t)).astype(np.float32)


def mix(a, b, t, axis=None):
    """Linear blend.  t is (S,S) for colour arrays or scalar/array for fields."""
    if isinstance(a, np.ndarray) and a.ndim == 3:
        t3 = t[..., None] if isinstance(t, np.ndarray) else t
        return a * (1.0 - t3) + b * t3
    return a * (1.0 - t) + b * t


def ramp(t: np.ndarray, stops) -> np.ndarray:
    """Piecewise-linear colour ramp.  stops = [(pos, (r,g,b)), ...]."""
    xs = np.array([s[0] for s in stops], dtype=np.float32)
    cols = np.array([s[1] for s in stops], dtype=np.float32)
    t = np.clip(t, 0.0, 1.0)
    out = np.empty(t.shape + (3,), np.float32)
    for c in range(3):
        out[..., c] = np.interp(t, xs, cols[:, c])
    return out


def wrap_delta(a: np.ndarray, b: np.ndarray, period: float = SIZE) -> np.ndarray:
    """Shortest signed distance on a periodic axis."""
    return np.mod(a - b + period * 0.5, period) - period * 0.5


def blur(a: np.ndarray, sigma: float) -> np.ndarray:
    return ndi.gaussian_filter(a, sigma, mode="wrap").astype(np.float32)


def to_u8(a: np.ndarray) -> np.ndarray:
    return np.clip(np.rint(np.asarray(a, dtype=np.float32) * 255.0), 0, 255).astype(np.uint8)


# ---------------------------------------------------------------------------
#  Tileable spectral synthesis
# ---------------------------------------------------------------------------
def fft_noise(seed: int, k_lo: float = 1.0, k_hi: float = 256.0, beta: float = 2.8,
              aniso=(1.0, 1.0), angle: float = 0.0, k0: float | None = None,
              bw: float = 0.6) -> np.ndarray:
    """Periodic Gaussian random field (unit variance).

    Frequencies are cycles per tile.  For fractal mode the power spectrum is
    k^-beta between k_lo and k_hi.  For band mode (k0 given) energy is a
    log-Gaussian bump around k0 (width bw octaves).  `aniso=(ax, ay)` weights
    fx/fy: ax > ay -> variation along Y is cheap -> horizontal streaks
    (stretched along X);  ax < ay -> vertical streaks / grain (stretched
    along Y), e.g. (1.0, 8.0) = fine vertical fibres.
    """
    rng = np.random.default_rng(seed)
    white = rng.standard_normal((SIZE, SIZE), dtype=np.float32)
    spec = np.fft.rfft2(white)
    fx, fy = _FX, _FY
    if angle:
        ca, sa = math.cos(angle), math.sin(angle)
        u = fx * ca + fy * sa
        v = -fx * sa + fy * ca
    else:
        u, v = fx, fy
    ax, ay = aniso
    k = np.sqrt((u * ax) ** 2 + (v * ay) ** 2).astype(np.float32)
    kk = np.maximum(k, 1e-3)
    if k0 is not None:
        amp = np.exp(-0.5 * (np.log(kk / k0) / bw) ** 2).astype(np.float32)
    else:
        amp = (kk ** (-beta / 2.0)).astype(np.float32)
        amp *= (1.0 - np.exp(-(k / k_lo) ** 2)).astype(np.float32)
        amp *= np.exp(-0.5 * (k / k_hi) ** 2).astype(np.float32)
    amp[0, 0] = 0.0
    spec *= amp
    out = np.fft.irfft2(spec, s=(SIZE, SIZE)).astype(np.float32)
    out -= out.mean()
    sd = float(out.std())
    return out / sd if sd > 1e-9 else out


def warp(field: np.ndarray, dx, dy, order: int = 1) -> np.ndarray:
    """Sample a periodic field at (x+dx, y+dy) with grid-wrap periodicity."""
    yy = _Y + dy
    xx = _X + dx
    return ndi.map_coordinates(field, [yy, xx], order=order, mode="grid-wrap").astype(np.float32)


def voronoi(nx: int, ny: int, seed: int, jitter: float = 0.65, wx=None, wy=None):
    """Periodic anisotropic Voronoi on the torus.

    nx, ny = number of cells across X / Y.  Cells are N/nx by N/ny pixels.
    Returns physical (pixel) distances d1, d2, and cell id.
    d2 - d1 is the distance to the nearest cell boundary in pixels.
    """
    rng = np.random.default_rng(seed)
    iu, iv = np.meshgrid(np.arange(nx), np.arange(ny))
    pu = (iu + 0.5 + jitter * (rng.random((ny, nx)) - 0.5)).ravel()
    pv = (iv + 0.5 + jitter * (rng.random((ny, nx)) - 0.5)).ravel()
    pts = np.column_stack([pu, pv]).astype(np.float64) % np.array([nx, ny], np.float64)
    tree = cKDTree(pts, boxsize=(float(nx), float(ny)))

    qx = _X + (0.0 if wx is None else wx)
    qy = _Y + (0.0 if wy is None else wy)
    qx = np.mod(qx, SIZE).astype(np.float32)
    qy = np.mod(qy, SIZE).astype(np.float32)
    u = (qx * (nx / SIZE)).astype(np.float64)
    v = (qy * (ny / SIZE)).astype(np.float64)
    u = np.clip(u, 0.0, nx - 1e-7)
    v = np.clip(v, 0.0, ny - 1e-7)
    _, idx = tree.query(np.column_stack([u.ravel(), v.ravel()]), k=2, workers=-1)
    idx = idx.reshape(SIZE, SIZE, 2)

    def phys_dist(j):
        su = pts[idx[..., j], 0]
        sv = pts[idx[..., j], 1]
        du = np.mod(u - su + nx * 0.5, nx) - nx * 0.5
        dv = np.mod(v - sv + ny * 0.5, ny) - ny * 0.5
        return np.sqrt((du * (SIZE / nx)) ** 2 + (dv * (SIZE / ny)) ** 2).astype(np.float32)

    d1 = phys_dist(0)
    d2 = phys_dist(1)
    cell = idx[..., 0].astype(np.int32)
    return d1, d2, cell


# ---------------------------------------------------------------------------
#  Height -> tangent-space normal (OpenGL +Y)
# ---------------------------------------------------------------------------
def gradient(h: np.ndarray):
    gx = (np.roll(h, -1, axis=1) - np.roll(h, 1, axis=1)) * 0.5
    gy = (np.roll(h, -1, axis=0) - np.roll(h, 1, axis=0)) * 0.5
    return gx.astype(np.float32), gy.astype(np.float32)


def normal_vec(h: np.ndarray, slope_rms: float = 0.35) -> np.ndarray:
    """OpenGL (+Y) tangent-space unit normals from a height field.

    Image rows increase downwards, so d(h)/d(row) is the slope along -Y in
    tangent space.  OpenGL green-up: G = +dh/drow, R = -dh/dx.
    """
    gx, gy = gradient(h)
    rms = float(np.sqrt(np.mean(gx * gx + gy * gy))) + 1e-8
    s = slope_rms / rms
    nx = -gx * s
    ny = gy * s
    nz = np.ones_like(nx)
    inv = 1.0 / np.sqrt(nx * nx + ny * ny + 1.0)
    return np.stack([nx * inv, ny * inv, nz * inv], axis=-1).astype(np.float32)


# ===========================================================================
#  01  SNOW  -- wind-sifted natural powder, subtle sastrugi & fine grains
# ===========================================================================
def gen_snow(seed: int = 1100):
    S = SIZE
    x, y = _X, _Y
    rng = np.random.default_rng(seed + 50)

    # broad wind-sculpted drifts (slightly stretched along the wind / X)
    drift = zscore(0.78 * fft_noise(seed + 1, 1.0, 10.0, 3.0, aniso=(1.0, 0.78))
                   + 0.46 * fft_noise(seed + 2, 3.0, 26.0, 2.6, aniso=(1.0, 0.85)))
    wxl = 46.0 * fft_noise(seed + 3, 1.0, 6.0, 2.8)
    wyl = 34.0 * fft_noise(seed + 4, 1.0, 6.0, 2.8)

    # wind ripples / soft sastrugi crests, elongated along X and gently warped
    rip0 = fft_noise(seed + 5, k0=12.0, bw=0.55, aniso=(0.36, 1.0), angle=0.08)
    rip0 = warp(rip0, wxl * 0.9 + 10.0 * fft_noise(seed + 6, 4.0, 20.0, 2.2), wyl * 0.9, order=1)
    rip0 = zscore(rip0)
    ripples = smoothstep(0.06, 0.98, 1.0 - np.abs(rip0) * 0.90)
    ripples = zscore(ripples)
    rip_mask = 0.55 + 0.45 * C(fft_noise(seed + 7, 1.0, 7.0, 2.6, aniso=(1.0, 0.7)))

    # secondary fine wind ripples
    rip2 = fft_noise(seed + 8, k0=34.0, bw=0.5, aniso=(0.42, 1.0), angle=0.06)
    rip2 = warp(rip2, wxl * 0.5, wyl * 0.5, order=1)
    ripples2 = zscore(smoothstep(0.10, 0.95, 1.0 - np.abs(rip2) * 0.90))
    rip2_mask = 0.35 + 0.65 * C(fft_noise(seed + 17, 2.0, 12.0, 2.4))

    # medium lumps
    med = fft_noise(seed + 9, 9.0, 80.0, 2.35, aniso=(1.0, 0.9))

    # powdery clumps (~25 px cells)
    cd1, cd2, ccell = voronoi(40, 40, seed + 10, jitter=0.82, wx=wxl * 0.5, wy=wyl * 0.5)
    crng = np.random.default_rng(seed + 11)
    clump = smoothstep(17.0, 1.0, cd1) * (0.30 + 0.70 * crng.random(40 * 40).astype(np.float32)[ccell])
    clump = zscore(clump)

    # fine snow grains (~7 px cellular bumps + sub-pixel grain)
    gd1, gd2, gcell = voronoi(150, 150, seed + 12, jitter=0.9)
    grng = np.random.default_rng(seed + 13)
    grain = smoothstep(4.3, 0.3, gd1) * (0.30 + 0.70 * grng.random(150 * 150).astype(np.float32)[gcell])
    grain = zscore(grain)
    fine = zscore(blur(rng.standard_normal((S, S)).astype(np.float32), 0.75))

    h = (0.82 * drift + 0.56 * ripples * rip_mask + 0.17 * ripples2 * rip2_mask
         + 0.32 * med + 0.18 * clump + 0.080 * grain + 0.030 * fine)

    # ---- albedo: cool near-white 230..250 ----
    low = C(fft_noise(seed + 20, 2.0, 14.0, 2.6, aniso=(1.0, 0.8)))
    mid = C(fft_noise(seed + 21, 8.0, 48.0, 2.2))
    base = np.array([0.949, 0.962, 0.979], np.float32)      # ~ (242, 245, 250)
    alb = np.empty((S, S, 3), np.float32)
    alb[:] = base
    tone = (low - 0.5) * 1.7 + (mid - 0.5) * 1.0 + 0.25 * drift
    alb += (tone * 0.0105)[..., None] * np.array([1.0, 0.92, 0.62], np.float32)

    hollow = zscore(blur(h, 10.0) - h)              # >0 inside hollows
    hc = np.clip(hollow, 0.0, 2.3)
    cc = np.clip(-hollow, 0.0, 2.3)
    alb -= (hc * 0.0130)[..., None] * np.array([1.30, 1.0, 0.48], np.float32)
    alb += (cc * 0.0085)[..., None] * np.array([1.0, 0.98, 0.82], np.float32)
    # wind-ripple crests read slightly warmer/brighter, lee troughs cooler/bluer
    rip_s = zscore(ripples)
    alb += (rip_s * rip_mask * 0.0070)[..., None] * np.array([1.0, 0.93, 0.70], np.float32)
    alb += (zscore(ripples2) * rip2_mask * 0.0035)[..., None] * np.array([1.0, 0.95, 0.78], np.float32)
    alb += (fine * 0.0055)[..., None]
    alb -= (grain * 0.0085)[..., None] * np.array([1.0, 0.90, 0.72], np.float32)

    # sparse specular ice-crystal sparkle (tiny, subtle)
    spk = C(blur(rng.standard_normal((S, S)).astype(np.float32), 0.7))
    spark = smoothstep(0.992, 0.9995, spk)
    alb += spark[..., None] * np.array([0.019, 0.018, 0.014], np.float32)
    alb = np.clip(alb, 230.0 / 255.0, 250.0 / 255.0)

    # ---- roughness: 0.70 .. 0.95 ----
    r_low = C(fft_noise(seed + 30, 1.0, 9.0, 2.6, aniso=(1.0, 0.7)))
    polish = smoothstep(0.55, 0.86, C(fft_noise(seed + 31, 2.0, 10.0, 2.4, aniso=(0.32, 1.0))))
    rip01 = smoothstep(-1.6, 1.2, zscore(ripples))
    rough = (0.862 + 0.060 * (r_low - 0.5) + 0.020 * fine + 0.011 * grain
             + 0.060 * (0.5 - rip01) * rip_mask
             - 0.085 * polish + 0.014 * clump + 0.012 * zscore(ripples2) * rip2_mask)
    rough = np.clip(rough, 0.706, 0.948)      # 8-bit safe: reads back as 0.706 .. 0.949

    nvec = normal_vec(h, 0.225)
    return {"albedo": alb, "normal": nvec, "roughness": rough}


# ===========================================================================
#  02  SNOW / GROOMED  -- snowcat corduroy, 42 grooves along V
# ===========================================================================
def gen_snow_groomed(seed: int = 2100):
    S = SIZE
    x, y = _X, _Y
    rng = np.random.default_rng(seed + 30)
    NG = 42                                    # 36..48 grooves across the tile
    period = S / NG

    # slow lateral sway of the tiller ridges along V
    wav = (1.55 * fft_noise(seed + 1, 1.0, 6.0, 2.4, aniso=(1.0, 0.28))
           + 0.50 * fft_noise(seed + 2, 5.0, 16.0, 2.0, aniso=(1.0, 0.5)))
    gx = (x + wav) * (NG / S)                 # x=0 sits on a flat crest; per-groove depth is continuous there
    gfloor = np.floor(gx)
    gi = np.mod(gfloor.astype(np.int32), NG)
    frac = gx - gfloor
    del gfloor
    c = 0.5 + 0.5 * np.cos(TWO_PI * frac)
    ridge = c ** 0.62                          # broad rounded crests, narrow valleys

    grng = np.random.default_rng(seed + 3)
    amp_g = grng.uniform(0.72, 1.12, NG).astype(np.float32)[gi]
    amod = (1.0 + 0.20 * fft_noise(seed + 4, 1.0, 5.0, 2.6, aniso=(1.0, 0.5))
            + 0.12 * fft_noise(seed + 5, 4.0, 14.0, 2.2, aniso=(1.0, 0.35)))
    # Valley depth is modulated per groove.  Using (1 - ridge) puts the groove
    # boundaries on the flat crests, so the per-groove amplitude changes are
    # perfectly continuous across the tile boundary (no seam, no crease).
    valley = 1.0 - ridge
    ridge_h = zscore(-(valley - valley.mean()) * amp_g * amod)

    # worn / polished patches where the corduroy is flattened
    smooth_patch = smoothstep(0.60, 0.86, C(fft_noise(seed + 6, 2.0, 10.0, 2.4, aniso=(0.55, 1.0))))
    ridge_h *= (1.0 - 0.55 * smooth_patch)

    broad = fft_noise(seed + 7, 1.0, 7.0, 2.8, aniso=(1.0, 0.55))
    streak = fft_noise(seed + 8, 12.0, 85.0, 2.0, aniso=(1.0, 7.0))        # drag streaks along V
    # small loose crumbs / clods
    cd1, cd2, ccell = voronoi(92, 92, seed + 9, jitter=0.92, wx=wav * 1.2, wy=0.0)
    crng = np.random.default_rng(seed + 10)
    crumb = smoothstep(5.2, 0.4, cd1) * (crng.random(92 * 92).astype(np.float32)[ccell] > 0.52)
    crumb = zscore(blur(crumb.astype(np.float32), 0.5))
    fine = zscore(blur(rng.standard_normal((S, S)).astype(np.float32), 0.7))

    # a few soft tiller skip marks / dimples
    dimple = np.zeros((S, S), np.float32)
    drng = np.random.default_rng(seed + 11)
    for _ in range(9):
        cx, cy = drng.uniform(0, S, 2)
        rx = drng.uniform(5.0, 14.0)
        ry = drng.uniform(9.0, 28.0)
        dx = wrap_delta(x, cx)
        dy = wrap_delta(y, cy)
        dimple += drng.uniform(0.25, 0.6) * np.exp(-0.5 * ((dx / rx) ** 2 + (dy / ry) ** 2))

    h = (1.00 * ridge_h + 0.20 * broad + 0.14 * streak + 0.08 * crumb
         + 0.030 * fine - 0.42 * dimple)

    # ---- albedo: slightly cool white, crests brighter, valleys cooler ----
    base = np.array([0.941, 0.953, 0.975], np.float32)     # ~ (240, 243, 249)
    rc = (ridge - ridge.min()) / (ridge.max() - ridge.min() + 1e-7)   # 0 valley .. 1 crest
    crest = (rc - 0.5) * (1.0 - 0.45 * smooth_patch)
    alb = np.empty((S, S, 3), np.float32)
    alb[:] = base
    alb += (crest * 0.036)[..., None] * np.array([1.0, 0.92, 0.66], np.float32)
    alb -= ((1.0 - rc) * 0.018)[..., None] * np.array([0.9, 0.55, 0.18], np.float32)
    low = C(fft_noise(seed + 20, 2.0, 12.0, 2.5, aniso=(1.0, 0.7)))
    alb += ((low - 0.5) * 0.014)[..., None] * np.array([1.0, 0.95, 0.8], np.float32)
    alb += (streak * 0.006)[..., None] * np.array([1.0, 0.98, 0.9], np.float32)
    alb += (crumb * 0.010)[..., None] * np.array([1.0, 0.98, 0.92], np.float32)
    alb += (fine * 0.0055)[..., None]
    alb -= (smooth_patch * 0.012)[..., None] * np.array([0.9, 0.8, 0.6], np.float32)
    alb -= (dimple * 0.012)[..., None] * np.array([1.0, 0.85, 0.6], np.float32)
    # tiny wind-blown cold crystals in grooves
    spk = C(blur(rng.standard_normal((S, S)).astype(np.float32), 0.65))
    alb += smoothstep(0.994, 0.9997, spk)[..., None] * np.array([0.016, 0.016, 0.014], np.float32)
    alb = np.clip(alb, 0.885, 0.990)

    # ---- roughness: packed snow, crests polished, valleys / crumbs rougher ----
    rough = (0.685 - 0.085 * (rc - 0.5) * 2.0 * amp_g + 0.030 * crumb + 0.020 * fine
             - 0.070 * smooth_patch + 0.035 * (1.0 - rc) + 0.014 * (low - 0.5) * 2.0)
    rough = np.clip(rough, 0.52, 0.88)

    nvec = normal_vec(h, 0.37)
    return {"albedo": alb, "normal": nvec, "roughness": rough}


# ===========================================================================
#  03  ROCK  -- folded grey-blue alpine gneiss: foliation, joints, lichen
# ===========================================================================
def gen_rock(seed: int = 3100):
    S = SIZE
    x, y = _X, _Y
    rng = np.random.default_rng(seed + 99)

    # ---- folded gneiss foliation (integer cycle vectors -> perfectly periodic) ----
    fold = 0.24 * fft_noise(seed + 1, 1.0, 4.0, 2.8) + 0.12 * fft_noise(seed + 2, 3.0, 10.0, 2.5)
    wx = 38.0 * fft_noise(seed + 3, 1.0, 5.0, 2.7) + 14.0 * fft_noise(seed + 4, 4.0, 14.0, 2.4)
    wy = 30.0 * fft_noise(seed + 5, 1.0, 5.0, 2.7) + 11.0 * fft_noise(seed + 6, 4.0, 14.0, 2.4)

    p1 = TWO_PI * ((2.0 * x + 9.0 * y) / S) + TWO_PI * fold
    p2 = TWO_PI * ((5.0 * x + 19.0 * y) / S) + TWO_PI * (1.05 * fold + 0.16 * fft_noise(seed + 7, 2.0, 12.0, 2.4))
    p3 = TWO_PI * ((11.0 * x + 41.0 * y) / S) + TWO_PI * (1.40 * fold + 0.22 * fft_noise(seed + 8, 3.0, 16.0, 2.3))

    b_main = np.tanh(2.1 * np.sin(p1 + 0.55 * np.sin(2.0 * p1 + 0.7) + 0.30 * np.sin(3.0 * p1 + 2.1)))
    b_fine = np.sin(p2 + 0.85 * np.sin(p1 + 0.4))
    b_lam = np.sin(p3 + 1.2 * np.sin(p2))

    saw = np.mod(p1 / TWO_PI, 1.0).astype(np.float32)
    saw_b = zscore(blur(saw, 4.5))

    # ---- primary fractured slabs / joints ----
    d1, d2, cell = voronoi(6, 9, seed + 10, jitter=0.82, wx=wx * 0.9, wy=wy * 0.9)
    edge = d2 - d1
    plate = smoothstep(0.0, 9.0, edge)               # 0 at joint, 1 on slab face
    crng = np.random.default_rng(seed + 11)
    ncell = 6 * 9
    cell_off = crng.uniform(-1, 1, ncell).astype(np.float32)
    cell_tone = crng.uniform(-1, 1, ncell).astype(np.float32)
    cell_hue = crng.uniform(-1, 1, ncell).astype(np.float32)
    open_mask = 0.35 + 0.65 * C(fft_noise(seed + 12, 1.0, 8.0, 2.4))

    # fine secondary fractures
    e1, e2, c2 = voronoi(19, 25, seed + 13, jitter=0.85,
                         wx=wx * 1.25 + 8.0 * fft_noise(seed + 14, 5.0, 18.0, 2.2), wy=wy * 1.25)
    edge2 = e2 - e1
    line2 = 1.0 - smoothstep(0.0, 2.6, edge2)
    line2 *= smoothstep(0.42, 0.72, C(fft_noise(seed + 15, 1.5, 9.0, 2.3))) * (0.4 + 0.6 * smoothstep(0.3, 0.9, plate))

    # long irregular joints: zero-contours of warped low-band fields
    n1 = warp(fft_noise(seed + 16, k0=2.7, bw=0.55, aniso=(0.72, 1.0), angle=-0.55), wx * 1.1, wy * 1.1)
    crack_a = blur(1.0 - smoothstep(0.0, 0.026, np.abs(n1)), 0.6)
    break_a = smoothstep(0.30, 0.62, C(fft_noise(seed + 19, 1.5, 8.0, 2.4)))
    crack_a *= 0.25 + 0.75 * break_a
    n2 = warp(fft_noise(seed + 17, k0=3.8, bw=0.55, aniso=(1.0, 0.85), angle=0.35), wx * 1.05, wy * 1.05)
    crack_b = blur(1.0 - smoothstep(0.0, 0.021, np.abs(n2)), 0.5)
    crack_b *= smoothstep(0.35, 0.7, C(fft_noise(seed + 18, 2.0, 8.0, 2.3))) * (0.30 + 0.70 * (1.0 - 0.6 * break_a))

    chips = fft_noise(seed + 20, 9.0, 120.0, 2.5, aniso=(1.25, 0.8))
    chips_r = zscore(1.0 - np.abs(fft_noise(seed + 21, 8.0, 46.0, 2.0, aniso=(1.1, 0.9))))
    medgrain = fft_noise(seed + 22, k0=48.0, bw=0.65)
    grain = fft_noise(seed + 23, k0=170.0, bw=0.45)
    fine2 = fft_noise(seed + 24, k0=92.0, bw=0.55)

    # sparse weathering pits
    pd1, pd2, pc = voronoi(44, 44, seed + 25, jitter=0.95)
    prng = np.random.default_rng(seed + 26)
    pit = (prng.random(44 * 44).astype(np.float32)[pc] > 0.86) * smoothstep(4.6, 0.4, pd1)
    pit = blur(pit.astype(np.float32), 0.6) * (0.35 + 0.65 * plate)

    # small spalled facets / chipped crystal faces (break up the smooth slab surface)
    q1, q2, qc = voronoi(34, 34, seed + 27, jitter=0.95, wx=wx * 0.7, wy=wy * 0.7)
    qrng = np.random.default_rng(seed + 28)
    qoff = qrng.uniform(-1, 1, 34 * 34).astype(np.float32)[qc]
    qplate = smoothstep(0.0, 4.0, q2 - q1)
    qline = (1.0 - smoothstep(0.0, 1.8, q2 - q1)) * smoothstep(0.35, 0.72, C(fft_noise(seed + 29, 2.0, 10.0, 2.3)))

    # ---- height ----
    h = np.zeros((S, S), np.float32)
    h += 0.72 * zscore(plate)
    h -= 0.50 * (1.0 - plate) * open_mask
    h += 0.80 * cell_off[cell] * (0.30 + 0.70 * plate)
    h += 0.17 * zscore(b_main) + 0.11 * saw_b + 0.10 * zscore(b_fine) + 0.045 * zscore(b_lam)
    h -= 0.62 * crack_a + 0.36 * crack_b + 0.20 * line2
    h += 0.34 * zscore(chips) + 0.17 * chips_r + 0.13 * medgrain + 0.050 * grain + 0.09 * fine2 - 0.38 * pit
    h += 0.11 * qoff * qplate - 0.34 * qline

    # ---- albedo: banded grey-blue gneiss ----
    zc = (0.48 * zscore(b_main) + 0.38 * zscore(b_fine) + 0.18 * zscore(b_lam)
          + 0.70 * fft_noise(seed + 30, 3.0, 20.0, 2.3)
          + 0.34 * cell_tone[cell] + 0.30 * fft_noise(seed + 31, 1.0, 6.0, 2.5)
          + 0.20 * qoff)
    t = 0.5 + 0.80 * (C(zscore(zc)) - 0.5)         # 0 dark biotite .. 1 pale quartz/feldspar (compressed)
    rock_ramp = [
        (0.00, (0.265, 0.282, 0.302)),
        (0.20, (0.330, 0.348, 0.370)),
        (0.42, (0.438, 0.456, 0.478)),
        (0.62, (0.560, 0.570, 0.580)),
        (0.82, (0.655, 0.655, 0.645)),
        (1.00, (0.700, 0.690, 0.662)),
    ]
    alb = ramp(t, rock_ramp)

    # slab-level hue drift: some slabs cooler slate, some warmer feldspar
    hue = cell_hue[cell]
    alb[..., 0] *= 1.0 + 0.040 * hue
    alb[..., 1] *= 1.0 + 0.014 * hue
    alb[..., 2] *= 1.0 - 0.030 * hue
    # large-scale weathering value drift (so the wall is not uniform in tone)
    alb *= (0.90 + 0.20 * C(fft_noise(seed + 41, 1.0, 5.0, 2.5)))[..., None]

    # weathering: iron staining & cool damp streaks
    w = C(fft_noise(seed + 32, 1.0, 8.0, 2.5, aniso=(1.0, 0.75)))
    iron = smoothstep(0.58, 0.88, w) * (0.45 + 0.55 * C(fft_noise(seed + 33, 4.0, 24.0, 2.2)))
    alb = mix(alb, np.array([0.455, 0.408, 0.330], np.float32), 0.20 * iron)
    cool = smoothstep(0.60, 0.90, 1.0 - w)
    alb = mix(alb, np.array([0.350, 0.382, 0.420], np.float32), 0.15 * cool)

    # crustose lichen: pale sage-grey patches (kept subtle)
    l1 = C(fft_noise(seed + 34, 1.5, 8.0, 2.4, aniso=(0.85, 1.0)))
    l2 = C(fft_noise(seed + 35, 7.0, 30.0, 2.0))
    lm = smoothstep(0.76, 0.92, l1) * smoothstep(0.42, 0.70, l2) * smoothstep(0.35, 0.9, plate)
    lm *= 0.42 + 0.58 * C(fft_noise(seed + 36, 14.0, 70.0, 1.8))
    alb = mix(alb, np.array([0.555, 0.570, 0.505], np.float32), 0.50 * lm)
    # a few ochre-rust lichen flecks
    alb = mix(alb, np.array([0.525, 0.455, 0.335], np.float32),
              0.32 * smoothstep(0.84, 0.95, C(fft_noise(seed + 39, 2.5, 11.0, 2.3))) * smoothstep(0.45, 0.8, plate))

    # mineral grains: feldspar + quartz sparkle, biotite / mica darkness
    g1 = C(blur(rng.standard_normal((S, S)).astype(np.float32), 0.62))
    g2 = C(blur(rng.standard_normal((S, S)).astype(np.float32), 0.5))
    feld = smoothstep(0.90, 0.995, g1)
    biot = smoothstep(0.91, 0.995, g2)
    alb += (feld * 0.100)[..., None] * np.array([1.0, 0.99, 0.95], np.float32)
    alb -= (biot * 0.095)[..., None] * np.array([0.93, 0.96, 1.0], np.float32)
    alb *= (1.0 + 0.052 * fft_noise(seed + 37, 20.0, 140.0, 2.0))[..., None]

    # fractures / joints: dark stain + warm halo
    crack_total = np.clip(crack_a + 0.58 * crack_b + 0.32 * line2 + 0.35 * qline, 0.0, 1.0)
    # narrow dark joint line (the bevel groove in the height field is wider than the stained crack itself)
    edge_dark = np.clip((1.0 - smoothstep(0.0, 3.0, edge)) * (0.50 + 0.50 * open_mask), 0.0, 1.0)
    dark = np.clip(crack_total + 0.52 * edge_dark, 0.0, 1.0)
    halo = np.clip(blur(np.clip(crack_total + 0.6 * edge_dark, 0, 1), 4.0), 0.0, 1.0)
    alb = mix(alb, np.array([0.345, 0.318, 0.275], np.float32), 0.11 * halo)
    alb = mix(alb, np.array([0.084, 0.086, 0.090], np.float32), 0.73 * dark)
    alb = mix(alb, np.array([0.055, 0.055, 0.057], np.float32), 0.66 * np.clip(pit, 0.0, 1.0))

    # cavity occlusion / crest lightening (baked micro-AO for depth)
    hb = blur(h, 10.0)
    cav = np.clip((hb - h) / (h.std() + 1e-6), 0.0, 2.6)
    crest = np.clip((h - hb) / (h.std() + 1e-6), 0.0, 2.6)
    alb *= (1.0 - 0.17 * np.clip(cav, 0.0, 1.6))[..., None]
    alb += (0.070 * np.clip(crest, 0.0, 1.6))[..., None] * np.array([1.0, 0.99, 0.95], np.float32)
    alb *= (1.0 + 0.11 * fft_noise(seed + 38, 30.0, 160.0, 1.9)
            + 0.070 * fft_noise(seed + 43, 8.0, 42.0, 2.2))[..., None]
    alb = np.clip(alb, 0.024, 0.93)

    # ---- roughness ----
    rough = (0.862 - 0.130 * t + 0.035 * fft_noise(seed + 40, 12.0, 110.0, 2.0)
             + 0.075 * lm + 0.045 * iron + 0.050 * cool + 0.030 * feld
             + 0.100 * dark + 0.060 * edge_dark - 0.055 * np.clip(crest, 0, 1.2)
             + 0.030 * zscore(chips_r) + 0.04 * pit + 0.03 * zscore(qoff))
    rough = np.clip(rough, 0.60, 0.95)

    nvec = normal_vec(h, 0.48)
    return {"albedo": alb, "normal": nvec, "roughness": rough}


# ===========================================================================
#  04  BARK  -- deep brown-grey spruce bark: vertical furrows + flaky plates
# ===========================================================================
def gen_bark(seed: int = 4100):
    S = SIZE
    x, y = _X, _Y
    rng = np.random.default_rng(seed + 7)
    trng = np.random.default_rng(seed + 8)

    # snaking vertical furrows: long plates ~ 114 x 341 px (3:1), strongly warped
    wx = (26.0 * fft_noise(seed + 1, 1.0, 5.0, 2.6, aniso=(2.2, 1.0))
          + 7.0 * fft_noise(seed + 2, 4.0, 14.0, 2.2, aniso=(2.0, 1.0)))
    wy = 11.0 * fft_noise(seed + 3, 2.0, 9.0, 2.4, aniso=(2.0, 1.0))
    d1, d2, cell = voronoi(9, 3, seed + 4, jitter=0.70, wx=wx, wy=wy)
    edge1 = d2 - d1
    plate = smoothstep(0.0, 7.0, edge1)
    dome = smoothstep(46.0, 4.0, d1)
    off1 = trng.uniform(-1, 1, 9 * 3).astype(np.float32)

    # secondary overlapping flakes ~ 45 x 146 px (3.2:1)
    wx2 = wx * 1.25 + 9.0 * fft_noise(seed + 5, 6.0, 18.0, 2.1, aniso=(2.4, 1.0))
    wy2 = wy * 1.25 + 9.0 * fft_noise(seed + 6, 5.0, 16.0, 2.1, aniso=(2.0, 1.0))
    e1, e2, c2 = voronoi(23, 8, seed + 7, jitter=0.86, wx=wx2, wy=wy2)
    edge2 = e2 - e1
    plate2 = smoothstep(0.0, 4.5, edge2)
    dome2 = smoothstep(20.0, 2.0, e1)
    n2 = 23 * 8
    off2 = trng.uniform(-1, 1, n2).astype(np.float32)
    tone2 = trng.uniform(-1, 1, n2).astype(np.float32)

    # fibres, ridges, rough chips, pores
    fiber = fft_noise(seed + 10, 18.0, 130.0, 2.0, aniso=(1.0, 6.5))
    ridgef = fft_noise(seed + 11, 8.0, 36.0, 2.1, aniso=(1.0, 4.5))
    chips = fft_noise(seed + 12, 16.0, 80.0, 2.2)
    grain = fft_noise(seed + 13, k0=150.0, bw=0.5)
    pd1, pd2, pc = voronoi(46, 46, seed + 14, jitter=0.95, wx=wx * 0.5, wy=wy * 0.5)
    prng = np.random.default_rng(seed + 15)
    pore = (prng.random(46 * 46).astype(np.float32)[pc] > 0.80) * smoothstep(4.6, 0.4, pd1)
    pore = blur(pore.astype(np.float32), 0.5) * (0.4 + 0.6 * plate)

    # long vertical fissures (zero-contours of a strongly vertical band field)
    nf = fft_noise(seed + 16, k0=6.5, bw=0.6, aniso=(1.0, 4.0), angle=0.03)
    fiss = blur(1.0 - smoothstep(0.0, 0.035, np.abs(nf)), 0.6)
    fiss *= smoothstep(0.35, 0.70, C(fft_noise(seed + 17, 2.0, 10.0, 2.3))) * (0.40 + 0.60 * plate)

    # crosswise bark cracks breaking the long ridges into flakes
    nc = fft_noise(seed + 18, k0=7.5, bw=0.65, aniso=(4.5, 1.0))
    cross = blur(1.0 - smoothstep(0.0, 0.036, np.abs(nc)), 0.6)
    cross *= smoothstep(0.38, 0.72, C(fft_noise(seed + 19, 2.0, 9.0, 2.3))) * (0.35 + 0.65 * plate)

    h = 1.00 * (1.05 * plate + 0.40 * dome + 0.36 * off1[cell])
    flake = (0.72 * plate2 + 0.26 * dome2 + 0.46 * off2[c2])
    h += 0.68 * flake * (0.20 + 0.80 * plate)
    h += 0.20 * zscore(fiber) + 0.20 * ridgef + 0.22 * zscore(chips) + 0.10 * grain - 0.03 * pore
    h -= 0.55 * fiss + 0.45 * cross + 0.30 * pore

    # ---- albedo ----
    hsm = blur(h, 3.0)
    t = C(zscore(hsm) + 0.30 * zscore(tone2[c2]) + 0.26 * fft_noise(seed + 20, 2.0, 9.0, 2.4))
    bark_ramp = [
        (0.00, (0.052, 0.044, 0.038)),
        (0.16, (0.102, 0.088, 0.075)),
        (0.34, (0.192, 0.168, 0.143)),
        (0.54, (0.308, 0.274, 0.234)),
        (0.74, (0.418, 0.383, 0.328)),
        (0.90, (0.508, 0.478, 0.418)),
        (1.00, (0.578, 0.548, 0.484)),
    ]
    alb = ramp(t, bark_ramp)
    hue = tone2[c2]
    alb[..., 0] *= 1.0 + 0.052 * hue
    alb[..., 1] *= 1.0 + 0.020 * hue
    alb[..., 2] *= 1.0 - 0.038 * hue

    # weathered silver-grey crust on exposed ridges
    w = C(fft_noise(seed + 21, 1.0, 7.0, 2.5, aniso=(1.0, 0.6)))
    silver = smoothstep(0.58, 0.90, w) * smoothstep(0.25, 0.7, plate) * (0.5 + 0.5 * C(chips * 0.7))
    alb = mix(alb, np.array([0.470, 0.465, 0.425], np.float32), 0.44 * silver)

    # moss / algae in damp furrows
    m = C(fft_noise(seed + 22, 2.0, 10.0, 2.3, aniso=(1.0, 0.55)))
    moss = smoothstep(0.62, 0.88, m) * (1.0 - 0.75 * plate)
    alb = mix(alb, np.array([0.190, 0.220, 0.140], np.float32), 0.32 * moss)

    # fibres / vertical striation
    alb *= (1.0 + 0.16 * zscore(fiber) + 0.12 * ridgef + 0.070 * zscore(chips) + 0.040 * grain)[..., None]

    # furrows, flake cracks, pores: narrow dark stain + cavity occlusion
    hb = blur(h, 9.0)
    cav = np.clip((hb - h) / (h.std() + 1e-6), 0.0, 2.4)
    alb *= (1.0 - 0.13 * np.clip(cav, 0.0, 1.5))[..., None]
    edge_line = 1.0 - smoothstep(0.0, 3.2, edge1)
    dark = np.clip(0.72 * edge_line + 0.42 * (1.0 - plate2) * (0.35 + 0.65 * plate)
                   + 0.45 * pore + 0.62 * fiss + 0.50 * cross, 0.0, 1.0)
    alb = mix(alb, np.array([0.068, 0.058, 0.048], np.float32), 0.62 * dark)
    alb *= 1.06

    # sparse pale crustose lichen flecks on ridges
    lsp = smoothstep(0.986, 0.998, C(blur(rng.standard_normal((S, S)).astype(np.float32), 1.1))) * plate
    alb = mix(alb, np.array([0.545, 0.565, 0.480], np.float32), 0.65 * lsp)
    alb = np.clip(alb, 0.018, 0.90)

    # ---- roughness ----
    rough = (0.885 - 0.045 * smoothstep(0.4, 0.9, plate) + 0.035 * zscore(chips)
             + 0.045 * dark + 0.045 * silver + 0.035 * moss - 0.030 * ridgef + 0.02 * grain)
    rough = np.clip(rough, 0.76, 0.97)

    nvec = normal_vec(h, 0.58)
    return {"albedo": alb, "normal": nvec, "roughness": rough}


# ===========================================================================
#  05  WOOD  -- weathered dark larch chalet plank wall (vertical boards)
# ===========================================================================
def gen_wood(seed: int = 5100):
    S = SIZE
    # shift the board layout so the tile wrap line crosses the middle of a board,
    # not a plank seam (keeps the seam statistics honest and the wrap natural)
    x = np.mod(_X + 104.0, S).astype(np.float32)
    y = _Y
    rng = np.random.default_rng(seed + 1)

    BOARD_W = np.array([208, 192, 224, 208, 192], np.float32)   # sums to 1024
    starts = np.array([0, 208, 400, 624, 832], np.float32)
    ends = starts + BOARD_W
    xf = x.astype(np.int32)
    b = np.searchsorted(ends.astype(np.int32), xf.ravel(), side="right").reshape(S, S).astype(np.int32)
    u = x - starts[b]
    wpx = BOARD_W[b]
    ds = np.minimum(u, wpx - 1.0 - u)              # px distance to nearest board edge

    brng = np.random.default_rng(seed + 2)
    b_tone = brng.uniform(0, 1, 5).astype(np.float32)
    b_shift = brng.uniform(0, S, 5).astype(np.float32)
    b_nrings = brng.uniform(9.0, 15.0, 5).astype(np.float32)
    b_cup = brng.uniform(0.35, 1.0, 5).astype(np.float32)
    b_off = brng.uniform(-0.5, 0.5, 5).astype(np.float32)
    b_ringphase = brng.uniform(0, 1, 5).astype(np.float32)

    # per-board shifted grain fields (periodic shifts keep sampling seamless)
    shift = b_shift[b]
    z0 = np.zeros((S, S), np.float32)
    # rings wobble slowly along the board: fields vary along Y, slowly along X
    wav1 = warp(fft_noise(seed + 3, 2.0, 10.0, 2.2, aniso=(2.6, 1.0)), z0, shift)
    wav2 = warp(fft_noise(seed + 4, 5.0, 18.0, 2.0, aniso=(2.2, 1.0)), z0, shift * 1.37)

    rc = u * (b_nrings[b] / wpx) + b_ringphase[b]
    rc += 0.80 * wav1 + 0.30 * wav2

    # knots: (board, u_local, y_center, rx, ry)
    KNOTS = [
        (1, 92.0, 300.0, 23.0, 44.0),
        (2, 142.0, 742.0, 31.0, 56.0),
        (4, 68.0, 156.0, 15.0, 26.0),
        (0, 150.0, 840.0, 14.0, 24.0),
    ]
    rc_eff = rc.copy()
    knot_core = np.zeros((S, S), np.float32)
    knot_halo = np.zeros((S, S), np.float32)
    knot_ring = np.zeros((S, S), np.float32)
    for (bk, uk, yk, rx, ry) in KNOTS:
        dx = x - (starts[bk] + uk)
        dy = wrap_delta(y, yk)
        dn = np.sqrt((dx / rx) ** 2 + (dy / ry) ** 2)
        wgt = np.exp(-1.35 * dn * dn)
        rc_eff += wgt * ((dn * 5.4 + 0.35) - rc)
        isb = (b == bk).astype(np.float32)
        core = smoothstep(1.08, 0.62, dn) * isb
        halo = smoothstep(2.1, 0.85, dn) * isb
        knot_core = np.maximum(knot_core, core)
        knot_halo = np.maximum(knot_halo, halo)
        knot_ring = np.maximum(knot_ring, core * (0.5 + 0.5 * np.cos(TWO_PI * 2.6 * dn)))

    rr = np.mod(rc_eff, 1.0)
    late = smoothstep(0.50, 0.93, rr) * (1.0 - smoothstep(0.965, 1.0, rr))
    late = blur(late, 0.7)

    fiber = warp(fft_noise(seed + 5, 24.0, 150.0, 1.85, aniso=(1.0, 7.0)), z0, shift * 0.8)
    fiber2 = warp(fft_noise(seed + 6, 55.0, 240.0, 1.6, aniso=(1.0, 10.0)), z0, shift * 1.7)
    ridgef = warp(fft_noise(seed + 7, 9.0, 42.0, 2.1, aniso=(1.0, 5.0)), z0, shift * 1.1)
    grain = fft_noise(seed + 12, k0=170.0, bw=0.5)
    grain_m = fft_noise(seed + 11, 18.0, 90.0, 2.2)

    # board seams + bevelled edges
    seam_n = fft_noise(seed + 8, 3.0, 16.0, 2.2, aniso=(2.5, 1.0))
    ds_eff = ds + 0.9 * seam_n
    seam_gap = np.clip(1.0 - smoothstep(0.8, 3.6, ds_eff), 0.0, 1.0)
    bevel = 1.0 - smoothstep(0.0, 13.0, ds)

    # weather checks: short, wandering vertical splits along the grain
    check = np.zeros((S, S), np.float32)
    crng = np.random.default_rng(seed + 9)
    for k in range(26):
        bk = int(crng.integers(0, 5))
        wb = float(BOARD_W[bk])
        uk = float(crng.uniform(0.16, 0.84)) * wb
        yc = float(crng.uniform(0, S))
        half = float(crng.uniform(32, 150))
        ww = float(crng.uniform(1.0, 2.6))
        amp = float(crng.uniform(0.0, 2.5))
        per = float(crng.uniform(70, 160))
        ph = float(crng.uniform(0, TWO_PI))
        dx = wrap_delta(x, starts[bk] + uk + amp * np.sin(TWO_PI * (y - yc) / per + ph))
        dy = wrap_delta(y, yc)
        taper = smoothstep(half, half * 0.55, np.abs(dy))
        m = np.exp(-(dx / ww) ** 2) * taper * (b == bk)
        check = np.maximum(check, m.astype(np.float32))
    # a split running out of each big knot
    for (bk, uk, yk, rx, ry) in KNOTS[:2]:
        dx = wrap_delta(x, starts[bk] + uk + 1.2 * np.sin(TWO_PI * (y - yk) / 120.0))
        dy = wrap_delta(y, yk)
        m = np.exp(-(dx / 1.8) ** 2) * smoothstep(ry * 3.2, ry * 0.8, np.abs(dy)) * (b == bk)
        check = np.maximum(check, m.astype(np.float32))
    check = blur(check, 0.5)

    # iron nails (2 per board, near board ends, inset from edges)
    nail_head = np.zeros((S, S), np.float32)
    nail_rust = np.zeros((S, S), np.float32)
    nrng = np.random.default_rng(seed + 10)
    for k in range(5):
        ys = [nrng.uniform(64, 118), nrng.uniform(898, 958)]
        xs = [22.0 + nrng.uniform(-3, 3), float(BOARD_W[k]) - 24.0 + nrng.uniform(-3, 3)]
        for yy0 in ys:
            for ux in xs:
                dx = wrap_delta(x, starts[k] + ux)
                dy = wrap_delta(y, yy0)
                dn = np.sqrt(dx * dx + dy * dy)
                head = smoothstep(4.7, 3.3, dn) * (b == k)
                rust = smoothstep(9.5, 3.8, dn) * (0.55 + 0.45 * C(grain_m)) * (b == k)
                nail_head = np.maximum(nail_head, head.astype(np.float32))
                nail_rust = np.maximum(nail_rust, rust.astype(np.float32))

    cup = 1.0 - (2.0 * u / wpx - 1.0) ** 2

    # ---- height ----
    h = 0.30 * b_off[b] + 0.32 * cup * b_cup[b]
    h += 0.11 * np.sin(TWO_PI * ((y + b_shift[b]) / S) + b_tone[b] * 6.0)
    h += 0.50 * late + 0.18 * knot_halo + 0.20 * knot_core * knot_ring
    h -= 0.50 * check
    h -= 1.35 * seam_gap + 0.36 * bevel
    h += 0.17 * zscore(fiber) + 0.085 * zscore(fiber2) + 0.13 * ridgef
    h += 0.22 * nail_head + 0.06 * grain_m + 0.025 * grain

    # ---- albedo ----
    board_cols = np.array([
        (0.285, 0.228, 0.168),
        (0.345, 0.310, 0.262),
        (0.225, 0.176, 0.136),
        (0.360, 0.318, 0.262),
        (0.298, 0.238, 0.178),
    ], np.float32)
    alb = board_cols[b].copy()
    alb *= (0.88 + 0.26 * b_tone[b])[..., None]

    # sun-bleached silver-grey weathering patches running along the grain
    w = C(fft_noise(seed + 13, 1.0, 7.0, 2.5, aniso=(1.0, 3.0)))
    w2 = C(fft_noise(seed + 14, 4.0, 22.0, 2.2, aniso=(1.0, 2.8)))
    bleach = smoothstep(0.52, 0.86, w) * (0.45 + 0.55 * w2)
    alb = mix(alb, np.array([0.430, 0.415, 0.375], np.float32), 0.52 * bleach)

    # growth rings + fine fibre grain
    alb *= (1.0 - 0.24 * late)[..., None]
    alb *= (1.0 + 0.085 * zscore(fiber) + 0.055 * zscore(fiber2) + 0.055 * ridgef + 0.030 * grain)[..., None]

    # dark rain streaks / damp staining running down the boards
    damp = smoothstep(0.62, 0.92, C(fft_noise(seed + 15, 2.0, 12.0, 2.3, aniso=(1.0, 5.0))))
    alb *= (1.0 - 0.17 * damp)[..., None]

    # knots
    kcol = np.array([0.135, 0.093, 0.060], np.float32)[None, None, :] * (0.72 + 0.52 * knot_ring[..., None])
    kcol += (0.020 * grain)[..., None]
    alb = mix(alb, kcol, 0.92 * knot_core)
    alb = mix(alb, np.array([0.235, 0.170, 0.115], np.float32), 0.42 * knot_halo * (1.0 - knot_core))

    # cracks, seams, bevels, moss in damp seams
    alb = mix(alb, np.array([0.045, 0.038, 0.031], np.float32), np.clip(0.92 * check, 0.0, 1.0))
    alb = mix(alb, np.array([0.032, 0.027, 0.023], np.float32), np.clip(seam_gap, 0.0, 1.0))
    alb *= (1.0 - 0.30 * bevel)[..., None]
    mos = smoothstep(0.55, 0.85, C(fft_noise(seed + 16, 1.5, 8.0, 2.4, aniso=(1.0, 3.0))))
    alb = mix(alb, np.array([0.155, 0.180, 0.115], np.float32), 0.34 * mos * seam_gap)

    # nails
    alb = mix(alb, np.array([0.320, 0.220, 0.125], np.float32), 0.60 * nail_rust)
    alb = mix(alb, np.array([0.115, 0.110, 0.100], np.float32), np.clip(0.90 * nail_head, 0.0, 1.0))

    # cavity occlusion + micro grain
    hb = blur(h, 9.0)
    cav = np.clip((hb - h) / (h.std() + 1e-6), 0.0, 2.5)
    alb *= (1.0 - 0.24 * np.clip(cav, 0.0, 1.5))[..., None]
    alb *= (1.0 + 0.035 * grain)[..., None]
    alb = np.clip(alb, 0.018, 0.88)

    # ---- roughness ----
    rough = (0.840 + 0.035 * bleach - 0.030 * late + 0.022 * zscore(fiber)
             + 0.10 * check + 0.10 * seam_gap + 0.02 * zscore(grain) + 0.05 * mos
             + 0.04 * damp - 0.24 * nail_head + 0.03 * bevel)
    rough = np.clip(rough, 0.55, 0.96)

    nvec = normal_vec(h, 0.40)
    return {"albedo": alb, "normal": nvec, "roughness": rough}


# ===========================================================================
#  06  PLASTER  -- warm off-white lime / stucco wall
# ===========================================================================
def gen_plaster(seed: int = 6100):
    S = SIZE
    x, y = _X, _Y
    rng = np.random.default_rng(seed + 7)

    trowel = fft_noise(seed + 1, 2.0, 16.0, 2.6, aniso=(1.0, 0.65), angle=0.35)
    coarse = fft_noise(seed + 2, 8.0, 70.0, 2.2)
    fine = fft_noise(seed + 3, k0=190.0, bw=0.55)
    sand = zscore(blur(rng.standard_normal((S, S)).astype(np.float32), 0.75))
    sweep = fft_noise(seed + 4, 7.0, 28.0, 1.8, aniso=(0.32, 1.0), angle=0.55)

    # sparse pock marks / air-bubble pits
    pd1, pd2, pc = voronoi(38, 38, seed + 5, jitter=0.95)
    prng = np.random.default_rng(seed + 6)
    pits = ((prng.random(38 * 38).astype(np.float32)[pc] > 0.86) * smoothstep(4.4, 0.5, pd1))
    pits = blur(pits.astype(np.float32), 0.6)

    # a few hairline cracks (broken zero-contours)
    wxc = 38.0 * fft_noise(seed + 8, 1.0, 5.0, 2.6)
    wyc = 30.0 * fft_noise(seed + 9, 1.0, 5.0, 2.6)
    nc1 = warp(fft_noise(seed + 10, k0=2.4, bw=0.5), wxc, wyc)
    cr1 = 1.0 - smoothstep(0.0, 0.015, np.abs(nc1))
    cr1 *= smoothstep(0.42, 0.68, C(fft_noise(seed + 11, 2.0, 8.0, 2.3)))
    nc2 = warp(fft_noise(seed + 12, k0=4.2, bw=0.5), wxc * 1.4, wyc * 1.4)
    cr2 = 1.0 - smoothstep(0.0, 0.012, np.abs(nc2))
    cr2 *= smoothstep(0.62, 0.84, C(fft_noise(seed + 13, 2.0, 9.0, 2.3)))
    crack = blur(np.clip(cr1 + 0.7 * cr2, 0.0, 1.0), 0.45)

    h = (0.55 * zscore(trowel) + 0.30 * coarse + 0.16 * sweep + 0.085 * sand
         + 0.055 * fine - 0.70 * pits - 0.62 * crack)

    # ---- albedo ----
    base = np.array([0.845, 0.818, 0.760], np.float32)        # ~ (215, 209, 194)
    m1 = fft_noise(seed + 20, 1.0, 7.0, 2.5)
    m2 = fft_noise(seed + 21, 5.0, 30.0, 2.2)
    alb = base[None, None, :] * (1.0 + 0.050 * m1 + 0.020 * m2 + 0.012 * coarse)[..., None]

    # warm ochre staining patches
    warm = smoothstep(0.55, 0.90, C(fft_noise(seed + 22, 2.0, 12.0, 2.4, aniso=(1.0, 0.55))))
    alb = mix(alb, alb * np.array([0.965, 0.925, 0.835], np.float32), 0.58 * warm)

    # cool damp streaks running vertically
    dampf = fft_noise(seed + 23, 2.0, 14.0, 2.3, aniso=(1.0, 5.0))
    damp = smoothstep(0.62, 0.95, C(dampf)) * (0.45 + 0.55 * C(m1))
    alb = mix(alb, alb * np.array([0.855, 0.885, 0.915], np.float32), 0.52 * damp)

    # faint green-grey algae bloom in dampest patches
    alg = smoothstep(0.72, 0.93, C(fft_noise(seed + 24, 1.8, 9.0, 2.4, aniso=(1.0, 0.5)))) * damp
    alb = mix(alb, alb * np.array([0.88, 0.93, 0.83], np.float32), 0.55 * alg)

    # aggregate / sand speckle
    g1 = C(blur(rng.standard_normal((S, S)).astype(np.float32), 0.55))
    g2 = C(blur(rng.standard_normal((S, S)).astype(np.float32), 0.8))
    alb += (sand * 0.010 + fine * 0.006)[..., None]
    alb -= (smoothstep(0.945, 0.997, g1) * 0.075)[..., None]
    alb += (smoothstep(0.93, 0.995, g2) * 0.040)[..., None]

    # cracks and pits: stained hairline + slight dirt shadow
    around = np.clip(blur(crack, 3.5), 0.0, 1.0)
    alb = mix(alb, alb * np.array([0.80, 0.76, 0.69], np.float32), 0.55 * around)
    alb = mix(alb, np.array([0.300, 0.270, 0.230], np.float32), 0.62 * crack)
    hb = blur(h, 8.0)
    cav = np.clip((hb - h) / (h.std() + 1e-6), 0.0, 2.4)
    alb *= (1.0 - 0.12 * np.clip(cav, 0.0, 1.6))[..., None]
    alb *= (1.0 - 0.16 * pits)[..., None]
    alb *= (1.0 + 0.045 * C(fft_noise(seed + 25, 7.0, 45.0, 2.1)) - 0.02)[..., None]
    alb = np.clip(alb, 0.05, 0.95)

    # ---- roughness ----
    rough = (0.865 + 0.035 * coarse + 0.040 * zscore(fine) + 0.02 * sand
             - 0.045 * smoothstep(0.4, 0.9, C(m1)) + 0.045 * crack + 0.03 * damp
             + 0.03 * pits + 0.02 * warm)
    rough = np.clip(rough, 0.78, 0.95)

    nvec = normal_vec(h, 0.19)
    return {"albedo": alb, "normal": nvec, "roughness": rough}


# ===========================================================================
#  07  ROOF  -- dark weathered wooden shakes, overlapping courses + thin snow
# ===========================================================================
def gen_roof(seed: int = 7100):
    S = SIZE
    # shift the shingle layout so the wrap lines cross shingle faces, not joints
    x = np.mod(_X + 37.0, S).astype(np.float32)
    y = np.mod(_Y + 64.0, S).astype(np.float32)
    rng = np.random.default_rng(seed + 1)
    ROWS = 8
    RH = S // ROWS
    row = (y // RH).astype(np.int32)
    yl = (y - row * RH).astype(np.float32)
    t = yl / RH

    offset = rng.integers(0, S, ROWS)
    row_bounds = []
    sh_widths = []
    for r in range(ROWS):
        widths = []
        tot = 0
        while tot < S - 78:
            ww = int(rng.integers(86, 158))
            if tot + ww > S - 78:
                ww = S - tot
            widths.append(ww)
            tot += ww
        if tot < S:
            widths.append(S - tot)
        widths = np.array(widths, np.float32)
        starts_r = np.cumsum(widths) - widths
        ends_r = np.cumsum(widths)
        row_bounds.append((starts_r, ends_r, widths))
        sh_widths.extend(widths.tolist())
    nsh = len(sh_widths)
    sh_widths = np.array(sh_widths, np.float32)

    sid = np.zeros((S, S), np.int32)
    u = np.zeros((S, S), np.float32)
    wsh = np.zeros((S, S), np.float32)
    base_id = 0
    for r in range(ROWS):
        m = row == r
        starts_r, ends_r, widths = row_bounds[r]
        xr = np.mod(x[m] - offset[r], S)
        idx = np.searchsorted(ends_r, xr, side="right")
        idx = np.clip(idx, 0, len(widths) - 1)
        u[m] = xr - starts_r[idx]
        wsh[m] = widths[idx]
        sid[m] = base_id + idx
        base_id += len(widths)

    srng = np.random.default_rng(seed + 2)
    sh_tone = srng.random(nsh).astype(np.float32)
    sh_hue = srng.uniform(-1, 1, nsh).astype(np.float32)
    sh_lift = srng.uniform(0.0, 1.0, nsh).astype(np.float32)
    sh_tilt = srng.uniform(-1.0, 1.0, nsh).astype(np.float32)
    sh_phase = srng.uniform(0.0, TWO_PI, nsh).astype(np.float32)
    sh_split = srng.uniform(0.22, 0.78, nsh).astype(np.float32)
    sh_split_on = (srng.random(nsh) < 0.58).astype(np.float32)
    sh_split_y0 = srng.uniform(12.0, 72.0, nsh).astype(np.float32)
    sh_split_len = srng.uniform(26.0, 64.0, nsh).astype(np.float32)

    # splits along the grain of individual shakes
    split_dx = u - sh_split[sid] * wsh
    split_mask = np.exp(-(split_dx / 1.55) ** 2)
    split_mask *= smoothstep(sh_split_y0[sid], sh_split_y0[sid] + 10.0, yl)
    split_mask *= smoothstep(sh_split_y0[sid] + sh_split_len[sid], sh_split_y0[sid] + sh_split_len[sid] - 12.0, yl)
    split_mask *= sh_split_on[sid]

    # vertical joints between shakes & horizontal lip seams between courses
    gap_n = C(fft_noise(seed + 3, 3.0, 16.0, 2.3, aniso=(2.5, 1.0)))
    egu = np.minimum(u, wsh - u)
    gap_w = 2.0 + 1.5 * gap_n
    edge_gap = 1.0 - smoothstep(0.5, gap_w, egu)

    ed_y = np.minimum(yl, RH - 1.0 - yl)
    seam_n = C(fft_noise(seed + 4, 2.0, 12.0, 2.3, aniso=(2.0, 1.0)))
    seam_y = 1.0 - smoothstep(0.4, 2.4 + 1.7 * seam_n, ed_y)
    lip = 1.0 - smoothstep(0.0, 18.0, yl)             # soft shadow below the upper lip

    # per-shingle shifted grain fields
    sx = np.mod(sh_phase[sid] * 173.0, S).astype(np.float32)
    sy = np.mod(sh_phase[sid] * 97.0, S).astype(np.float32)
    grain_w = warp(fft_noise(seed + 5, 12.0, 85.0, 2.0, aniso=(1.0, 6.0)), sx, sy)
    grain_f = warp(fft_noise(seed + 6, 45.0, 180.0, 1.7, aniso=(1.0, 9.0)), sx * 1.3, sy * 0.7)
    chips = fft_noise(seed + 7, 14.0, 80.0, 2.2)
    bow = fft_noise(seed + 8, 1.0, 6.0, 2.5)

    # ---- height ----
    h = 0.70 * t + 0.20 * sh_lift[sid] + 0.14 * sh_tilt[sid] * (2.0 * u / wsh - 1.0)
    h += 0.10 * bow * (0.5 + 0.5 * t)
    h += 0.15 * zscore(grain_w) + 0.065 * zscore(grain_f) + 0.07 * zscore(chips)
    h -= 0.95 * edge_gap + 0.72 * seam_y + 0.42 * split_mask

    # ---- albedo: dark weathered shakes ----
    roof_pal = np.array([
        (0.105, 0.088, 0.074),
        (0.160, 0.133, 0.108),
        (0.215, 0.180, 0.144),
        (0.280, 0.243, 0.196),
        (0.350, 0.322, 0.275),
        (0.425, 0.405, 0.362),
    ], np.float32)
    tone_shift = fft_noise(seed + 10, 2.0, 12.0, 2.3, aniso=(1.0, 0.7))
    tone = np.clip(0.07 + 0.78 * sh_tone[sid] + 0.09 * tone_shift, 0.0, 1.0)
    alb = ramp(tone, [(i / 5.0, roof_pal[i]) for i in range(6)])

    hue = sh_hue[sid]
    alb[..., 0] *= 1.0 + 0.065 * hue
    alb[..., 1] *= 1.0 + 0.020 * hue
    alb[..., 2] *= 1.0 - 0.050 * hue

    alb *= (1.0 + 0.20 * zscore(grain_w) + 0.095 * zscore(grain_f) + 0.05 * chips)[..., None]

    # worn / silvered lower edge of every course
    worn = smoothstep(0.70, 1.0, t)
    lip_edge = smoothstep(0.88, 0.985, t)
    alb = mix(alb, np.array([0.385, 0.370, 0.335], np.float32), 0.30 * worn + 0.16 * lip_edge)

    # lichen & moss
    lich = (smoothstep(0.74, 0.93, C(fft_noise(seed + 11, 2.0, 10.0, 2.3, aniso=(1.0, 0.8))))
            * smoothstep(0.30, 0.70, C(fft_noise(seed + 12, 8.0, 36.0, 2.0))))
    alb = mix(alb, np.array([0.410, 0.430, 0.350], np.float32), 0.38 * lich)
    moss = (smoothstep(0.55, 0.86, C(fft_noise(seed + 13, 2.0, 12.0, 2.4, aniso=(1.0, 0.6))))
            * np.clip(0.85 * lip + seam_y + 0.6 * edge_gap, 0.0, 1.0))
    alb = mix(alb, np.array([0.140, 0.165, 0.105], np.float32), 0.34 * moss)

    # shadow under the course lip + dark joints + splits
    alb *= (1.0 - 0.50 * lip)[..., None]
    alb = mix(alb, np.array([0.028, 0.024, 0.020], np.float32), np.clip(0.93 * edge_gap + 0.82 * seam_y, 0.0, 1.0))
    alb = mix(alb, np.array([0.042, 0.034, 0.027], np.float32), np.clip(0.85 * split_mask, 0.0, 1.0))

    hb = blur(h, 8.0)
    cav = np.clip((hb - h) / (h.std() + 1e-6), 0.0, 2.4)
    alb *= (1.0 - 0.27 * np.clip(cav, 0.0, 1.5))[..., None]
    alb *= (1.0 + 0.035 * fft_noise(seed + 14, 40.0, 180.0, 1.8))[..., None]
    alb = np.clip(alb, 0.015, 0.88)

    # ---- thin wind-packed snow drifts + frost rime gathered under lips & in joints ----
    s1 = fft_noise(seed + 20, 1.0, 8.0, 2.6, aniso=(2.2, 1.0))           # drifts stretched along the courses
    s4 = fft_noise(seed + 27, 2.0, 11.0, 2.5)                            # scattered drift patches
    s2 = fft_noise(seed + 21, 6.0, 28.0, 2.1)                            # ragged break-up
    s3 = fft_noise(seed + 26, 30.0, 95.0, 1.8)                           # fine snow edge grain
    snow_grain = fft_noise(seed + 22, k0=120.0, bw=0.55)
    base = (0.30 * zscore(s1) + 0.52 * zscore(s4) + 0.42 * zscore(s2) + 0.14 * zscore(s3)
            + 0.62 * lip + 0.86 * seam_y + 0.18 * smoothstep(0.55, 1.0, t))
    thr = float(np.quantile(base, 0.862))
    full = smoothstep(thr, thr + 0.34, base)
    frost = smoothstep(thr - 0.58, thr - 0.04, base) * (1.0 - full)
    snow_amt = np.clip(full + 0.54 * frost, 0.0, 1.0)

    snow_var = 0.032 * zscore(fft_noise(seed + 23, 8.0, 50.0, 2.2)) + 0.024 * snow_grain + 0.014 * zscore(s2)
    scc = np.array([0.812, 0.845, 0.888], np.float32)[None, None, :] + snow_var[..., None] * np.array([1.0, 0.97, 0.90], np.float32)
    scc *= (1.0 - 0.10 * np.clip(edge_gap + 0.6 * split_mask, 0.0, 1.0))[..., None]
    alb = mix(alb, np.clip(scc, 0.0, 0.93), snow_amt)

    # ---- normals: shingle relief blended with soft snow ----
    n_roof = normal_vec(h, 0.48)
    h_snow = (0.34 * fft_noise(seed + 24, 10.0, 70.0, 2.1)
              + 0.18 * fft_noise(seed + 25, 35.0, 180.0, 1.8) + 0.16 * snow_grain)
    n_snow = normal_vec(h_snow, 0.16)
    nvec = n_roof * (1.0 - snow_amt[..., None]) + n_snow * snow_amt[..., None]
    nvec /= np.maximum(np.linalg.norm(nvec, axis=-1, keepdims=True), 1e-7)

    # ---- roughness ----
    rough_roof = (0.85 + 0.05 * zscore(grain_w) + 0.045 * zscore(chips) - 0.07 * worn
                  + 0.06 * lich - 0.03 * tone + 0.05 * lip)
    rough_roof = np.clip(rough_roof, 0.68, 0.96)
    rough_snow = np.clip(0.72 + 0.055 * zscore(snow_grain) + 0.030 * zscore(s2), 0.58, 0.88)
    rough = rough_roof * (1.0 - snow_amt) + rough_snow * snow_amt
    rough = np.clip(rough, 0.56, 0.96)

    return {"albedo": alb, "normal": nvec, "roughness": rough}


# ===========================================================================
#  08  GONDOLA METAL  -- neutral light painted steel, tintable, light wear
# ===========================================================================
def gen_gondola_metal(seed: int = 8100):
    S = SIZE
    rng = np.random.default_rng(seed + 7)
    base = np.array([0.735, 0.755, 0.775], np.float32)      # neutral cool light grey
    mottle = fft_noise(seed + 1, 2.0, 14.0, 2.4)
    fine = fft_noise(seed + 2, k0=150.0, bw=0.5)
    streak = fft_noise(seed + 3, 18.0, 80.0, 1.7, aniso=(3.0, 1.0))
    alb = base[None, None, :] * (1.0 + 0.011 * mottle + 0.007 * streak + 0.004 * fine)[..., None]

    # faint scratches (sparse thin bright lines, mostly horizontal-ish)
    nsc = fft_noise(seed + 4, k0=34.0, bw=0.55, aniso=(3.0, 1.0), angle=0.12)
    scr = 1.0 - smoothstep(0.0, 0.011, np.abs(nsc))
    scr *= smoothstep(0.64, 0.90, C(fft_noise(seed + 5, 3.0, 11.0, 2.3)))
    alb += (scr * 0.050)[..., None]

    # faint grime / handling patches (kept subtle so the paint reads as clean steel)
    grime = smoothstep(0.68, 0.94, C(fft_noise(seed + 6, 1.0, 8.0, 2.4)))
    alb = mix(alb, alb * np.array([0.90, 0.91, 0.915], np.float32), 0.36 * grime)

    # sparse tiny paint chips revealing primer / steel
    g1 = C(blur(rng.standard_normal((S, S)).astype(np.float32), 0.85))
    chips = smoothstep(0.9960, 0.9998, g1) * (0.4 + 0.6 * smoothstep(0.4, 0.8, C(mottle)))
    alb = mix(alb, np.array([0.360, 0.370, 0.380], np.float32), 0.72 * chips)

    # subtle rain streaks
    damp = smoothstep(0.68, 0.94, C(fft_noise(seed + 8, 2.0, 12.0, 2.3, aniso=(1.0, 0.2))))
    alb *= (1.0 - 0.04 * damp)[..., None]
    alb = np.clip(alb, 0.12, 0.93)

    rough = np.clip(0.40 + 0.045 * grime + 0.020 * zscore(streak) + 0.014 * zscore(fine)
                    + 0.16 * chips + 0.05 * scr + 0.02 * damp, 0.28, 0.68)
    return {"albedo": alb, "normal": None, "roughness": rough}


# ===========================================================================
#  Save / validate
# ===========================================================================
GENERATORS = {
    "snow": gen_snow,
    "snow_groomed": gen_snow_groomed,
    "rock": gen_rock,
    "bark": gen_bark,
    "wood": gen_wood,
    "plaster": gen_plaster,
    "roof": gen_roof,
    "gondola_metal": gen_gondola_metal,
}

# name, label, description, has_normal
MATERIALS = [
    ("snow", "SNOW", "Wind-sifted powder / soft sastrugi / fine grains", True),
    ("snow_groomed", "SNOW - CORDUROY", "Snowcat tiller ridges, 42 grooves along V", True),
    ("rock", "GNEISS", "Grey-blue alpine gneiss / folded foliation, joints, lichen", True),
    ("bark", "SPRUCE BARK", "Deep brown-grey vertical furrows / flaky plates", True),
    ("wood", "WEATHERED LARCH", "Chalet board wall / 5 boards, knots, checks, iron nails", True),
    ("plaster", "LIME PLASTER", "Warm off-white stucco / trowel grain, stains, hairline cracks", True),
    ("roof", "SHINGLE ROOF", "Dark wooden shakes / overlapping courses, thin snow drifts", True),
    ("gondola_metal", "GONDOLA PAINT", "Neutral painted steel / tintable albedo, light wear (optional)", False),
]


def save_material(name: str, out: dict) -> None:
    OUT.mkdir(parents=True, exist_ok=True)
    alb = np.clip(out["albedo"], 0.0, 1.0)
    Image.fromarray(to_u8(alb), "RGB").save(OUT / f"{name}_albedo.png")
    if out.get("normal") is not None:
        n = out["normal"]
        n = n / np.maximum(np.linalg.norm(n, axis=-1, keepdims=True), 1e-7)
        Image.fromarray(to_u8(n * 0.5 + 0.5), "RGB").save(OUT / f"{name}_normal.png")
    if out.get("roughness") is not None:
        Image.fromarray(to_u8(np.clip(out["roughness"], 0.0, 1.0)), "L").save(OUT / f"{name}_roughness.png")


def file_list(has_normal: bool = True):
    names = ["albedo", "normal", "roughness"] if has_normal else ["albedo", "roughness"]
    return names


def seam_ratio(arr: np.ndarray):
    """Boundary discontinuity ratio vs. mean interior step (1.0 = seamless)."""
    a = arr.astype(np.float32)
    if a.ndim == 2:
        a = a[..., None]
    dh = float(np.abs(a[:, 0] - a[:, -1]).mean())
    dv = float(np.abs(a[0, :] - a[-1, :]).mean())
    ih = float(np.abs(np.diff(a, axis=1)).mean()) + 1e-6
    iv = float(np.abs(np.diff(a, axis=0)).mean()) + 1e-6
    return dh / ih, dv / iv


def validate() -> None:
    print("\n================ VALIDATION ================")
    ok = True
    for name, label, _desc, has_normal in MATERIALS:
        for suf in file_list(has_normal):
            p = OUT / f"{name}_{suf}.png"
            if not p.exists():
                print(f"MISSING: {p.name}")
                ok = False
                continue
            im = Image.open(p)
            arr = np.asarray(im)
            if im.size != (SIZE, SIZE):
                print(f"BAD SIZE: {p.name} {im.size}")
                ok = False
            rh, rv = seam_ratio(arr)
            extra = ""
            if suf == "albedo" and name == "snow":
                lo, hi = int(arr.min()), int(arr.max())
                extra = f"  range={lo}..{hi}  meanRGB={tuple(round(float(v), 1) for v in arr.reshape(-1, 3).mean(0))}"
            if suf == "roughness" and name == "snow":
                extra = f"  range={arr.min()/255:.3f}..{arr.max()/255:.3f}  mean={arr.mean()/255:.3f}"
            if suf == "normal":
                n = arr.astype(np.float32) / 255.0 * 2.0 - 1.0
                ln = np.linalg.norm(n, axis=-1)
                extra = f"  meanRGB={tuple(round(float(v), 1) for v in arr.reshape(-1, 3).mean(0))} |n|={ln.mean():.3f}  G_top={arr[:SIZE//2, :, 1].mean():.1f}"
            print(f"  {p.name:30s} {im.size[0]}x{im.size[1]} {im.mode:4s} seamH={rh:.2f} seamV={rv:.2f}{extra}")
            if rh > 1.9 or rv > 1.9:
                print(f"    ! elevated boundary discontinuity in {p.name}")

    # ---- OpenGL +Y normal convention self-test on a synthetic bump ----
    yy, xx = np.mgrid[0:SIZE, 0:SIZE].astype(np.float32)
    bump = np.exp(-((xx - 512) ** 2 + (yy - 512) ** 2) / (2.0 * 40.0 ** 2))
    nb = normal_vec(bump, 0.5)
    top_g = float(nb[412, 512, 1])
    bot_g = float(nb[612, 512, 1])
    left_r = float(nb[512, 412, 0])
    right_r = float(nb[512, 612, 0])
    # OpenGL: top side of bump -> green > 0.5 (up), left side -> red < 0.5 (points left)
    conv_ok = (top_g > 0.55) and (bot_g < 0.45) and (left_r < 0.45) and (right_r > 0.55)
    print(f"  OpenGL +Y convention self-test: topG={top_g:.3f} bottomG={bot_g:.3f} leftR={left_r:.3f} rightR={right_r:.3f} -> {'PASS' if conv_ok else 'FAIL'}")
    ok = ok and conv_ok
    print("============================================\n")
    if not ok:
        print("VALIDATION FAILED")


# ===========================================================================
#  Lit previews / contact sheet
# ===========================================================================
def srgb_to_lin(c):
    c = np.clip(c, 0.0, 1.0)
    return np.where(c <= 0.04045, c / 12.92, ((c + 0.055) / 1.055) ** 2.4).astype(np.float32)


def lin_to_srgb(c):
    c = np.clip(c, 0.0, 1.0)
    return np.where(c <= 0.0031308, 12.92 * c, 1.055 * np.power(c, 1.0 / 2.4) - 0.055).astype(np.float32)


def render_lit(alb_u8: np.ndarray, nrm_u8: np.ndarray | None, rgh_u8: np.ndarray | None) -> np.ndarray:
    """Simple sun + sky PBR-ish preview so the textures can be judged in context."""
    alb = srgb_to_lin(alb_u8.astype(np.float32) / 255.0)
    if nrm_u8 is None:
        n = np.zeros(alb.shape, np.float32)
        n[..., 2] = 1.0
    else:
        n = nrm_u8.astype(np.float32) / 255.0 * 2.0 - 1.0
        n /= np.maximum(np.linalg.norm(n, axis=-1, keepdims=True), 1e-6)
    r = np.full(alb.shape[:2], 0.75, np.float32) if rgh_u8 is None else rgh_u8.astype(np.float32) / 255.0

    L = np.array([-0.48, 0.62, 0.62], np.float32)
    L /= np.linalg.norm(L)
    V = np.array([0.0, 0.0, 1.0], np.float32)
    H = L + V
    H /= np.linalg.norm(H)

    ndl = np.clip((n * L).sum(-1), 0.0, 1.0)
    ndh = np.clip((n * H).sum(-1), 0.0, 1.0)
    ndv = np.clip(n[..., 2], 0.0, 1.0)

    # cool sky hemisphere ambient + warm-ish alpine sun from upper-left
    amb = (0.33 + 0.16 * n[..., 2])[..., None] * np.array([0.72, 0.82, 0.98], np.float32)
    sun = (0.98 * ndl)[..., None] * np.array([1.08, 1.01, 0.91], np.float32)
    col = alb * (amb + sun)

    # GGX specular (Smith-Schlick visibility, F0 = 0.04)
    a = np.maximum(r * r, 0.003)
    a2 = a * a
    den = ndh * ndh * (a2 - 1.0) + 1.0
    D = a2 / (np.pi * den * den + 1e-6)
    k = (r + 1.0) ** 2 / 8.0
    G = (ndl / (ndl * (1.0 - k) + k + 1e-5)) * (ndv / (ndv * (1.0 - k) + k + 1e-5))
    F = 0.04 + 0.96 * np.power(1.0 - np.clip(((H * V).sum()), 0.0, 1.0), 5.0)
    spec = np.clip(D * G * F / (4.0 * ndl * ndv + 0.02) * ndl, 0.0, 4.0)
    col = col + spec[..., None] * np.array([1.0, 0.97, 0.90], np.float32) * 0.85

    col = col * 0.94
    col = col / (1.0 + 0.14 * col)                 # gentle filmic shoulder
    out = lin_to_srgb(col)
    return np.clip(out * 255.0 + 0.5, 0.0, 255.0).astype(np.uint8)


def load_rgb(name: str) -> np.ndarray:
    return np.asarray(Image.open(OUT / name).convert("RGB"))


def load_gray(name: str) -> np.ndarray:
    return np.asarray(Image.open(OUT / name).convert("L"))


def _font(name: str, size: int):
    p = ROOT / "assets" / "fonts" / name
    try:
        return ImageFont.truetype(str(p), size)
    except Exception:
        return ImageFont.load_default()


def paste_rounded(canvas: Image.Image, img: Image.Image, x: int, y: int, radius: int = 7,
                  border=(44, 53, 64)) -> None:
    mask = Image.new("L", img.size, 0)
    ImageDraw.Draw(mask).rounded_rectangle([0, 0, img.size[0] - 1, img.size[1] - 1], radius=radius, fill=255)
    canvas.paste(img, (x, y), mask)
    ImageDraw.Draw(canvas).rounded_rectangle([x, y, x + img.size[0] - 1, y + img.size[1] - 1],
                                             radius=radius, outline=border, width=1)


def build_contact_sheet() -> bool:
    missing = []
    for name, _label, _desc, has_normal in MATERIALS:
        for suf in file_list(has_normal):
            if not (OUT / f"{name}_{suf}.png").exists():
                missing.append(f"{name}_{suf}.png")
    if missing:
        print("Contact sheet skipped, missing:", ", ".join(missing))
        return False

    SHOTS.mkdir(parents=True, exist_ok=True)
    TILE = 300
    GAP = 14
    MARGIN = 28
    ROWLABEL = 42
    ROWGAP = 18
    HEADER = 124
    COLHEAD = 34
    W = MARGIN * 2 + 4 * TILE + 3 * GAP
    H = HEADER + COLHEAD + len(MATERIALS) * (ROWLABEL + TILE + ROWGAP) + 54

    BG = (17, 21, 26)
    PANEL = (24, 29, 36)
    TEXT = (234, 239, 244)
    MUTED = (140, 153, 166)
    FAINT = (90, 102, 114)
    ACCENT = (240, 138, 60)
    canvas = Image.new("RGB", (W, H), BG)
    d = ImageDraw.Draw(canvas)

    f_kicker = _font("BarlowCondensed-SemiBold.ttf", 19)
    f_title = _font("BarlowCondensed-SemiBold.ttf", 48)
    f_sub = _font("BarlowCondensed-Medium.ttf", 19)
    f_col = _font("BarlowCondensed-SemiBold.ttf", 16)
    f_name = _font("BarlowCondensed-SemiBold.ttf", 27)
    f_num = _font("BarlowCondensed-SemiBold.ttf", 21)
    f_desc = _font("BarlowCondensed-Medium.ttf", 18)
    f_foot = _font("BarlowCondensed-Medium.ttf", 16)

    # header
    d.rectangle([MARGIN, 27, MARGIN + 4, 92], fill=ACCENT)
    d.text((MARGIN + 18, 25), "ALPINE SNOWBOARD  /  ART PIPELINE", font=f_kicker, fill=ACCENT)
    d.text((MARGIN + 16, 47), "PROCEDURAL PBR TEXTURE ATLAS", font=f_title, fill=TEXT)

    rt1 = "1024 x 1024 px   |   seamless tiles   |   sRGB albedo   |   OpenGL +Y normal   |   linear roughness"
    rt2 = "numpy + scipy + Pillow   |   100% procedural, no external imagery   |   deterministic seeds"
    w1 = d.textlength(rt1, font=f_sub)
    w2 = d.textlength(rt2, font=f_sub)
    d.text((W - MARGIN - w1, 46), rt1, font=f_sub, fill=TEXT)
    d.text((W - MARGIN - w2, 72), rt2, font=f_sub, fill=MUTED)
    d.line([MARGIN, 108, W - MARGIN, 108], fill=(50, 60, 71), width=1)

    cols = ["ALBEDO  /  sRGB", "NORMAL  /  OpenGL (+Y)", "ROUGHNESS  /  linear", "LIT PREVIEW  /  2x2 tiled"]
    xs = [MARGIN + i * (TILE + GAP) for i in range(4)]
    for i, c in enumerate(cols):
        d.rectangle([xs[i] + 1, HEADER + 4, xs[i] + 8, HEADER + 12], fill=ACCENT if i == 3 else (74, 88, 102))
        d.text((xs[i] + 15, HEADER + 1), c, font=f_col, fill=TEXT if i == 3 else MUTED)

    y0 = HEADER + COLHEAD
    for idx, (name, label, desc, has_normal) in enumerate(MATERIALS):
        y = y0 + idx * (ROWLABEL + TILE + ROWGAP)
        d.text((MARGIN, y + 9), f"{idx + 1:02d}", font=f_num, fill=ACCENT)
        d.text((MARGIN + 30, y + 3), label, font=f_name, fill=TEXT)
        lw = d.textlength(label, font=f_name)
        d.text((MARGIN + 30 + lw + 20, y + 12), desc, font=f_desc, fill=MUTED)
        small = f"{name}_albedo.png"
        if has_normal:
            small += f"   +   {name}_normal.png"
        small += f"   +   {name}_roughness.png"
        sw = d.textlength(small, font=f_foot)
        d.text((W - MARGIN - sw, y + 14), small, font=f_foot, fill=FAINT)
        d.line([MARGIN, y + ROWLABEL - 5, W - MARGIN, y + ROWLABEL - 5], fill=(36, 43, 51), width=1)

        ty = y + ROWLABEL
        alb = load_rgb(f"{name}_albedo.png")
        im_alb = Image.fromarray(alb).resize((TILE, TILE), Image.LANCZOS)
        paste_rounded(canvas, im_alb, xs[0], ty)

        if has_normal:
            nrm = load_rgb(f"{name}_normal.png")
            im_nrm = Image.fromarray(nrm).resize((TILE, TILE), Image.LANCZOS)
            rgh = load_gray(f"{name}_roughness.png")
            lit = render_lit(alb, nrm, rgh)
        else:
            nrm = None
            rgh = load_gray(f"{name}_roughness.png")
            im_nrm = Image.new("RGB", (TILE, TILE), PANEL)
            nd = ImageDraw.Draw(im_nrm)
            msg = "no normal map (optional material)"
            mw = nd.textlength(msg, font=f_foot)
            nd.text(((TILE - mw) / 2, TILE / 2 - 10), msg, font=f_foot, fill=FAINT)
            paste_rounded(canvas, im_nrm, xs[1], ty)
            lit = render_lit(alb, None, rgh)

        im_rgh = Image.fromarray(rgh).convert("RGB").resize((TILE, TILE), Image.LANCZOS)
        paste_rounded(canvas, im_rgh, xs[2], ty)

        tiled = np.tile(lit, (2, 2, 1))
        im_lit = Image.fromarray(tiled).resize((TILE, TILE), Image.LANCZOS)
        paste_rounded(canvas, im_lit, xs[3], ty, border=(70, 58, 44))

    foot = "Generated by tools/gen_textures.py  /  all maps wrap on both axes  /  normal maps were verified OpenGL +Y with a bump self-test"
    d.line([MARGIN, H - 48, W - MARGIN, H - 48], fill=(40, 48, 57), width=1)
    d.text((MARGIN, H - 37), foot, font=f_foot, fill=FAINT)
    out_path = SHOTS / "textures_contact_sheet.png"
    canvas.save(out_path)
    print(f"Saved {out_path}  ({W}x{H})")
    return True


def build_seam_sheet() -> None:
    """1:1 pixel crops of 2x2 tiled lit previews, rolled to put the wrap seam in the centre."""
    names = [("snow", "SNOW"), ("rock", "GNEISS"), ("wood", "LARCH"), ("roof", "SHINGLE + SNOW")]
    CROP = 512
    PAD = 22
    HEAD = 78
    W = PAD * 2 + CROP * 2 + PAD
    H = HEAD + CROP * 2 + PAD * 3
    BG = (17, 21, 26)
    canvas = Image.new("RGB", (W, H), BG)
    d = ImageDraw.Draw(canvas)
    f_title = _font("BarlowCondensed-SemiBold.ttf", 34)
    f_sub = _font("BarlowCondensed-Medium.ttf", 18)
    f_lab = _font("BarlowCondensed-SemiBold.ttf", 22)
    d.rectangle([PAD, 22, PAD + 4, 64], fill=(240, 138, 60))
    d.text((PAD + 16, 18), "SEAM CHECK  /  2x2 TILE, 1:1 PIXELS, SEAM ROLLED TO CENTRE", font=f_title, fill=(234, 239, 244))
    d.text((PAD + 16, 54), "each panel = 512 x 512 px crop centred on the four-tile meeting point (lit preview)", font=f_sub, fill=(140, 153, 166))

    for i, (name, label) in enumerate(names):
        alb = load_rgb(f"{name}_albedo.png")
        nrm = load_rgb(f"{name}_normal.png")
        rgh = load_gray(f"{name}_roughness.png")
        lit = render_lit(alb, nrm, rgh)
        rolled = np.roll(lit, (SIZE // 2, SIZE // 2), axis=(0, 1))      # seam now through centre
        crop = rolled[CROP // 2:SIZE + CROP // 2, CROP // 2:SIZE + CROP // 2]
        tile = Image.fromarray(crop)
        x = PAD + (i % 2) * (CROP + PAD)
        y = HEAD + PAD + (i // 2) * (CROP + PAD)
        paste_rounded(canvas, tile, x, y, radius=6, border=(56, 66, 78))
        # pill label
        tw = d.textlength(label, font=f_lab)
        d.rounded_rectangle([x + 12, y + 12, x + 32 + tw, y + 46], radius=6, fill=(17, 21, 26))
        d.text((x + 22, y + 16), label, font=f_lab, fill=(240, 138, 60))
        # tiny centre cross-hair marker ticks outside the seam
        cx, cy = x + CROP // 2, y + CROP // 2
        for dx, dy in ((-1, 0), (1, 0), (0, -1), (0, 1)):
            d.line([cx + dx * (CROP // 2 - 14), cy + dy * (CROP // 2 - 14),
                    cx + dx * (CROP // 2 - 2), cy + dy * (CROP // 2 - 2)], fill=(240, 138, 60), width=2)

    out = SHOTS / "textures_seam_check.png"
    canvas.save(out)
    print(f"Saved {out}")


def build_detail_sheet() -> None:
    """1:1 crops (512 px) of hero albedo maps + lit previews for close inspection."""
    names = [("snow", "SNOW"), ("snow_groomed", "CORDUROY"), ("rock", "GNEISS"), ("bark", "BARK"),
             ("wood", "LARCH"), ("plaster", "PLASTER"), ("roof", "ROOF"), ("gondola_metal", "PAINT")]
    CROP = 512
    PAD = 18
    LAB = 34
    HEAD = 74
    W = PAD * 2 + CROP * 4 + PAD * 3
    ROWS = 2
    H = HEAD + ROWS * (CROP + LAB) + (ROWS + 1) * PAD
    BG = (17, 21, 26)
    canvas = Image.new("RGB", (W, H), BG)
    d = ImageDraw.Draw(canvas)
    f_title = _font("BarlowCondensed-SemiBold.ttf", 34)
    f_sub = _font("BarlowCondensed-Medium.ttf", 18)
    f_lab = _font("BarlowCondensed-SemiBold.ttf", 21)
    d.rectangle([PAD, 22, PAD + 4, 64], fill=(240, 138, 60))
    d.text((PAD + 16, 18), "DETAIL CROPS  /  1:1 PIXELS  /  ALBEDO AT 100%", font=f_title, fill=(234, 239, 244))
    d.text((PAD + 16, 54), "center 512 x 512 px of each albedo map, un-resampled", font=f_sub, fill=(140, 153, 166))

    for i, (name, label) in enumerate(names):
        alb = load_rgb(f"{name}_albedo.png")
        crop = alb[SIZE // 2 - CROP // 2:SIZE // 2 + CROP // 2, SIZE // 2 - CROP // 2:SIZE // 2 + CROP // 2]
        x = PAD + (i % 4) * (CROP + PAD)
        y = HEAD + PAD + (i // 4) * (CROP + LAB + PAD)
        paste_rounded(canvas, Image.fromarray(crop), x, y, radius=6, border=(56, 66, 78))
        d.text((x + 4, y + CROP + 6), label, font=f_lab, fill=(240, 138, 60))
        d.text((x + 4 + d.textlength(label, font=f_lab) + 12, y + CROP + 8), f"{name}_albedo.png", font=f_sub, fill=(140, 153, 166))

    out = SHOTS / "textures_detail_crops.png"
    canvas.save(out)
    print(f"Saved {out}")


# ===========================================================================
#  Main
# ===========================================================================
def main():
    ap = argparse.ArgumentParser(description="Generate procedural PBR textures for Alpine Snowboard.")
    ap.add_argument("--only", default="", help="comma separated subset of generators")
    ap.add_argument("--no-sheet", action="store_true", help="skip contact sheets")
    ap.add_argument("--no-validate", action="store_true", help="skip validation printout")
    args = ap.parse_args()

    OUT.mkdir(parents=True, exist_ok=True)
    SHOTS.mkdir(parents=True, exist_ok=True)
    wanted = [n for n in GENERATORS if not args.only or n in [s.strip() for s in args.only.split(",") if s.strip()]]
    if not wanted:
        raise SystemExit(f"No generator matches --only={args.only!r}. Options: {', '.join(GENERATORS)}")

    t_all = time.time()
    for name in wanted:
        t0 = time.time()
        out = GENERATORS[name]()
        save_material(name, out)
        a8 = to_u8(np.clip(out["albedo"], 0, 1))
        msg = f"[{time.time() - t0:5.1f}s] {name:14s} albedo mean RGB=({a8[..., 0].mean():.1f}, {a8[..., 1].mean():.1f}, {a8[..., 2].mean():.1f})"
        if out.get("roughness") is not None:
            r = out["roughness"]
            msg += f"  rough mean={r.mean():.3f} [{r.min():.2f}..{r.max():.2f}]"
        print(msg)
    print(f"generated {len(wanted)} material(s) in {time.time() - t_all:.1f}s")

    if not args.no_validate:
        validate()
    if not args.no_sheet:
        ok = build_contact_sheet()
        if ok:
            build_seam_sheet()
            build_detail_sheet()


if __name__ == "__main__":
    main()
