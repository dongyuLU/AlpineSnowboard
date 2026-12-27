#!/usr/bin/env python3
"""Alpine Snowboard — 世界生成器。

生成：
  data/heightmap.bin     1025x1025 float32 高度场（米; y=0 为海拔 1500m 基准转换后的世界坐标）
  data/trail_id.bin      1025x1025 uint8 雪道标签（0=野雪, 1..12=雪道编号）
  data/terrain_mask.png  R=压雪强度 G=雪道流向 B=岩石偏置
  data/far_height.bin    257x257 float32 远山高度场
  data/world.json        雪道、缆车、站点、设施、标识、造雪机等
  data/vegetation.json   树木与岩石
  docs/trail_map.png     度假村全景雪道图（供文档/审阅）
  screenshots/map_debug_hillshade.png  调试用山体阴影
  screenshots/map_debug_slopes.png     调试用坡度+雪道图

世界海拔 = 世界 y + ALT_OFFSET (1500m)。
"""
from __future__ import annotations

import json
import math
import os
import sys
import time
from pathlib import Path

import numpy as np
from PIL import Image, ImageDraw, ImageFont
from scipy.interpolate import PchipInterpolator, RegularGridInterpolator
from scipy.ndimage import gaussian_filter
from scipy.spatial import cKDTree

ROOT = Path(__file__).resolve().parent.parent
sys.path.insert(0, str(ROOT / "tools"))
from trail_defs import TrailDef, build_trails, trail_stats  # noqa: E402

DATA = ROOT / "data"
DOCS = ROOT / "docs"
SHOTS = ROOT / "screenshots"
for d in (DATA, DOCS, SHOTS):
    d.mkdir(parents=True, exist_ok=True)

HALF = 2048.0
SIZE = 4096.0
RES = 1025
STEP = SIZE / (RES - 1)  # 4.0 m
# 高度场直接以海拔（米）作为世界 y；基准海平面不参与场景。
ALT_OFFSET = 0.0
SEED = 20261227


# ---------------------------------------------------------------------------
# 噪声
# ---------------------------------------------------------------------------
def _fade(t):
    return t * t * t * (t * (t * 6.0 - 15.0) + 10.0)


def _grad2(ix, iz, seed):
    """8 方向单位梯度场。"""
    ix = np.asarray(ix, dtype=np.int64)
    iz = np.asarray(iz, dtype=np.int64)
    h = (ix * 374761393 + iz * 668265263 + int(seed) * 982451653) & 0x7FFFFFFF
    h = ((h ^ (h >> 13)) * 1274126177) & 0x7FFFFFFF
    ang = (h & 7) * (math.pi / 4.0)
    return np.cos(ang), np.sin(ang)


def perlin(x, z, seed=1):
    x = np.asarray(x, dtype=np.float64)
    z = np.asarray(z, dtype=np.float64)
    xi = np.floor(x).astype(np.int64)
    zi = np.floor(z).astype(np.int64)
    xf = x - xi
    zf = z - zi
    u = _fade(xf)
    v = _fade(zf)
    gx00, gz00 = _grad2(xi, zi, seed)
    gx10, gz10 = _grad2(xi + 1, zi, seed)
    gx01, gz01 = _grad2(xi, zi + 1, seed)
    gx11, gz11 = _grad2(xi + 1, zi + 1, seed)
    n00 = gx00 * xf + gz00 * zf
    n10 = gx10 * (xf - 1.0) + gz10 * zf
    n01 = gx01 * xf + gz01 * (zf - 1.0)
    n11 = gx11 * (xf - 1.0) + gz11 * (zf - 1.0)
    nx0 = n00 * (1 - u) + n10 * u
    nx1 = n01 * (1 - u) + n11 * u
    return (nx0 * (1 - v) + nx1 * v) * 1.45


def fbm(x, z, feature=500.0, octaves=5, seed=1, gain=0.5, lacunarity=2.03):
    x = np.asarray(x, dtype=np.float64)
    z = np.asarray(z, dtype=np.float64)
    total = np.zeros(np.broadcast(x, z).shape, dtype=np.float64)
    amp = 1.0
    norm = 0.0
    freq = 1.0 / feature
    for i in range(octaves):
        total += amp * perlin(x * freq + i * 17.31, z * freq - i * 9.73, seed + i * 53)
        norm += amp
        amp *= gain
        freq *= lacunarity
    return total / norm


def ridged(x, z, feature=400.0, octaves=4, seed=1, gain=0.55, lacunarity=2.1):
    x = np.asarray(x, dtype=np.float64)
    z = np.asarray(z, dtype=np.float64)
    total = np.zeros(np.broadcast(x, z).shape, dtype=np.float64)
    amp = 1.0
    norm = 0.0
    freq = 1.0 / feature
    for i in range(octaves):
        n = 1.0 - np.abs(perlin(x * freq + i * 11.7, z * freq + i * 23.1, seed + i * 37))
        total += amp * n * n
        norm += amp
        amp *= gain
        freq *= lacunarity
    return total / norm


def smoothstep(e0, e1, x):
    t = np.clip((x - e0) / (e1 - e0), 0.0, 1.0)
    return t * t * (3.0 - 2.0 * t)


def smootherstep(e0, e1, x):
    t = np.clip((x - e0) / (e1 - e0), 0.0, 1.0)
    return t * t * t * (t * (t * 6.0 - 15.0) + 10.0)


# ---------------------------------------------------------------------------
# 基础地形
# ---------------------------------------------------------------------------
XS = np.linspace(-HALF, HALF, RES)
ZS = np.linspace(-HALF, HALF, RES)
XX, ZZ = np.meshgrid(XS, ZS)  # shape (RES, RES); [z, x]

# 山体南北剖面（海拔）——控制山脚约 1500m、峰顶约 3000m
Z_PROFILE = [
    (-2048, 2380), (-1750, 2570), (-1500, 2760), (-1250, 2870), (-1050, 2850),
    (-840, 2800), (-650, 2660), (-450, 2500), (-250, 2340), (-50, 2210),
    (150, 2110), (300, 2030), (440, 1950), (650, 1850), (900, 1715),
    (1100, 1620), (1320, 1542), (1500, 1512), (1700, 1500), (1900, 1490), (2048, 1475),
]


def base_altitude(x, z):
    """未经雪道修正的宏观山体海拔（米）。"""
    prof = PchipInterpolator([p[0] for p in Z_PROFILE], [p[1] for p in Z_PROFILE])
    alt = prof(z)
    # 主峰 Kristallhorn 与次峰 Adlerhorn
    peaks = [
        (-620, -1260, 155, 335, 280),
        (820, -1220, 95, 300, 270),
        (-1360, -680, 80, 310, 300),
        (1400, -640, 80, 320, 300),
        (-1700, 950, 56, 340, 430),
        (1680, 880, 48, 360, 430),
        (-900, 1680, 30, 300, 310),
        (1120, 1660, 26, 330, 300),
    ]
    for cx, cz, amp, sx, sz in peaks:
        alt += amp * np.exp(-(((x - cx) / sx) ** 2 + ((z - cz) / sz) ** 2))
    # 大尺度山脊与沟谷
    alt += 46.0 * fbm(x, z, feature=780.0, octaves=4, seed=11)
    alt += 24.0 * fbm(x, z, feature=330.0, octaves=3, seed=23)
    # 高海拔裸岩山脊
    high = smoothstep(2150.0, 2800.0, alt)
    ridge = ridged(x, z, feature=540.0, octaves=3, seed=41)
    alt += high * (ridge - 0.52) * 58.0
    # 西侧冰蚀谷与东侧林间盆地，让山体更有层次
    alt -= 32.0 * np.exp(-(((x + 1220) / 250) ** 2 + ((z + 240) / 560) ** 2))
    alt -= 28.0 * np.exp(-(((x - 1080) / 290) ** 2 + ((z - 540) / 420) ** 2))
    return alt


def make_base_grid():
    print("[1/8] 构建基础山体…", flush=True)
    alt = base_altitude(XX, ZZ)
    # 边缘略抬升，形成围合的山谷感
    edge = np.maximum(np.abs(XX), np.abs(ZZ))
    alt += smoothstep(1650.0, 2048.0, edge) * 24.0
    return alt


# ---------------------------------------------------------------------------
# 缆车线路定义（地形完成后计算缆索高度）
# ---------------------------------------------------------------------------
LIFT_DEFS = [
    dict(
        id="gipfelbahn", name="吉普费尔峰主缆车", en="Gipfelbahn", kind="6人高速吊椅",
        accent="#e46f2e", color=[0.90, 0.43, 0.18], bottom=(140.0, 1318.0), top=(-100.0, -840.0),
        speed=24.0, chair_spacing=36.0, tower_fracs=[0.048, 0.14, 0.235, 0.33, 0.425, 0.52, 0.615, 0.71, 0.805, 0.90, 0.955],
        approach="southbound", unload_target=(-66.0, -758.0), unload_yaw=-2.33,
        unload_trail=6,
        zone_toward=+12.0, zone_radius=21.0, description="山谷总站 → 峰顶站 · 直达海拔 2805m 的主缆车",
    ),
    dict(
        id="waldbahn", name="林海缆车", en="Waldbahn", kind="4人吊椅",
        accent="#4aa6d8", color=[0.18, 0.55, 0.76], bottom=(900.0, 1322.0), top=(742.0, 478.0),
        speed=13.0, chair_spacing=28.0, tower_fracs=[0.085, 0.22, 0.36, 0.50, 0.64, 0.78, 0.915],
        approach="southbound", unload_target=(674.0, 523.0), unload_yaw=2.14,
        unload_trail=8,
        zone_toward=+10.0, zone_radius=22.0, description="山谷东站 → 山腰阿德勒霍斯特 · 穿过云杉林",
    ),
    dict(
        id="adlerbahn", name="鹰峰缆车", en="Adlerbahn", kind="4人吊椅",
        accent="#d7b34a", color=[0.86, 0.66, 0.22], bottom=(800.0, 420.0), top=(520.0, -500.0),
        speed=14.0, chair_spacing=30.0, tower_fracs=[0.085, 0.22, 0.36, 0.50, 0.64, 0.78, 0.925],
        approach="northbound", unload_target=(525.0, -452.0), unload_yaw=math.pi,
        unload_trail=5,
        zone_toward=-13.0, zone_radius=12.0, description="山腰阿德勒霍斯特 → 阿德勒高地 · 通往高山黑道",
    ),
]


