extends Node3D
## Alpine Snowboard — showcase + validation scene for AlpineProps (src/world/props.gd).
##
## Run headless for interface/geometry checks:
##   Godot --headless --path . res://tests/test_props.tscn
## Run windowed to render the multi-angle showcase (screenshots/props_*.png):
##   Godot --path . res://tests/test_props.tscn --resolution 1440x900

const SHOT_DIR := "res://screenshots/"
const ALL_KINDS: Array[String] = [
    "chalet", "restaurant", "service_center", "station", "snow_cannon",
    "snow_fence", "signpost", "piste_marker", "summit_cross", "arch",
    "village", "lift_chair", "railing",
]
const CHALET_TRI_LIMIT := 15000

var cam: Camera3D
var _fails: int = 0
var _checks: int = 0


func _ready() -> void:
    if DisplayServer.get_name() == "headless":
        await _validate()
        await _cleanup()
        return
    _build_world()
    await get_tree().process_frame
    await get_tree().process_frame
    await _run_shots()
    await _cleanup()


# ===========================================================================
#  Headless validation
# ===========================================================================
func _check(cond: bool, msg: String) -> void:
    _checks += 1
    if not cond:
        _fails += 1
        push_error("VALIDATION FAILED: " + msg)
        print("FAIL: ", msg)


func _collect_labels(n: Node, out: Array) -> void:
    if n is Label3D:
        out.append(n)
    for c in n.get_children():
        _collect_labels(c, out)


