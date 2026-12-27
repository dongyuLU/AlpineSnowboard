class_name AlpineWorld
extends Node3D
## 晶峰雪场 — 世界构建与查询中心。
## 负责环境光照、地形 LOD、森林岩石、雪道标识、设施建筑、碰撞与雪道查询。
## 缆车系统与角色/相机由主控制器另行创建并接入。

const DATA_DIR := "res://data/"
const TEX_DIR := "res://assets/textures/"
const SUN_DIR := Vector3(0.86, 0.48, 0.20)  # 指向太阳（东偏南，约 29° 高度角，冬日侧光）
const ALT_OFFSET := 0.0

var quality := 2
var world_data: Dictionary = {}
var vegetation: Dictionary = {}
var trails: Array = []
var trail_by_number: Dictionary = {}
var lifts_data: Array = []
var signs_data: Array = []
var arches_data: Array = []
var landmarks_data: Array = []
var cannons_data: Array = []
var nets_data: Array = []
var pads_data: Array = []
var meta: Dictionary = {}

var terrain: AlpineTerrain
var env_node: WorldEnvironment
var environment: Environment
var sky: Sky
var sky_mat: ShaderMaterial
var sun: DirectionalLight3D
var terrain_material: ShaderMaterial
var forest: Node3D
var decor: Node3D
var props_root: Node3D
var lift_system: Node3D
var _built := false
var _obstacle_grid: Dictionary = {}
var _grid_cell := 24.0
var _last_cam_pos := Vector3(1e9, 0.0, 0.0)
var _lod_timer := 0.0
var _build_times: Dictionary = {}
var building_obstacles: Array = []
var _rng := RandomNumberGenerator.new()
var _quality_labels := ["低", "中", "高", "极高"]
var _arch_marker: MeshInstance3D
var _summit_pos := Vector3(-620.0, 3010.0, -1260.0)
var _summit_alt := 3010.0
var _num_trees := 0
var _num_rocks := 0


func _ready() -> void:
	process_mode = Node.PROCESS_MODE_PAUSABLE
	_rng.seed = 20261227
	_load_data()
	set_process(true)
	build_all()


func _load_json(path: String) -> Variant:
	if not FileAccess.file_exists(path):
		push_error("AlpineWorld: missing %s" % path)
		return {}
	var txt := FileAccess.get_file_as_string(path)
	var parsed: Variant = JSON.parse_string(txt)
	return parsed


func _load_data() -> void:
	var t0 := Time.get_ticks_msec()
	world_data = _load_json(DATA_DIR + "world.json")
	vegetation = _load_json(DATA_DIR + "vegetation.json")
	if not (world_data is Dictionary):
		push_error("AlpineWorld: world.json invalid")
		return
	trails = world_data.get("trails", [])
	for t in trails:
		trail_by_number[int(t["number"])] = t
	lifts_data = world_data.get("lifts", [])
	signs_data = world_data.get("signposts", [])
	arches_data = world_data.get("arches", [])
	landmarks_data = world_data.get("landmarks", [])
	cannons_data = world_data.get("snow_cannons", [])
	nets_data = world_data.get("nets", [])
	pads_data = world_data.get("pads", [])
	meta = world_data.get("meta", {})
	_build_times["load_json_ms"] = Time.get_ticks_msec() - t0


func build_all() -> void:
	var t0 := Time.get_ticks_msec()
	_build_environment()
	_build_terrain()
	_build_static_obstacles()
	_build_forest()
	_build_decor()
	_build_props()
	_build_lifts()
	_built = true
	_build_times["build_ms"] = Time.get_ticks_msec() - t0
	if OS.has_feature("editor") or OS.is_debug_build():
		print("[AlpineWorld] built in %d ms %s" % [Time.get_ticks_msec() - t0, JSON.stringify(_build_times)])


