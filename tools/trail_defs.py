"""Alpine Snowboard — 雪道设计数据与样条工具。

坐标：x 向东，z 向南；+z 为山脚方向；海拔单位米。
每条雪道由若干 (x, z) 控制点定义，Catmull-Rom 样条按 4m 弧长采样。
实际世界高度由 generate_world.py 刻入高度场；本文件只定义线路与剖面。
"""
from __future__ import annotations

import math
from dataclasses import dataclass, field
from typing import Callable

import numpy as np
from scipy.interpolate import CubicSpline, PchipInterpolator


@dataclass
class TrailDef:
    number: int
    name: str
    en: str
    difficulty: str
    key: str  # blue / red / black
    tagline: str
    width: float
    pts: list[tuple[float, float]]
    start_alt: float | None = None
    end_alt: float = 1540.0
    start_ref: str | None = None
    end_ref: str | None = None
    drop_profile: list[tuple[float, float]] | None = None
    rollers: tuple[float, float, float] | None = None  # amplitude m, wavelength m, phase
    shoulder: float = 28.0
    canyon: bool = False
    id: str = ""
    # computed
    samples: np.ndarray = field(default_factory=lambda: np.zeros((0, 2)))
    tangents: np.ndarray = field(default_factory=lambda: np.zeros((0, 2)))
    arc: np.ndarray = field(default_factory=lambda: np.zeros((0,)))
    alt: np.ndarray = field(default_factory=lambda: np.zeros((0,)))
    slope_pct: np.ndarray = field(default_factory=lambda: np.zeros((0,)))


def _catmull_rom_resample(pts: list[tuple[float, float]], spacing: float = 4.0) -> np.ndarray:
    """Centripetal-ish Catmull-Rom via natural cubic spline in chord length, resampled by arc length."""
    p = np.asarray(pts, dtype=float)
    # remove duplicates
    keep = [0]
    for i in range(1, len(p)):
        if np.linalg.norm(p[i] - p[keep[-1]]) > 0.5:
            keep.append(i)
    p = p[keep]
    d = np.linalg.norm(np.diff(p, axis=0), axis=1)
    t = np.concatenate([[0.0], np.cumsum(d)])
    cs = CubicSpline(t, p, axis=0, bc_type="natural")
    tt = np.linspace(0, t[-1], max(200, int(t[-1] / 1.2)))
    dense = cs(tt)
    dd = np.linalg.norm(np.diff(dense, axis=0), axis=1)
    arc = np.concatenate([[0.0], np.cumsum(dd)])
    total = arc[-1]
    n = int(math.floor(total / spacing)) + 1
    target = np.linspace(0.0, total, n)
    out = np.empty((n, 2))
    out[:, 0] = np.interp(target, arc, dense[:, 0])
    out[:, 1] = np.interp(target, arc, dense[:, 1])
    return out


def _tangents(samples: np.ndarray) -> np.ndarray:
    g = np.gradient(samples, axis=0)
    ln = np.linalg.norm(g, axis=1, keepdims=True)
    ln[ln < 1e-9] = 1.0
    return g / ln


def compute_alt(trail: TrailDef, forced_start_alt: float | None = None) -> None:
    s = trail.samples
    arc = trail.arc
    L = float(arc[-1])
    start_alt = forced_start_alt if forced_start_alt is not None else trail.start_alt
    assert start_alt is not None, trail.name
    drop = start_alt - trail.end_alt
    if trail.drop_profile:
        prof = PchipInterpolator(
            [p[0] for p in trail.drop_profile], [p[1] for p in trail.drop_profile]
        )
        frac = np.clip(prof(arc / L), 0.0, 1.0)
        alt = start_alt - drop * frac
    else:
        u = arc / L
        # smooth ease at the very start/end, otherwise linear downhill
        alt = start_alt - drop * u
    if trail.rollers:
        amp, wl, phase = trail.rollers
        # fade rollers in/out near the ends
        env = np.clip(arc / 60.0, 0, 1) * np.clip((L - arc) / 60.0, 0, 1)
        env = env * env * (3 - 2 * env)
        alt = alt + env * amp * (0.55 + 0.45 * np.cos(2 * np.pi * arc / wl + phase) - 0.55)
    trail.alt = alt
    seg_len = np.diff(arc)
    ds = np.diff(alt) / np.maximum(seg_len, 1e-6)
    ds = np.concatenate([[ds[0] if len(ds) else 0.0], ds])
    trail.slope_pct = ds * 100.0