func _validate() -> void:
    print("=== AlpineProps validation ===")
    _check(AlpineProps.kind_exists("chalet"), "kind_exists(chalet)")
    _check(AlpineProps.list_kinds().size() >= 13, "list_kinds size")
    var total_tris: int = 0
    for k in ALL_KINDS:
        var n: Node3D = AlpineProps.build(k, {})
        _check(n != null and n is Node3D, "build(%s) returns Node3D" % k)
        if n == null:
            continue
        var tris: int = int(n.get_meta("tri_count", -1))
        var front: String = str(n.get_meta("front", ""))
        _check(tris > 0, "build(%s) tri_count > 0 (got %d)" % [k, tris])
        _check(front == "-Z", "build(%s) meta front == -Z" % k)
        _check(n.get_meta("kind", "") == k, "build(%s) meta kind" % k)
        total_tris += tris
        var labels: Array = []
        _collect_labels(n, labels)
        var bad_facing: int = 0
        var bad_ds: int = 0
        for l in labels:
            var lab: Label3D = l
            if lab.double_sided:
                bad_ds += 1
            var f: Vector3 = lab.transform.basis.z.normalized()
            # every label must face outward; side-wall signs (|x| ~ 1) are fine,
            # but nothing may face backwards (+Z).
            if f.dot(Vector3(0, 0, -1)) < 0.25 and absf(f.x) < 0.8:
                bad_facing += 1
        _check(bad_ds == 0, "%s labels must not be double-sided" % k)
        _check(bad_facing == 0, "%s labels must face -Z (bad=%d)" % [k, bad_facing])
        print("  %-14s tris=%6d  labels=%2d  children=%2d" % [k, tris, labels.size(), n.get_child_count()])
        if k == "chalet":
            _check(tris < CHALET_TRI_LIMIT, "chalet tris %d must be < %d" % [tris, CHALET_TRI_LIMIT])
        n.free()
    print("  total default-kind tris=", total_tris)

    # --- option coverage ---------------------------------------------------
    var st: Node3D = AlpineProps.build("station", {
        "lift_name": "GIPFELBAHN", "lift_en": "全景缆车", "accent": Color("#e5483d"),
        "is_top": false, "length": 20.0, "lights": false, "elevation": "1 620 m",
    })
    _check(st.get_meta("lift_name", "") == "GIPFELBAHN", "station lift_name meta")
    _check(st.get_meta("is_top", true) == false, "station is_top meta")
    _check(absf(float(st.get_meta("length", 0.0)) - 20.0) < 0.01, "station length meta")
    var st_labels: Array = []
    _collect_labels(st, st_labels)
    _check(st_labels.size() >= 6, "station sign labels present (%d)" % st_labels.size())
    print("  station(custom) tris=", st.get_meta("tri_count", -1), " labels=", st_labels.size())
    st.free()
    # station name with CJK fallback font
    var st_cn: Node3D = AlpineProps.build("station", {"lift_name": "云顶索道", "is_top": true, "length": 14.0, "lights": false})
    _check(int(st_cn.get_meta("tri_count", 0)) > 0, "station CJK name builds")
    st_cn.free()

    # signpost: custom items incl. arrows ← → ↑, #hex colour
    var sp: Node3D = AlpineProps.build("signpost", {
        "title": "雪道指引", "resort": "ALPENBLICK",
        "items": [
            {"text": "2 全景雪道", "de": "PANORAMAWEG", "distance": "1.2 km", "color": "#2f8cff", "arrow": "←"},
            {"text": "4 森林雪道", "de": "WALDPISTE", "distance": "0.8 km", "color": "#e5483d", "arrow": "→"},
            {"text": "7 专家雪道", "de": "GIPFELABFAHRT", "distance": "2.4 km", "color": "#141a22", "arrow": "↑"},
            {"text": "1 山谷雪道", "de": "TALABFAHRT", "distance": "3.6 km", "color": "orange", "arrow": "up"},
            {"text": "9 家庭雪道", "de": "FAMILIENWEG", "distance": "450 m", "color": "green", "arrow": "right"},
        ],
    })
    var sp_labels: Array = []
    _collect_labels(sp, sp_labels)
    _check(sp_labels.size() >= 13, "signpost custom labels (%d)" % sp_labels.size())
    var found_cn: bool = false
    var found_de: bool = false
    for l in sp_labels:
        var t: String = (l as Label3D).text
        if t.contains("全景雪道"):
            found_cn = true
        if t.contains("PANORAMAWEG"):
            found_de = true
    _check(found_cn, "signpost contains Chinese trail name")
    _check(found_de, "signpost contains German trail name")
    print("  signpost(custom 5 items) tris=", sp.get_meta("tri_count", -1), " labels=", sp_labels.size())
    sp.free()

    # fence / arch wide option limits
    var f1: Node3D = AlpineProps.build("snow_fence", {"length": 6.0, "spacing": 2.0})
    var f2: Node3D = AlpineProps.build("snow_fence", {"length": 64.0})
    _check(int(f2.get_meta("tri_count", 0)) > int(f1.get_meta("tri_count", 0)), "snow_fence length scales")
    print("  snow_fence 6m tris=", f1.get_meta("tri_count", -1), " 64m tris=", f2.get_meta("tri_count", -1))
    f1.free()
    f2.free()
    var a1: Node3D = AlpineProps.build("arch", {"width": 9.0, "title": "缆车乘坐区", "subtitle": "LIFT BOARDING"})
    _check(int(a1.get_meta("tri_count", 0)) > 0, "arch width=9 builds")
    a1.free()

    # village composition
    var v: Node3D = AlpineProps.build("village", {"count": 2, "lights": false})
    _check(v.get_child_count() == 3, "village(count=2) has 2 houses + chapel, got %d" % v.get_child_count())
    var v_all: Node3D = AlpineProps.build("village", {"count": 6, "lights": false})
    _check(v_all.get_child_count() == 7, "village(count=6) has 7 children")
    print("  village 6 houses+chapel tris=", v_all.get_meta("tri_count", -1))
    v.free()
    v_all.free()

    # helpers
    var sign: Node3D = AlpineProps.build_station_sign("GIPFELBAHN", true, "#ef7d25", "全景缆车 · PANORAMABAHN")
    _check(sign != null and sign.get_child_count() >= 4, "build_station_sign works")
    sign.free()
    var ground: MeshInstance3D = AlpineProps.build_ground({"size": Vector2(40, 30), "grid": 12, "mounds": 1.5})
    _check(ground != null and ground.mesh != null, "build_ground works")
    ground.free()
    print("=== validation: %d checks, %d failed ===" % [_checks, _fails])
    if _fails == 0:
        print("PROPS_HEADLESS_OK")
    else:
        print("PROPS_HEADLESS_FAILED")


