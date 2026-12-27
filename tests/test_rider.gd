extends Node3D
## RiderModel 独立自测场景：雪地地台 + 冷暖三点光 + 相机 + 缆车吊椅。
## 自动切换姿态并保存 screenshots/rider_*.png，然后退出。全部资源程序化生成，不依赖外部贴图。

const RiderScript := preload("res://src/player/rider_model.gd")
const SHOT_DIR := "res://screenshots/"

var rider
var cam: Camera3D
var chair: Node3D
var env: Environment
var key_light: DirectionalLight3D
var rim_light: DirectionalLight3D
var fill_light: DirectionalLight3D
var snow_mat: StandardMaterial3D
var _saved: Array[String] = []

func _ready() -> void:
	_build_environment()
	_build_lights()
	_build_terrain()
	_build_scenery()
	chair = _build_chair()
	chair.position = Vector3(0.0, 1.34, 0.0)
	chair.visible = false
	rider = RiderScript.new()
	rider.name = "Rider"
	add_child(rider)
	_build_camera()
	_run()

# ============================================================================
#  环境 / 灯光
# ============================================================================
func _build_environment() -> void:
	env = Environment.new()
	var sky := Sky.new()
	var sm := ProceduralSkyMaterial.new()
	sm.sky_top_color = Color(0.075, 0.215, 0.50)
	sm.sky_horizon_color = Color(0.70, 0.81, 0.93)
	sm.sky_curve = 0.11
	sm.ground_bottom_color = Color(0.38, 0.47, 0.61)
	sm.ground_horizon_color = Color(0.77, 0.84, 0.92)
	sm.ground_curve = 0.08
	sm.sun_angle_max = 16.0
	sm.sun_curve = 0.12
	sky.sky_material = sm
	env.sky = sky
	env.background_mode = Environment.BG_SKY
	env.ambient_light_source = Environment.AMBIENT_SOURCE_SKY
	env.ambient_light_energy = 0.58
	env.ambient_light_sky_contribution = 1.0
	env.reflected_light_source = Environment.REFLECTION_SOURCE_SKY
	env.tonemap_mode = Environment.TONE_MAPPER_ACES
	env.tonemap_exposure = 0.95
	env.tonemap_white = 6.0
	env.ssao_enabled = false
	env.ssao_radius = 1.1
	env.ssao_intensity = 1.55
	env.ssao_power = 1.5
	env.ssao_detail = 0.6
	env.ssao_light_affect = 0.15
	env.glow_enabled = true
	env.glow_intensity = 0.20
	env.glow_strength = 0.9
	env.glow_bloom = 0.015
	env.glow_hdr_threshold = 1.45
	env.glow_blend_mode = Environment.GLOW_BLEND_MODE_SOFTLIGHT
	env.fog_enabled = true
	env.fog_light_color = Color(0.64, 0.77, 0.93)
	env.fog_light_energy = 0.85
	env.fog_density = 0.0052
	env.fog_sky_affect = 0.42
	env.adjustment_enabled = true
	env.adjustment_contrast = 1.08
	env.adjustment_saturation = 1.08
	env.adjustment_brightness = 1.0
	var we := WorldEnvironment.new()
	we.environment = env
	add_child(we)

func _build_lights() -> void:
	# 冷色主光（带阴影）
	key_light = DirectionalLight3D.new()
	key_light.name = "Key_ColdSun"
	key_light.light_color = Color(0.86, 0.93, 1.0)
	key_light.light_energy = 2.05
	key_light.light_specular = 0.9
	key_light.shadow_enabled = true
	key_light.shadow_bias = 0.06
	key_light.shadow_normal_bias = 1.6
	key_light.shadow_blur = 1.8
	key_light.directional_shadow_mode = DirectionalLight3D.SHADOW_ORTHOGONAL
	key_light.directional_shadow_max_distance = 18.0
	key_light.directional_shadow_fade_start = 0.85
	key_light.light_angular_distance = 0.0
	add_child(key_light)
	key_light.look_at_from_position(Vector3(4.8, 6.8, 4.2), Vector3(0.0, 0.7, 0.0), Vector3.UP)

	# 暖色轮廓光（逆光，不投影）
	rim_light = DirectionalLight3D.new()
	rim_light.name = "Rim_Warm"
	rim_light.light_color = Color(1.0, 0.64, 0.36)
	rim_light.light_energy = 2.75
	rim_light.light_specular = 1.1
	rim_light.shadow_enabled = false
	add_child(rim_light)
	rim_light.look_at_from_position(Vector3(-4.6, 3.8, -3.4), Vector3(0.0, 1.0, 0.0), Vector3.UP)

	# 冷色补光（前左低位）
	fill_light = DirectionalLight3D.new()
	fill_light.name = "Fill_Cool"
	fill_light.light_color = Color(0.60, 0.77, 1.0)
	fill_light.light_energy = 0.58
	fill_light.light_specular = 0.35
	fill_light.shadow_enabled = false
	add_child(fill_light)
	fill_light.look_at_from_position(Vector3(-3.2, 2.4, 4.8), Vector3(0.0, 1.0, 0.0), Vector3.UP)