# ===========================================================================
#  环境 / 天空 / 光照
# ===========================================================================
func _build_environment() -> void:
	sky_mat = ShaderMaterial.new()
	sky_mat.shader = load("res://src/shaders/sky.gdshader")
	sky_mat.set_shader_parameter("sun_dir", SUN_DIR)
	sky_mat.set_shader_parameter("zenith_color", Color(0.032, 0.11, 0.34))
	sky_mat.set_shader_parameter("mid_color", Color(0.115, 0.33, 0.69))
	sky_mat.set_shader_parameter("horizon_color", Color(0.58, 0.75, 0.92))
	sky_mat.set_shader_parameter("sun_color", Color(1.0, 0.87, 0.66))
	sky_mat.set_shader_parameter("cloud_amount", 0.28)
	sky_mat.set_shader_parameter("exposure", 1.0)
	sky = Sky.new()
	sky.sky_material = sky_mat
	sky.radiance_size = Sky.RADIANCE_SIZE_256
	sky.process_mode = Sky.PROCESS_MODE_QUALITY

	environment = Environment.new()
	environment.background_mode = Environment.BG_SKY
	environment.sky = sky
	environment.ambient_light_source = Environment.AMBIENT_SOURCE_SKY
	environment.ambient_light_energy = 0.58
	environment.ambient_light_sky_contribution = 1.0
	environment.reflected_light_source = Environment.REFLECTION_SOURCE_SKY
	environment.tonemap_mode = Environment.TONE_MAPPER_ACES
	environment.tonemap_exposure = 0.94
	environment.tonemap_white = 6.0
	environment.glow_enabled = true
	environment.glow_intensity = 0.28
	environment.glow_strength = 0.85
	environment.glow_bloom = 0.04
	environment.glow_hdr_threshold = 1.15
	environment.glow_hdr_scale = 1.2
	environment.glow_blend_mode = Environment.GLOW_BLEND_MODE_SOFTLIGHT
	environment.fog_enabled = true
	environment.fog_mode = Environment.FOG_MODE_EXPONENTIAL
	environment.fog_density = 0.000060
	environment.fog_light_color = Color(0.53, 0.70, 0.90)
	environment.fog_light_energy = 0.76
	environment.fog_sun_scatter = 0.24
	environment.fog_aerial_perspective = 0.24
	environment.fog_sky_affect = 0.14
	environment.ssao_enabled = true
	environment.ssao_radius = 2.2
	environment.ssao_intensity = 1.5
	environment.ssao_power = 1.4
	environment.ssao_detail = 0.6
	environment.ssao_light_affect = 0.08
	environment.adjustment_enabled = true
	environment.adjustment_brightness = 1.0
	environment.adjustment_contrast = 1.08
	environment.adjustment_saturation = 1.12

	env_node = WorldEnvironment.new()
	env_node.name = "WorldEnvironment"
	env_node.environment = environment
	add_child(env_node)

	sun = DirectionalLight3D.new()
	sun.name = "Sun"
	sun.light_color = Color(1.0, 0.92, 0.79)
	sun.light_energy = 2.25
	sun.light_specular = 0.85
	sun.shadow_enabled = true
	sun.directional_shadow_mode = DirectionalLight3D.SHADOW_PARALLEL_4_SPLITS
	sun.directional_shadow_split_1 = 0.07
	sun.directional_shadow_split_2 = 0.2
	sun.directional_shadow_split_3 = 0.48
	sun.directional_shadow_max_distance = 280.0
	sun.directional_shadow_fade_start = 0.86
	sun.directional_shadow_pancake_size = 24.0
	sun.shadow_bias = 0.035
	sun.shadow_normal_bias = 1.2
	sun.shadow_blur = 0.85
	sun.shadow_opacity = 0.94
	sun.light_angular_distance = 0.0
	add_child(sun)
	sun.position = Vector3(0.0, 5000.0, 0.0)
	sun.look_at(sun.position - SUN_DIR, Vector3.UP)
	_apply_quality_to_environment(quality)