RAW_TRAILS: list[dict] = [
    # ---------------- BLUE ----------------
    dict(
        number=1,
        id="sonnenwiese",
        name="阳光草甸",
        en="Sonnenwiese",
        difficulty="初级",
        key="blue",
        tagline="宽阔平缓 · 初学者练习坡",
        width=38.0,
        start_ref="dorfabfahrt",
        end_alt=1540.0,
        shoulder=32.0,
        pts=[
            (60, 980), (180, 1005), (300, 1045), (390, 1110), (385, 1190),
            (310, 1245), (275, 1272), (220, 1288), (170, 1298), (150, 1300),
        ],
    ),
    dict(
        number=2,
        id="waldgefluester",
        name="松林低语",
        en="Waldgeflüster",
        difficulty="初级",
        key="blue",
        tagline="穿越云杉林的观光雪道",
        width=24.0,
        start_alt=1970.0,
        end_alt=1575.0,
        shoulder=28.0,
        pts=[
            (645, 520), (540, 570), (420, 650), (350, 770), (380, 900),
            (500, 980), (590, 1080), (680, 1180), (790, 1268), (884, 1306),
        ],
    ),
    dict(
        number=3,
        id="alpenpromenade",
        name="阿尔卑斯长廊",
        en="Alpenpromenade",
        difficulty="初级",
        key="blue",
        tagline="绵长缓弯 · 横贯西坡的长距离全景巡游",
        width=26.0,
        start_ref="dorfabfahrt",
        end_alt=1540.0,
        shoulder=30.0,
        pts=[
            (350, 680), (220, 700), (80, 730), (-70, 760), (-220, 790),
            (-370, 830), (-470, 900), (-500, 990), (-460, 1080),
            (-360, 1140), (-200, 1170), (-40, 1210), (30, 1260), (85, 1290), (120, 1302),
        ],
    ),
    dict(
        number=4,
        id="dorfabfahrt",
        name="归乡村道",
        en="Dorfabfahrt",
        difficulty="初级",
        key="blue",
        tagline="从山腰驿站缓缓滑向山脚村庄",
        width=26.0,
        start_alt=1970.0,
        end_alt=1540.0,
        shoulder=28.0,
        pts=[
            (625, 510), (490, 580), (350, 680), (270, 800), (160, 880),
            (60, 980), (110, 1100), (200, 1170), (200, 1230),
            (160, 1268), (140, 1290), (135, 1304),
        ],
    ),
    # ---------------- RED ----------------
    dict(
        number=5,
        id="hochgrat",
        name="高山高速道",
        en="Hochgrat",
        difficulty="中级",
        key="red",
        tagline="宽阔开阔 · 一路畅滑的高山主坡",
        width=36.0,
        start_alt=2550.0,
        end_alt=1970.0,
        shoulder=30.0,
        pts=[
            (510, -430), (475, -355), (530, -275), (565, -185), (550, -95),
            (595, -10), (600, 85), (640, 185), (660, 285), (695, 375),
            (720, 445),
        ],
    ),
    dict(
        number=6,
        id="serpentine",
        name="蛇形回旋",
        en="Serpentine",
        difficulty="中级",
        key="red",
        tagline="连续 S 弯 · 节奏流畅的大回转",
        width=24.0,
        start_alt=2805.0,
        end_alt=1970.0,
        shoulder=26.0,
        pts=[
            (-70, -765), (20, -680), (-40, -570), (90, -460), (70, -340),
            (130, -230), (70, -110), (150, 10), (140, 140), (250, 250),
            (400, 330), (560, 400), (680, 450), (700, 470),
        ],
    ),
    dict(
        number=7,
        id="gratblick",
        name="山脊远眺",
        en="Gratblick",
        difficulty="中级",
        key="red",
        tagline="沿西侧山脊远眺群峰与山谷",
        width=20.0,
        start_alt=2805.0,
        end_alt=1540.0,
        shoulder=28.0,
        pts=[
            (-265, -772), (-460, -750), (-700, -670), (-880, -550),
            (-1000, -380), (-1000, -200), (-920, -30), (-830, 150),
            (-770, 330), (-790, 500), (-850, 660), (-790, 830),
            (-700, 980), (-590, 1120), (-460, 1240), (-300, 1310),
            (-140, 1315), (0, 1308), (70, 1302), (122, 1304),
        ],
    ),
    dict(
        number=8,
        id="tannenweg",
        name="冷杉秘径",
        en="Tannenweg",
        difficulty="中级",
        key="red",
        tagline="穿行冷杉密林的中速林间雪道",
        width=16.0,
        start_alt=1970.0,
        end_alt=1575.0,
        shoulder=24.0,
        pts=[
            (670, 525), (600, 570), (560, 650), (600, 760), (690, 860),
            (660, 980), (700, 1100), (760, 1190), (830, 1250), (900, 1306),
        ],
    ),
    dict(
        number=9,
        id="wellenreiter",
        name="雪浪起伏",
        en="Wellenreiter",
        difficulty="中级",
        key="red",
        tagline="连续波浪地形与天然弯墙的综合道",
        width=20.0,
        start_alt=1970.0,
        end_alt=1575.0,
        shoulder=26.0,
        rollers=(1.55, 46.0, 0.8),
        pts=[
            (785, 520), (930, 570), (1040, 670), (1000, 800), (1080, 900),
            (1020, 1020), (1070, 1120), (1000, 1210), (940, 1280), (915, 1308),
        ],
    ),
    # ---------------- BLACK ----------------
    dict(
        number=10,
        id="koenigsfalle",
        name="国王陡壁",
        en="Königsfalle",
        difficulty="高级",
        key="black",
        tagline="直面主峰陡壁的大落差速降",
        width=16.0,
        start_alt=2805.0,
        end_alt=1970.0,
        shoulder=24.0,
        drop_profile=[(0.0, 0.0), (0.08, 0.0216), (0.50, 0.663), (0.62, 0.811), (0.85, 0.966), (1.0, 1.0)],
        pts=[
            (-170, -762), (-330, -650), (-410, -500), (-440, -340),
            (-390, -185), (-300, -40), (-190, 100), (-60, 220),
            (100, 320), (290, 390), (400, 440), (500, 470), (580, 482),
            (650, 478),
        ],
    ),
    dict(
        number=11,
        id="steinschlucht",
        name="岩壁峡谷",
        en="Steinschlucht",
        difficulty="高级",
        key="black",
        tagline="穿过两侧岩壁夹峙的狭窄峡谷",
        width=10.0,
        start_alt=2550.0,
        end_alt=1970.0,
        shoulder=20.0,
        canyon=True,
        drop_profile=[(0.0, 0.0), (0.10, 0.0357), (0.22, 0.143), (0.62, 0.731), (0.78, 0.921), (1.0, 1.0)],
        pts=[
            (600, -438), (690, -360), (800, -270), (850, -150), (820, -30),
            (850, 110), (880, 260), (850, 370), (790, 440), (730, 480), (680, 500),
        ],
    ),
    dict(
        number=12,
        id="teufelskehre",
        name="魔鬼急弯",
        en="Teufelskehre",
        difficulty="高级",
        key="black",
        tagline="陡坡、急弯与连续换刃的技术挑战",
        width=14.0,
        start_alt=2550.0,
        end_ref="serpentine",
        shoulder=24.0,
        drop_profile=[(0.0, 0.0), (0.14, 0.10), (0.32, 0.38), (0.50, 0.52), (0.68, 0.82), (0.84, 0.93), (1.0, 1.0)],
        pts=[
            (445, -442), (330, -340), (430, -230), (300, -110), (220, 20),
            (300, 130), (420, 190), (430, 300), (400, 330),
        ],
    ),
]