func _build_camera() -> void:
	cam = Camera3D.new()
	cam.name = "ShotCamera"
	cam.near = 0.05
	cam.far = 300.0
	cam.fov = 36.0
	add_child(cam)
	cam.current = true
	var attr := CameraAttributesPractical.new()
	attr.dof_blur_far_enabled = true
	attr.dof_blur_far_distance = 9.5
	attr.dof_blur_far_transition = 8.0
	attr.dof_blur_amount = 0.045
	cam.attributes = attr
	_set_camera(Vector3(3.0, 1.32, -1.55), Vector3(0.02, 0.94, 0.0), 35.0)

func _set_camera(pos: Vector3, target: Vector3, fov: float) -> void:
	cam.position = pos
	cam.look_at(target, Vector3.UP)
	cam.fov = fov

# ============================================================================
#  雪地
# ============================================================================
func _terrain_h(x: float, z: float) -> float:
	var r: float = sqrt(x * x + z * z)
	if r < 2.7:
		return 0.0
	var t: float = smoothstep(2.7, 8.0, r)
	var n1: float = 0.5 + 0.5 * sin(x * 0.37 + 1.3) * cos(z * 0.31 - 0.6)
	var h: float = t * (0.16 + 0.42 * n1)
	var far: float = smoothstep(9.0, 35.0, r)
	var ang: float = atan2(z, x)
	var ridge: float = 0.55 + 0.45 * sin(ang * 3.0 + 0.8) * cos(ang * 2.0 - 0.4) + 0.24 * sin(ang * 7.0 + 0.9)
	var back: float = clampf(-(x + z) / (r * 1.4142 + 0.001), 0.0, 1.0)
	h += far * (2.0 + 5.8 * maxf(ridge, 0.0) + 2.8 * back)
	h += smoothstep(6.0, 22.0, r) * 0.45 * sin(x * 0.46 + z * 0.33)
	return h

func _make_snow_maps() -> Array:
	var n: int = 256
	var albedo := Image.create(n, n, false, Image.FORMAT_RGB8)
	var normal := Image.create(n, n, false, Image.FORMAT_RGB8)
	var heights := PackedFloat32Array()
	heights.resize(n * n)
	# 无缝平铺的轻柔风雪波纹（正弦叠加保证周期）与低对比反照率
	for y in n:
		var v: float = TAU * float(y) / float(n)
		for x in n:
			var u: float = TAU * float(x) / float(n)
			var slow: float = 0.5 + 0.26 * sin(u * 2.0 + 0.9 * sin(v * 2.0 + 0.4)) + 0.18 * sin(v * 3.0 + 0.6 * sin(u * 2.0 + 1.1)) + 0.06 * sin(u * 5.0 + v * 4.0)
			var c: float = 0.90 + 0.050 * slow + 0.016 * sin(u * 14.0 + v * 9.0 + 0.4)
			albedo.set_pixel(x, y, Color(c * 0.972 + 0.008, c * 0.985 + 0.006, c * 0.998 + 0.012))
			heights[y * n + x] = 0.40 * sin(u * 2.0 + 1.3 * sin(v * 3.0 + 0.2)) + 0.22 * sin(v * 3.0 + 1.1 * sin(u * 2.0 + 0.6)) + 0.14 * sin(u * 5.0 + v * 4.0 + 0.9) + 0.08 * sin(v * 7.0 - u * 3.0 + 1.7) + 0.04 * sin(u * 9.0 + v * 11.0 + 0.3)
	albedo.generate_mipmaps()
	var strength: float = 4.0
	for y in n:
		for x in n:
			var hl: float = heights[y * n + (x - 1 + n) % n]
			var hr: float = heights[y * n + (x + 1) % n]
			var hu: float = heights[((y - 1 + n) % n) * n + x]
			var hd: float = heights[((y + 1) % n) * n + x]
			var nv := Vector3(-(hr - hl) * strength, -(hd - hu) * strength, 1.0).normalized()
			normal.set_pixel(x, y, Color(nv.x * 0.5 + 0.5, nv.y * 0.5 + 0.5, nv.z * 0.5 + 0.5))
	normal.generate_mipmaps()
	return [albedo, normal]