func _apply_quality_to_environment(q: int) -> void:
	if sun == null:
		return
	var shadow_dists := [110.0, 180.0, 280.0, 400.0]
	sun.directional_shadow_max_distance = shadow_dists[q]
	sun.directional_shadow_split_1 = 0.07
	sun.directional_shadow_split_2 = 0.22 if q < 3 else 0.2
	sun.directional_shadow_split_3 = 0.5 if q < 2 else 0.48
	if environment != null:
		environment.ssao_enabled = q >= 1
		environment.ssao_intensity = [0.0, 1.2, 1.5, 1.8][q]
		environment.glow_enabled = true
		environment.fog_density = [0.00005, 0.000060, 0.000060, 0.000054][q]
	var vp := get_viewport()
	if vp != null:
		match q:
			0:
				vp.msaa_3d = Viewport.MSAA_DISABLED
				vp.scaling_3d_scale = 0.8
				vp.screen_space_aa = Viewport.SCREEN_SPACE_AA_FXAA
			1:
				vp.msaa_3d = Viewport.MSAA_2X
				vp.scaling_3d_scale = 0.92
				vp.screen_space_aa = Viewport.SCREEN_SPACE_AA_FXAA
			2:
				vp.msaa_3d = Viewport.MSAA_4X
				vp.scaling_3d_scale = 1.0
				vp.screen_space_aa = Viewport.SCREEN_SPACE_AA_FXAA
			_:
				vp.msaa_3d = Viewport.MSAA_4X
				vp.scaling_3d_scale = 1.0
				vp.screen_space_aa = Viewport.SCREEN_SPACE_AA_FXAA


# ===========================================================================
#  地形
# ===========================================================================
func _build_terrain() -> void:
	var t0 := Time.get_ticks_msec()
	terrain_material = ShaderMaterial.new()
	terrain_material.shader = load("res://src/shaders/terrain.gdshader")
	var tex_names := {
		"snow_albedo": "snow_albedo.png", "snow_normal": "snow_normal.png", "snow_rough": "snow_roughness.png",
		"groomed_albedo": "snow_groomed_albedo.png", "groomed_normal": "snow_groomed_normal.png", "groomed_rough": "snow_groomed_roughness.png",
		"rock_albedo": "rock_albedo.png", "rock_normal": "rock_normal.png", "rock_rough": "rock_roughness.png",
	}
	for k in tex_names.keys():
		var path: String = TEX_DIR + tex_names[k]
		if ResourceLoader.exists(path):
			terrain_material.set_shader_parameter(k, load(path))
		else:
			push_warning("AlpineWorld: missing texture %s" % path)
	var mask_path := DATA_DIR + "terrain_mask.png"
	if ResourceLoader.exists(mask_path):
		terrain_material.set_shader_parameter("terrain_mask", load(mask_path))
	terrain_material.set_shader_parameter("half_size", 2048.0)
	terrain_material.set_shader_parameter("snow_tint", Color(0.94, 0.97, 1.0))
	terrain_material.set_shader_parameter("groom_tint", Color(0.985, 0.995, 1.0))
	terrain_material.set_shader_parameter("rock_tint", Color(0.58, 0.63, 0.73))
	terrain_material.set_shader_parameter("snow_brightness", 0.66)
	terrain_material.set_shader_parameter("normal_strength", 0.72)
	terrain = AlpineTerrain.new()
	terrain.name = "Terrain"
	add_child(terrain)
	terrain.setup(terrain_material, quality)
	_build_times["terrain_ms"] = Time.get_ticks_msec() - t0


# ===========================================================================
#  查询 API
# ===========================================================================
func get_height(x: float, z: float) -> float:
	return terrain.height(x, z)


func get_normal(x: float, z: float) -> Vector3:
	return terrain.normal(x, z)


func get_gradient(x: float, z: float) -> Vector2:
	return terrain.gradient(x, z)


func get_trail_number(x: float, z: float) -> int:
	return terrain.trail_number(x, z)


func get_trail(number: int) -> Dictionary:
	return trail_by_number.get(number, {})


func has_trail(number: int) -> bool:
	return trail_by_number.has(number)