# ===========================================================================
#  Windowed showcase world
# ===========================================================================
func _build_world() -> void:
    _setup_env()
    var ground: MeshInstance3D = AlpineProps.build_ground({"size": Vector2(180.0, 140.0), "grid": 48, "mounds": 0.0})
    ground.position = Vector3(0, 0, -4)
    add_child(ground)
    _add_snow_fields()

    # ---- hero resort arrangement (front = camera side = -Z) ----
    _place("restaurant", {"name": "GIPFELSTUBE", "subtitle": "山顶餐厅 · 全景露台"}, Vector3(17.4, 0, -4.0))
    _place("service_center", {"name": "ALPINE SERVICE", "name_cn": "滑雪服务中心", "accent_color": "#ef7d25"}, Vector3(-17.6, 0, -3.8))
    _place("station", {
        "lift_name": "GIPFELBAHN", "lift_subtitle": "全景缆车 · PANORAMABAHN", "elevation": "2 486 m",
        "accent_color": "#ef7d25", "is_top": true, "length": 18.0,
    }, Vector3(0, 0, -4.0))
    _place("arch", {"title": "缆车乘坐区", "subtitle": "Gipfelbahn · 山谷缆车", "accent_color": "#ef7d25", "width": 9.0}, Vector3(0, 0, -16.6))
    _place("chalet", {"name": "CHALET ALPENRUH", "number": "12", "lights": true}, Vector3(7.9, 0, -24.0), 9.0)
    _place("signpost", {}, Vector3(1.7, 0, -25.5), 0.0)
    _place("snow_cannon", {}, Vector3(-1.6, 0, -19.3), -14.0)
    _place("snow_fence", {"length": 8.0}, Vector3(-7.0, 0, -20.6))
    _place("piste_marker", {"number": "1", "color": "orange"}, Vector3(5.3, 0, -20.9))
    _place("piste_marker", {"number": "2", "color": "blue"}, Vector3(-6.3, 0, -22.4))
    _place("piste_marker", {"number": "3", "color": "orange"}, Vector3(-12.5, 0, -19.2))
    _place("summit_cross", {"height": 8.0, "name": "ALPENKREUZ", "elevation": "2 486 m ü. M."}, Vector3(-11.8, 0, -22.6), 10.0)
    _place("lift_chair", {}, Vector3(-6.6, 0.20, -10.68))

    # ---- far village + chapel ----
    var village: Node3D = AlpineProps.build("village", {"count": 5, "lights": false, "chapel": true, "spread": 1.0})
    village.position = Vector3(-6.5, 0, 25.5)
    village.scale = Vector3.ONE * 0.92
    add_child(village)
    print("PROP village tris=", village.get_meta("tri_count", -1), " children=", village.get_child_count())

    _make_lift_line()
    _add_mountains()
    _add_trees()

    cam = Camera3D.new()
    cam.name = "ShowcaseCamera"
    cam.near = 0.1
    cam.far = 600.0
    cam.current = true
    add_child(cam)


func _settle(seconds: float) -> void:
    await get_tree().create_timer(seconds).timeout


func _place(kind: String, opts: Dictionary, pos: Vector3, yaw: float = 0.0) -> Node3D:
    var n: Node3D = AlpineProps.build(kind, opts)
    n.position = pos
    n.rotation.y = deg_to_rad(yaw)
    add_child(n)
    print("PROP %-14s tris=%6d children=%2d" % [kind, int(n.get_meta("tri_count", -1)), n.get_child_count()])
    return n