func _build_terrain() -> void:
	var maps: Array = _make_snow_maps()
	snow_mat = StandardMaterial3D.new()
	snow_mat.albedo_texture = ImageTexture.create_from_image(maps[0])
	snow_mat.albedo_texture_force_srgb = true
	snow_mat.albedo_color = Color(0.68, 0.735, 0.84)
	snow_mat.roughness = 0.76
	snow_mat.metallic_specular = 0.42
	snow_mat.normal_enabled = true
	snow_mat.normal_texture = ImageTexture.create_from_image(maps[1])
	snow_mat.normal_scale = 0.40
	snow_mat.texture_filter = BaseMaterial3D.TEXTURE_FILTER_LINEAR_WITH_MIPMAPS_ANISOTROPIC

	var x0: float = -40.0
	var x1: float = 18.0
	var z0: float = -40.0
	var z1: float = 18.0
	var nx: int = 128
	var nz: int = 128
	var st := SurfaceTool.new()
	st.begin(Mesh.PRIMITIVE_TRIANGLES)
	for iz in nz + 1:
		var z: float = lerpf(z0, z1, float(iz) / float(nz))
		for ix in nx + 1:
			var x: float = lerpf(x0, x1, float(ix) / float(nx))
			var y: float = _terrain_h(x, z)
			st.set_uv(Vector2(x / 3.2, z / 3.2))
			st.add_vertex(Vector3(x, y, z))
	for iz in nz:
		for ix in nx:
			var a: int = iz * (nx + 1) + ix
			var b: int = a + 1
			var c: int = a + nx + 1
			var d: int = c + 1
			st.add_index(a)
			st.add_index(b)
			st.add_index(d)
			st.add_index(a)
			st.add_index(d)
			st.add_index(c)
	st.generate_normals()
	st.generate_tangents()
	var mesh: ArrayMesh = st.commit()
	mesh.surface_set_material(0, snow_mat)
	var mi := MeshInstance3D.new()
	mi.name = "SnowTerrain"
	mi.mesh = mesh
	add_child(mi)

# ============================================================================
#  场景小物：雪岩 / 雪道标杆 / 缆车吊椅
# ============================================================================
func _std_mat(color: Color, rough: float, metal: float = 0.0) -> StandardMaterial3D:
	var m := StandardMaterial3D.new()
	m.albedo_color = color
	m.roughness = rough
	m.metallic = metal
	return m

func _add_box(parent: Node3D, size: Vector3, pos: Vector3, mat: Material, rot: Vector3 = Vector3.ZERO) -> MeshInstance3D:
	var mi := MeshInstance3D.new()
	var bm := BoxMesh.new()
	bm.size = size
	mi.mesh = bm
	mi.material_override = mat
	mi.position = pos
	mi.rotation = rot
	parent.add_child(mi)
	return mi

func _add_cyl(parent: Node3D, radius: float, height: float, pos: Vector3, mat: Material, rot: Vector3 = Vector3.ZERO, top_r: float = -1.0) -> MeshInstance3D:
	var mi := MeshInstance3D.new()
	var cm := CylinderMesh.new()
	cm.bottom_radius = radius
	cm.top_radius = radius if top_r < 0.0 else top_r
	cm.height = height
	cm.radial_segments = 20
	cm.rings = 3
	mi.mesh = cm
	mi.material_override = mat
	mi.position = pos
	mi.rotation = rot
	parent.add_child(mi)
	return mi

func _add_sphere(parent: Node3D, radius: float, pos: Vector3, mat: Material, scl: Vector3 = Vector3.ONE, rot: Vector3 = Vector3.ZERO) -> MeshInstance3D:
	var mi := MeshInstance3D.new()
	var sm := SphereMesh.new()
	sm.radius = radius
	sm.height = radius * 2.0
	sm.radial_segments = 28
	sm.rings = 14
	mi.mesh = sm
	mi.material_override = mat
	mi.position = pos
	mi.scale = scl
	mi.rotation = rot
	parent.add_child(mi)
	return mi