func nearest_trail_point(pos: Vector3, prefer_number: int = 0) -> Dictionary:
	"""返回最近雪道中心线上的安全恢复点。"""
	var best: Dictionary = {}
	var best_d: float = 1e18
	for t in trails:
		var sm: Array = t.get("samples", [])
		var n: int = sm.size()
		for i in range(0, n, 2):
			var p: Array = sm[i]
			var dx: float = float(p[0]) - pos.x
			var dz: float = float(p[2]) - pos.z
			var d2: float = dx * dx + dz * dz
			if int(t["number"]) == prefer_number:
				d2 *= 0.35
			if d2 < best_d:
				best_d = d2
				var j: int = mini(i + 2, n - 1)
				var q: Array = sm[j]
				var tx: float = float(q[0]) - float(p[0])
				var tz: float = float(q[2]) - float(p[2])
				var l: float = sqrt(tx * tx + tz * tz)
				if l < 1e-5:
					tx = 0.0
					tz = 1.0
				else:
					tx /= l
					tz /= l
				best = {
					"position": Vector3(float(p[0]), terrain.height(float(p[0]), float(p[2])) + 0.02, float(p[2])),
					"tangent": Vector2(tx, tz),
					"trail": int(t["number"]),
					"index": i,
					"distance": sqrt(best_d),
				}
	return best


func nearest_lift_point(pos: Vector3) -> Dictionary:
	var best := {}
	var bd: float = 1e18
	for lf in lifts_data:
		var zone: Dictionary = lf["load_zone"]
		var dx: float = pos.x - float(zone["x"])
		var dz: float = pos.z - float(zone["z"])
		var d: float = sqrt(dx * dx + dz * dz)
		if d < bd:
			bd = d
			best = {"lift": lf, "distance": d, "zone": zone}
	return best


func get_zone_hint(pos: Vector3) -> Dictionary:
	"""供 HUD 判断附近是否有缆车上客区。"""
	for i in range(lifts_data.size()):
		var lf: Dictionary = lifts_data[i]
		var zone: Dictionary = lf["load_zone"]
		var dx: float = pos.x - float(zone["x"])
		var dz: float = pos.z - float(zone["z"])
		var r: float = float(zone.get("radius", 11.5))
		var d: float = sqrt(dx * dx + dz * dz)
		if d < r + 16.0:
			return {"lift_index": i, "lift": lf, "in_zone": d <= r, "distance": d, "radius": r}
	return {}


func get_trail_ahead(pos: Vector3, forward: Vector3) -> Dictionary:
	# 仅用于提示（可选）
	return {}


func _process(delta: float) -> void:
	if not _built:
		return
	_lod_timer -= delta
	if _lod_timer <= 0.0:
		_lod_timer = 0.12
		var cam := get_viewport().get_camera_3d()
		if cam != null:
			var cp := cam.global_position
			if terrain != null:
				terrain.update_lod(cp)
			if forest != null and forest.has_method("update_lod"):
				forest.update_lod(cp)
			_last_cam_pos = cp


# 以下构建函数在后续文件中逐步补齐
func _build_static_obstacles() -> void:
	var t0 := Time.get_ticks_msec()
	_obstacle_grid.clear()
	var trees: Array = vegetation.get("trees", [])
	_num_trees = trees.size()
	for tr in trees:
		_add_circle_obstacle("tree", float(tr["x"]), float(tr["z"]), float(tr.get("r", 0.5)))
	var rks: Array = vegetation.get("rocks", [])
	_num_rocks = rks.size()
	for rk in rks:
		_add_circle_obstacle("rock", float(rk["x"]), float(rk["z"]), float(rk.get("r", 0.7)))
	# 防护网：线段碰撞
	for net in nets_data:
		var pts: Array = net.get("points", [])
		for i in range(pts.size() - 1):
			var a: Array = pts[i]
			var b: Array = pts[i + 1]
			_add_segment_obstacle("net", float(a[0]), float(a[1]), float(b[0]), float(b[1]), 0.42)
	# 缆车塔架
	for lf in lifts_data:
		for tw in lf.get("towers", []):
			_add_circle_obstacle("tower", float(tw["x"]), float(tw["z"]), 1.15)
	# 建筑 / 造雪机
	for lm in landmarks_data:
		var k: String = str(lm.get("kind", ""))
		if k == "chalet":
			_add_circle_obstacle("building", float(lm["x"]), float(lm["z"]), 4.2 * float(lm.get("scale", 1.0)))
		elif k == "restaurant":
			_add_circle_obstacle("building", float(lm["x"]), float(lm["z"]), 7.4 * float(lm.get("scale", 1.0)))
		elif k == "service_center":
			_add_circle_obstacle("building", float(lm["x"]), float(lm["z"]), 7.0 * float(lm.get("scale", 1.0)))
	for cn in cannons_data:
		_add_circle_obstacle("cannon", float(cn["x"]), float(cn["z"]), 0.55)
	_build_times["obstacles_ms"] = Time.get_ticks_msec() - t0