func _run_shots() -> void:
    var shots: Array = [
        {"file": "props_test.png", "pos": Vector3(0.8, 10.8, -45.5), "target": Vector3(0.5, 5.0, -7.0), "fov": 50.0},
        {"file": "props_chalet.png", "pos": Vector3(15.4, 5.7, -38.6), "target": Vector3(7.3, 4.15, -24.2), "fov": 43.5},
        {"file": "props_station.png", "pos": Vector3(-4.2, 5.9, -28.8), "target": Vector3(0.4, 4.25, -9.4), "fov": 55.0},
        {"file": "props_lift_chair.png", "pos": Vector3(-9.6, 3.3, -17.8), "target": Vector3(-6.6, 2.6, -11.2), "fov": 38.0},
        {"file": "props_restaurant.png", "pos": Vector3(22.4, 5.0, -27.6), "target": Vector3(17.6, 4.5, -10.8), "fov": 50.0},
        {"file": "props_service.png", "pos": Vector3(-14.9, 6.0, -27.0), "target": Vector3(-17.8, 5.1, -8.0), "fov": 50.5},
        {"file": "props_signpost.png", "pos": Vector3(0.5, 2.55, -31.0), "target": Vector3(1.72, 2.25, -25.5), "fov": 40.0},
        {"file": "props_snow_cannon.png", "pos": Vector3(-0.6, 2.25, -25.0), "target": Vector3(-1.7, 1.55, -19.4), "fov": 42.0},
        {"file": "props_fence_marker.png", "pos": Vector3(-7.4, 1.85, -24.7), "target": Vector3(-7.95, 1.1, -20.8), "fov": 46.0},
        {"file": "props_village.png", "pos": Vector3(-2.2, 7.2, 9.5), "target": Vector3(-6.5, 6.2, 26.5), "fov": 54.0},
    ]
    for s in shots:
        cam.fov = float(s["fov"])
        cam.position = s["pos"]
        cam.look_at(s["target"], Vector3.UP)
        await _settle(0.42)
        await RenderingServer.frame_post_draw
        var img: Image = get_viewport().get_texture().get_image()
        var path: String = SHOT_DIR + str(s["file"])
        var err: int = img.save_png(path)
        print("SHOT %s %s err=%d" % [path, str(img.get_size()), err])
    print("PROPS_TEST_OK")


# ===========================================================================
#  Environment
# ===========================================================================
func _setup_env() -> void:
    var env := Environment.new()
    env.background_mode = Environment.BG_SKY
    var sky := Sky.new()
    var sm := ProceduralSkyMaterial.new()
    sm.sky_top_color = Color(0.10, 0.26, 0.55)
    sm.sky_horizon_color = Color(0.88, 0.79, 0.68)
    sm.sky_curve = 0.13
    sm.ground_bottom_color = Color(0.56, 0.63, 0.75)
    sm.ground_horizon_color = Color(0.83, 0.84, 0.86)
    sm.sun_angle_max = 20.0
    sm.sun_curve = 0.08
    sky.sky_material = sm
    env.sky = sky
    env.ambient_light_source = Environment.AMBIENT_SOURCE_SKY
    env.ambient_light_energy = 0.62
    env.ambient_light_sky_contribution = 1.0
    env.ambient_light_color = Color(0.62, 0.72, 0.9)
    env.tonemap_mode = Environment.TONE_MAPPER_ACES
    env.tonemap_exposure = 0.80
    env.tonemap_white = 1.12
    env.ssao_enabled = true
    env.ssao_radius = 1.2
    env.ssao_intensity = 2.0
    env.ssao_power = 1.4
    env.glow_enabled = true
    env.glow_intensity = 0.5
    env.glow_bloom = 0.06
    env.glow_hdr_threshold = 1.05
    env.fog_enabled = true
    env.fog_light_color = Color(0.78, 0.83, 0.90)
    env.fog_density = 0.0026
    env.fog_sky_affect = 0.22
    env.fog_sun_scatter = 0.25
    env.adjustment_enabled = true
    env.adjustment_contrast = 1.05
    env.adjustment_saturation = 1.06
    env.adjustment_brightness = 1.0
    var we := WorldEnvironment.new()
    we.name = "WorldEnvironment"
    we.environment = env
    add_child(we)
    var sun := DirectionalLight3D.new()
    sun.name = "WarmSun"
    sun.rotation_degrees = Vector3(-23.0, 205.0, 0.0)
    sun.light_color = Color(1.0, 0.82, 0.64)
    sun.light_energy = 1.72
    sun.shadow_enabled = true
    sun.directional_shadow_max_distance = 95.0
    sun.directional_shadow_mode = DirectionalLight3D.SHADOW_PARALLEL_4_SPLITS
    sun.directional_shadow_blend_splits = true
    sun.shadow_blur = 1.6
    sun.shadow_bias = 0.035
    sun.shadow_normal_bias = 1.6
    add_child(sun)
    var fill := DirectionalLight3D.new()
    fill.name = "CoolSkyFill"
    fill.rotation_degrees = Vector3(-34.0, 26.0, 0.0)
    fill.light_color = Color(0.60, 0.74, 1.0)
    fill.light_energy = 0.28
    fill.shadow_enabled = false
    add_child(fill)