def build_trails() -> list[TrailDef]:
    trails: list[TrailDef] = []
    for raw in RAW_TRAILS:
        pts = list(raw["pts"])
        t = TrailDef(
            **{k: v for k, v in raw.items() if k != "pts"},
            pts=pts,
        )
        t.samples = _catmull_rom_resample(pts, 4.0)
        t.tangents = _tangents(t.samples)
        d = np.linalg.norm(np.diff(t.samples, axis=0), axis=1)
        t.arc = np.concatenate([[0.0], np.cumsum(d)])
        trails.append(t)
    by_id = {t.id: t for t in trails}
    # Pass 1: trails with explicit start altitude
    for t in trails:
        if t.start_ref is None:
            if t.end_ref is not None:
                ref = by_id[t.end_ref]
                pend = t.samples[-1]
                j = int(np.argmin(np.linalg.norm(ref.samples - pend, axis=1)))
                t.end_alt = float(ref.alt[j])
            compute_alt(t)
    # Pass 2: trails that start at a junction on another trail
    for _ in range(3):
        for t in trails:
            if t.start_ref is not None and not len(t.alt):
                ref = by_id[t.start_ref]
                p0 = t.samples[0]
                j = int(np.argmin(np.linalg.norm(ref.samples - p0, axis=1)))
                start_alt = float(ref.alt[j])
                if t.end_ref is not None:
                    eref = by_id[t.end_ref]
                    pend = t.samples[-1]
                    ej = int(np.argmin(np.linalg.norm(eref.samples - pend, axis=1)))
                    t.end_alt = float(eref.alt[ej])
                compute_alt(t, forced_start_alt=start_alt)
                t.start_alt = start_alt
    return trails