func _grid_key(x: float, z: float) -> Vector2i:
	return Vector2i(int(floor(x / _grid_cell)), int(floor(z / _grid_cell)))


func _insert_obstacle_cells(col: Dictionary, minx: float, minz: float, maxx: float, maxz: float) -> void:
	var x0: int = int(floor(minx / _grid_cell))
	var x1: int = int(floor(maxx / _grid_cell))
	var z0: int = int(floor(minz / _grid_cell))
	var z1: int = int(floor(maxz / _grid_cell))
	for cz in range(z0, z1 + 1):
		for cx in range(x0, x1 + 1):
			var k: Vector2i = Vector2i(cx, cz)
			if not _obstacle_grid.has(k):
				_obstacle_grid[k] = []
			_obstacle_grid[k].append(col)


func _add_circle_obstacle(kind: String, x: float, z: float, r: float, extra: Dictionary = {}) -> void:
	var pad: float = 1.0
	var col := {"type": "circle", "kind": kind, "x": x, "z": z, "r": r}
	if not extra.is_empty():
		col.merge(extra)
	_insert_obstacle_cells(col, x - r - pad, z - r - pad, x + r + pad, z + r + pad)


func _add_segment_obstacle(kind: String, ax: float, az: float, bx: float, bz: float, thick: float) -> void:
	var pad: float = 1.0 + thick
	var col := {"type": "segment", "kind": kind, "ax": ax, "az": az, "bx": bx, "bz": bz, "thick": thick}
	_insert_obstacle_cells(col, minf(ax, bx) - pad, minf(az, bz) - pad, maxf(ax, bx) + pad, maxf(az, bz) + pad)


func collision_at(pos: Vector3, radius: float = 0.42) -> Dictionary:
	"""查询与玩家（XZ 平面圆）相交的障碍；返回穿透最深的碰撞信息。"""
	var key: Vector2i = _grid_key(pos.x, pos.z)
	var list: Array = _obstacle_grid.get(key, [])
	var best: Dictionary = {"hit": false, "kind": "", "normal": Vector2.ZERO, "depth": 0.0, "x": pos.x, "z": pos.z}
	for c in list:
		if c["type"] == "circle":
			var dx: float = pos.x - float(c["x"])
			var dz: float = pos.z - float(c["z"])
			var d2: float = dx * dx + dz * dz
			var rr: float = float(c["r"]) + radius
			if d2 < rr * rr:
				var d: float = sqrt(d2)
				var nrm: Vector2
				if d < 1e-4:
					nrm = Vector2(0.0, 1.0)
				else:
					nrm = Vector2(dx / d, dz / d)
				var depth: float = rr - d
				if depth > float(best["depth"]):
					best = {"hit": true, "kind": c["kind"], "normal": nrm, "depth": depth, "x": c["x"], "z": c["z"]}
		elif c["type"] == "segment":
			var ax: float = float(c["ax"])
			var az: float = float(c["az"])
			var bx: float = float(c["bx"])
			var bz: float = float(c["bz"])
			var vx: float = bx - ax
			var vz: float = bz - az
			var l2: float = vx * vx + vz * vz
			var t: float = 0.0
			if l2 > 1e-8:
				t = clampf(((pos.x - ax) * vx + (pos.z - az) * vz) / l2, 0.0, 1.0)
			var px: float = ax + vx * t
			var pz: float = az + vz * t
			var dx2: float = pos.x - px
			var dz2: float = pos.z - pz
			var rr2: float = float(c["thick"]) + radius
			var d2s: float = dx2 * dx2 + dz2 * dz2
			if d2s < rr2 * rr2:
				var ds: float = sqrt(d2s)
				# 防护网法向：优先取线段垂线，沿最近方向
				var nrm2: Vector2
				if ds > 1e-4:
					nrm2 = Vector2(dx2 / ds, dz2 / ds)
				else:
					nrm2 = Vector2(-vz, vx).normalized()
				var depth2: float = rr2 - ds
				if depth2 > float(best["depth"]):
					best = {"hit": true, "kind": "net", "normal": nrm2, "depth": depth2, "x": px, "z": pz}
	return best