# ===========================================================================
#  Test-only set dressing: snow fields, trees, distant mountains, lift cable
# ===========================================================================
func _add_snow_fields() -> void:
    # soft, low snow berms at the edge of the play area (flat centre)
    var b: AlpineProps.Batch = AlpineProps.Batch.new()
    var berms: Array = [
        [Vector3(-40, -0.2, -30), Vector3(11, 1.4, 6)], [Vector3(40, -0.2, -32), Vector3(12, 1.5, 6)],
        [Vector3(-46, -0.3, 6), Vector3(8, 1.8, 14)], [Vector3(46, -0.3, 8), Vector3(8, 1.8, 14)],
        [Vector3(-30, -0.3, 38), Vector3(15, 2.0, 8)], [Vector3(30, -0.3, 40), Vector3(15, 2.0, 8)],
        [Vector3(0, -0.4, 46), Vector3(20, 2.2, 8)],
        [Vector3(-25, -0.1, -10), Vector3(6, 0.45, 2.2)], [Vector3(28, -0.1, -12), Vector3(6, 0.42, 2.0)],
        [Vector3(-17.5, -0.05, -31), Vector3(4.6, 0.5, 2.2)], [Vector3(20.5, -0.05, -30.5), Vector3(4.6, 0.5, 2.0)],
        [Vector3(-11.0, -0.1, 13.0), Vector3(4.6, 0.45, 2.0)], [Vector3(6.2, -0.1, 14.8), Vector3(4.0, 0.55, 1.8)],
        [Vector3(-20.0, -0.1, 14.2), Vector3(4.2, 0.5, 1.9)], [Vector3(17.5, -0.1, 12.0), Vector3(3.8, 0.5, 1.8)],
    ]
    for bm in berms:
        AlpineProps._ellipsoid(b, "snow", bm[0], bm[1], 16, 6)
    b.commit(self, false, "SnowBerms")


func _add_rock_cluster(b: AlpineProps.Batch, pos: Vector3, s: float, rng: RandomNumberGenerator) -> void:
    for k in range(3):
        var off := Vector3((rng.randf() - 0.5) * 1.3 * s, 0.25 * s, (rng.randf() - 0.5) * 1.1 * s)
        var rad := Vector3((0.6 + rng.randf() * 0.4) * s, (0.42 + rng.randf() * 0.3) * s, (0.55 + rng.randf() * 0.35) * s)
        AlpineProps._ellipsoid(b, "stone_dark", pos + off, rad, 10, 5, Basis(Vector3.UP, rng.randf() * 3.0))
    AlpineProps._ellipsoid(b, "snow", pos + Vector3(0.1, 0.72 * s, 0.0), Vector3(0.82 * s, 0.22 * s, 0.7 * s), 12, 5)
    AlpineProps._drift(b, pos + Vector3(-0.2, 0.05, 0.1), 1.3 * s, 0.24 * s, 0.95 * s)


func _add_tree_to_batch(b: AlpineProps.Batch, pos: Vector3, s: float, rng: RandomNumberGenerator) -> void:
    # trunk
    AlpineProps._cyl(b, "wood_dark", pos + Vector3(0, -0.1, 0), pos + Vector3(0, 1.5 * s, 0), 0.19 * s, 0.08 * s, 7, true)
    # 5 snow-laden conifer tiers
    for i in range(5):
        var t: float = float(i) / 4.0
        var y0: float = (0.85 + 1.42 * float(i)) * s
        var r: float = (1.58 - 0.26 * float(i)) * s * (0.9 + rng.randf() * 0.18)
        var h: float = (2.25 - 0.12 * float(i)) * s
        AlpineProps._cyl(b, "foliage", pos + Vector3(0, y0, 0), pos + Vector3(0, y0 + h, 0), r, 0.03 * s, 9, false)
        AlpineProps._cyl(b, "snow", pos + Vector3(0, y0 + h * 0.72, 0), pos + Vector3(0, y0 + h * 1.035, 0), r * 0.45, 0.025 * s, 9, false)
    # snow mound at the base
    AlpineProps._drift(b, pos + Vector3(0, 0.0, 0), 1.35 * s, 0.22 * s, 1.15 * s)