func _build_scenery() -> void:
	var rock_mat := _std_mat(Color(0.15, 0.17, 0.20), 0.92)
	var rock_hi := _std_mat(Color(0.26, 0.28, 0.32), 0.85)
	var snow_cap := _std_mat(Color(0.72, 0.77, 0.85), 0.7)
	var rocks: Array = [
		[-4.1, 0.15, -2.9, 0.82, 0.55, 0.72, 0.4],
		[-7.0, 0.15, -5.6, 1.35, 0.85, 1.05, 1.4],
		[-1.8, 0.15, -7.2, 1.05, 0.62, 0.9, 2.6],
		[5.9, 0.15, -5.2, 1.15, 0.7, 1.0, 0.9],
		[6.8, 0.15, 2.6, 0.85, 0.5, 0.75, 2.0],
		[-6.6, 0.15, 2.2, 0.9, 0.55, 0.8, 1.1],
	]
	for rd in rocks:
		var x: float = rd[0]
		var z: float = rd[2]
		var gy: float = _terrain_h(x, z)
		var base := Node3D.new()
		base.position = Vector3(x, gy, z)
		base.rotation.y = rd[6]
		add_child(base)
		var s: Vector3 = Vector3(rd[3], rd[4], rd[5])
		_add_sphere(base, 1.0, Vector3(0.0, s.y * 0.10, 0.0), rock_mat, Vector3(s.x, s.y, s.z))
		_add_sphere(base, 1.0, Vector3(-s.x * 0.42, s.y * 0.03, s.z * 0.3), rock_hi, Vector3(s.x * 0.55, s.y * 0.62, s.z * 0.58))
		_add_sphere(base, 1.0, Vector3(0.0, s.y * 0.72, 0.0), snow_cap, Vector3(s.x * 1.035, s.y * 0.47, s.z * 1.035))
		_add_sphere(base, 1.0, Vector3(s.x * 0.34, s.y * 0.42, -s.z * 0.2), snow_cap, Vector3(s.x * 0.62, s.y * 0.32, s.z * 0.6))
	# 雪道标杆（橙/黑）
	var pole_orange := _std_mat(Color(0.93, 0.42, 0.10), 0.45)
	var pole_dark := _std_mat(Color(0.07, 0.08, 0.09), 0.5)
	var pole_cream := _std_mat(Color(0.94, 0.92, 0.85), 0.5)
	var poles: Array = [[-3.6, -2.2, 0.03], [-5.3, 1.4, -0.04], [3.8, -3.9, -0.02], [-2.4, 3.1, 0.05], [-8.6, -1.8, 0.04]]
	for pd in poles:
		var px: float = pd[0]
		var pz: float = pd[1]
		var gy: float = _terrain_h(px, pz)
		var g := Node3D.new()
		g.position = Vector3(px, gy, pz)
		g.rotation.z = pd[2]
		add_child(g)
		_add_cyl(g, 0.024, 1.62, Vector3(0.0, 0.81, 0.0), pole_orange)
		_add_cyl(g, 0.0252, 0.14, Vector3(0.0, 1.30, 0.0), pole_dark)
		_add_cyl(g, 0.0252, 0.10, Vector3(0.0, 0.94, 0.0), pole_cream)
		_add_cyl(g, 0.0252, 0.14, Vector3(0.0, 1.02, 0.0), pole_dark)
		_add_sphere(g, 0.033, Vector3(0.0, 1.62, 0.0), pole_orange)
		_add_sphere(g, 0.22, Vector3(0.0, 0.02, 0.0), snow_cap, Vector3(1.0, 0.24, 1.0))