# ---------------------------------------------------------------------------
# 站点与设施用地（pads）
# ---------------------------------------------------------------------------
BASE_PADS = [
    # cx, cz, target_alt, core_radius, falloff, kind
    (140.0, 1315.0, 1540.0, 54.0, 36.0, "main_base"),
    (900.0, 1322.0, 1575.0, 40.0, 30.0, "wald_base"),
    (740.0, 470.0, 1970.0, 66.0, 36.0, "mid_hub"),
    (520.0, -490.0, 2550.0, 40.0, 25.0, "adler_top"),
    (-110.0, -815.0, 2805.0, 64.0, 33.0, "gipfel"),
    (300.0, 1600.0, 1515.0, 175.0, 105.0, "village"),
    (-258.0, -862.0, 2807.0, 27.0, 27.0, "gipfel_restaurant"),
    (590.0, -548.0, 2550.0, 19.0, 20.0, "adler_hut"),
    (584.0, 468.0, 1970.0, 21.0, 20.0, "hub_restaurant"),
    (315.0, 1425.0, 1536.0, 27.0, 25.0, "service_center"),
    (985.0, 1375.0, 1568.0, 18.0, 20.0, "wald_hut"),
]

VILLAGE_HOUSES = [
    # x, z, yaw, scale
    (8.0, 1492.0, -0.25, 0.95),
    (108.0, 1502.0, 0.10, 1.05),
    (208.0, 1488.0, -0.08, 0.92),
    (304.0, 1502.0, 0.15, 1.00),
    (402.0, 1490.0, -0.12, 0.90),
    (498.0, 1508.0, 0.18, 1.04),
    (55.0, 1582.0, 0.12, 0.95),
    (158.0, 1596.0, -0.18, 1.02),
    (264.0, 1578.0, 0.06, 1.06),
    (368.0, 1594.0, -0.10, 0.94),
    (470.0, 1580.0, 0.15, 0.98),
    (570.0, 1598.0, -0.20, 0.90),
    (16.0, 1676.0, -0.12, 0.90),
    (116.0, 1682.0, 0.16, 0.98),
    (220.0, 1674.0, -0.10, 0.95),
    (324.0, 1684.0, 0.12, 1.02),
    (428.0, 1672.0, -0.16, 0.92),
    (530.0, 1681.0, 0.10, 0.95),
    (626.0, 1676.0, -0.08, 0.88),
    (-78.0, 1586.0, 0.20, 0.86),
    (48.0, 1378.0, 0.22, 0.92),
    (462.0, 1384.0, -0.15, 0.96),
]


def apply_pads(h, pads, mask=None):
    """将 pads 的目标高度按 smoothstep 混合进高度场。"""
    for (cx, cz, target, core, fall, kind) in pads:
        d = np.sqrt((XX - cx) ** 2 + (ZZ - cz) ** 2)
        w = 1.0 - smootherstep(core, core + fall, d)
        if mask is not None:
            w = w * mask
        h[:] = h * (1.0 - w) + target * w
    return h


# ---------------------------------------------------------------------------
# 雪道雕刻与掩码
# ---------------------------------------------------------------------------
def build_grid_points():
    return np.column_stack([XX.ravel(), ZZ.ravel()])


def carve_trails(h0, pads, trails):
    """在基础高度场上雕刻雪道。返回 final height, groom, flow, trail_id, rock_bias, Wcarve。"""
    print("[3/8] 雕刻雪道与站点平台…", flush=True)
    H = h0.copy()
    apply_pads(H, pads)
    def _dbg(tag):
        Image.fromarray(np.clip(hillshade(H) * 255, 0, 255).astype(np.uint8)).save(SHOTS / f"dbg_stage_{tag}.png")
    _dbg("1_pads")
    pts = build_grid_points()
    n = pts.shape[0]
    acc_w = np.zeros(n, dtype=np.float64)
    acc_wh = np.zeros(n, dtype=np.float64)
    groom = np.zeros(n, dtype=np.float32)
    flow = np.zeros(n, dtype=np.float32)
    groom_score = np.zeros(n, dtype=np.float32)
    trail_id = np.zeros(n, dtype=np.uint8)
    best_ratio = np.full(n, 1e9, dtype=np.float32)
    # 用于岩石偏置
    rock_bias = np.zeros(n, dtype=np.float32)

    down_h = None
    for t in trails:
        half = t.width * 0.5
        shoulder = t.shoulder
        infl = half + shoulder
        kd = cKDTree(t.samples)
        d, idx = kd.query(pts, k=1, distance_upper_bound=infl, workers=-1)
        ok = np.isfinite(d)
        dd = d[ok]
        ii = idx[ok]
        wi = 1.0 - smootherstep(half, half + shoulder, dd)
        ti = t.alt[ii]
        acc_w[ok] += wi
        acc_wh[ok] += wi * ti
        # 雪道压雪视觉宽度：略窄于可滑行宽度，向外柔和淡出
        gi = 1.0 - smoothstep(half - 1.5, half + 5.0, dd)
        better = gi > groom_score[ok]
        sel = np.nonzero(ok)[0][better]
        groom[sel] = np.maximum(groom[sel], gi[better])
        groom_score[sel] = gi[better]
        # 流向：最近采样的切线（指向下坡方向）
        tang = t.tangents[ii]
        ang = np.arctan2(tang[:, 1], tang[:, 0])
        flow[sel] = ((ang[better] + math.pi) / (2 * math.pi)).astype(np.float32)
        # HUD 雪道标签：在压雪/边沿范围内
        inside = dd <= half + 1.0
        if np.any(inside):
            local_idx = np.nonzero(ok)[0][inside]
            ratio = (dd[inside] / max(half, 1.0)).astype(np.float32)
            upd = ratio < best_ratio[local_idx]
            uidx = local_idx[upd]
            best_ratio[uidx] = ratio[upd]
            trail_id[uidx] = t.number
    W = np.clip(acc_w, 0.0, 1.0)
    Htrail = np.where(acc_w > 1e-6, acc_wh / np.maximum(acc_w, 1e-6), 0.0).reshape(RES, RES)
    W = W.reshape(RES, RES)
    H = H * (1.0 - W) + Htrail * W
    _dbg("2_trails")
    groom = groom.reshape(RES, RES)
    flow = flow.reshape(RES, RES)
    trail_id = trail_id.reshape(RES, RES)
    rock_bias = rock_bias.reshape(RES, RES)
    Wcarve = W.copy()

    # 峡谷岩壁（Steinschlucht）：雪道两侧陡直岩壁
    st = next(t for t in trails if t.canyon)
    half = st.width * 0.5
    kd = cKDTree(st.samples)
    d, idx = kd.query(pts, k=1, distance_upper_bound=half + 46.0, workers=-1)
    ok = np.isfinite(d)
    dd = d[ok]
    ii = idx[ok]
    arc_i = st.arc[ii]
    L = st.arc[-1]
    fade = np.clip(arc_i / 70.0, 0, 1) * np.clip((L - arc_i) / 60.0, 0, 1)
    fade = fade * fade * (3 - 2 * fade)
    profile = smoothstep(half + 1.0, half + 9.0, dd) * (1.0 - smootherstep(half + 14.0, half + 42.0, dd))
    noise = 0.72 + 0.28 * (perlin(st.samples[ii, 0] * 0.085, st.samples[ii, 1] * 0.085, 71) * 0.5 + 0.5)
    noise = noise * (0.82 + 0.18 * np.sin(arc_i * 0.071 + 1.3))
    wall = 17.0 * profile * fade * noise
    Hf = H.ravel()
    Hf[ok] += wall
    rb = np.zeros(n, dtype=np.float32)
    rb[ok] = np.clip(profile * fade * 1.25, 0, 1).astype(np.float32)
    rock_bias = np.maximum(rock_bias.ravel(), rb).reshape(RES, RES)
    H = Hf.reshape(RES, RES)
    _dbg("3_canyon")

    # 其它黑道/红道的局部雪堤（让边沿更有立体感）
    for t in trails:
        if t.canyon:
            continue
        if t.key == "black":
            amp, off, wid = 3.2, 5.0, 10.0
        elif t.number in (5, 7):
            amp, off, wid = 1.5, 4.0, 9.0
        else:
            continue
        half = t.width * 0.5
        kd = cKDTree(t.samples)
        d, idx = kd.query(pts, k=1, distance_upper_bound=half + off + wid, workers=-1)
        ok = np.isfinite(d)
        dd = d[ok]
        ii = idx[ok]
        arc_i = t.arc[ii]
        L = t.arc[-1]
        fade = np.clip(arc_i / 55.0, 0, 1) * np.clip((L - arc_i) / 55.0, 0, 1)
        prof = smoothstep(half + 1.0, half + off, dd) * (1.0 - smoothstep(half + off + 1.0, half + off + wid, dd))
        Hf = H.ravel()
        Hf[ok] += amp * prof * fade
        H = Hf.reshape(RES, RES)
    _dbg("4_banks")

    # 平台区最终整平：站前广场、村庄与建筑用地必须平整，避免雪道肩部把建筑埋住；
    # 雪道末端本来就在各平台的设计高程附近，因此只会形成自然平缓的进站缓冲区。
    apply_pads(H, pads)
    _dbg("4b_plaza")

    # 雪道外自然积雪起伏：风吹雪丘 + 细碎地形
    print("[4/8] 添加雪丘、风蚀纹理与坡面细节…", flush=True)
    detail = (
        3.4 * fbm(XX, ZZ, feature=110.0, octaves=4, seed=301)
        + 1.6 * fbm(XX, ZZ, feature=36.0, octaves=3, seed=307)
        + 0.55 * fbm(XX, ZZ, feature=13.0, octaves=2, seed=313)
    )
    # 雪丘的波浪感：垂直于主风向
    sastrugi = 1.5 * np.sin(XX * 0.021 + ZZ * 0.009 + 2.6 * fbm(XX, ZZ, 180.0, 3, 331))
    off_mask = (1.0 - Wcarve)
    # 站台内避免大起伏
    pad_flat = np.zeros_like(H)
    for (cx, cz, target, core, fall, kind) in pads:
        d = np.sqrt((XX - cx) ** 2 + (ZZ - cz) ** 2)
        pad_flat = np.maximum(pad_flat, 1.0 - smootherstep(core * 0.8, core + fall, d))
    detail_mask = off_mask * (1.0 - pad_flat)
    H += (detail + sastrugi) * detail_mask
    _dbg("5_detail")
    # 站台与主滑行区压低细节；雪道外只保留自然起伏
    return H, groom, flow, trail_id.astype(np.uint8), rock_bias, Wcarve