func _find_summit() -> void:
	var best_h: float = -1e9
	var bx: float = -620.0
	var bz: float = -1260.0
	var x: float = -1000.0
	while x <= -250.0:
		var z: float = -1650.0
		while z <= -950.0:
			var h: float = terrain.height(x, z)
			if h > best_h:
				best_h = h
				bx = x
				bz = z
			z += 8.0
		x += 8.0
	_summit_pos = Vector3(bx, best_h, bz)
	_summit_alt = best_h


func _build_forest() -> void:
	var t0 := Time.get_ticks_msec()
	_find_summit()
	forest = AlpineForest.new()
	forest.name = "Forest"
	add_child(forest)
	forest.setup(terrain, vegetation, quality)
	_build_times["forest_ms"] = Time.get_ticks_msec() - t0


func _build_decor() -> void:
	var t0 := Time.get_ticks_msec()
	decor = AlpineDecor.new()
	decor.name = "TrailDecor"
	add_child(decor)
	decor.setup(terrain, world_data, quality)
	_build_times["decor_ms"] = Time.get_ticks_msec() - t0


func _build_props() -> void:
	var t0 := Time.get_ticks_msec()
	props_root = Node3D.new()
	props_root.name = "AlpineResort"
	add_child(props_root)
	if not ClassDB.class_exists("AlpineProps") and not ResourceLoader.exists("res://src/world/props.gd"):
		push_warning("AlpineWorld: props.gd unavailable, skipping resort buildings")
		return
	# 缆车上下站（由缆车数据生成）
	for lf in lifts_data:
		for st in lf.get("stations", []):
			var opts := {
				"lift_name": str(lf["name"]),
				"lift_en": str(lf["en"]),
				"lift_subtitle": ("%s · 通往 %s" % [str(lf["type"]), str(lf["en"])]),
				"accent_color": str(lf["accent"]),
				"is_top": str(st["kind"]) == "top",
				"length": 20.0,
				"lights": true,
			}
			var node: Node3D = AlpineProps.build("station", opts)
			if node != null:
				node.name = "Station_%s_%s" % [str(lf["id"]), str(st["kind"])]
				node.position = Vector3(float(st["x"]), float(st["y"]), float(st["z"]))
				node.rotation.y = float(st["yaw"])
				props_root.add_child(node)
	# 酒店、餐厅、服务中心与村庄木屋
	for lm in landmarks_data:
		var kind: String = str(lm.get("kind", "chalet"))
		var opts2: Dictionary = {}
		var node2: Node3D = null
		match kind:
			"chalet":
				opts2 = {
					"name": str(lm.get("name", "CHALET")),
					"scale": float(lm.get("scale", 1.0)),
					"lights": false if bool(lm.get("village", false)) else true,
				}
				node2 = AlpineProps.build("chalet", opts2)
			"restaurant":
				opts2 = {
					"name": str(lm.get("name", "GIPFELSTUBE")).to_upper(),
					"subtitle": str(lm.get("subtitle", "山顶餐厅 · 全景露台")),
					"scale": float(lm.get("scale", 1.0)),
					"lights": true,
				}
				node2 = AlpineProps.build("restaurant", opts2)
			"service_center":
				opts2 = {
					"name": "ALPINE SERVICE",
					"name_cn": "滑雪服务中心",
					"scale": float(lm.get("scale", 1.0)),
					"lights": true,
				}
				node2 = AlpineProps.build("service_center", opts2)
		if node2 != null:
			node2.name = "Landmark_%s_%d" % [kind, props_root.get_child_count()]
			node2.position = Vector3(float(lm["x"]), float(lm["y"]), float(lm["z"]))
			node2.rotation.y = float(lm.get("yaw", 0.0))
			props_root.add_child(node2)
	# 峰顶十字架
	var cross_opts := {
		"height": 9.0, "name": "KRISTALLHORN",
		"elevation": "%s m ü. M." % _fmt_alt(_summit_alt),
	}
	var cross: Node3D = AlpineProps.build("summit_cross", cross_opts)
	if cross != null:
		cross.name = "SummitCross"
		cross.position = _summit_pos + Vector3(0.0, 0.05, 0.0)
		cross.rotation.y = 0.3
		props_root.add_child(cross)
	# 缆车乘坐区入口拱门
	for arch in arches_data:
		var aopts := {
			"title": str(arch.get("title", "缆车乘坐区")),
			"subtitle": str(arch.get("subtitle", "BOARDING")),
			"accent_color": str(arch.get("accent", "#e46f2e")),
			"width": 9.0,
			"lights": true,
		}
		var anode: Node3D = AlpineProps.build("arch", aopts)
		if anode != null:
			anode.name = "BoardingArch_%s" % str(arch.get("lift_id", ""))
			var ay: float = terrain.height(float(arch["x"]), float(arch["z"]))
			anode.position = Vector3(float(arch["x"]), ay, float(arch["z"]))
			anode.rotation.y = float(arch.get("yaw", 0.0))
			props_root.add_child(anode)
	# 雪道指示牌
	for sg in signs_data:
		var items: Array = []
		for it in sg.get("items", []):
			var arrow_raw: String = str(it.get("arrow", "↑"))
			var arrow: String = "straight"
			if arrow_raw == "←" or arrow_raw == "left":
				arrow = "left"
			elif arrow_raw == "→" or arrow_raw == "right":
				arrow = "right"
			items.append({
				"text": str(it.get("text", "")),
				"de": str(it.get("sub", it.get("de", it.get("en", "")))),
				"color": str(it.get("color", "blue")),
				"arrow": arrow,
			})
		var sopts := {
			"title": str(sg.get("title", "雪道指引")),
			"resort": "KRISTALLHORN",
			"subtitle_de": str(sg.get("subtitle", "PISTENLEITUNG")),
			"items": items,
		}
		var snode: Node3D = AlpineProps.build("signpost", sopts)
		if snode != null:
			snode.name = "Signpost_%d" % props_root.get_child_count()
			snode.position = Vector3(float(sg["x"]), float(sg.get("y", terrain.height(float(sg["x"]), float(sg["z"])))), float(sg["z"]))
			snode.rotation.y = float(sg.get("yaw", 0.0))
			props_root.add_child(snode)
	# 造雪机
	for cn in cannons_data:
		var cnode: Node3D = AlpineProps.build("snow_cannon", {"lights": false})
		if cnode != null:
			cnode.name = "SnowCannon_%d" % props_root.get_child_count()
			cnode.position = Vector3(float(cn["x"]), terrain.height(float(cn["x"]), float(cn["z"])), float(cn["z"]))
			cnode.rotation.y = float(cn.get("yaw", 0.0))
			props_root.add_child(cnode)
	_build_times["props_ms"] = Time.get_ticks_msec() - t0


func _build_lifts() -> void:
	var t0 := Time.get_ticks_msec()
	lift_system = AlpineLiftSystem.new()
	lift_system.name = "LiftSystem"
	add_child(lift_system)
	lift_system.setup(terrain, lifts_data, quality)
	_build_times["lifts_ms"] = Time.get_ticks_msec() - t0


func _fmt_alt(v: float) -> String:
	var s: String = str(int(round(v)))
	if s.length() == 4:
		return s.substr(0, 1) + " " + s.substr(1, 3)
	return s


func set_quality(q: int) -> void:
	quality = clampi(q, 0, 3)
	_apply_quality_to_environment(quality)
	if terrain != null:
		terrain.set_quality(quality)
		if terrain.get_viewport() != null and terrain.get_viewport().get_camera_3d() != null:
			terrain.prebuild_near(terrain.get_viewport().get_camera_3d().global_position)
	if forest != null and forest.has_method("set_quality"):
		forest.set_quality(quality)
	if lift_system != null and lift_system.has_method("set_quality"):
		lift_system.set_quality(quality)


func get_quality() -> int:
	return quality