func _build_chair() -> Node3D:
	var root := Node3D.new()
	root.name = "LiftChair"
	add_child(root)
	var wood := _std_mat(Color(0.31, 0.22, 0.15), 0.62)
	var wood_hi := _std_mat(Color(0.39, 0.28, 0.19), 0.58)
	var steel := _std_mat(Color(0.16, 0.18, 0.20), 0.38, 0.75)
	var rubber := _std_mat(Color(0.06, 0.065, 0.07), 0.8)
	# ---- 座面木条（顶面 y=0）----
	for k in 4:
		var z: float = -0.165 + 0.109 * float(k)
		_add_box(root, Vector3(1.12, 0.036, 0.096), Vector3(0.0, -0.019, z), wood if k % 2 == 0 else wood_hi)
	# ---- 靠背（后倾）----
	var back := Node3D.new()
	back.position = Vector3(0.0, 0.01, 0.243)
	back.rotation.x = 0.15
	root.add_child(back)
	for k in 2:
		_add_box(back, Vector3(1.10, 0.175, 0.034), Vector3(0.0, 0.23 + 0.20 * float(k), 0.0), wood if k == 0 else wood_hi)
	_add_box(back, Vector3(1.12, 0.045, 0.048), Vector3(0.0, 0.505, 0.0), steel)
	# ---- 侧框 + 扶手 ----
	for sx in [-1.0, 1.0]:
		_add_box(root, Vector3(0.05, 0.07, 0.46), Vector3(sx * 0.585, 0.00, 0.02), steel)
		_add_box(root, Vector3(0.05, 0.055, 0.48), Vector3(sx * 0.60, 0.235, 0.02), steel)
		_add_cyl(root, 0.020, 0.22, Vector3(sx * 0.60, 0.12, -0.18), steel)
		_add_cyl(root, 0.020, 0.24, Vector3(sx * 0.60, 0.13, 0.22), steel)
		_add_box(root, Vector3(0.085, 0.045, 0.40), Vector3(sx * 0.60, 0.262, 0.02), rubber)
		# 座椅下方的侧腿
		_add_cyl(root, 0.024, 0.26, Vector3(sx * 0.50, -0.15, 0.04), steel, Vector3(0.0, 0.0, sx * 0.18))
		_add_cyl(root, 0.024, 0.36, Vector3(sx * 0.56, 0.24, 0.24), steel, Vector3(0.15, 0.0, 0.0))
	# ---- 中央吊杆 + 索道 ----
	_add_box(root, Vector3(0.10, 0.13, 0.13), Vector3(0.0, 0.24, 0.26), steel)
	_add_box(root, Vector3(0.085, 1.62, 0.11), Vector3(0.0, 1.08, 0.255), steel)
	_add_box(root, Vector3(0.52, 0.10, 0.15), Vector3(0.0, 1.93, 0.255), steel)
	_add_cyl(root, 0.07, 0.24, Vector3(0.0, 2.02, 0.255), steel, Vector3(0.0, 0.0, PI * 0.5))
	_add_box(root, Vector3(0.36, 0.20, 0.22), Vector3(0.0, 2.03, 0.255), steel)
	# 索道缆绳（沿 X 方向，轻微下垂用两段）
	for seg in 2:
		var cx: float = -7.0 + 7.0 * float(seg)
		_add_cyl(root, 0.028, 14.2, Vector3(cx, 2.16, 0.255), steel, Vector3(0.0, 0.0, PI * 0.5 + (0.012 if seg == 0 else -0.012)))
	return root

# ============================================================================
#  截图流程
# ============================================================================
func _set_pose(p: Dictionary) -> void:
	rider.lean = float(p.get("lean", 0.0))
	rider.crouch = float(p.get("crouch", 0.0))
	rider.brake = float(p.get("brake", 0.0))
	rider.speed_factor = float(p.get("speed_factor", 0.0))
	rider.steer = float(p.get("steer", 0.0))
	rider.seated = bool(p.get("seated", false))
	rider.airborne = bool(p.get("airborne", false))
	rider.recovering = bool(p.get("recovering", false))

func _wait(sec: float) -> void:
	var t: float = 0.0
	while t < sec:
		await get_tree().process_frame
		t += get_process_delta_time()

func _settle(sim_seconds: float = 1.0) -> void:
	Engine.time_scale = 2.4
	await _wait(sim_seconds)
	Engine.time_scale = 1.0
	await get_tree().process_frame
	await get_tree().process_frame

func _capture(fname: String) -> void:
	await RenderingServer.frame_post_draw
	var img: Image = get_viewport().get_texture().get_image()
	var err: int = img.save_png(SHOT_DIR + fname)
	if err != OK:
		push_error("RIDER_TEST save_png failed: " + fname)
	else:
		_saved.append(fname)
		print("RIDER_SHOT ", fname, " ", img.get_width(), "x", img.get_height())

func _model_bounds() -> AABB:
	var inv: Transform3D = rider.global_transform.affine_inverse()
	var out := AABB()
	var first := true
	for mi in rider.find_children("*", "MeshInstance3D", true, false):
		var local: Transform3D = inv * (mi as MeshInstance3D).global_transform
		var a: AABB = local * (mi as MeshInstance3D).get_aabb()
		if first:
			out = a
			first = false
		else:
			out = out.merge(a)
	return out