# ---------------------------------------------------------------------------
# 估算、校正、地表
# ---------------------------------------------------------------------------
def height_sampler(H):
    interp = RegularGridInterpolator((ZS, XS), H, bounds_error=False, fill_value=None)

    def h_at(x, z):
        x = np.asarray(x, dtype=float)
        z = np.asarray(z, dtype=float)
        scalar = (x.ndim == 0 and z.ndim == 0)
        xb, zb = np.broadcast_arrays(x, z)
        shape = xb.shape
        xf = np.atleast_1d(xb).ravel()
        zf = np.atleast_1d(zb).ravel()
        pts = np.stack([np.clip(zf, -HALF, HALF), np.clip(xf, -HALF, HALF)], axis=-1)
        out = np.asarray(interp(pts))
        if scalar:
            return float(out[0])
        return out.reshape(shape)

    return h_at


def compute_correction(H0, trails, pads):
    """用归一化高斯核把宏观山体柔顺地拉向雪道设计高程（无截断窗，避免接缝）。"""
    print("[2/8] 计算宏观地形校正场…", flush=True)
    # 粗网格 257x257（16m），再三次插值到全分辨率
    CN = 257
    cxs = np.linspace(-HALF, HALF, CN)
    czs = np.linspace(-HALF, HALF, CN)
    CXX, CZZ = np.meshgrid(cxs, czs)
    h0_at = height_sampler(H0)
    anchors = []
    for t in trails:
        for i in range(0, len(t.samples), 2):
            x, z = t.samples[i]
            anchors.append((x, z, float(h0_at(x, z)), float(t.alt[i]), 1.0, 105.0))
    for (cx, cz, target, core, fall, kind) in pads:
        anchors.append((cx, cz, float(h0_at(cx, cz)), target, 3.0, 62.0 if kind != "village" else 170.0))
    # 山峰/山脊锚点，避免校正场把山顶抹平
    named = [
        (-620, -1260, 3005, 3.5, 240.0), (820, -1220, 2890, 3.0, 220.0),
        (-1360, -680, 2740, 2.5, 220.0), (1400, -640, 2760, 2.5, 220.0),
        (-1760, -900, 2820, 2.0, 220.0), (1760, -900, 2800, 2.0, 220.0),
        (-1800, 1400, 1640, 1.5, 260.0), (1800, 1400, 1680, 1.5, 260.0),
        (300, 1980, 1465, 1.5, 260.0),
    ]
    for x, z, target, w, sig in named:
        anchors.append((x, z, float(h0_at(x, z)), target, w, sig))
    A = np.array([[a[0], a[1]] for a in anchors], dtype=np.float64)
    resid = np.array([a[3] - a[2] for a in anchors], dtype=np.float64)
    aw = np.array([a[4] for a in anchors], dtype=np.float64)
    asig = np.array([a[5] for a in anchors], dtype=np.float64)
    kd = cKDTree(A)
    CP = np.column_stack([CXX.ravel(), CZZ.ravel()])
    K = 28
    dists, inds = kd.query(CP, k=K, workers=-1)
    ww = aw[inds] * np.exp(-(dists * dists) / (2.0 * asig[inds] ** 2))
    wsum = ww.sum(axis=1)
    corr = (ww * resid[inds]).sum(axis=1) / np.maximum(wsum, 1e-12)
    # 远离锚点时平滑衰减，避免把别处的校正外推太远
    conf = 1.0 - np.exp(-wsum)
    corr *= conf
    corr = corr.reshape(CN, CN)
    corr = gaussian_filter(corr, sigma=0.8, mode="nearest")
    interp = RegularGridInterpolator((czs, cxs), corr, bounds_error=False, fill_value=None, method="cubic")
    corr_full = interp(np.stack([ZZ, XX], axis=-1))
    h1 = H0 + corr_full
    res = []
    for t in trails:
        d = t.alt - h0_at(t.samples[:, 0], t.samples[:, 1]) - interp(np.stack([t.samples[:, 1], t.samples[:, 0]], axis=-1))
        res.append(np.abs(d))
    allres = np.concatenate(res)
    print(f"      校正后雪道锚点残差: 中位 {np.median(allres):.1f}m, 90% {np.percentile(allres, 90):.1f}m", flush=True)
    return h1, corr_full


# ---------------------------------------------------------------------------
# 远山
# ---------------------------------------------------------------------------
def build_far_height(h_local, h_at):
    print("[6/8] 生成远景群山…", flush=True)
    FN = 257
    FSTEP = 64.0
    FHALF = 8192.0
    fxs = np.linspace(-FHALF, FHALF, FN)
    FX, FZ = np.meshgrid(fxs, fxs)
    # 方形边界距离与边缘高度
    cx = np.clip(FX, -HALF, HALF)
    cz = np.clip(FZ, -HALF, HALF)
    h_edge = h_at(cx, cz)
    dx = np.maximum(np.abs(FX) - HALF, 0.0)
    dz = np.maximum(np.abs(FZ) - HALF, 0.0)
    dist = np.sqrt(dx * dx + dz * dz)
    t = np.clip(dist / 5600.0, 0.0, 1.0)
    # 山系轮廓：距离越远，山峰越高
    ridge_a = ridged(FX, FZ, feature=1700.0, octaves=5, seed=501, gain=0.52)
    ridge_b = ridged(FX + 500.0, FZ - 320.0, feature=850.0, octaves=4, seed=521)
    broad = fbm(FX, FZ, feature=2300.0, octaves=3, seed=541)
    mountains = (
        smoothstep(0.0, 0.34, t) * (240.0 + 430.0 * np.clip(ridge_a, 0, 1))
        + smoothstep(0.08, 1.0, t) * (520.0 + 780.0 * np.clip(ridge_b, 0, 1))
        + smoothstep(0.0, 0.8, t) * 180.0 * broad
    )
    far = h_edge + 340.0 * t + mountains
    # 南侧（山脚方向）远山刻意压低，保证从山顶望向山谷时能看到开阔天空
    dir_z = np.where(dist > 1e-6, dz / np.maximum(dist, 1e-6), 0.0)
    south_fac = smoothstep(0.10, 0.85, dir_z)
    far = h_edge + 340.0 * t * (1.0 - 0.50 * south_fac) + mountains * (1.0 - 0.54 * south_fac)
    # 更远背景群峰形成锯齿状天际线
    far += smoothstep(0.42, 1.0, t) * 650.0 * np.clip(ridged(FX * 0.7, FZ * 0.7, 2400.0, 4, 563), 0, 1) ** 1.4 * (1.0 - 0.60 * south_fac)
    # 地图范围内以本地高度覆盖，确保拼接连续
    inside = (np.abs(FX) <= HALF + 1e-6) & (np.abs(FZ) <= HALF + 1e-6)
    far = np.where(inside, h_at(FX, FZ), far)
    # 边界附近轻微平滑衔接
    boundary = (np.abs(np.abs(FX) - HALF) < 65) | (np.abs(np.abs(FZ) - HALF) < 65)
    # 不强行覆盖边界：保留精度
    return far.astype(np.float32), fxs