def trail_stats(t: TrailDef) -> dict:
    L = float(t.arc[-1])
    drop = float(t.alt[0] - t.alt[-1])
    ds = np.diff(t.alt) / np.maximum(np.diff(t.arc), 1e-6)
    deg = np.abs(np.degrees(np.arctan(np.clip(ds, -1, 5))))
    return dict(
        length=round(L, 1),
        drop=round(drop, 1),
        avg_deg=round(math.degrees(math.atan(drop / L)), 1),
        avg_pct=round(drop / L * 100, 1),
        max_pct=round(float(np.max(np.abs(t.slope_pct))), 1),
        min_pct=round(float(np.min(np.abs(t.slope_pct))), 1),
        max_deg=round(float(np.max(deg)), 1),
        start_alt=round(float(t.alt[0]), 1),
        end_alt=round(float(t.alt[-1]), 1),
        monotonic=bool(np.all(np.diff(t.alt) <= 0.05)),
    )


if __name__ == "__main__":
    trails = build_trails()
    print(f"{'#':>2} {'name':<12} {'key':<5} {'len':>7} {'drop':>6} {'avg°':>5} {'avg%':>5} {'max%':>6} {'max°':>5} {'start':>6} {'end':>6}")
    for t in trails:
        st = trail_stats(t)
        print(f"{t.number:>2} {t.name:<12} {t.key:<5} {st['length']:>7.0f} {st['drop']:>6.0f} {st['avg_deg']:>5.1f} {st['avg_pct']:>5.1f} {st['max_pct']:>6.1f} {st['max_deg']:>5.1f} {st['start_alt']:>6.0f} {st['end_alt']:>6.0f} mono={st['monotonic']}")