func _add_trees() -> void:
    var rng := RandomNumberGenerator.new()
    rng.seed = 20261227
    var b: AlpineProps.Batch = AlpineProps.Batch.new()
    var tree_list: Array = [
        [Vector3(17.8, 0, -29.4), 1.0], [Vector3(27.6, 0, -29.0), 1.05], [Vector3(28.8, 0, -13.2), 0.85],
        [Vector3(-16.4, 0, -27.6), 1.05], [Vector3(-22.2, 0, -23.8), 1.2], [Vector3(-25.8, 0, -15.8), 0.9],
        [Vector3(29.6, 0, -9.6), 1.2], [Vector3(-30.4, 0, -6.0), 1.25],
        [Vector3(9.8, 0, 10.8), 1.25], [Vector3(-17.4, 0, 12.6), 1.15], [Vector3(15.6, 0, 13.2), 1.3],
        [Vector3(-27.6, 0, 12.0), 1.2], [Vector3(23.6, 0, 8.4), 1.15], [Vector3(-25.8, 0, 8.4), 1.2],
        [Vector3(35.4, 0, 2.6), 1.15], [Vector3(-36.4, 0, 2.8), 1.2], [Vector3(-19.0, 0, -32.0), 0.95],
        [Vector3(20.2, 0, -32.6), 1.0], [Vector3(32.0, 0, -19.0), 1.0], [Vector3(-32.4, 0, -18.4), 1.0],
        [Vector3(38.5, 0, -12.0), 1.1], [Vector3(-40.0, 0, -11.0), 1.1],
    ]
    for tr in tree_list:
        _add_tree_to_batch(b, tr[0], float(tr[1]), rng)
    # small rock/snow outcrops
    var rocks: Array = [
        [Vector3(20.0, 0, -26.6), 0.9], [Vector3(-15.0, 0, -30.2), 0.95], [Vector3(-27.0, 0, -20.4), 1.0],
        [Vector3(28.2, 0, -22.6), 1.0], [Vector3(1.0, 0, 10.6), 0.8], [Vector3(18.0, 0, 9.8), 0.9],
        [Vector3(-12.2, 0, 9.2), 0.7], [Vector3(-39.0, 0, -24.0), 1.3], [Vector3(41.0, 0, -25.0), 1.4],
    ]
    for rk in rocks:
        _add_rock_cluster(b, rk[0], float(rk[1]), rng)
    b.commit(self, true, "TreesAndRocks")


func _add_mountains() -> void:
    var rng := RandomNumberGenerator.new()
    rng.seed = 7731
    var b: AlpineProps.Batch = AlpineProps.Batch.new()
    # two hazy alpine ridgelines — low, wide massifs softened by distance fog
    var peaks: Array = [
        [-150.0, 188.0, 31.0, 50.0], [-112.0, 168.0, 25.0, 43.0], [-78.0, 192.0, 35.0, 56.0],
        [-42.0, 174.0, 26.0, 45.0], [-8.0, 198.0, 38.0, 60.0], [28.0, 176.0, 26.0, 45.0],
        [64.0, 190.0, 33.0, 54.0], [102.0, 172.0, 25.0, 43.0], [138.0, 186.0, 30.0, 50.0],
        [176.0, 198.0, 28.0, 48.0],
        [-96.0, 134.0, 17.0, 39.0], [-58.0, 128.0, 15.0, 36.0], [-20.0, 138.0, 19.0, 41.0],
        [16.0, 130.0, 15.0, 36.0], [52.0, 136.0, 18.0, 39.0], [88.0, 127.0, 14.0, 35.0],
        [124.0, 137.0, 17.0, 38.0],
    ]
    for pk in peaks:
        var px: float = float(pk[0])
        var pz: float = float(pk[1])
        var ph: float = float(pk[2])
        var pr: float = float(pk[3])
        var lean_x: float = (rng.randf() - 0.5) * 12.0
        AlpineProps._cyl(b, "snow", Vector3(px, -5.0, pz), Vector3(px + lean_x, ph, pz + 4.0), pr, 0.45, 7, true)
        # rocky buttress on the camera-facing flank (softened by fog)
        AlpineProps._cyl(b, "stone_dark", Vector3(px - pr * 0.30, -5.0, pz - pr * 0.58), Vector3(px - pr * 0.22 + lean_x * 0.3, ph * 0.62, pz - pr * 0.12), pr * 0.44, 0.45, 6, true)
    # snow-tipped spruce forest band behind the village
    for k in range(118):
        var fx: float = -102.0 + 204.0 * float(k) / 117.0 + rng.randf_range(-1.7, 1.7)
        var fz: float = 68.0 + rng.randf_range(-6.0, 8.0) + absf(fx) * 0.07
        var fh: float = rng.randf_range(5.5, 12.5)
        var fr: float = fh * rng.randf_range(0.29, 0.40)
        AlpineProps._cyl(b, "foliage", Vector3(fx, -2.5, fz), Vector3(fx, fh, fz + 1.2), fr, 0.22, 7, false)
        if k % 4 == 0:
            AlpineProps._cyl(b, "snow", Vector3(fx, fh * 0.76, fz + 0.8), Vector3(fx, fh + 0.30, fz + 1.3), fr * 0.33, 0.16, 7, false)
    # rolling white foothills to hide the horizon line
    for k in range(9):
        var hx: float = -80.0 + 20.0 * float(k)
        AlpineProps._ellipsoid(b, "snow", Vector3(hx + rng.randf_range(-4, 4), -2.6, 52.0 + rng.randf_range(-3, 4)), Vector3(17.0, 6.2, 10.0), 14, 6)
    b.commit(self, false, "Mountains")