# ---------------------------------------------------------------------------
# 缆车几何与数据
# ---------------------------------------------------------------------------
def build_lifts(h_at, trails):
    print("[5/8] 计算三条缆车线路、塔架与净空…", flush=True)
    out = []
    for spec in LIFT_DEFS:
        P0 = np.array(spec["bottom"], dtype=float)
        P1 = np.array(spec["top"], dtype=float)
        delta = P1 - P0
        L = float(np.linalg.norm(delta))
        dirv = delta / L
        right = np.array([-dirv[1], dirv[0]])
        p0_alt = float(h_at(P0[0], P0[1]))
        p1_alt = float(h_at(P1[0], P1[1]))
        # 上/下行缆索左右偏移
        SIDE = 1.15
        def up_xz(s):
            return P0 + dirv * s + right * SIDE
        def down_xz(s):
            return P0 + dirv * s - right * SIDE

        # 支撑点（塔架）
        tower_s = []
        for f in spec["tower_fracs"]:
            s = f * L
            # 避免塔架落在任何雪道走廊内（留 7m 净距），必要时沿线路微调
            for shift in (0, 14, -14, 28, -28, 42, -42, 56, -56, 70, -70):
                ss = s + shift
                if ss < 42 or ss > L - 42:
                    continue
                xz = up_xz(ss)
                c = P0 + dirv * ss
                ok = True
                for t in trails:
                    dd = np.min(np.linalg.norm(t.samples - c, axis=1))
                    if dd < t.width * 0.5 + 6.5:
                        ok = False
                        break
                if ok:
                    s = ss
                    break
            tower_s.append(s)
        # 去重、排序，保持相邻塔距 60~300m
        tower_s = sorted(set(round(s, 1) for s in tower_s))
        supports_s = [0.0] + tower_s + [L]

        # 初始支撑座高
        def gseat(s):
            xz = up_xz(s)
            return float(h_at(xz[0], xz[1]))

        support_seat = [gseat(0.0) + 1.1] + [gseat(s) + 10.2 for s in tower_s] + [gseat(L) + 1.15]

        def span_sag(a, b):
            span = b - a
            return float(np.clip(span * 0.0115, 0.35, 1.7))

        def eval_seat(s, sup_s, sup_y):
            # 找到所在跨
            k = int(np.searchsorted(sup_s, s, side="right") - 1)
            k = max(0, min(k, len(sup_s) - 2))
            a, b = sup_s[k], sup_s[k + 1]
            u = (s - a) / max(b - a, 1e-6)
            sag = span_sag(a, b)
            return sup_y[k] * (1 - u) + sup_y[k + 1] * u - sag * 4.0 * u * (1.0 - u)

        # 迭代抬高塔顶：站台进出站区（距两端 70m 内）允许缆索逐渐降低至座面高度；
        # 只对中间跨段要求 6.5m 以上净空，避免把站台端点误判为需要抬升的障碍。
        for _ in range(60):
            changed = False
            ss = np.arange(70.0, max(71.0, L - 69.0), 2.0)
            ground = np.array([gseat(s) for s in ss])
            seat = np.array([eval_seat(s, supports_s, support_seat) for s in ss])
            clear = seat - ground
            bad = np.nonzero(clear < 6.5)[0]
            if len(bad) == 0:
                break
            # 对最差点抬升对应塔架
            for bi in bad[:: max(1, len(bad) // 6)]:
                s = float(ss[bi])
                k = int(np.searchsorted(supports_s, s, side="right") - 1)
                cands = []
                if 1 <= k <= len(tower_s):
                    cands.append(k)
                if 1 <= k + 1 <= len(tower_s):
                    cands.append(k + 1)
                for kk in cands:
                    support_seat[kk] += min(8.0, max(0.30, 6.5 - float(clear[bi]) + 0.20))
                    changed = True
            if not changed:
                break

        # 最终路径采样
        ss_all = np.arange(0.0, L + 0.001, 4.0)
        if ss_all[-1] < L - 1e-3:
            ss_all = np.append(ss_all, L)
        gy = np.array([gseat(s) for s in ss_all])
        seat_y = np.array([eval_seat(s, supports_s, support_seat) for s in ss_all])
        clearance = seat_y - gy
        up_pts = []
        for s, y in zip(ss_all, seat_y):
            xz = up_xz(float(s))
            up_pts.append([round(float(xz[0]), 3), round(float(y), 3), round(float(xz[1]), 3)])
        down_pts = []
        for k in range(len(ss_all) - 1, -1, -1):
            s = float(ss_all[k])
            xz = down_xz(s)
            down_pts.append([round(float(xz[0]), 3), round(float(seat_y[k]), 3), round(float(xz[1]), 3)])
        towers = []
        for s in tower_s:
            xz_c = P0 + dirv * s
            gy_t = float(h_at(xz_c[0], xz_c[1]))
            seat_t = float(eval_seat(s, supports_s, support_seat))
            towers.append({
                "s": round(float(s), 2), "x": round(float(xz_c[0]), 2), "z": round(float(xz_c[1]), 2),
                "ground_y": round(gy_t, 2), "cable_y": round(seat_t + 2.45, 2),
                "height": round(seat_t + 2.45 + 0.9 - gy_t, 2),
            })
        # 上客区与下车点
        zone_xz = up_xz(0.0) + dirv * spec["zone_toward"]
        if spec["approach"] == "southbound":
            gate_xz = up_xz(0.0) + dirv * 0.8
        else:
            gate_xz = up_xz(0.0) - dirv * 1.0
        load_zone = {
            "x": round(float(zone_xz[0]), 2), "z": round(float(zone_xz[1]), 2),
            "y": round(float(h_at(zone_xz[0], zone_xz[1])), 2),
            "radius": float(spec.get("zone_radius", 11.5)),
            "gate_x": round(float(gate_xz[0]), 2), "gate_z": round(float(gate_xz[1]), 2),
            "approach": spec["approach"],
        }
        ux, uz = spec["unload_target"]
        uy = float(h_at(ux, uz))
        unload = {"x": ux, "z": uz, "y": round(uy, 3), "yaw": round(spec["unload_yaw"], 4)}
        s_unload = max(10.0, L - 26.0)
        # 站房位置：P - dir*4.5
        def station(kind, P, yaw_dir):
            c = P - yaw_dir * 4.5
            y = float(h_at(c[0], c[1]))
            yaw = math.atan2(-yaw_dir[0], -yaw_dir[1])
            return {
                "kind": kind, "lift_id": spec["id"], "x": round(float(c[0]), 2),
                "y": round(y, 2), "z": round(float(c[1]), 2), "yaw": round(float(yaw), 4),
                "length": 20.0, "lift_name": spec["name"], "lift_en": spec["en"],
                "accent": spec["accent"], "kind_label": spec["kind"],
            }
        stations = [station("bottom", P0, dirv), station("top", P1, dirv)]
        ride_time = (s_unload / spec["speed"])
        lift = {
            "id": spec["id"], "name": spec["name"], "en": spec["en"], "type": spec["kind"],
            "accent": spec["accent"], "color": spec["color"], "description": spec["description"],
            "speed": spec["speed"], "length": round(L, 2), "loop_len": round(2.0 * L, 2),
            "chair_spacing": spec["chair_spacing"],
            "up_path": up_pts, "down_path": down_pts,
            "towers": towers, "stations": stations,
            "load_zone": load_zone, "unload": unload,
            "unload_trigger_s": round(float(s_unload), 2),
            "ride_time": round(ride_time, 1),
            "unload_trail": int(spec.get("unload_trail", 0)),
            "min_clearance": round(float(np.min(clearance)), 2),
            "p0": [round(float(P0[0]), 2), round(float(p0_alt), 2), round(float(P0[1]), 2)],
            "p1": [round(float(P1[0]), 2), round(float(p1_alt), 2), round(float(P1[1]), 2)],
            "tower_s": [round(float(s), 1) for s in tower_s],
        }
        out.append(lift)
        mid_clear = float(np.min([eval_seat(float(s), supports_s, support_seat) - gseat(float(s)) for s in np.arange(70.0, max(71.0, L - 69.0), 2.0)]))
        print(f"      {spec['en']}: L={L:.0f}m, 塔架 {len(towers)}, 速度 {spec['speed']}m/s, 乘坐 {ride_time:.0f}s, 中段最小净空 {mid_clear:.1f}m, 塔高 {[round(t['height'], 1) for t in towers]}, 塔距 {[round(tower_s[i+1]-tower_s[i]) for i in range(len(tower_s)-1)]}", flush=True)
    return out


# ---------------------------------------------------------------------------
# 站点、地标、标识、防护网、造雪机
# ---------------------------------------------------------------------------
DIFF_COLOR = {"blue": "#2f8cff", "red": "#e5483d", "black": "#10161d"}
DIFF_NAME = {"blue": "初级", "red": "中级", "black": "高级"}


def make_house_pads(h_at):
    pads = []
    for (x, z, yaw, sc) in VILLAGE_HOUSES:
        target = round(float(h_at(x, z)) * 2.0) / 2.0
        pads.append((x, z, target, 11.0 * sc, 13.0, "house"))
    return pads


def trail_lookup(trails):
    all_pts = []
    owners = []
    widths = []
    for t in trails:
        all_pts.append(t.samples)
        owners.append(np.full(len(t.samples), t.number, dtype=np.int32))
        widths.append(np.full(len(t.samples), t.width, dtype=np.float32))
    return np.vstack(all_pts), np.concatenate(owners), np.concatenate(widths)


def make_trail_json(trails):
    out = []
    for t in trails:
        st = trail_stats(t)
        arr = np.concatenate([t.samples[:, :1], t.alt[:, None], t.samples[:, 1:2]], axis=1)
        out.append({
            "number": t.number, "id": t.id, "name": t.name, "en": t.en,
            "difficulty": t.difficulty, "key": t.key, "tagline": t.tagline,
            "color": DIFF_COLOR[t.key], "width": t.width,
            "length": st["length"], "drop": st["drop"], "avg_deg": st["avg_deg"],
            "avg_pct": st["avg_pct"], "max_deg": st["max_deg"], "max_pct": st["max_pct"],
            "start_alt": round(float(t.alt[0]), 1), "end_alt": round(float(t.alt[-1]), 1),
            "start": [round(float(t.samples[0, 0]), 2), round(float(t.samples[0, 1]), 2)],
            "end": [round(float(t.samples[-1, 0]), 2), round(float(t.samples[-1, 1]), 2)],
            "canyon": bool(t.canyon),
            "samples": [[round(float(p[0]), 2), round(float(p[1]), 2), round(float(p[2]), 2)] for p in arr],
        })
    return out


def trail_point(t: TrailDef, arc_m: float):
    s = float(np.clip(arc_m, 0.0, t.arc[-1]))
    i = int(np.clip(np.searchsorted(t.arc, s) - 1, 0, len(t.arc) - 2))
    u = (s - t.arc[i]) / max(t.arc[i + 1] - t.arc[i], 1e-6)
    p = t.samples[i] * (1 - u) + t.samples[i + 1] * u
    tang = t.tangents[i] * (1 - u) + t.tangents[i + 1] * u
    tang = tang / max(np.linalg.norm(tang), 1e-9)
    return p, tang


def build_signposts(trails, lifts, h_at):
    """中文 + 德文雪道指示牌。箭头依据“沿雪道下滑、面向南侧”的读牌视角计算。"""
    by_id = {t.id: t for t in trails}

    def arrow_from_dx(dx, dz, viewer_faces_south=True, tol=28.0):
        # 面向南（+Z）时，东（+X）在左侧；面向北时相反
        side = dx if viewer_faces_south else -dx
        if side > tol:
            return "←"
        if side < -tol:
            return "→"
        return "↑"

    def item(t: TrailDef, arrow=None, note=None, dx=None):
        d = {
            "text": f"{t.number}  {t.name}", "sub": f"{t.en} · {t.arc[-1] / 1000:.1f} km",
            "color": DIFF_COLOR[t.key], "arrow": arrow or "↑",
            "difficulty": t.difficulty,
        }
        if note:
            d["note"] = note
        return d

    signs = []

    def add(x, z, yaw, title, subtitle, items, style="trail"):
        y = float(h_at(x, z))
        signs.append({
            "x": round(float(x), 2), "y": round(y, 2), "z": round(float(z), 2),
            "yaw": round(float(yaw), 4), "title": title, "subtitle": subtitle,
            "items": items, "style": style,
        })

    # 1. 峰顶出发区
    add(-82, -748, 0.0, "峰顶出发区", "GIPFEL · 2 805 m", [
        item(by_id["serpentine"], "↑"), item(by_id["koenigsfalle"], "→"),
        item(by_id["gratblick"], "→", "西侧山脊 · 通往山谷小镇"),
    ])
    # 2. 黑道警告牌
    add(-206, -746, 0.0, "⚠ 高级雪道", "国王陡壁 · 最大坡度约 40°", [
        item(by_id["koenigsfalle"], "→", "仅限熟练滑雪者 · 请控制速度"),
    ], style="warning")
    # 3. 阿尔卑斯长廊岔口（4 号道上）
    add(392, 650, 0.10, "长廊岔口", "ALPENPROMENADE · 1 852 m", [
        item(by_id["alpenpromenade"], "→", "绵长缓弯 · 西坡全景巡游"),
        item(by_id["dorfabfahrt"], "↑"),
    ])
    # 4. 阳光草甸岔口（4 号道上）
    add(86, 958, 0.10, "草甸岔口", "SONNENWIESE · 1 698 m", [
        item(by_id["sonnenwiese"], "←", "宽阔平缓 · 初学者练习坡"),
        item(by_id["dorfabfahrt"], "↑"),
    ])
    # 5. 山腰驿站分流牌
    add(686, 550, 0.0, "阿德勒霍斯特", "ADLERHORST · 1 970 m", [
        item(by_id["wellenreiter"], "←", "地形起伏 · 通往林海缆车下站"),
        item(by_id["tannenweg"], "→"), item(by_id["waldgefluester"], "→"),
        item(by_id["dorfabfahrt"], "→"),
    ])
    # 6. 山腰鹰峰缆车指引（面向由南向北前往缆车的滑雪者）
    add(778, 492, math.pi, "鹰峰缆车", "ADLERBAHN · 上客区", [
        {"text": "↑  Adlerbahn 鹰峰缆车", "sub": "前往 2 550 m 高山区域 · 约 67 秒", "color": "#d7b34a", "arrow": "↑"},
        {"text": "减速进入上客区 · 自动上椅", "sub": "无需按键 · 请留意雪道内标识", "color": "#334155", "arrow": "↑"},
    ], style="lift")
    # 7. 阿德勒高地出发牌
    add(540, -414, 0.0, "阿德勒高地", "ADLERHÖHE · 2 550 m", [
        item(by_id["hochgrat"], "↑", "宽阔高速 · 通往山腰驿站"),
        item(by_id["steinschlucht"], "←", "岩壁峡谷 · 陡坡窄道"),
        item(by_id["teufelskehre"], "→", "连续陡坡与急弯 · 汇入蛇形回旋"),
    ])
    add(616, -422, 0.0, "⚠ 高级雪道", "岩壁峡谷 · 窄道 · 请减速", [
        item(by_id["steinschlucht"], "←", "两侧岩壁夹峙 · 不可横向穿出"),
    ], style="warning")
    add(412, -422, 0.0, "⚠ 高级雪道", "魔鬼急弯 · 连续陡坡急弯", [
        item(by_id["teufelskehre"], "→", "入弯前减速 · 保持重心稳定"),
    ], style="warning")
    # 8. 山脚主缆车 / 林海缆车上客区
    add(116, 1284, 0.0, "吉普费尔峰主缆车", "GIPFELBAHN · 上客区", [
        {"text": "↓  减速进入上客区", "sub": "停稳后自动安排下一班六人吊椅 · 约 90 秒抵达峰顶", "color": "#e46f2e", "arrow": "↓"},
        {"text": "→  林海缆车 Waldbahn", "sub": "山谷东站 · 约 200 m", "color": "#4aa6d8", "arrow": "→"},
    ], style="lift")
    add(895, 1250, 0.0, "林海缆车", "WALDBAHN · 上客区", [
        {"text": "↓  减速进入上客区", "sub": "停稳后自动安排下一班四人吊椅 · 约 66 秒抵达山腰", "color": "#4aa6d8", "arrow": "↓"},
    ], style="lift")
    # 9. 山脚欢迎牌 & 服务中心
    add(238, 1372, 0.0, "晶峰雪场", "KRISTALLHORN · 1 540 m", [
        {"text": "滑雪服务中心", "sub": "Ski Service · 雪具租赁与休息", "color": "#334155", "arrow": "→"},
        {"text": "阿尔卑斯小镇", "sub": "Dorf · 餐厅与山间木屋", "color": "#334155", "arrow": "↓"},
    ], style="welcome")
    # 10. 山脊观景点（7 号道）
    add(-1018, -326, 0.0, "山脊观景台", "GRATBLICK · 2 590 m", [
        {"text": "西侧山脊", "sub": "远眺阿尔卑斯群峰与山谷", "color": "#e5483d", "arrow": "→"},
        item(by_id["gratblick"], "↑", "沿山脊继续下行 · 通往山谷小镇"),
    ], style="view")
    # 11. 魔鬼急弯并入蛇形回旋的汇流提示
    add(478, 342, 0.0, "汇流点", "EINMÜNDUNG · 12 → 6", [
        item(by_id["serpentine"], "↑", "沿蛇形回旋继续前往山腰驿站"),
        {"text": "12  魔鬼急弯 终点", "sub": "Teufelskehre · 已汇入 6 号道", "color": "#10161d", "arrow": "→"},
    ], style="trail")
    return signs


def build_arches(lifts):
    arches = []
    for lf in lifts:
        zone = lf["load_zone"]
        P0 = np.array([lf["p0"][0], lf["p0"][2]])
        P1 = np.array([lf["p1"][0], lf["p1"][2]])
        dirv = (P1 - P0) / np.linalg.norm(P1 - P0)
        app = -dirv if lf["load_zone"]["approach"] == "southbound" else dirv
        c = np.array([zone["x"], zone["z"]])
        # 拱门放在进入上客区的入口前 7m
        pos = c - app * 7.0
        yaw = math.atan2(-app[0], -app[1])
        arches.append({
            "lift_id": lf["id"], "x": round(float(pos[0]), 2), "z": round(float(pos[1]), 2),
            "yaw": round(float(yaw), 4), "accent": lf["accent"], "title": "缆车乘坐区",
            "subtitle": f"{lf['en']} · 减速自动上椅", "width": 9.0,
        })
    return arches


def build_nets(trails, h_at):
    """沿陡坡边缘设置橙色安全防护网（分段折线）。"""
    by_id = {t.id: t for t in trails}
    specs = [
        ("koenigsfalle", [(120, 500, 1), (120, 500, -1), (520, 780, 1), (760, 1030, -1)]),
        ("teufelskehre", [(120, 400, 1), (120, 400, -1), (620, 860, 1), (620, 860, -1)]),
        ("gratblick", [(360, 700, -1), (1480, 1780, -1), (820, 1060, 1)]),
        ("hochgrat", [(40, 250, 1), (40, 250, -1)]),
        ("steinschlucht", []),
    ]
    nets = []
    for tid, runs in specs:
        t = by_id[tid]
        for (a, b, side) in runs:
            pts = []
            arcs = np.arange(a, min(b, t.arc[-1] - 8), 4.0)
            for s in arcs:
                p, tang = trail_point(t, float(s))
                left = np.array([tang[1], -tang[0]])
                off = t.width * 0.5 + 2.2
                q = p + left * side * off
                pts.append([round(float(q[0]), 2), round(float(q[1]), 2)])
            if len(pts) >= 3:
                nets.append({"trail": t.number, "side": side, "points": pts})
    return nets


def build_snow_cannons(trails, h_at):
    specs = [
        ("hochgrat", 330, 1), ("koenigsfalle", 260, -1), ("serpentine", 520, 1),
        ("waldgefluester", 430, -1), ("sonnenwiese", 280, 1), ("alpenpromenade", 980, 1),
        ("tannenweg", 510, 1), ("wellenreiter", 430, -1), ("dorfabfahrt", 430, 1),
        ("steinschlucht", 760, 1), ("gratblick", 1250, 1),
    ]
    by_id = {t.id: t for t in trails}
    out = []
    for tid, arc_m, side in specs:
        t = by_id[tid]
        p, tang = trail_point(t, min(arc_m, t.arc[-1] - 30))
        left = np.array([tang[1], -tang[0]])
        q = p + left * side * (t.width * 0.5 + 4.6)
        x, z = float(q[0]), float(q[1])
        # 朝向雪道中心
        yaw = math.atan2(-(p[0] - x), -(p[1] - z))
        out.append({"x": round(x, 2), "z": round(z, 2), "yaw": round(yaw, 3), "trail": t.number})
    return out


def build_landmarks(h_at):
    items = []

    def add(kind, x, z, yaw=0.0, scale=1.0, **opts):
        items.append({
            "kind": kind, "x": round(float(x), 2), "z": round(float(z), 2),
            "y": round(float(h_at(x, z)), 2), "yaw": round(float(yaw), 4),
            "scale": round(float(scale), 3), **opts,
        })

    # 餐厅 / 服务中心 / 木屋
    add("restaurant", -258, -862, math.pi + 0.10, 1.16, name="Gipfelstube", title="峰顶餐厅", subtitle="2 807 m · 全景露台")
    add("chalet", 590, -548, math.pi + 0.28, 1.15, name="Adlerhütte", title="阿德勒小屋", subtitle="2 550 m · 热饮与休息")
    add("restaurant", 584, 468, -math.pi * 0.52, 0.98, name="Waldhaus", title="林间山屋", subtitle="1 970 m · 山腰餐厅")
    add("service_center", 315, 1425, 0.05, 1.0, name="Ski Service", title="滑雪服务中心", subtitle="Ski Service · 1 536 m")
    add("chalet", 985, 1375, -0.55, 1.05, name="Waldhütte", title="林间小馆", subtitle="1 568 m")
    # 村庄木屋（add 时读取 pad 之后的地形高度；使用地面 y 由 world 重采样也可以）
    for i, (x, z, yaw, sc) in enumerate(VILLAGE_HOUSES):
        add("chalet", x, z, yaw, sc, name=f"Dorfhaus {i + 1}", village=True)
    return items


# ---------------------------------------------------------------------------
# 植被与岩石
# ---------------------------------------------------------------------------
def generate_vegetation(H, trails, pads, lifts, landmarks, h_at):
    print("[7/8] 布置云杉林、雪松与岩石…", flush=True)
    rng = np.random.default_rng(SEED + 7)
    trail_pts, trail_owner, trail_w = trail_lookup(trails)
    kd_trail = cKDTree(trail_pts)
    # 塔架与缆索走廊
    lift_pts = []
    for lf in lifts:
        for p in lf["up_path"][::2]:
            lift_pts.append([p[0], p[2]])
        for p in lf["down_path"][::4]:
            lift_pts.append([p[0], p[2]])
    kd_lift = cKDTree(np.array(lift_pts))
    # 非树木区：站点、建筑、上客区、下客区
    forbidden_circles = []
    for (cx, cz, target, core, fall, kind) in pads:
        if kind == "village":
            forbidden_circles.append((cx, cz, 46.0))
        elif kind == "house":
            forbidden_circles.append((cx, cz, core + 10))
        else:
            forbidden_circles.append((cx, cz, core + 9))
    for lf in lifts:
        z = lf["load_zone"]
        forbidden_circles.append((z["x"], z["z"], 18.0))
        u = lf["unload"]
        forbidden_circles.append((u["x"], u["z"], 18.0))
    for lm in landmarks:
        if lm["kind"] != "chalet" or lm.get("village"):
            forbidden_circles.append((lm["x"], lm["z"], 16.0 * lm.get("scale", 1.0) + 8))
    for t in trails:
        forbidden_circles.append((t.samples[0, 0], t.samples[0, 1], 15.0))
        forbidden_circles.append((t.samples[-1, 0], t.samples[-1, 1], 15.0))
    fc = np.array([[c[0], c[1], c[2]] for c in forbidden_circles], dtype=float)

    # 候选点：10m 抖动网格
    cxs = np.arange(-1960.0, 1961.0, 10.0)
    czs = np.arange(-1960.0, 1961.0, 10.0)
    GX, GZ = np.meshgrid(cxs, czs)
    cx = (GX + rng.uniform(-4.2, 4.2, GX.shape)).ravel()
    cz = (GZ + rng.uniform(-4.2, 4.2, GZ.shape)).ravel()
    cand = np.column_stack([cx, cz])
    hg = h_at(cx, cz)
    alt = hg + ALT_OFFSET
    # 地形梯度 / 坡度
    eps = 4.0
    gx = (h_at(cx + eps, cz) - h_at(cx - eps, cz)) / (2 * eps)
    gz = (h_at(cx, cz + eps) - h_at(cx, cz - eps)) / (2 * eps)
    slope_deg = np.degrees(np.arctan(np.sqrt(gx * gx + gz * gz)))

    # 距雪道距离（k=4，分别检查各雪道半宽）
    d_tr, idx_tr = kd_trail.query(cand, k=4, workers=-1)
    owners = trail_owner[idx_tr]
    widths = trail_w[idx_tr]
    # 森林距雪道边 >= 7.5m；黑道/峡谷略宽
    margin = np.where(owners >= 10, 9.5, 7.2)
    inside_trail = np.any(d_tr < widths * 0.5 + margin, axis=1)
    del d_tr, idx_tr
    # 缆车走廊
    d_lift, _ = kd_lift.query(cand, k=1, workers=-1)
    inside_lift = d_lift < 7.5
    # 站点/建筑禁区
    inside_fc = np.zeros(len(cand), dtype=bool)
    for (fx, fz, fr) in fc:
        inside_fc |= ((cx - fx) ** 2 + (cz - fz) ** 2) < fr * fr

    # 森林密度：海拔带 × 坡度 × 斑块噪声 × 林间空地
    elev_ok = smoothstep(1560.0, 1690.0, alt) * (1.0 - smoothstep(2290.0, 2480.0, alt))
    slope_ok = 1.0 - smoothstep(31.0, 39.0, slope_deg)
    patch = 0.5 + 0.52 * fbm(cx, cz, feature=440.0, octaves=3, seed=811) + 0.17 * fbm(cx, cz, 135.0, 2, 817)
    clearing = smoothstep(-0.20, 0.12, fbm(cx, cz, feature=275.0, octaves=3, seed=823))
    south_penalty = 1.0 - 0.50 * smoothstep(1520.0, 1700.0, cz) * (1.0 - smoothstep(800.0, 1000.0, np.abs(cx - 340.0)))
    # 村庄与主基地附近更开阔
    open_area = 1.0 - 0.56 * np.exp(-(((cx - 330.0) / 500.0) ** 2 + ((cz - 1540.0) / 220.0) ** 2))
    forest_boost = 1.0 + 0.55 * np.exp(-(((cx - 620.0) / 430.0) ** 2 + ((cz - 900.0) / 380.0) ** 2))
    prob = elev_ok * slope_ok * np.clip(0.22 + 1.08 * patch, 0.0, 0.94) * (0.46 + 0.54 * clearing) * south_penalty * open_area * forest_boost
    prob[inside_trail | inside_lift | inside_fc] = 0.0
    # 高海拔岩石带减少树木
    prob[alt > 2360] *= 0.42
    prob[slope_deg > 35.0] *= 0.15
    keep = rng.random(len(cand)) < prob
    tree_xy = cand[keep]
    tree_h = alt[keep]
    print(f"      候选 {len(cand)}, 选中树木 {len(tree_xy)}", flush=True)
    # 强制控制数量，避免过量（更加茂密的针叶林带）
    order = rng.permutation(len(tree_xy))
    if len(order) > 16500:
        order = order[:16500]
    tree_xy = tree_xy[order]
    tree_alt = tree_h[order]

    trees = []
    for (x, z), a in zip(tree_xy, tree_alt):
        rr = rng.random()
        if rr < 0.13:
            variant = 3
            sc = float(rng.uniform(0.62, 1.08))
            radius = 0.26 * sc + 0.12
        elif rr < 0.42:
            variant = 0
            sc = float(rng.uniform(0.76, 1.22))
            radius = 0.44 * sc + 0.10
        elif rr < 0.78:
            variant = 1
            sc = float(rng.uniform(0.72, 1.14))
            radius = 0.52 * sc + 0.12
        else:
            variant = 2
            sc = float(rng.uniform(0.74, 1.16))
            radius = 0.38 * sc + 0.10
        trees.append({
            "x": round(float(x), 2), "z": round(float(z), 2),
            "scale": round(sc, 3), "variant": variant,
            "rot": round(float(rng.uniform(0, math.tau)), 3),
            "r": round(radius, 3),
        })

    # ---------------- 岩石 ----------------
    rocks = []
    # 已有树位置 KD 用于避让
    tree_arr = np.array([[t["x"], t["z"]] for t in trees]) if trees else np.zeros((0, 2))
    kd_trees = cKDTree(tree_arr) if len(tree_arr) else None

    def rock_ok(x, z, radius, trail_space=3.5):
        # 距雪道
        d, ix = kd_trail.query([[x, z]], k=4)
        d = d[0]
        owners = trail_owner[ix[0]]
        widths = trail_w[ix[0]]
        if np.any(d < widths * 0.5 + trail_space + radius):
            return False
        if kd_lift.query([[x, z]])[0][0] < 6.5 + radius:
            return False
        for (fx, fz, fr) in fc:
            if (x - fx) ** 2 + (z - fz) ** 2 < (fr + radius) ** 2:
                return False
        if kd_trees is not None and len(tree_arr):
            if kd_trees.query([[x, z]])[0][0] < 2.2 + radius * 0.7:
                return False
        return True

    # a) 山野巨石（陡坡、高海拔、山脊附近）
    field_attempts = 0
    while len(rocks) < 290 and field_attempts < 4000:
        field_attempts += 1
        x = float(rng.uniform(-1960, 1960))
        z = float(rng.uniform(-1960, 1900))
        hg0 = float(h_at(x, z))
        a = hg0 + ALT_OFFSET
        if a < 1750:
            continue
        eps = 4.0
        gx0 = (float(h_at(x + eps, z)) - float(h_at(x - eps, z))) / (2 * eps)
        gz0 = (float(h_at(x, z + eps)) - float(h_at(x, z - eps))) / (2 * eps)
        sl = math.degrees(math.atan(math.hypot(gx0, gz0)))
        cluster = 0.5 + 0.5 * float(perlin(x / 210.0, z / 210.0, 911))
        want = 0.18 + 0.65 * smoothstep(2300, 2750, a) + 0.45 * smoothstep(18, 38, sl)
        want *= (0.35 + 0.65 * cluster)
        if rng.random() > want:
            continue
        radius = float(rng.choice([0.55, 0.8, 1.0, 1.35, 1.7, 2.2, 2.8], p=[0.22, 0.22, 0.2, 0.16, 0.11, 0.06, 0.03]))
        if not rock_ok(x, z, radius, 5.0):
            continue
        rocks.append({
            "x": round(x, 2), "z": round(z, 2), "y": round(hg0, 2),
            "scale": round(radius, 2), "variant": int(rng.integers(0, 4)),
            "rot": round(float(rng.uniform(0, math.tau)), 3),
            "r": round(radius * 0.78, 3), "kind": "boulder",
        })
    # b) 雪道边巨石点缀
    edge_trails = ["gratblick", "koenigsfalle", "steinschlucht", "teufelskehre", "hochgrat", "serpentine", "tannenweg", "wellenreiter", "alpenpromenade"]
    by_id = {t.id: t for t in trails}
    for tid in edge_trails:
        t = by_id[tid]
        tt = t.arc[-1]
        for s in np.arange(120.0, tt - 60.0, 78.0):
            if rng.random() < 0.25:
                continue
            side = 1 if rng.random() < 0.5 else -1
            p, tang = trail_point(t, float(s + rng.uniform(-18, 18)))
            left = np.array([tang[1], -tang[0]])
            radius = float(rng.uniform(0.55, 1.35))
            q = p + left * side * (t.width * 0.5 + 4.0 + radius + rng.uniform(0.0, 2.2))
            x, z = float(q[0]), float(q[1])
            if not rock_ok(x, z, radius, 2.0):
                continue
            rocks.append({
                "x": round(x, 2), "z": round(z, 2), "y": round(float(h_at(x, z)), 2),
                "scale": round(radius, 2), "variant": int(rng.integers(0, 4)),
                "rot": round(float(rng.uniform(0, math.tau)), 3),
                "r": round(radius * 0.78, 3), "kind": "boulder",
            })
    # c) 峰顶/峡谷边缘的大石块
    extra = [(-560, -1210, 3.4), (-480, -1180, 2.2), (-730, -1170, 2.6), (750, -1180, 3.0),
             (905, -1080, 2.4), (860, 30, 2.1), (905, 80, 1.7), (790, 200, 2.0), (1130, 940, 2.0),
             (-990, 40, 2.2), (-860, 590, 1.8), (-1080, 180, 2.4)]
    for (x, z, radius) in extra:
        if not rock_ok(x, z, radius, 2.0):
            continue
        rocks.append({
            "x": round(float(x), 2), "z": round(float(z), 2), "y": round(float(h_at(x, z)), 2),
            "scale": round(radius, 2), "variant": int(rng.integers(0, 4)),
            "rot": round(float(rng.uniform(0, math.tau)), 3),
            "r": round(radius * 0.78, 3), "kind": "boulder",
        })
    print(f"      巨石 {len(rocks)}", flush=True)
    return {"trees": trees, "rocks": rocks}


# ---------------------------------------------------------------------------
# 可视化输出
# ---------------------------------------------------------------------------
def hillshade(H, light_az=155.0, light_alt=34.0):
    """直接按法线与太阳方向点乘计算山体阴影。方位角自正北顺时针，155° 为南偏东。"""
    dz, dx = np.gradient(H, STEP)
    nx = -dx
    ny = np.ones_like(H)
    nz = -dz
    ln = np.sqrt(nx * nx + ny * ny + nz * nz)
    nx /= ln
    ny /= ln
    nz /= ln
    az = math.radians(light_az)
    alt = math.radians(light_alt)
    # 指向太阳的单位向量（x 东, z 南）
    lx = math.cos(alt) * math.sin(az)
    lz = -math.cos(alt) * math.cos(az)
    ly = math.sin(alt)
    return np.clip(nx * lx + ny * ly + nz * lz, 0.0, 1.0)


def save_debug_images(H, trails, lifts, pads):
    shade = hillshade(H)
    altn = (H - H.min()) / max(H.max() - H.min(), 1e-6)
    rgb = np.zeros((RES, RES, 3), dtype=np.float32)
    base = 0.42 + 0.55 * shade
    rgb[..., 0] = base * (0.86 + 0.12 * altn)
    rgb[..., 1] = base * (0.90 + 0.08 * altn)
    rgb[..., 2] = base * (0.96 + 0.03 * altn)
    img = Image.fromarray(np.clip(rgb * 255, 0, 255).astype(np.uint8))
    img.save(SHOTS / "map_debug_hillshade.png")

    # 坡度 + 雪道图
    dz, dx = np.gradient(H, STEP)
    sl = np.degrees(np.arctan(np.hypot(dx, dz)))
    img2 = Image.fromarray(np.clip((1 - shade[:, :] * 0.6) * 230, 0, 255).astype(np.uint8)).convert("RGB")
    d = ImageDraw.Draw(img2)
    def to_px(x, z):
        return ((x + HALF) / SIZE * (RES - 1), (z + HALF) / SIZE * (RES - 1))
    for t in trails:
        col = {"blue": (47, 140, 255), "red": (229, 72, 61), "black": (20, 26, 34)}[t.key]
        pts = [to_px(float(p[0]), float(p[1])) for p in t.samples[::2]]
        d.line(pts, fill=col, width=3)
    for lf in lifts:
        d.line([to_px(lf["p0"][0], lf["p0"][2]), to_px(lf["p1"][0], lf["p1"][2])], fill=(230, 170, 20), width=2)
    img2.save(SHOTS / "map_debug_slopes.png")


def draw_trail_map(H, trails, lifts, landmarks, signs, pads, out_path):
    """绘制文档/展示用的度假村全景雪道图。"""
    from PIL import ImageFilter

    W = 1800
    Hh = 1800
    map_px = 1480
    ox, oy = (W - map_px) // 2, 190
    # 背景
    img = Image.new("RGB", (W, Hh), (244, 247, 250))
    shade = hillshade(H)
    altn = (H - H.min()) / max(H.max() - H.min(), 1e-6)
    # 雪地色阶（低饱和蓝灰）
    rgb = np.zeros((RES, RES, 3), dtype=np.float32)
    lo = np.array([226, 234, 242], dtype=np.float32)
    hi = np.array([255, 255, 255], dtype=np.float32)
    col = lo[None, None, :] * (1 - altn[..., None]) + hi[None, None, :] * altn[..., None]
    sh = 0.80 + 0.28 * shade
    rgb = col * sh[..., None]
    coords = np.linspace(0, RES - 1, map_px)
    xi = np.clip(coords.astype(int), 0, RES - 1)
    relief = rgb[np.ix_(xi, xi)]
    # 等高线
    contour = np.zeros((RES, RES), dtype=bool)
    for lvl in np.arange(1550, 3001, 100):
        contour |= (np.floor(H / 100.0) != np.floor((H + 1.0) / 100.0))
    cimg = Image.fromarray((contour * 255).astype(np.uint8)).resize((map_px, map_px), Image.Resampling.BILINEAR)
    relief_img = Image.fromarray(np.clip(relief, 0, 255).astype(np.uint8)).convert("RGBA")
    c_over = Image.new("RGBA", (map_px, map_px), (0, 0, 0, 0))
    c_over.putalpha(cimg.point(lambda v: int(v * 0.18)))
    relief_img.alpha_composite(c_over)
    img.paste(relief_img.convert("RGB"), (ox, oy))
    d = ImageDraw.Draw(img, "RGBA")
    d.rectangle([ox, oy, ox + map_px - 1, oy + map_px - 1], outline=(196, 208, 221, 255), width=2)
    # 森林点（用噪声/高度近似表现云杉林）
    rng = np.random.default_rng(SEED + 99)
    hs_map = height_sampler(H)
    for _ in range(2600):
        x = rng.uniform(-1980, 1980)
        z = rng.uniform(-1980, 1980)
        hg = float(hs_map(x, z)) + ALT_OFFSET
        if hg < 1630 or hg > 2320 or z > 1520:
            continue
        px = ox + (x + HALF) / SIZE * map_px
        py = oy + (z + HALF) / SIZE * map_px
        rr = rng.uniform(1.4, 3.0)
        d.ellipse([px - rr, py - rr, px + rr, py + rr], fill=(46, 92, 74, 30))
    # 缆车线/塔架
    for lf in lifts:
        a = to_map(lf["p0"][0], lf["p0"][2], ox, oy, map_px)
        b = to_map(lf["p1"][0], lf["p1"][2], ox, oy, map_px)
        d.line([a, b], fill=(255, 255, 255, 235), width=9)
        d.line([a, b], fill=(55, 64, 78, 245), width=3)
        for tw in lf["towers"]:
            p = to_map(tw["x"], tw["z"], ox, oy, map_px)
            d.ellipse([p[0] - 5, p[1] - 5, p[0] + 5, p[1] + 5], fill=(244, 246, 250, 255), outline=(55, 64, 78, 255), width=2)
        for st in lf["stations"]:
            p = to_map(st["x"], st["z"], ox, oy, map_px)
            d.rounded_rectangle([p[0] - 10, p[1] - 10, p[0] + 10, p[1] + 10], radius=5, fill=(55, 64, 78, 255), outline=(255, 255, 255, 255), width=2)
    # 防护网略
    # 雪道（先白描边再彩线）
    for t in trails:
        col = {"blue": (38, 128, 235), "red": (220, 65, 56), "black": (23, 30, 38)}[t.key]
        pts = [to_map(float(p[0]), float(p[1]), ox, oy, map_px) for p in t.samples[::2]]
        d.line(pts, fill=(255, 255, 255, 245), width=max(10, int(t.width * map_px / SIZE * 2.2)), joint="curve")
    for t in trails:
        col = {"blue": (38, 128, 235), "red": (220, 65, 56), "black": (23, 30, 38)}[t.key]
        pts = [to_map(float(p[0]), float(p[1]), ox, oy, map_px) for p in t.samples[::2]]
        d.line(pts, fill=col + (255,), width=max(5, int(t.width * map_px / SIZE * 1.35)), joint="curve")
    # 雪道编号圆标
    for t in trails:
        mid_i = len(t.samples) // 2
        p = to_map(float(t.samples[mid_i, 0]), float(t.samples[mid_i, 1]), ox, oy, map_px)
        r = 21
        fill = {"blue": (38, 128, 235), "red": (220, 65, 56), "black": (23, 30, 38)}[t.key]
        d.ellipse([p[0] - r, p[1] - r, p[0] + r, p[1] + r], fill=(255, 255, 255, 255), outline=fill + (255,), width=3)
        d.ellipse([p[0] - r + 4, p[1] - r + 4, p[0] + r - 4, p[1] + r - 4], fill=fill + (255,))
        txt = str(t.number)
        try:
            fnt = ImageFont.truetype(str(ROOT / "assets" / "fonts" / "BarlowCondensed-SemiBold.ttf"), 27)
            bb = d.textbbox((0, 0), txt, font=fnt)
            d.text((p[0] - (bb[2] - bb[0]) / 2 - bb[0], p[1] - (bb[3] - bb[1]) / 2 - bb[1] - 1), txt, font=fnt, fill=(255, 255, 255, 255))
        except Exception:
            pass
    # 建筑/餐馆小标
    for lm in landmarks:
        if lm["kind"] in ("restaurant", "service_center", "station"):
            p = to_map(lm["x"], lm["z"], ox, oy, map_px)
            d.ellipse([p[0] - 5, p[1] - 5, p[0] + 5, p[1] + 5], fill=(190, 112, 51, 255), outline=(255, 255, 255, 255), width=2)
    # 标题（中文 + 英文）
    try:
        f_cn_b = ImageFont.truetype(str(ROOT / "assets" / "fonts" / "NotoSansSC-Variable.ttf"), 56)
        f_cn = ImageFont.truetype(str(ROOT / "assets" / "fonts" / "NotoSansSC-Variable.ttf"), 24)
        f_en_b = ImageFont.truetype(str(ROOT / "assets" / "fonts" / "BarlowCondensed-SemiBold.ttf"), 78)
        f_en_s = ImageFont.truetype(str(ROOT / "assets" / "fonts" / "BarlowCondensed-Medium.ttf"), 28)
        f_small = ImageFont.truetype(str(ROOT / "assets" / "fonts" / "NotoSansSC-Variable.ttf"), 18)
    except Exception:
        f_cn_b = f_cn = f_en_b = f_en_s = f_small = ImageFont.load_default()
    d.text((70, 42), "KRISTALLHORN", font=f_en_b, fill=(20, 31, 46, 255))
    d.text((72, 128), "晶峰雪场 · 全景雪道图", font=f_cn_b, fill=(20, 31, 46, 255))
    d.text((W - 500, 64), "ALPINE SNOWBOARD", font=f_en_s, fill=(44, 118, 183, 255))
    d.text((W - 500, 102), "海拔 1 500 – 3 000 m  ·  落差 1 500 m  ·  4 × 4 km", font=f_cn, fill=(70, 86, 106, 255))
    # 图例
    lx = 70
    ly = Hh - 96
    legend = [("蓝道 · 初级", (38, 128, 235)), ("红道 · 中级", (220, 65, 56)), ("黑道 · 高级", (23, 30, 38)), ("吊椅缆车", (55, 64, 78))]
    for i, (name, c) in enumerate(legend):
        xx = lx + i * 185
        d.ellipse([xx, ly, xx + 22, ly + 22], fill=c + (255,))
        d.text((xx + 32, ly - 2), name, font=f_cn, fill=(34, 46, 62, 255))
    d.text((70, Hh - 48), "本图由 tools/generate_world.py 根据实际高度场与雪道样条自动绘制 · 仅供导航参考", font=f_small, fill=(110, 124, 140, 255))
    img.save(out_path)


def to_map(x, z, ox, oy, map_px):
    return (ox + (x + HALF) / SIZE * map_px, oy + (z + HALF) / SIZE * map_px)


def save_outputs(H, trails, lifts, pads, signs, nets, cannons, landmarks, arches, vegetation, far_height, fxs):
    print("[8/8] 写出数据与预览…", flush=True)
    H32 = H.astype("<f4")
    H32.tofile(DATA / "heightmap.bin")
    far_height.astype("<f4").tofile(DATA / "far_height.bin")
    # 主输出由主流程补充（trail mask 等）


if __name__ == "__main__":
    t_start = time.time()
    trails = build_trails()
    H0 = make_base_grid()
    print(f"      H0 海拔: {H0.min() + ALT_OFFSET:.0f} – {H0.max() + ALT_OFFSET:.0f} m", flush=True)
    H1, corr = compute_correction(H0, trails, BASE_PADS)
    print(f"      H1 海拔: {H1.min() + ALT_OFFSET:.0f} – {H1.max() + ALT_OFFSET:.0f} m (corr {corr.min():.0f}..{corr.max():.0f})", flush=True)
    # 房屋平台目标高程必须在“总平台”应用之后取值，否则会切出凹坑
    tmp_pads = H1.copy()
    apply_pads(tmp_pads, BASE_PADS)
    house_pads = make_house_pads(height_sampler(tmp_pads))
    pads = BASE_PADS + house_pads
    H, groom, flow, trail_id, rock_bias, Wcarve = carve_trails(H1, pads, trails)
    h_at = height_sampler(H)
    # 验证雪道
    print("[验证] 雪道高程残差与坡度：")
    for t in trails:
        hh = h_at(t.samples[:, 0], t.samples[:, 1])
        resid = np.abs(hh - t.alt)
        st = trail_stats(t)
        if resid.max() > 8:
            j = int(np.argmax(resid))
            print(f"        最大残差点 #{t.number}: ({t.samples[j, 0]:.0f},{t.samples[j, 1]:.0f}) 目标 {t.alt[j]:.1f} 实际 {hh[j]:.1f} W={Wcarve[int(round((t.samples[j,1]+HALF)/STEP)), int(round((t.samples[j,0]+HALF)/STEP))]:.2f}")
        print(f"      #{t.number:>2} {t.en:<14} len={st['length']:>6.0f}m drop={st['drop']:>5.0f}m avg={st['avg_deg']:>4.1f}° max={max(abs(st['max_deg']), abs(st['min_pct'])):.1f}% 残差={resid.mean():.2f}/{resid.max():.2f}m")
    print(f"      海拔范围: {H.min() + ALT_OFFSET:.0f} – {H.max() + ALT_OFFSET:.0f} m")
    # 保存掩码与高度场
    H.astype("<f4").tofile(DATA / "heightmap.bin")
    trail_id.astype(np.uint8).tofile(DATA / "trail_id.bin")
    mask = np.zeros((RES, RES, 4), dtype=np.uint8)
    mask[..., 0] = np.clip(groom * 255.0, 0, 255).astype(np.uint8)
    mask[..., 1] = np.clip(flow * 255.0, 0, 255).astype(np.uint8)
    mask[..., 2] = np.clip(rock_bias * 255.0, 0, 255).astype(np.uint8)
    mask[..., 3] = 255
    Image.fromarray(mask, mode="RGBA").save(DATA / "terrain_mask.png")
    far_height, fxs = build_far_height(H, h_at)
    far_height.astype("<f4").tofile(DATA / "far_height.bin")
    lifts = build_lifts(h_at, trails)
    signs = build_signposts(trails, lifts, h_at)
    arches = build_arches(lifts)
    nets = build_nets(trails, h_at)
    cannons = build_snow_cannons(trails, h_at)
    landmarks = build_landmarks(h_at)
    vegetation = generate_vegetation(H, trails, pads, lifts, landmarks, h_at)
    save_debug_images(H, trails, lifts, pads)
    # 雪道 JSON
    trails_json = make_trail_json(trails)
    world = {
        "name": "Kristallhorn", "name_cn": "晶峰雪场", "subtitle": "ALPINE SNOWBOARD",
        "meta": {
            "bounds": [-HALF, -HALF, HALF, HALF], "size": SIZE, "res": RES, "step": STEP,
            "alt_offset": ALT_OFFSET, "min_alt": round(float(H.min() + ALT_OFFSET), 1),
            "max_alt": round(float(H.max() + ALT_OFFSET), 1),
            "trail_count": len(trails), "lift_count": len(lifts),
            "generated_by": "tools/generate_world.py",
        },
        "trails": trails_json,
        "lifts": lifts,
        "pads": [{"x": p[0], "z": p[1], "alt": p[2], "core": p[3], "falloff": p[4], "kind": p[5]} for p in pads],
        "signposts": signs, "arches": arches, "nets": nets, "snow_cannons": cannons,
        "landmarks": landmarks,
        "village_houses": [{"x": x, "z": z, "yaw": yaw, "scale": sc} for (x, z, yaw, sc) in VILLAGE_HOUSES],
    }
    (DATA / "world.json").write_text(json.dumps(world, ensure_ascii=False, separators=(",", ":")), encoding="utf-8")
    (DATA / "vegetation.json").write_text(json.dumps(vegetation, ensure_ascii=False, separators=(",", ":")), encoding="utf-8")
    draw_trail_map(H, trails, lifts, landmarks, signs, pads, DOCS / "trail_map.png")
    meta = {
        "heightmap": {"width": RES, "height": RES, "half": HALF, "step": STEP, "alt_offset": ALT_OFFSET, "dtype": "float32", "byte_order": "little"},
        "far": {"width": 257, "half": 8192.0, "step": 64.0, "dtype": "float32"},
        "trails": len(trails), "lifts": len(lifts), "trees": len(vegetation["trees"]), "rocks": len(vegetation["rocks"]),
    }
    (DATA / "world_meta.json").write_text(json.dumps(meta, ensure_ascii=False, indent=2), encoding="utf-8")
    print(f"完成，用时 {time.time() - t_start:.1f}s", flush=True)
    print("文件:", sorted(p.name + f' ({p.stat().st_size // 1024}KB)' for p in DATA.iterdir()), flush=True)