func _run() -> void:
	await get_tree().process_frame
	await get_tree().process_frame
	print("RIDER_TEST_START built=", rider._built, " renderer=", RenderingServer.get_current_rendering_method())

	# 1) 静止待机
	_set_pose({})
	await _settle(1.6)
	_set_camera(Vector3(3.02, 1.32, -1.58), Vector3(0.02, 0.94, 0.0), 35.0)
	var ib: AABB = _model_bounds()
	print("RIDER_CHECK idle_bounds_pos=", ib.position.snapped(Vector3(0.001, 0.001, 0.001)), " size=", ib.size.snapped(Vector3(0.001, 0.001, 0.001)))
	await _capture("rider_idle.png")

	# 2) 正常滑行
	_set_pose({"speed_factor": 1.0, "lean": 0.0, "steer": 0.0, "crouch": 0.10})
	await _settle(1.0)
	_set_camera(Vector3(3.05, 1.27, -1.50), Vector3(0.02, 0.93, 0.02), 35.0)
	await _capture("rider_ride.png")

	# 3) 右压刃（前刃 / 脚尖侧）
	_set_pose({"speed_factor": 0.9, "lean": 1.0, "steer": 1.0, "crouch": 0.20})
	await _settle(1.25)
	_set_camera(Vector3(2.38, 1.10, -3.02), Vector3(0.10, 0.80, 0.0), 36.0)
	await _capture("rider_carve_right.png")

	# 4) 左压刃（后刃 / 脚跟侧）
	_set_pose({"speed_factor": 0.88, "lean": -1.0, "steer": -1.0, "crouch": 0.12})
	await _settle(1.35)
	_set_camera(Vector3(2.48, 1.22, -2.96), Vector3(0.0, 0.86, 0.0), 36.0)
	await _capture("rider_carve_left.png")

	# 5) 下压（W 加速深蹲）
	_set_pose({"speed_factor": 0.95, "crouch": 1.0, "lean": 0.0, "steer": 0.0})
	await _settle(1.15)
	_set_camera(Vector3(2.96, 1.10, -1.72), Vector3(0.03, 0.82, -0.02), 35.5)
	var cb: AABB = _model_bounds()
	print("RIDER_CHECK crouch_min_y=", snappedf(cb.position.y, 0.001), " top_y=", snappedf(cb.end.y, 0.001), " smooth_crouch=", snappedf(rider._s_crouch, 0.001))
	await _capture("rider_crouch.png")

	# 6) 横板刹车
	_set_pose({"brake": 1.0, "speed_factor": 0.4, "crouch": 0.25, "lean": 0.0, "steer": 0.0})
	await _settle(1.5)
	_set_camera(Vector3(2.12, 1.10, 3.38), Vector3(0.0, 0.80, 0.02), 36.5)
	await _capture("rider_brake.png")

	# 7) 近景：头盔 / 雪镜 / 肩部细节
	_set_pose({"speed_factor": 0.55, "lean": 0.35, "steer": 0.2, "crouch": 0.18})
	await _settle(1.2)
	var hp: Vector3 = rider._head.global_position
	_set_camera(hp + Vector3(1.12, 0.10, -1.04), hp + Vector3(-0.04, 0.01, 0.0), 28.0)
	await _capture("rider_closeup.png")

	# 8) 近景：单板 / 固定器 / 雪靴
	_set_pose({"speed_factor": 0.25, "lean": 0.0, "steer": 0.0, "crouch": 0.22})
	await _settle(1.1)
	_set_camera(Vector3(1.50, 0.68, 1.64), Vector3(0.0, 0.32, 0.10), 38.0)
	await _capture("rider_gear.png")

	# 9) 缆车坐姿
	_set_pose({"seated": true})
	rider.position = Vector3(0.0, 1.34, 0.0)
	chair.visible = true
	Engine.time_scale = 2.4
	await _wait(1.6)
	Engine.time_scale = 1.0
	await get_tree().process_frame
	_set_camera(Vector3(2.55, 1.86, -3.10), Vector3(0.0, 1.27, -0.09), 36.0)
	await _settle(0.65)
	await _capture("rider_seated.png")

	# 10) 游戏距离后视（角色约占画面 1/4 高）
	_set_pose({"speed_factor": 1.0, "lean": -0.28, "steer": -0.15, "crouch": 0.12})
	rider.position = Vector3.ZERO
	chair.visible = false
	await _settle(1.2)
	_set_camera(Vector3(1.35, 2.05, 5.55), Vector3(0.0, 0.82, -0.42), 44.0)
	await _capture("rider_back.png")

	Engine.time_scale = 1.0
	await get_tree().process_frame
	print("RIDER_TEST_OK shots=", _saved.size(), " saved=", _saved)
	await get_tree().process_frame
	get_tree().quit()