func _make_lift_line() -> void:
    var root := Node3D.new()
    root.name = "TestLiftLine"
    var b: AlpineProps.Batch = AlpineProps.Batch.new()
    var x: float = -6.6
    var z0: float = -14.4
    var z1: float = 0.7
    var top_y: float = 5.35
    var cable_y: float = 4.66
    var accent: String = AlpineProps._paint_key(Color("#ef7d25"))
    for z in [z0, z1]:
        AlpineProps._box(b, "stone_dark", Vector3(x, 0.18, z), Vector3(0.72, 0.36, 0.72))
        AlpineProps._drift(b, Vector3(x, 0.0, z), 0.62, 0.16, 0.52)
        AlpineProps._cyl(b, "metal_dark", Vector3(x, 0.30, z), Vector3(x, top_y, z), 0.14, 0.10, 12, true)
        AlpineProps._box(b, accent, Vector3(x, 1.05, z), Vector3(0.34, 0.17, 0.34))
        AlpineProps._box(b, "metal_steel", Vector3(x, top_y - 0.06, z), Vector3(1.85, 0.14, 0.24))
        AlpineProps._cyl(b, "metal_steel", Vector3(x - 0.62, top_y - 0.06, z), Vector3(x - 0.38, top_y - 0.06, z), 0.19, 0.19, 14, true)
        AlpineProps._cyl(b, "metal_steel", Vector3(x + 0.38, top_y - 0.06, z), Vector3(x + 0.62, top_y - 0.06, z), 0.19, 0.19, 14, true)
        AlpineProps._cyl(b, "metal_steel", Vector3(x - 0.23, cable_y - 0.18, z), Vector3(x + 0.23, cable_y - 0.18, z), 0.20, 0.20, 14, true)
        AlpineProps._cyl(b, "metal_dark", Vector3(x - 0.27, cable_y - 0.18, z), Vector3(x + 0.27, cable_y - 0.18, z), 0.055, 0.055, 10, true)
        AlpineProps._snow_patch(b, Vector3(x, top_y + 0.14, z), Vector3(0.74, 0.075, 0.19), 10, 4)
    AlpineProps._cyl(b, "iron", Vector3(x, cable_y, z0 - 0.16), Vector3(x, cable_y, z1 + 0.16), 0.035, 0.035, 8, true)
    # tension weight / small tie-down near the far pole
    AlpineProps._box(b, "metal_dark", Vector3(x + 0.55, 0.16, z1 + 0.45), Vector3(0.5, 0.32, 0.55))
    AlpineProps._snow_patch(b, Vector3(x + 0.55, 0.36, z1 + 0.45), Vector3(0.30, 0.06, 0.31), 10, 4)
    b.commit(root)
    add_child(root)


# ===========================================================================
#  Teardown (free caches so the renderer exits without RID leaks)
# ===========================================================================
func _cleanup() -> void:
    cam = null
    for c in get_children():
        c.queue_free()
    await get_tree().process_frame
    await get_tree().process_frame
    AlpineProps.clear_caches()
    await get_tree().process_frame
    await get_tree().process_frame
    if _fails > 0:
        get_tree().quit(1)
    else:
        get_tree().quit(0)
