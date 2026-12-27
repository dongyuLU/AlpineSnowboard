class_name RiderModel
extends Node3D
## Alpine Snowboard — 全程序化写实单板滑雪者 (Godot 4.5, Forward+)
## 无外部模型 / 骨架 / 动画；所有几何体、材质与关节节点均在脚本内生成。
## 本地坐标：+Y 向上，-Z 为板头前进方向，+X 为角色右侧（脚尖侧）。
## 站立：原点 = 单板底面中心与雪面的接触点。
## seated = true：原点 = 吊椅座面中心，单板自然悬挂于脚下。

# ============================================================================
#  公共接口（主控制器每帧写入）
# ============================================================================
var lean: float = 0.0          ## -1 左倾(后刃) .. +1 右倾(前刃)
var crouch: float = 0.0        ## 0 站立 .. 1 深蹲下压
var brake: float = 0.0         ## 0..1 横板刹车
var speed_factor: float = 0.0  ## 0 静止 .. 1 高速
var steer: float = 0.0         ## -1 左 .. +1 右
var seated: bool = false       ## 缆车坐姿
var airborne: bool = false     ## 预留（轻微腾空姿态）
var recovering: bool = false   ## 撞击后短暂失衡

# ============================================================================
#  尺寸 / 关节常量
# ============================================================================
const BOARD_LEN := 1.54
const BOARD_HALF := 0.77
const BOARD_W := 0.29
const BOARD_TOP := 0.027
const STANCE_Z := 0.245
const DUCK: Array[float] = [0.27, -0.16]      # 左(前)脚 / 右(后)脚 的鸭式外八
const ANKLE_LOCAL := Vector3(-0.006, 0.205, 0.0)
const THIGH_LEN := 0.45
const SHIN_LEN := 0.43
const UPPER_ARM := 0.29
const FOREARM := 0.265
const HIP_HALF := 0.094
const SHOULDER_Y := 0.415
const SHOULDER_Z := 0.205
const HIP_STAND_Y := 0.985
const WAIST_Y := 0.085
const HEAD_Y := 0.605
const HIP_X := -0.008

# ============================================================================
#  内部状态
# ============================================================================
var _built := false
var _time := 0.0
var _s_lean := 0.0
var _s_crouch := 0.0
var _s_brake := 0.0
var _s_speed := 0.0
var _s_steer := 0.0
var _s_seat := 0.0
var _s_air := 0.0
var _s_recover := 0.0

var _mats: Dictionary = {}
var _rig: Node3D
var _board_root: Node3D
var _body_root: Node3D
var _spine: Node3D
var _head: Node3D
var _foot_root: Array[Node3D] = []
var _leg_upper: Array[Node3D] = []
var _leg_lower: Array[Node3D] = []
var _arm_upper: Array[Node3D] = []
var _arm_lower: Array[Node3D] = []
var _hand: Array[Node3D] = []
var _ankle_world: Array[Vector3] = [Vector3.ZERO, Vector3.ZERO]
var _knee_world: Array[Vector3] = [Vector3.ZERO, Vector3.ZERO]
var _jacket_rings: Array = []

# ============================================================================
#  Godot 生命周期
# ============================================================================
func _ready() -> void:
	if not _built:
		build()
		_built = true
		_s_speed = clampf(speed_factor, 0.0, 1.0)
		_s_air = 1.0 if airborne else 0.0
		_s_recover = 1.0 if recovering else 0.0
		_s_seat = 1.0 if seated else 0.0
		_apply_pose(0.0)

func _process(delta: float) -> void:
	if not _built:
		return
	_time += delta
	var dt: float = clampf(delta, 0.0, 0.05)
	_s_lean = _damp(_s_lean, clampf(lean, -1.0, 1.0), 8.0, dt)
	_s_crouch = _damp(_s_crouch, clampf(crouch, 0.0, 1.0), 7.5, dt)
	_s_brake = _damp(_s_brake, clampf(brake, 0.0, 1.0), 6.0, dt)
	_s_speed = _damp(_s_speed, clampf(speed_factor, 0.0, 1.0), 3.2, dt)
	_s_steer = _damp(_s_steer, clampf(steer, -1.0, 1.0), 7.5, dt)
	_s_seat = _damp(_s_seat, 1.0 if seated else 0.0, 4.6, dt)
	_s_air = _damp(_s_air, 1.0 if airborne else 0.0, 6.0, dt)
	_s_recover = _damp(_s_recover, 1.0 if recovering else 0.0, 5.5, dt)
	_apply_pose(dt)

## 立即跳到当前目标姿态（用于截图 / 场景重置，无需等待缓动）。
func snap_pose() -> void:
	if not _built:
		return
	_s_lean = clampf(lean, -1.0, 1.0)
	_s_crouch = clampf(crouch, 0.0, 1.0)
	_s_brake = clampf(brake, 0.0, 1.0)
	_s_speed = clampf(speed_factor, 0.0, 1.0)
	_s_steer = clampf(steer, -1.0, 1.0)
	_s_seat = 1.0 if seated else 0.0
	_s_air = 1.0 if airborne else 0.0
	_s_recover = 1.0 if recovering else 0.0
	_apply_pose(0.0)

func _damp(current: float, target: float, rate: float, delta: float) -> float:
	return lerpf(current, target, 1.0 - exp(-rate * delta))

# ============================================================================
#  构建入口
# ============================================================================
func build() -> void:
	if _built:
		return
	_init_materials()
	_rig = Node3D.new()
	_rig.name = "Rig"
	add_child(_rig)
	_jacket_rings = _make_jacket_rings()
	_build_board()
	_build_feet()
	_build_pelvis_and_jacket()
	_build_head()
	_build_limbs()
	_built = true
	_apply_pose(0.0)

# ============================================================================
#  材质
# ============================================================================
func _mat(key: String, color: Color, rough: float, metal: float = 0.0, extra: Dictionary = {}) -> void:
	var m := StandardMaterial3D.new()
	m.albedo_color = color
	m.roughness = rough
	m.metallic = metal
	if extra.get("rim", false):
		m.rim_enabled = true
		m.rim = float(extra.get("rim_amount", 0.32))
		m.rim_tint = float(extra.get("rim_tint", 0.55))
	if extra.has("clearcoat"):
		m.clearcoat_enabled = true
		m.clearcoat = float(extra["clearcoat"])
		m.clearcoat_roughness = 0.14
	if extra.has("emission"):
		m.emission_enabled = true
		m.emission = extra["emission"]
		m.emission_energy_multiplier = float(extra.get("emission_energy", 1.0))
	if extra.has("specular"):
		m.metallic_specular = float(extra["specular"])
	if extra.has("cull_off") and extra["cull_off"]:
		m.cull_mode = BaseMaterial3D.CULL_DISABLED
	if extra.has("uv_scale"):
		m.uv1_scale = extra["uv_scale"]
	_mats[key] = m

func _init_materials() -> void:
	# 外套：深青色防泼水硬壳 + 暖橙肩轭
	_mat("jacket", Color("134a4d"), 0.58, 0.0, {"rim": true, "rim_amount": 0.28})
	_mat("jacket_dark", Color("0c3437"), 0.66, 0.0, {"rim": true, "rim_amount": 0.22})
	_mat("orange", Color("df6b25"), 0.60, 0.0, {"rim": true, "rim_amount": 0.22})
	_mat("orange_dark", Color("b95419"), 0.62, 0.0)
	_mat("orange_trim", Color("df6b25"), 0.56, 0.0, {"cull_off": true, "rim": true, "rim_amount": 0.2})
	_mat("cream", Color("e9dfc9"), 0.46, 0.0, {"rim": true, "rim_amount": 0.18})
	_mat("line_light", Color("b9c3c4"), 0.55, 0.0)
	# 雪裤：炭灰
	_mat("pants", Color("30373f"), 0.82, 0.0, {"rim": true, "rim_amount": 0.24})
	_mat("pants_dark", Color("222830"), 0.86, 0.0, {"rim": true, "rim_amount": 0.2})
	_mat("pants_cuff", Color("1b2026"), 0.9, 0.0)
	_mat("rubber", Color("0f1114"), 0.8, 0.0)
	# 雪靴 / 固定器
	_mat("boot", Color("1c2127"), 0.46, 0.03, {"rim": true, "rim_amount": 0.2})
	_mat("boot_panel", Color("303841"), 0.4, 0.06)
	_mat("boot_cuff", Color("222a31"), 0.6, 0.0)
	_mat("binding", Color("14181d"), 0.4, 0.16)
	_mat("binding_panel", Color("272e36"), 0.36, 0.24)
	_mat("strap", Color("181c21"), 0.7, 0.0)
	_mat("strap_orange", Color("ee7a2d"), 0.58, 0.0)
	_mat("metal", Color("b4bbc2"), 0.24, 0.92)
	_mat("metal_dark", Color("4d545c"), 0.3, 0.86)
	_mat("metal_orange", Color("f07b25"), 0.28, 0.72, {"emission": Color("f07b25"), "emission_energy": 0.05})
	_mat("zipper", Color("262c32"), 0.36, 0.66)
	# 手套
	_mat("glove", Color("1e2329"), 0.72, 0.0, {"rim": true, "rim_amount": 0.2})
	_mat("glove_panel", Color("2e363e"), 0.58, 0.0)
	_mat("glove_orange", Color("eb7429"), 0.58, 0.0)
	# 头盔 / 雪镜 / 护脸
	_mat("helmet", Color("252c33"), 0.5, 0.14, {"rim": true, "rim_amount": 0.25})
	_mat("helmet_panel", Color("333b44"), 0.38, 0.18)
	_mat("helmet_pad", Color("161a1e"), 0.88, 0.0)
	_mat("vent", Color("0a0c0f"), 0.32, 0.1)
	_mat("goggle_frame", Color("13171c"), 0.4, 0.05)
	_mats["lens"] = _make_lens_material()
	_mat("gaiter", Color("262c32"), 0.88, 0.0, {"rim": true, "rim_amount": 0.22})
	_mat("gaiter_dark", Color("1c2126"), 0.9, 0.0)
	_mat("lining", Color("d96b25"), 0.68, 0.0)
	# 单板
	_mat("board_base", Color("111316"), 0.46, 0.15)
	_mat("board_edge", Color("d6c9ad"), 0.4, 0.05)
	_mat("board_inset", Color("0c2f31"), 0.42, 0.1)

func _make_lens_material() -> StandardMaterial3D:
	var w: int = 192
	var h: int = 96
	var img := Image.create(w, h, false, Image.FORMAT_RGB8)
	for y in h:
		var v: float = (float(y) + 0.5) / float(h)
		for x in w:
			var u: float = (float(x) + 0.5) / float(w)
			var c: Color
			if v < 0.34:
				c = Color(0.98, 0.73, 0.37).lerp(Color(0.95, 0.53, 0.17), v / 0.34)
			elif v < 0.62:
				c = Color(0.95, 0.53, 0.17).lerp(Color(0.60, 0.25, 0.075), (v - 0.34) / 0.28)
			else:
				c = Color(0.60, 0.25, 0.075).lerp(Color(0.17, 0.07, 0.03), (v - 0.62) / 0.38)
			# 斜向高光（镀膜反光）
			var d: float = v - 0.22 + 0.58 * (u - 0.42)
			var glint: float = exp(-pow(d / 0.045, 2.0)) * smoothstep(0.08, 0.30, u) * (1.0 - smoothstep(0.70, 0.9, u))
			c = c.lerp(Color(1.0, 0.95, 0.83), glint * 0.88)
			var d2: float = v - 0.43 + 0.58 * (u - 0.42)
			var glint2: float = exp(-pow(d2 / 0.026, 2.0)) * smoothstep(0.16, 0.38, u) * (1.0 - smoothstep(0.78, 0.95, u))
			c = c.lerp(Color(1.0, 0.86, 0.64), glint2 * 0.42)
			# 远处山脊的倒影
			var ridge_line: float = 0.63 + 0.07 * sin(u * 13.0 + 0.6) + 0.035 * sin(u * 31.0 + 1.0)
			var rockm: float = smoothstep(ridge_line - 0.012, ridge_line + 0.012, v) * (1.0 - smoothstep(0.80, 0.96, v))
			c = c.lerp(Color(0.11, 0.06, 0.035), rockm * 0.72)
			c = c.lerp(Color(1.0, 0.82, 0.55), exp(-pow((v - ridge_line) / 0.01, 2.0)) * 0.45)
			# 边缘压暗，模拟弧面镜片的曲面
			var edge: float = smoothstep(0.0, 0.14, u) * (1.0 - smoothstep(0.86, 1.0, u)) * smoothstep(0.0, 0.12, v) * (1.0 - smoothstep(0.88, 1.0, v))
			c = c.lerp(Color(c.r * 0.36, c.g * 0.36, c.b * 0.36), 1.0 - edge)
			img.set_pixel(x, y, c)
	img.generate_mipmaps()
	var tex := ImageTexture.create_from_image(img)
	var m := StandardMaterial3D.new()
	m.albedo_texture = tex
	m.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
	m.albedo_color = Color(1, 1, 1)
	m.albedo_texture_force_srgb = true
	m.texture_filter = BaseMaterial3D.TEXTURE_FILTER_LINEAR_WITH_MIPMAPS_ANISOTROPIC
	return m

# ============================================================================
#  几何工具：buckets -> ArrayMesh（按材质分 surface，平滑法线）
# ============================================================================
func _sgnpow(x: float, e: float) -> float:
	return signf(x) * pow(absf(x), e)

func _bucket_put(buckets: Dictionary, key: String, verts: Array, idx: Array) -> void:
	if not buckets.has(key):
		buckets[key] = {"verts": PackedVector3Array(), "idx": PackedInt32Array()}
	var b: Dictionary = buckets[key]
	var off: int = b.verts.size()
	for v in verts:
		b.verts.append(v)
	for i in idx:
		b.idx.append(off + int(i))

func _finish_mesh(buckets: Dictionary, parent: Node3D, name_hint: String = "Mesh", cast_shadow: bool = true) -> MeshInstance3D:
	var am := ArrayMesh.new()
	for key in buckets.keys():
		var b: Dictionary = buckets[key]
		if b.idx.is_empty():
			continue
		if not _mats.has(key):
			push_warning("RiderModel: missing material '%s'" % key)
			continue
		var st := SurfaceTool.new()
		st.begin(Mesh.PRIMITIVE_TRIANGLES)
		for v in b.verts:
			st.add_vertex(v)
		for i in b.idx:
			st.add_index(i)
		st.generate_normals()
		st.commit(am)
		am.surface_set_material(am.get_surface_count() - 1, _mats[key])
	var mi := MeshInstance3D.new()
	mi.name = name_hint
	mi.mesh = am
	mi.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_ON if cast_shadow else GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	parent.add_child(mi)
	return mi

## 超椭球 / 圆角盒：e1,e2=1 为椭球，~0.35 为圆角盒子。
func _super_into(buckets: Dictionary, key: String, radii: Vector3, center: Vector3 = Vector3.ZERO, e1: float = 0.7, e2: float = 0.7, rot: Basis = Basis.IDENTITY, nu: int = 10, nv: int = 20) -> void:
	var verts: Array[Vector3] = []
	var idx: Array[int] = []
	for i in nu + 1:
		var u: float = lerpf(-PI * 0.5 + 0.014, PI * 0.5 - 0.014, float(i) / float(nu))
		var cu: float = cos(u)
		var su: float = sin(u)
		var rr: float = pow(absf(cu), e1)
		var py: float = radii.y * _sgnpow(su, e1)
		for j in nv:
			var v: float = TAU * float(j) / float(nv)
			var px: float = radii.x * rr * _sgnpow(cos(v), e2)
			var pz: float = radii.z * rr * _sgnpow(sin(v), e2)
			verts.append(center + rot * Vector3(px, py, pz))
	for i in nu:
		for j in nv:
			var j2: int = (j + 1) % nv
			var a: int = i * nv + j
			var b: int = i * nv + j2
			var c: int = (i + 1) * nv + j2
			var d: int = (i + 1) * nv + j
			idx.append_array([a, b, c, a, c, d])
	_bucket_put(buckets, key, verts, idx)

## 沿 Y 的椭圆截面放样。rings 自下而上，每项 {y, rx, rz, rx_b?, cx?, cz?, mat}。
func _loft_into(buckets: Dictionary, rings: Array, radial: int, cap_bottom: bool = true, cap_top: bool = true) -> void:
	var n: int = rings.size()
	if n < 2:
		return
	var rowpts: Array = []
	for r in rings:
		var pts: Array[Vector3] = []
		var rx_f: float = float(r.rx)
		var rx_b: float = float(r.get("rx_b", r.rx))
		var rz: float = float(r.rz)
		var cx: float = float(r.get("cx", 0.0))
		var cz: float = float(r.get("cz", 0.0))
		var yy: float = float(r.y)
		for j in radial:
			var a: float = TAU * float(j) / float(radial)
			var ca: float = cos(a)
			var sa: float = sin(a)
			var rx: float = rx_b if ca < 0.0 else rx_f
			pts.append(Vector3(cx + rx * ca, yy, cz + rz * sa))
		rowpts.append(pts)
	# 按连续同材质合并成块
	var i := 0
	while i < n - 1:
		var key: String = str(rings[i].get("mat", "jacket"))
		var j := i
		while j < n - 1 and str(rings[j].get("mat", "jacket")) == key:
			j += 1
		var verts: Array[Vector3] = []
		var idx: Array[int] = []
		for ri in range(i, j + 1):
			for p in rowpts[ri]:
				verts.append(p)
		for ri in range(i, j):
			var b0: int = (ri - i) * radial
			var b1: int = (ri - i + 1) * radial
			for k in radial:
				var k2: int = (k + 1) % radial
				idx.append_array([b0 + k, b0 + k2, b1 + k2, b0 + k, b1 + k2, b1 + k])
		_bucket_put(buckets, key, verts, idx)
		i = j
	if cap_bottom:
		_cap_into(buckets, str(rings[0].get("mat", "jacket")), rowpts[0], true)
	if cap_top:
		_cap_into(buckets, str(rings[n - 1].get("mat", "jacket")), rowpts[n - 1], false)

func _cap_into(buckets: Dictionary, key: String, ring_pts: Array, is_bottom: bool) -> void:
	var c := Vector3.ZERO
	for p in ring_pts:
		c += p
	c /= float(ring_pts.size())
	var verts: Array[Vector3] = [c]
	for p in ring_pts:
		verts.append(p)
	var idx: Array[int] = []
	var n: int = ring_pts.size()
	for k in n:
		var k2: int = (k + 1) % n
		if is_bottom:
			idx.append_array([0, 1 + k2, 1 + k])
		else:
			idx.append_array([0, 1 + k, 1 + k2])
	_bucket_put(buckets, key, verts, idx)

## 沿路径扫掠椭圆/圆角矩形截面（线缆、拉链、绑带、镜框…）。
## half_a = e1(法线)方向半尺寸, half_b = e2(侧向)方向半尺寸; power=1 椭圆, 0.5 扁平带。
func _sweep_into(buckets: Dictionary, key: String, pts: Array, half_a: float, half_b: float, normals: Array = [], power: float = 1.0, radial: int = 10, closed: bool = false, caps: bool = true) -> void:
	var n: int = pts.size()
	if n < 2:
		return
	var tangents: Array[Vector3] = []
	for i in n:
		var p0: Vector3
		var p1: Vector3
		if closed:
			p0 = pts[(i - 1 + n) % n]
			p1 = pts[(i + 1) % n]
		else:
			p0 = pts[maxi(i - 1, 0)]
			p1 = pts[mini(i + 1, n - 1)]
		var t: Vector3 = p1 - p0
		if t.length_squared() < 1e-10:
			t = Vector3.UP
		tangents.append(t.normalized())
	var rows: Array = []
	var prev := Vector3.ZERO
	for i in n:
		var t: Vector3 = tangents[i]
		var e1: Vector3
		if normals.size() == n:
			var hn: Vector3 = normals[i]
			e1 = hn - t * hn.dot(t)
		elif i == 0:
			var ref := Vector3.UP
			if absf(t.dot(ref)) > 0.9:
				ref = Vector3.RIGHT
			e1 = ref - t * ref.dot(t)
		else:
			var q := Quaternion(tangents[i - 1], t)
			e1 = q * prev
			e1 = e1 - t * e1.dot(t)
		if e1.length_squared() < 1e-8:
			var ref2 := Vector3.RIGHT
			if absf(t.dot(ref2)) > 0.9:
				ref2 = Vector3.BACK
			e1 = ref2 - t * ref2.dot(t)
		e1 = e1.normalized()
		prev = e1
		var e2: Vector3 = e1.cross(t)
		var row: Array[Vector3] = []
		for k in radial:
			var a: float = TAU * float(k) / float(radial)
			row.append(pts[i] + e1 * (_sgnpow(cos(a), power) * half_a) + e2 * (_sgnpow(sin(a), power) * half_b))
		rows.append(row)
	var verts: Array[Vector3] = []
	var idx: Array[int] = []
	for i in n:
		for k in radial:
			verts.append(rows[i][k])
	var segs: int = n if closed else n - 1
	for i in segs:
		var i2: int = (i + 1) % n
		for k in radial:
			var k2: int = (k + 1) % radial
			var a: int = i * radial + k
			var b: int = i * radial + k2
			var c: int = i2 * radial + k2
			var d: int = i2 * radial + k
			idx.append_array([a, b, c, a, c, d])
	_bucket_put(buckets, key, verts, idx)
	if caps and not closed:
		_cap_into(buckets, key, rows[0], true)
		_cap_into(buckets, key, rows[n - 1], false)

func _circle_pts(center: Vector3, rx: float, rz: float, count: int, y_fn: Callable = Callable()) -> Array:
	var pts: Array = []
	for i in count:
		var a: float = TAU * float(i) / float(count)
		var p := center + Vector3(rx * cos(a), 0.0, rz * sin(a))
		if y_fn.is_valid():
			p.y = y_fn.call(a)
		pts.append(p)
	return pts

func _ellipse_normals(count: int, rx: float, rz: float, tilt_y: float = 0.0) -> Array:
	var out: Array = []
	for i in count:
		var a: float = TAU * float(i) / float(count)
		out.append(Vector3(cos(a) / maxf(rx, 0.001), tilt_y, sin(a) / maxf(rz, 0.001)).normalized())
	return out

func _ring_normals(center: Vector3, rx: float, rz: float, count: int) -> Array:
	var out: Array = []
	for i in count:
		var a: float = TAU * float(i) / float(count)
		out.append(Vector3(cos(a), 0.0, sin(a)))
	return out

# ============================================================================
#  单板
# ============================================================================
func _board_half_width(u: float) -> float:
	var au: float = absf(u)
	if au >= 1.0:
		return 0.004
	var tip: float = sqrt(maxf(0.0, 1.0 - pow(au, 7.0)))
	return 0.145 * (0.98 + 0.05 * au * au) * tip

func _board_bottom_y(u: float) -> float:
	var au: float = absf(u)
	var k: float = smoothstep(0.64, 1.0, au)
	return 0.004 + 0.082 * k * k

func _board_thick(u: float) -> float:
	var au: float = absf(u)
	var tip: float = sqrt(maxf(0.0, 1.0 - pow(au, 7.0)))
	return 0.015 * (0.24 + 0.76 * tip)

func _build_board() -> void:
	_board_root = Node3D.new()
	_board_root.name = "BoardRoot"
	_rig.add_child(_board_root)
	# --- 板体（板底 + 奶油色侧墙）---
	var buckets: Dictionary = {}
	var rows_z: int = 52
	var radial: int = 24
	var e: float = 0.36
	var all_rows: Array = []
	for i in rows_z + 1:
		var u: float = 1.0 - 2.0 * float(i) / float(rows_z)  # 从板尾(+Z)到板头(-Z)
		var z: float = u * BOARD_HALF
		var hw: float = _board_half_width(u)
		var by: float = _board_bottom_y(u)
		var th: float = _board_thick(u)
		var mid: float = by + th * 0.5
		var row: Array[Vector3] = []
		for j in radial:
			var a: float = TAU * float(j) / float(radial)
			var x: float = hw * _sgnpow(cos(a), e)
			var y: float = mid + (th * 0.5) * _sgnpow(sin(a), e)
			row.append(Vector3(x, y, z))
		all_rows.append(row)
	var edge_verts: Array[Vector3] = []
	var edge_idx: Array[int] = []
	var base_verts: Array[Vector3] = []
	var base_idx: Array[int] = []
	for i in rows_z:
		var r0: Array = all_rows[i]
		var r1: Array = all_rows[i + 1]
		for j in radial:
			var j2: int = (j + 1) % radial
			var a0: Vector3 = r0[j]
			var a1: Vector3 = r0[j2]
			var b0: Vector3 = r1[j]
			var b1: Vector3 = r1[j2]
			# 判定板底：环截面 sin 分量在下半部
			var am: float = TAU * (float(j) + 0.5) / float(radial)
			var yn: float = _sgnpow(sin(am), e)
			if yn < -0.46:
				var o: int = base_verts.size()
				base_verts.append_array([a0, a1, b1, a0, b1, b0])
				base_idx.append_array([o, o + 1, o + 2, o + 3, o + 4, o + 5])
			else:
				var o2: int = edge_verts.size()
				edge_verts.append_array([a0, a1, b1, a0, b1, b0])
				edge_idx.append_array([o2, o2 + 1, o2 + 2, o2 + 3, o2 + 4, o2 + 5])
	_bucket_put(buckets, "board_edge", edge_verts, edge_idx)
	_bucket_put(buckets, "board_base", base_verts, base_idx)
	# --- 板面（带贴图，微拱）---
	var top_buckets: Dictionary = {}
	# 用自定义顶点/UV 表面生成
	var st := SurfaceTool.new()
	st.begin(Mesh.PRIMITIVE_TRIANGLES)
	var cols: int = 10
	var trows: int = 64
	var uv_list: Array[Vector2] = []
	var vpos: Array[Vector3] = []
	for i in trows + 1:
		var u: float = -1.0 + 2.0 * float(i) / float(trows)
		var z: float = u * BOARD_HALF
		var hw: float = _board_half_width(u) * 1.004
		var ty: float = _board_bottom_y(u) + _board_thick(u)
		for j in cols + 1:
			var tt: float = -1.0 + 2.0 * float(j) / float(cols)
			var x: float = tt * hw
			var y: float = ty + 0.0009 + 0.0007 * (1.0 - tt * tt)
			vpos.append(Vector3(x, y, z))
			uv_list.append(Vector2(tt * 0.5 + 0.5, float(i) / float(trows)))
	for i in trows:
		for j in cols:
			var a: int = i * (cols + 1) + j
			var b: int = a + 1
			var c: int = a + cols + 1
			var d: int = c + 1
			# rows:-Z -> +Z, cols:-X -> +X -> 法线 +Y
			for tri in [[a, b, d], [a, d, c]]:
				for vi in tri:
					st.set_uv(uv_list[vi])
					st.add_vertex(vpos[vi])
	var top_mesh := ArrayMesh.new()
	st.generate_normals()
	st.commit(top_mesh)
	var top_mat: StandardMaterial3D = _make_board_top_material()
	top_mesh.surface_set_material(0, top_mat)
	var top_mi := MeshInstance3D.new()
	top_mi.name = "BoardTopSheet"
	top_mi.mesh = top_mesh
	top_mi.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	_board_root.add_child(top_mi)
	_finish_mesh(buckets, _board_root, "BoardBody")
	# --- 板头/板尾保护头（小圆角包边）---
	var tip_b: Dictionary = {}
	_super_into(tip_b, "board_edge", Vector3(0.036, 0.012, 0.05), Vector3(0.0, _board_bottom_y(1.0) + 0.006, -BOARD_HALF + 0.045), 0.5, 0.6, Basis(Vector3.RIGHT, 0.18), 10, 20)
	_super_into(tip_b, "board_edge", Vector3(0.034, 0.012, 0.05), Vector3(0.0, _board_bottom_y(1.0) + 0.006, BOARD_HALF - 0.045), 0.5, 0.6, Basis(Vector3.RIGHT, -0.18), 10, 20)
	_finish_mesh(tip_b, _board_root, "BoardTips")

func _band(x: float, a: float, b: float, e: float) -> float:
	return smoothstep(a - e, a + e, x) * (1.0 - smoothstep(b - e, b + e, x))

func _hash2(ix: int, iy: int) -> float:
	var n: int = ix * 374761393 + iy * 668265263
	n = (n ^ (n >> 13)) * 1274126177
	n = n ^ (n >> 16)
	return float(n & 0xFFFFFF) / float(0xFFFFFF)

func _vnoise(x: float, y: float) -> float:
	var ix: int = int(floor(x))
	var iy: int = int(floor(y))
	var fx: float = x - float(ix)
	var fy: float = y - float(iy)
	fx = fx * fx * (3.0 - 2.0 * fx)
	fy = fy * fy * (3.0 - 2.0 * fy)
	var a: float = _hash2(ix, iy)
	var b: float = _hash2(ix + 1, iy)
	var c: float = _hash2(ix, iy + 1)
	var d: float = _hash2(ix + 1, iy + 1)
	return lerpf(lerpf(a, b, fx), lerpf(c, d, fx), fy)

func _fbm2(x: float, y: float) -> float:
	return _vnoise(x, y) * 0.62 + _vnoise(x * 2.07 + 3.1, y * 2.07 + 7.3) * 0.26 + _vnoise(x * 4.3 + 11.0, y * 4.3 + 1.7) * 0.12

func _make_board_top_material() -> StandardMaterial3D:
	var w: int = 192
	var h: int = 768
	var img := Image.create(w, h, false, Image.FORMAT_RGB8)
	for y in h:
		var v: float = (float(y) + 0.5) / float(h)
		for x in w:
			var t: float = ((float(x) + 0.5) / float(w)) * 2.0 - 1.0
			# --- 深色木纹 ---
			var warp: float = _fbm2(t * 2.2 + 3.1, v * 1.35 + 1.7)
			var grain: float = 0.5 + 0.5 * sin((t * 8.5 + 0.85 * warp + 0.22 * sin(v * 7.0 + 0.6)) * 12.0 + v * 2.1)
			var fine: float = _fbm2(t * 11.0 + 20.0, v * 42.0 + 5.0)
			var lum: float = 0.16 + 0.54 * pow(grain, 3.2) + 0.26 * (fine - 0.5)
			lum = clampf(lum, 0.0, 1.0)
			var wood := Color(0.056, 0.047, 0.040).lerp(Color(0.27, 0.195, 0.125), lum * 0.86)
			# 木纹轻微透印
			var wood_light := wood.lerp(Color(0.41, 0.31, 0.21), 0.24)
			wood = wood.lerp(wood_light, 0.14 + 0.16 * fine)
			var col := wood
			# --- 图案：奶油斜带 + 橙色饰条 ---
			var aa: float = 0.006
			var d: float = v - 0.17 * t
			var cream_m: float = _band(d, 0.330, 0.420, aa)
			cream_m = maxf(cream_m, 1.0 - smoothstep(0.022, 0.036, v))
			cream_m = maxf(cream_m, smoothstep(0.945, 0.960, absf(t)))
			cream_m = maxf(cream_m, _band(v, 0.862, 0.874, aa))
			var cream_col := Color(0.72, 0.67, 0.56).lerp(Color(0.54, 0.49, 0.38), 0.18 + 0.32 * fine)
			col = col.lerp(cream_col, cream_m)
			var orange_m: float = _band(d, 0.437, 0.468, aa)
			var d2: float = v + 0.23 * t
			orange_m = maxf(orange_m, _band(d2, 0.660, 0.696, aa))
			orange_m = maxf(orange_m, smoothstep(0.884, 0.897, v))
			orange_m = maxf(orange_m, _band(d, 0.086, 0.112, 0.004))
			var orange_col := Color(0.92, 0.46, 0.13).lerp(Color(0.74, 0.34, 0.085), 0.35 * fine)
			col = col.lerp(orange_col, orange_m * (1.0 - cream_m * 0.2))
			# 细奶油线
			var pin_m: float = _band(d, 0.482, 0.494, 0.004)
			pin_m = maxf(pin_m, _band(d2, 0.714, 0.726, 0.004))
			col = col.lerp(cream_col, pin_m)
			# 小块墨绿嵌色（呼应板刃）
			var teal_m: float = _band(d, 0.305, 0.320, 0.004)
			col = col.lerp(Color(0.05, 0.20, 0.21), teal_m * 0.85)
			# 顶端/末端压暗，增加真实感
			var end_dark: float = 1.0 - 0.22 * smoothstep(0.93, 1.0, absf(t))
			col = Color(col.r * end_dark, col.g * end_dark, col.b * end_dark)
			img.set_pixel(x, y, col)
	img.generate_mipmaps()
	var tex := ImageTexture.create_from_image(img)
	var m := StandardMaterial3D.new()
	m.albedo_texture = tex
	m.albedo_color = Color(1, 1, 1)
	m.albedo_texture_force_srgb = true
	m.roughness = 0.58
	m.metallic = 0.02
	m.clearcoat_enabled = false
	m.specular_mode = BaseMaterial3D.SPECULAR_DISABLED
	m.texture_filter = BaseMaterial3D.TEXTURE_FILTER_LINEAR_WITH_MIPMAPS_ANISOTROPIC
	return m

# ============================================================================
#  雪靴 + 固定器（板体子节点，随板倾斜/旋转；双脚鸭式外八）
# ============================================================================
func _build_feet() -> void:
	for i in 2:
		var fr := Node3D.new()
		fr.name = "FootR" if i == 1 else "FootL"
		fr.position = Vector3(0.0, BOARD_TOP, STANCE_Z if i == 1 else -STANCE_Z)
		fr.rotation.y = DUCK[i]
		_board_root.add_child(fr)
		_foot_root.append(fr)
		_build_one_foot(fr, i)

func _build_one_foot(fr: Node3D, i: int) -> void:
	var b: Dictionary = {}
	var out: float = -1.0 if i == 0 else 1.0   # 外侧方向（左= -Z，右= +Z）

	# ---------------- 固定器底座 ----------------
	_super_into(b, "binding", Vector3(0.153, 0.015, 0.083), Vector3(0.010, 0.014, 0.0), 0.3, 0.42, Basis.IDENTITY, 8, 24)
	_super_into(b, "binding_panel", Vector3(0.118, 0.007, 0.060), Vector3(0.012, 0.031, 0.0), 0.35, 0.45, Basis.IDENTITY, 6, 16)
	for sx in [0.090, -0.094]:
		for sz in [-0.064, 0.064]:
			_super_into(b, "metal", Vector3(0.010, 0.004, 0.010), Vector3(sx, 0.032, sz), 0.5, 0.5, Basis.IDENTITY, 5, 10)
	# 侧翼 / 跟杯
	for sz in [-0.079, 0.079]:
		_super_into(b, "binding_panel", Vector3(0.104, 0.052, 0.015), Vector3(0.004, 0.082, sz), 0.42, 0.5, Basis.IDENTITY, 8, 18)
		_super_into(b, "binding", Vector3(0.07, 0.035, 0.012), Vector3(-0.045, 0.085, sz * 0.96), 0.4, 0.5, Basis.IDENTITY, 6, 14)
	_super_into(b, "binding", Vector3(0.036, 0.086, 0.079), Vector3(-0.128, 0.103, 0.0), 0.45, 0.5, Basis.IDENTITY, 10, 20)
	_super_into(b, "binding_panel", Vector3(0.020, 0.050, 0.054), Vector3(-0.148, 0.115, 0.0), 0.45, 0.5, Basis.IDENTITY, 8, 16)

	# ---------------- 高背（弧形壳体，带橙色包边与中央加强筋） ----------------
	var hb_bottom: float = 0.105
	var hb_top: float = 0.368
	var hb_center: float = 0.004
	var hb_thick: float = 0.017
	var hb_rows: int = 10
	var hb_cols: int = 16
	var hb_out: Array = []
	var hb_in: Array = []
	for r in hb_rows + 1:
		var t: float = float(r) / float(hb_rows)
		var amp: float = 1.04 * (1.0 - 0.68 * pow(t, 6.0))
		var rad: float = lerpf(0.122, 0.101, t)
		var y: float = lerpf(hb_bottom, hb_top, t)
		var xoff: float = hb_center - 0.030 * t
		var orow: Array[Vector3] = []
		var irow: Array[Vector3] = []
		for c in hb_cols + 1:
			var phi: float = lerpf(-amp, amp, float(c) / float(hb_cols))
			var yv: float = y - 0.014 * t * pow(absf(phi) / 1.05, 2.0)
			orow.append(Vector3(xoff - rad * cos(phi), yv, 0.94 * rad * sin(phi)))
			irow.append(Vector3(xoff - (rad - hb_thick) * cos(phi), yv, 0.94 * (rad - hb_thick) * sin(phi)))
		hb_out.append(orow)
		hb_in.append(irow)
	var hb_ov: Array[Vector3] = []
	var hb_oi: Array[int] = []
	var hb_iv: Array[Vector3] = []
	var hb_ii: Array[int] = []
	for r in hb_rows:
		for c in hb_cols:
			var a: int = r * (hb_cols + 1) + c
			var bb: int = a + 1
			var cc: int = a + hb_cols + 1
			var dd: int = cc + 1
			var o: int = hb_ov.size()
			hb_ov.append_array([hb_out[r][c], hb_out[r][c + 1], hb_out[r + 1][c + 1], hb_out[r][c], hb_out[r + 1][c + 1], hb_out[r + 1][c]])
			hb_oi.append_array([o, o + 1, o + 2, o + 3, o + 4, o + 5])
			var o2: int = hb_iv.size()
			hb_iv.append_array([hb_in[r][c], hb_in[r + 1][c], hb_in[r + 1][c + 1], hb_in[r][c], hb_in[r + 1][c + 1], hb_in[r][c + 1]])
			hb_ii.append_array([o2, o2 + 1, o2 + 2, o2 + 3, o2 + 4, o2 + 5])
	_bucket_put(b, "binding", hb_ov, hb_oi)
	_bucket_put(b, "binding_panel", hb_iv, hb_ii)
	# 边缘条（上缘 + 两侧）
	var rim_v: Array[Vector3] = []
	var rim_i: Array[int] = []
	for c in hb_cols:
		var o3: int = rim_v.size()
		rim_v.append_array([hb_out[hb_rows][c], hb_in[hb_rows][c], hb_in[hb_rows][c + 1], hb_out[hb_rows][c], hb_in[hb_rows][c + 1], hb_out[hb_rows][c + 1]])
		rim_i.append_array([o3, o3 + 1, o3 + 2, o3 + 3, o3 + 4, o3 + 5])
	for r in hb_rows:
		for c in [0, hb_cols]:
			var o4: int = rim_v.size()
			if c == 0:
				rim_v.append_array([hb_out[r][c], hb_in[r][c], hb_in[r + 1][c], hb_out[r][c], hb_in[r + 1][c], hb_out[r + 1][c]])
			else:
				rim_v.append_array([hb_out[r][c], hb_out[r + 1][c], hb_in[r + 1][c], hb_out[r][c], hb_in[r + 1][c], hb_in[r][c]])
			rim_i.append_array([o4, o4 + 1, o4 + 2, o4 + 3, o4 + 4, o4 + 5])
	_bucket_put(b, "orange_trim", rim_v, rim_i)
	# 高背中央加强筋与奶油 logo
	var rib_pts: Array = []
	for k in 9:
		var t2: float = float(k) / 8.0
		var rad2: float = lerpf(0.122, 0.101, t2) + 0.006
		rib_pts.append(Vector3(hb_center - 0.030 * t2 - rad2, lerpf(hb_bottom + 0.012, hb_top - 0.028, t2), 0.0))
	_sweep_into(b, "binding_panel", rib_pts, 0.008, 0.020, [], 0.55, 10, false, true)
	_super_into(b, "cream", Vector3(0.004, 0.022, 0.011), Vector3(hb_center - 0.030 * 0.56 - lerpf(0.122, 0.101, 0.56) - 0.015, lerpf(hb_bottom, hb_top, 0.56), 0.0), 0.4, 0.45, Basis.IDENTITY, 6, 12)
	# 高背顶部橙色护条（沿弧线）
	var top_pts: Array = []
	for k in 13:
		var phi2: float = lerpf(-0.34, 0.34, float(k) / 12.0)
		var rr: float = 0.101
		top_pts.append(Vector3(hb_center - 0.030 - rr * cos(phi2), hb_top - 0.008 * pow(absf(phi2) / 0.34, 2.0) + 0.004, 0.94 * rr * sin(phi2)))
	_sweep_into(b, "strap_orange", top_pts, 0.007, 0.009, [], 1.0, 8, false, true)

	# ---------------- 雪靴：鞋底 ----------------
	_super_into(b, "rubber", Vector3(0.162, 0.021, 0.061), Vector3(0.012, 0.045, 0.0), 0.26, 0.42, Basis.IDENTITY, 8, 24)
	_super_into(b, "cream", Vector3(0.157, 0.013, 0.060), Vector3(0.012, 0.070, 0.0), 0.3, 0.42, Basis.IDENTITY, 8, 24)
	# 鞋底防滑齿（两侧可见的小凸块）
	for k in 5:
		var tx: float = -0.110 + 0.058 * float(k)
		_super_into(b, "rubber", Vector3(0.017, 0.010, 0.064), Vector3(tx, 0.028, 0.0), 0.45, 0.45, Basis.IDENTITY, 5, 14)
	# 鞋面：鞋头 / 脚背 / 后跟
	_super_into(b, "boot", Vector3(0.108, 0.060, 0.052), Vector3(0.060, 0.128, 0.0), 0.72, 0.68, Basis.IDENTITY, 12, 24)
	_super_into(b, "boot", Vector3(0.088, 0.076, 0.054), Vector3(0.000, 0.146, 0.0), 0.82, 0.72, Basis.IDENTITY, 12, 24)
	_super_into(b, "boot", Vector3(0.050, 0.068, 0.055), Vector3(-0.064, 0.132, 0.0), 0.66, 0.66, Basis.IDENTITY, 10, 20)
	# 鞋头防撞包边 / 后跟稳定片
	_super_into(b, "boot_panel", Vector3(0.050, 0.050, 0.052), Vector3(0.132, 0.118, 0.0), 0.62, 0.62, Basis.IDENTITY, 10, 22)
	_super_into(b, "boot_panel", Vector3(0.030, 0.062, 0.051), Vector3(-0.098, 0.108, 0.0), 0.6, 0.65, Basis.IDENTITY, 8, 18)
	# 靴筒（前倾，向鞋舌过渡）
	var cuff_rings: Array = [
		{"y": 0.120, "rx": 0.078, "rz": 0.060, "cx": -0.034, "mat": "boot"},
		{"y": 0.170, "rx": 0.074, "rz": 0.059, "cx": -0.030, "mat": "boot"},
		{"y": 0.225, "rx": 0.069, "rz": 0.058, "cx": -0.021, "mat": "boot"},
		{"y": 0.280, "rx": 0.064, "rz": 0.058, "cx": -0.011, "mat": "boot"},
		{"y": 0.325, "rx": 0.062, "rz": 0.059, "cx": -0.003, "mat": "boot"},
		{"y": 0.352, "rx": 0.060, "rz": 0.060, "cx": 0.001, "mat": "boot"},
		{"y": 0.370, "rx": 0.054, "rz": 0.054, "cx": 0.004, "mat": "boot_cuff"},
		{"y": 0.379, "rx": 0.043, "rz": 0.043, "cx": 0.005, "mat": "boot_cuff"},
	]
	_loft_into(b, cuff_rings, 24, true, true)
	# 鞋舌
	_super_into(b, "boot_cuff", Vector3(0.034, 0.100, 0.038), Vector3(0.036, 0.276, 0.0), 0.66, 0.62, Basis(Vector3.BACK, 0.10), 10, 20)
	_super_into(b, "boot_panel", Vector3(0.016, 0.060, 0.017), Vector3(0.070, 0.310, 0.0), 0.55, 0.55, Basis(Vector3.BACK, 0.14), 8, 14)
	# 靴筒束带（带橙色条 + 外侧卡扣）
	var cs_c: Vector3 = Vector3(-0.006, 0.302, 0.0)
	var cs_pts: Array = _circle_pts(cs_c, 0.069, 0.064, 28)
	_sweep_into(b, "strap", cs_pts, 0.006, 0.013, _ring_normals(cs_c, 0.069, 0.064, 28), 0.55, 8, true, false)
	_sweep_into(b, "strap_orange", _circle_pts(cs_c + Vector3(0, 0, 0), 0.074, 0.069, 28), 0.0035, 0.0045, _ring_normals(cs_c, 0.074, 0.069, 28), 0.6, 6, true, false)
	_super_into(b, "metal_dark", Vector3(0.020, 0.022, 0.010), Vector3(0.010, 0.302, out * 0.073), 0.45, 0.5, Basis.IDENTITY, 6, 12)
	_super_into(b, "metal_orange", Vector3(0.012, 0.013, 0.005), Vector3(0.010, 0.302, out * 0.082), 0.45, 0.5, Basis.IDENTITY, 5, 10)
	# BOA 旋钮（外侧）
	_super_into(b, "metal", Vector3(0.022, 0.022, 0.011), Vector3(-0.006, 0.245, out * 0.064), 0.55, 0.55, Basis.IDENTITY, 8, 16)
	_super_into(b, "metal_orange", Vector3(0.014, 0.014, 0.008), Vector3(-0.006, 0.245, out * 0.073), 0.55, 0.55, Basis.IDENTITY, 6, 14)
	_super_into(b, "cream", Vector3(0.006, 0.006, 0.004), Vector3(-0.006, 0.245, out * 0.080), 0.6, 0.6, Basis.IDENTITY, 4, 8)
	# 侧帮橙色标牌
	_super_into(b, "orange", Vector3(0.026, 0.010, 0.004), Vector3(-0.020, 0.212, out * 0.059), 0.5, 0.5, Basis.IDENTITY, 5, 12)
	_super_into(b, "cream", Vector3(0.012, 0.004, 0.003), Vector3(-0.020, 0.212, out * 0.063), 0.5, 0.5, Basis.IDENTITY, 4, 10)
	# 鞋带 / 钢丝绳（脚背三排）
	var lace_x: Array[float] = [0.026, 0.058, 0.090]
	var lace_y: Array[float] = [0.220, 0.204, 0.187]
	for k in 3:
		var lp: Array = []
		for q in 7:
			var zz: float = lerpf(-0.044, 0.044, float(q) / 6.0)
			var yy2: float = lace_y[k] - 0.030 * (zz / 0.044) * (zz / 0.044)
			lp.append(Vector3(lace_x[k] + 0.004 * (1.0 - (zz / 0.044) * (zz / 0.044)), yy2, zz))
		_sweep_into(b, "strap", lp, 0.0036, 0.0036, [], 1.0, 6, false, true)
	# 鞋舌顶部小提环
	var loop_pts: Array = [Vector3(0.060, 0.352, -0.018), Vector3(0.074, 0.382, -0.012), Vector3(0.080, 0.392, 0.0), Vector3(0.074, 0.382, 0.012), Vector3(0.060, 0.352, 0.018)]
	_sweep_into(b, "strap_orange", loop_pts, 0.0045, 0.0075, [], 0.8, 8, false, true)

	# ---------------- 脚踝绑带（弧形包覆脚背 + 橙色条 + 棘轮扣） ----------------
	var as_c: Vector3 = Vector3(-0.008, 0.0, 0.0)
	var as_pts: Array = []
	var as_nrm: Array = []
	for k in 17:
		var th: float = lerpf(-1.95, 1.95, float(k) / 16.0)
		var ct: float = cos(th)
		var st2: float = sin(th)
		var yy3: float = 0.268 + 0.040 * pow(maxf(ct, 0.0), 1.25)
		as_pts.append(Vector3(as_c.x + 0.076 * ct, yy3, 0.069 * st2))
		as_nrm.append(Vector3(ct, 0.32, st2 * 1.06).normalized())
	_sweep_into(b, "strap", as_pts, 0.007, 0.031, as_nrm, 0.5, 12, false, true)
	var as2_pts: Array = []
	var as2_nrm: Array = []
	for k in 13:
		var th2: float = lerpf(-1.45, 1.45, float(k) / 12.0)
		var ct2: float = cos(th2)
		var st3: float = sin(th2)
		var yy4: float = 0.268 + 0.040 * pow(maxf(ct2, 0.0), 1.25)
		var n2 := Vector3(ct2, 0.32, st3 * 1.06).normalized()
		as2_pts.append(Vector3(as_c.x + 0.076 * ct2, yy4, 0.069 * st3) + n2 * 0.0085)
		as2_nrm.append(n2)
	_sweep_into(b, "strap_orange", as2_pts, 0.004, 0.010, as2_nrm, 0.55, 8, false, true)
	# 棘轮扣（外侧）
	_super_into(b, "metal_dark", Vector3(0.016, 0.024, 0.022), Vector3(as_c.x - 0.020, 0.286, 0.077), 0.45, 0.5, Basis.IDENTITY, 6, 14)
	_super_into(b, "metal_orange", Vector3(0.011, 0.016, 0.014), Vector3(as_c.x - 0.020, 0.291, 0.090), 0.45, 0.5, Basis.IDENTITY, 5, 12)

	# ---------------- 脚尖绑带（弧形包覆鞋头 + 橙色条） ----------------
	var ts_pts: Array = []
	var ts_nrm: Array = []
	for k in 15:
		var th3: float = lerpf(-1.42, 1.42, float(k) / 14.0)
		var ct3: float = cos(th3)
		var st4: float = sin(th3)
		var yy5: float = 0.118 + 0.078 * pow(maxf(ct3, 0.0), 1.12)
		ts_pts.append(Vector3(0.104 + 0.022 * ct3, yy5, 0.060 * st4))
		ts_nrm.append(Vector3(0.28, ct3, st4).normalized())
	_sweep_into(b, "strap", ts_pts, 0.006, 0.025, ts_nrm, 0.5, 10, false, true)
	var ts2_pts: Array = []
	var ts2_nrm: Array = []
	for k in 11:
		var th4: float = lerpf(-1.1, 1.1, float(k) / 10.0)
		var ct4: float = cos(th4)
		var st5: float = sin(th4)
		var yy6: float = 0.118 + 0.078 * pow(maxf(ct4, 0.0), 1.12)
		var n4 := Vector3(0.28, ct4, st5).normalized()
		ts2_pts.append(Vector3(0.104 + 0.022 * ct4, yy6, 0.060 * st5) + n4 * 0.0075)
		ts2_nrm.append(n4)
	_sweep_into(b, "strap_orange", ts2_pts, 0.0035, 0.009, ts2_nrm, 0.55, 8, false, true)
	_super_into(b, "metal_dark", Vector3(0.014, 0.020, 0.018), Vector3(0.100, 0.158, 0.070), 0.45, 0.5, Basis.IDENTITY, 6, 12)

	_finish_mesh(b, fr, "FootGear")

# ============================================================================
#  躯干：雪裤臀部 + 硬壳外套（肩轭 / 拉链 / 领口 / 兜帽 / 抽绳 / 胸袋）
# ============================================================================
func _make_jacket_rings() -> Array:
	return [
		{"y": -0.150, "rx": 0.128, "rx_b": 0.134, "rz": 0.172, "cx": 0.0, "mat": "jacket_dark"},
		{"y": -0.132, "rx": 0.142, "rx_b": 0.150, "rz": 0.187, "cx": 0.0, "mat": "jacket_dark"},
		{"y": -0.075, "rx": 0.140, "rx_b": 0.152, "rz": 0.186, "cx": 0.0, "mat": "jacket"},
		{"y": -0.015, "rx": 0.136, "rx_b": 0.143, "rz": 0.177, "cx": 0.0, "mat": "jacket"},
		{"y": 0.050, "rx": 0.133, "rx_b": 0.136, "rz": 0.172, "cx": 0.0, "mat": "jacket"},
		{"y": 0.130, "rx": 0.140, "rx_b": 0.135, "rz": 0.180, "cx": 0.002, "mat": "jacket"},
		{"y": 0.210, "rx": 0.150, "rx_b": 0.138, "rz": 0.193, "cx": 0.003, "mat": "jacket"},
		{"y": 0.290, "rx": 0.158, "rx_b": 0.142, "rz": 0.208, "cx": 0.006, "mat": "jacket"},
		{"y": 0.360, "rx": 0.160, "rx_b": 0.142, "rz": 0.222, "cx": 0.008, "mat": "jacket"},
		{"y": 0.410, "rx": 0.152, "rx_b": 0.138, "rz": 0.228, "cx": 0.006, "mat": "jacket"},
		{"y": 0.445, "rx": 0.136, "rx_b": 0.128, "rz": 0.212, "cx": 0.004, "mat": "jacket"},
		{"y": 0.475, "rx": 0.112, "rx_b": 0.112, "rz": 0.165, "cx": 0.002, "mat": "jacket"},
		{"y": 0.500, "rx": 0.086, "rx_b": 0.090, "rz": 0.105, "cx": 0.004, "mat": "jacket"},
		{"y": 0.520, "rx": 0.072, "rx_b": 0.078, "rz": 0.082, "cx": 0.004, "mat": "jacket"},
	]

func _profile_at(rings: Array, y: float) -> Dictionary:
	if y <= float(rings[0].y):
		return rings[0]
	var n: int = rings.size()
	if y >= float(rings[n - 1].y):
		return rings[n - 1]
	for i in n - 1:
		var a: Dictionary = rings[i]
		var b: Dictionary = rings[i + 1]
		if y >= float(a.y) and y <= float(b.y):
			var t: float = (y - float(a.y)) / maxf(float(b.y) - float(a.y), 0.0001)
			return {
				"rx": lerpf(float(a.rx), float(b.rx), t),
				"rx_b": lerpf(float(a.get("rx_b", a.rx)), float(b.get("rx_b", b.rx)), t),
				"rz": lerpf(float(a.rz), float(b.rz), t),
				"cx": lerpf(float(a.get("cx", 0.0)), float(b.get("cx", 0.0)), t),
			}
	return rings[n - 1]

## 躯干表面上的点：y 为脊线局部高度，a 为绕 Y 的方位角（0=正前 +X，-π/2=左，+π/2=右）。
func _torso_surface(y: float, a: float, lift: float = 0.0) -> Vector3:
	var pr: Dictionary = _profile_at(_jacket_rings, y)
	var ca: float = cos(a)
	var rx: float = float(pr.rx_b) if ca < 0.0 else float(pr.rx)
	return Vector3(float(pr.cx) + (rx + lift) * ca, y, (float(pr.rz) + lift) * sin(a))

func _torso_normal(y: float, a: float) -> Vector3:
	var pr: Dictionary = _profile_at(_jacket_rings, y)
	var rx: float = float(pr.rx_b) if cos(a) < 0.0 else float(pr.rx)
	return Vector3(cos(a) / maxf(rx, 0.01), 0.0, sin(a) / maxf(float(pr.rz), 0.01)).normalized()

func _build_pelvis_and_jacket() -> void:
	_body_root = Node3D.new()
	_body_root.name = "BodyRoot"
	_rig.add_child(_body_root)
	# ---------------- 雪裤臀部 ----------------
	var pb: Dictionary = {}
	var pelvis_rings: Array = [
		{"y": -0.200, "rx": 0.050, "rx_b": 0.065, "rz": 0.085, "mat": "pants"},
		{"y": -0.182, "rx": 0.098, "rx_b": 0.120, "rz": 0.148, "mat": "pants"},
		{"y": -0.140, "rx": 0.126, "rx_b": 0.152, "rz": 0.176, "mat": "pants"},
		{"y": -0.080, "rx": 0.130, "rx_b": 0.154, "rz": 0.186, "mat": "pants_dark"},
		{"y": -0.020, "rx": 0.130, "rx_b": 0.146, "rz": 0.184, "mat": "pants"},
		{"y": 0.045, "rx": 0.126, "rx_b": 0.134, "rz": 0.176, "mat": "pants"},
		{"y": 0.075, "rx": 0.112, "rx_b": 0.116, "rz": 0.160, "mat": "pants"},
	]
	_loft_into(pb, pelvis_rings, 26, true, true)
	# 裤腰抽绳头 / 带环细节（衣摆下方露出一点）
	_super_into(pb, "strap", Vector3(0.010, 0.030, 0.020), Vector3(0.118, -0.085, -0.060), 0.6, 0.6, Basis(Vector3.BACK, -0.3), 5, 10)
	_super_into(pb, "metal_orange", Vector3(0.006, 0.014, 0.006), Vector3(0.135, -0.100, -0.066), 0.6, 0.6, Basis(Vector3.BACK, -0.3), 5, 10)
	_finish_mesh(pb, _body_root, "PantsSeat")

	# ---------------- 硬壳外套主体 ----------------
	_spine = Node3D.new()
	_spine.name = "Spine"
	_rig.add_child(_spine)
	var jb: Dictionary = {}
	_loft_into(jb, _jacket_rings, 30, true, true)
	# 橙色肩轭（略大一层，覆盖肩部与上胸）
	var yoke_rings: Array = [
		{"y": 0.402, "rx": 0.161, "rx_b": 0.145, "rz": 0.230, "cx": 0.007, "mat": "orange"},
		{"y": 0.424, "rx": 0.155, "rx_b": 0.141, "rz": 0.234, "cx": 0.006, "mat": "orange"},
		{"y": 0.447, "rx": 0.143, "rx_b": 0.134, "rz": 0.218, "cx": 0.004, "mat": "orange"},
		{"y": 0.477, "rx": 0.118, "rx_b": 0.118, "rz": 0.170, "cx": 0.002, "mat": "orange"},
		{"y": 0.502, "rx": 0.092, "rx_b": 0.096, "rz": 0.111, "cx": 0.004, "mat": "orange"},
		{"y": 0.527, "rx": 0.076, "rx_b": 0.082, "rz": 0.086, "cx": 0.004, "mat": "orange"},
	]
	_loft_into(jb, yoke_rings, 30, true, true)
	# 肩轭下缘包边
	var yp_pts: Array = _circle_pts(Vector3(0.007, 0.399, 0.0), 0.160, 0.229, 40)
	_sweep_into(jb, "jacket_dark", yp_pts, 0.0045, 0.008, _ring_normals(Vector3(0.007, 0.399, 0.0), 0.160, 0.229, 40), 0.7, 8, true, false)

	# 主拉链（前中，沿衣身曲面）
	var zp: Array = []
	for k in 28:
		var yy: float = lerpf(-0.143, 0.506, float(k) / 27.0)
		var p: Vector3 = _torso_surface(yy, 0.0, 0.0042 + 0.0068 * smoothstep(0.388, 0.404, yy))
		zp.append(p)
	_sweep_into(jb, "zipper", zp, 0.0040, 0.011, [], 0.5, 8, false, true)
	# 门襟缝线
	var pl: Array = []
	for k in 24:
		var yy2: float = lerpf(-0.130, 0.355, float(k) / 23.0)
		pl.append(_torso_surface(yy2, 0.075, 0.0022))
	_sweep_into(jb, "jacket_dark", pl, 0.0022, 0.0045, [], 0.6, 6, false, true)
	# 拉链头 + 橙色拉绳
	var zf: Vector3 = _torso_surface(0.402, 0.0, 0.0195)
	_super_into(jb, "metal", Vector3(0.007, 0.015, 0.009), zf, 0.45, 0.5, Basis.IDENTITY, 6, 12)
	_super_into(jb, "metal_orange", Vector3(0.006, 0.020, 0.009), zf + Vector3(0.008, -0.030, 0.004), 0.5, 0.5, Basis(Vector3.BACK, 0.18), 6, 12)
	# 衣摆反光细条
	var hem_pts: Array = _circle_pts(Vector3(0.0, -0.122, 0.0), 0.143, 0.188, 40)
	_sweep_into(jb, "line_light", hem_pts, 0.0030, 0.0045, _ring_normals(Vector3(0.0, -0.122, 0.0), 0.143, 0.188, 40), 0.65, 6, true, false)

	# 左胸斜拉链口袋 + 橙色拉头
	var cp: Array = []
	var cn: Array = []
	for k in 10:
		var tt: float = float(k) / 9.0
		var yy3: float = lerpf(0.330, 0.272, tt)
		var aa: float = lerpf(-0.84, -0.46, tt)
		cp.append(_torso_surface(yy3, aa, 0.0045))
		cn.append(_torso_normal(yy3, aa))
	_sweep_into(jb, "zipper", cp, 0.0038, 0.008, cn, 0.5, 8, false, true)
	var cp_end: Vector3 = cp[cp.size() - 1] + cn[cn.size() - 1] * 0.010
	_super_into(jb, "metal_orange", Vector3(0.006, 0.018, 0.008), cp_end + Vector3(0.0, -0.012, 0.0), 0.5, 0.5, Basis(Vector3.BACK, -0.2), 6, 12)
	# 右胸小标牌（奶油 + 橙色）
	var rp: Vector3 = _torso_surface(0.345, 0.66, 0.0048)
	var rn: Vector3 = _torso_normal(0.345, 0.66)
	var ryaw: float = -atan2(rn.z, rn.x)
	_super_into(jb, "cream", Vector3(0.004, 0.011, 0.030), rp, 0.4, 0.45, Basis(Vector3.UP, ryaw), 5, 14)
	_super_into(jb, "orange", Vector3(0.0045, 0.011, 0.009), rp + Vector3(0.0, 0.0, 0.0) + rn * 0.0012 + Basis(Vector3.UP, ryaw) * Vector3(0, 0, -0.023), 0.4, 0.45, Basis(Vector3.UP, ryaw), 5, 10)

	# 立领 / 橙色内衬
	var collar_rings: Array = [
		{"y": 0.490, "rx": 0.102, "rx_b": 0.098, "rz": 0.096, "cx": 0.008, "mat": "jacket"},
		{"y": 0.528, "rx": 0.091, "rx_b": 0.088, "rz": 0.086, "cx": 0.014, "mat": "jacket"},
		{"y": 0.562, "rx": 0.084, "rx_b": 0.082, "rz": 0.079, "cx": 0.020, "mat": "jacket"},
		{"y": 0.593, "rx": 0.085, "rx_b": 0.084, "rz": 0.081, "cx": 0.026, "mat": "lining"},
		{"y": 0.609, "rx": 0.079, "rx_b": 0.078, "rz": 0.076, "cx": 0.030, "mat": "lining"},
		{"y": 0.616, "rx": 0.068, "rx_b": 0.068, "rz": 0.066, "cx": 0.032, "mat": "lining"},
	]
	_loft_into(jb, collar_rings, 26, false, true)

	# 兜帽（堆叠在颈后）
	_super_into(jb, "jacket", Vector3(0.060, 0.084, 0.128), Vector3(-0.098, 0.462, 0.0), 0.78, 0.8, Basis(Vector3.BACK, 0.30), 12, 24)
	_super_into(jb, "jacket_dark", Vector3(0.050, 0.050, 0.108), Vector3(-0.074, 0.515, 0.0), 0.78, 0.8, Basis(Vector3.BACK, 0.22), 10, 20)
	# 兜帽开口橙色衬里边
	var hd_pts: Array = []
	for k in 11:
		var th5: float = lerpf(-1.25, 1.25, float(k) / 10.0)
		hd_pts.append(Vector3(-0.050 + 0.018 * cos(th5 * 0.9), 0.520 + 0.010 * cos(th5), 0.106 * sin(th5)))
	_sweep_into(jb, "lining", hd_pts, 0.008, 0.009, [], 0.8, 8, false, true)

	# 领口抽绳（奶白，两端金属头）
	for sz in [-1.0, 1.0]:
		var cpts: Array = []
		for k in 10:
			var tt2: float = float(k) / 9.0
			cpts.append(Vector3(0.094 + 0.062 * tt2, 0.582 - 0.160 * tt2 - 0.012 * sin(tt2 * PI), sz * (0.042 + 0.014 * tt2)))
		_sweep_into(jb, "cream", cpts, 0.0032, 0.0032, [], 1.0, 6, false, true)
		_super_into(jb, "metal_dark", Vector3(0.0045, 0.011, 0.0045), cpts[cpts.size() - 1] + Vector3(0.0, -0.008, 0.0), 0.7, 0.7, Basis.IDENTITY, 5, 8)

	# 腋下 / 侧缝细节线
	for sz in [-1.0, 1.0]:
		var sp: Array = []
		for k in 12:
			var yy4: float = lerpf(-0.095, 0.355, float(k) / 11.0)
			sp.append(_torso_surface(yy4, sz * 1.36, 0.0020))
		_sweep_into(jb, "jacket_dark", sp, 0.0022, 0.0042, [], 0.6, 6, false, true)

	_finish_mesh(jb, _spine, "Jacket")

# ============================================================================
#  头部：护脸脖套 + 头盔 + 雪镜（暖色镀膜镜片）+ 耳垫 + 下巴带
# ============================================================================
func _helmet_top_y(x: float, z: float) -> float:
	var hx: float = x / 0.136
	var hz: float = z / 0.128
	return 0.045 + 0.124 * sqrt(maxf(0.0, 1.0 - hx * hx - hz * hz))

func _goggle_pt(s: float, t: float) -> Vector3:
	var p: float = clampf(s, -1.0, 1.0)
	var q: float = clampf(t, -1.0, 1.0)
	p *= sqrt(maxf(0.0, 1.0 - 0.20 * q * q * q * q))
	q *= sqrt(maxf(0.0, 1.0 - 0.20 * p * p * p * p))
	var qq: float = q
	if qq < 0.0:
		qq *= 1.0 - 0.32 * exp(-pow(p / 0.30, 2.0))
	var z: float = 0.108 * p
	var y: float = 0.010 + 0.049 * qq
	var x: float = 0.146 - 0.038 * p * p - 0.008 * qq * qq
	return Vector3(x, y, z)

func _up_basis(n: Vector3, front_hint: Vector3) -> Basis:
	var y: Vector3 = n.normalized()
	var x: Vector3 = front_hint - y * front_hint.dot(y)
	if x.length_squared() < 1e-6:
		x = Vector3.RIGHT - y * y.x
	x = x.normalized()
	return Basis(x, y, x.cross(y))

func _build_head() -> void:
	_head = Node3D.new()
	_head.name = "Head"
	_rig.add_child(_head)
	var b: Dictionary = {}
	# ---------------- 护脸 / 脖套 ----------------
	var gaiter_rings: Array = [
		{"y": -0.250, "rx": 0.066, "rx_b": 0.068, "rz": 0.062, "cx": 0.028, "mat": "gaiter_dark"},
		{"y": -0.190, "rx": 0.062, "rx_b": 0.066, "rz": 0.060, "cx": 0.018, "mat": "gaiter_dark"},
		{"y": -0.130, "rx": 0.068, "rx_b": 0.072, "rz": 0.066, "cx": 0.012, "mat": "gaiter"},
		{"y": -0.085, "rx": 0.082, "rx_b": 0.082, "rz": 0.076, "cx": 0.008, "mat": "gaiter"},
		{"y": -0.048, "rx": 0.094, "rx_b": 0.088, "rz": 0.082, "cx": 0.005, "mat": "gaiter"},
		{"y": -0.012, "rx": 0.098, "rx_b": 0.092, "rz": 0.085, "cx": 0.004, "mat": "gaiter"},
		{"y": 0.028, "rx": 0.098, "rx_b": 0.094, "rz": 0.086, "cx": 0.003, "mat": "gaiter"},
		{"y": 0.060, "rx": 0.092, "rx_b": 0.090, "rz": 0.082, "cx": 0.002, "mat": "gaiter"},
		{"y": 0.080, "rx": 0.078, "rx_b": 0.080, "rz": 0.072, "cx": 0.002, "mat": "gaiter"},
	]
	_loft_into(b, gaiter_rings, 24, true, true)
	# 鼻梁处护脸隆起
	_super_into(b, "gaiter", Vector3(0.020, 0.026, 0.021), Vector3(0.096, -0.020, 0.0), 0.78, 0.78, Basis.IDENTITY, 8, 16)
	# 护脸下缘 / 夹克领口的阴影（深色收束）
	_super_into(b, "gaiter_dark", Vector3(0.072, 0.030, 0.068), Vector3(0.024, -0.236, 0.0), 0.85, 0.85, Basis.IDENTITY, 8, 18)

	# ---------------- 头盔 ----------------
	_super_into(b, "helmet", Vector3(0.136, 0.124, 0.128), Vector3(0.0, 0.045, 0.0), 0.94, 0.97, Basis.IDENTITY, 18, 36)
	_super_into(b, "helmet", Vector3(0.112, 0.074, 0.116), Vector3(-0.022, 0.004, 0.0), 0.88, 0.94, Basis.IDENTITY, 12, 28)
	# 帽檐
	_super_into(b, "helmet", Vector3(0.046, 0.010, 0.080), Vector3(0.114, 0.079, 0.0), 0.55, 0.62, Basis(Vector3.BACK, -0.22), 8, 22)
	# 顶部导流筋
	for sz in [-1.0, 1.0]:
		var rpts: Array = []
		var rnrm: Array = []
		for k in 10:
			var xx: float = lerpf(0.088, -0.100, float(k) / 9.0)
			var zz: float = sz * 0.062
			var yy: float = _helmet_top_y(xx, zz) + 0.002
			rpts.append(Vector3(xx, yy, zz))
			rnrm.append(Vector3(xx / (0.136 * 0.136), (yy - 0.045) / (0.124 * 0.124), zz / (0.128 * 0.128)).normalized())
		_sweep_into(b, "helmet_panel", rpts, 0.0065, 0.012, rnrm, 0.6, 8, false, true)
	# 通风槽
	var vent_xz: Array = [[0.030, -0.036], [0.030, 0.036], [-0.030, -0.040], [-0.030, 0.040], [-0.088, 0.0], [0.060, 0.0]]
	for vx in vent_xz:
		var x0: float = vx[0]
		var z0: float = vx[1]
		var y0: float = _helmet_top_y(x0, z0) + 0.0015
		var vn := Vector3(x0 / (0.136 * 0.136), (y0 - 0.045) / (0.124 * 0.124), z0 / (0.128 * 0.128)).normalized()
		_super_into(b, "vent", Vector3(0.026, 0.0045, 0.0095), Vector3(x0, y0, z0), 0.55, 0.6, _up_basis(vn, Vector3(0, 0, 1)), 5, 12)
	# 耳垫
	for sz in [-1.0, 1.0]:
		_super_into(b, "helmet_pad", Vector3(0.038, 0.052, 0.024), Vector3(-0.014, -0.038, sz * 0.104), 0.72, 0.66, Basis.IDENTITY, 9, 20)
		_super_into(b, "orange", Vector3(0.010, 0.016, 0.004), Vector3(-0.020, -0.048, sz * 0.126), 0.5, 0.5, Basis.IDENTITY, 5, 10)

	# ---------------- 雪镜带（环绕头盔） ----------------
	var strap_c: Vector3 = Vector3(0.0, 0.028, 0.0)
	_sweep_into(b, "strap", _circle_pts(strap_c, 0.138, 0.130, 44), 0.0045, 0.019, _ring_normals(strap_c, 0.138, 0.130, 44), 0.5, 8, true, false)
	_sweep_into(b, "strap_orange", _circle_pts(strap_c, 0.1405, 0.1325, 44), 0.0030, 0.006, _ring_normals(strap_c, 0.1405, 0.1325, 44), 0.55, 6, true, false)
	_super_into(b, "cream", Vector3(0.026, 0.010, 0.004), Vector3(0.020, 0.030, 0.1345), 0.5, 0.5, Basis(Vector3.UP, -0.15), 5, 12)
	_super_into(b, "orange", Vector3(0.008, 0.010, 0.004), Vector3(0.056, 0.030, 0.126), 0.5, 0.5, Basis(Vector3.UP, -0.42), 5, 10)

	# ---------------- 雪镜镜片（曲面网格） ----------------
	var ls: int = 24
	var lt: int = 12
	var lst := SurfaceTool.new()
	lst.begin(Mesh.PRIMITIVE_TRIANGLES)
	for i in ls + 1:
		var s0: float = -1.0 + 2.0 * float(i) / float(ls)
		for j in lt + 1:
			var t0: float = -1.0 + 2.0 * float(j) / float(lt)
			lst.set_uv(Vector2(0.5 + 0.5 * s0, 0.5 - 0.5 * t0))
			lst.add_vertex(_goggle_pt(s0, t0))
	for i in ls:
		for j in lt:
			var a: int = i * (lt + 1) + j
			var b10: int = a + lt + 1
			var b01: int = a + 1
			var b11: int = b10 + 1
			for vi in [a, b10, b11, a, b11, b01]:
				lst.add_index(vi)
	lst.generate_normals()
	var lens_mesh := ArrayMesh.new()
	lst.commit(lens_mesh)
	lens_mesh.surface_set_material(0, _mats["lens"])
	var lens_mi := MeshInstance3D.new()
	lens_mi.name = "GoggleLens"
	lens_mi.mesh = lens_mesh
	lens_mi.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	_head.add_child(lens_mi)
	# 镜框（闭合环，稍靠后）
	var frame_pts: Array = []
	var fc: int = 36
	for k in fc:
		var th: float = TAU * float(k) / float(fc)
		var s1: float = _sgnpow(cos(th), 0.56)
		var t1: float = _sgnpow(sin(th), 0.56)
		frame_pts.append(_goggle_pt(s1, t1) + Vector3(-0.004, 0.0, 0.0))
	_sweep_into(b, "goggle_frame", frame_pts, 0.0095, 0.0105, [], 1.0, 10, true, false)
	# 镜框侧面连接带扣
	for sz in [-1.0, 1.0]:
		_super_into(b, "goggle_frame", Vector3(0.040, 0.018, 0.012), Vector3(0.062, 0.022, sz * 0.112), 0.55, 0.6, Basis(Vector3.UP, -sz * 0.45), 7, 16)
		_super_into(b, "orange", Vector3(0.010, 0.007, 0.008), Vector3(0.052, 0.036, sz * 0.112), 0.5, 0.5, Basis(Vector3.UP, -sz * 0.45), 5, 10)
	# 镜框顶部小标牌
	_super_into(b, "cream", Vector3(0.007, 0.006, 0.022), Vector3(0.134, 0.069, 0.0), 0.5, 0.5, Basis.IDENTITY, 5, 12)
	_super_into(b, "orange", Vector3(0.0075, 0.0062, 0.007), Vector3(0.1345, 0.069, 0.0), 0.5, 0.5, Basis.IDENTITY, 5, 10)

	# ---------------- 下巴带 ----------------
	var chin_pts: Array = [
		Vector3(-0.010, -0.070, -0.102), Vector3(0.010, -0.110, -0.078),
		Vector3(0.048, -0.148, -0.052), Vector3(0.074, -0.160, -0.024),
		Vector3(0.080, -0.164, 0.0),
		Vector3(0.074, -0.160, 0.024), Vector3(0.048, -0.148, 0.052),
		Vector3(0.010, -0.110, 0.078), Vector3(-0.010, -0.070, 0.102),
	]
	_sweep_into(b, "strap", chin_pts, 0.0052, 0.0052, [], 1.0, 8, false, true)
	_super_into(b, "metal_dark", Vector3(0.012, 0.014, 0.008), Vector3(0.022, -0.126, 0.070), 0.45, 0.5, Basis(Vector3.BACK, 0.4), 5, 10)
	_finish_mesh(b, _head, "HeadGear")

	# 颈部（跟随躯干，不随头部转动；很短的深色连接段）
	var nb: Dictionary = {}
	var neck_rings: Array = [
		{"y": 0.500, "rx": 0.072, "rz": 0.068, "cx": 0.018, "mat": "gaiter_dark"},
		{"y": 0.545, "rx": 0.066, "rz": 0.063, "cx": 0.020, "mat": "gaiter_dark"},
		{"y": 0.585, "rx": 0.062, "rz": 0.060, "cx": 0.022, "mat": "gaiter_dark"},
	]
	_loft_into(nb, neck_rings, 20, true, true)
	_finish_mesh(nb, _spine, "Neck")

# ============================================================================
#  四肢：雪裤腿（工装袋 / 护膝 / 弹力裤脚）+ 袖筒 + 手套（分指）
# ============================================================================
func _build_limbs() -> void:
	for i in 2:
		var sd: float = -1.0 if i == 0 else 1.0      # 左= -1 外侧(-Z)，右= +1 外侧(+Z)
		var out_arm: float = sd
		var ln: String = "L" if i == 0 else "R"

		# ---------------- 大腿 ----------------
		var lu := Node3D.new()
		lu.name = "LegUpper" + ln
		_rig.add_child(lu)
		_leg_upper.append(lu)
		var tb: Dictionary = {}
		var thigh_rings: Array = [
			{"y": -0.470, "rx": 0.078, "rz": 0.079, "cx": 0.0, "mat": "pants"},
			{"y": -0.430, "rx": 0.084, "rz": 0.085, "cx": 0.0, "mat": "pants"},
			{"y": -0.370, "rx": 0.090, "rz": 0.091, "cx": 0.0, "mat": "pants"},
			{"y": -0.310, "rx": 0.094, "rz": 0.096, "cx": 0.0, "mat": "pants"},
			{"y": -0.230, "rx": 0.100, "rz": 0.102, "cx": 0.0, "mat": "pants"},
			{"y": -0.150, "rx": 0.104, "rz": 0.106, "cx": 0.0, "mat": "pants"},
			{"y": -0.070, "rx": 0.106, "rz": 0.106, "cx": 0.0, "mat": "pants"},
			{"y": 0.000, "rx": 0.103, "rz": 0.102, "cx": 0.0, "mat": "pants"},
			{"y": 0.040, "rx": 0.090, "rz": 0.092, "cx": 0.0, "mat": "pants"},
		]
		_loft_into(tb, thigh_rings, 24, true, true)
		# 工装口袋 + 袋盖 + 橙色拉头
		_super_into(tb, "pants", Vector3(0.058, 0.078, 0.023), Vector3(-0.006, -0.238, sd * 0.094), 0.45, 0.5, Basis(Vector3.RIGHT, 0.03), 10, 20)
		_super_into(tb, "pants_dark", Vector3(0.062, 0.028, 0.022), Vector3(-0.006, -0.158, sd * 0.101), 0.42, 0.5, Basis(Vector3.RIGHT, 0.06), 8, 18)
		_super_into(tb, "metal_orange", Vector3(0.006, 0.012, 0.007), Vector3(0.030, -0.170, sd * 0.121), 0.5, 0.5, Basis.IDENTITY, 5, 10)
		# 前侧立体压线（裤中线）
		var tseam: Array = []
		for k in 11:
			var yy: float = lerpf(-0.44, -0.04, float(k) / 10.0)
			var rr: float = lerpf(0.083, 0.104, float(k) / 10.0)
			tseam.append(Vector3(rr + 0.0018, yy, 0.0))
		_sweep_into(tb, "pants_dark", tseam, 0.0018, 0.004, [], 0.6, 6, false, true)
		_finish_mesh(tb, lu, "Thigh")

		# ---------------- 小腿（膝球 + 护膝片 + 裤腿 + 罗纹裤脚） ----------------
		var ll := Node3D.new()
		ll.name = "LegLower" + ln
		_rig.add_child(ll)
		_leg_lower.append(ll)
		var sb: Dictionary = {}
		_super_into(sb, "pants", Vector3(0.085, 0.080, 0.085), Vector3(0.0, 0.0, 0.0), 0.9, 0.9, Basis.IDENTITY, 9, 22)
		var shin_rings: Array = [
			{"y": -0.348, "rx": 0.083, "rz": 0.084, "cx": 0.002, "mat": "pants_cuff"},
			{"y": -0.337, "rx": 0.090, "rz": 0.091, "cx": 0.002, "mat": "pants_cuff"},
			{"y": -0.326, "rx": 0.086, "rz": 0.087, "cx": 0.002, "mat": "pants_cuff"},
			{"y": -0.315, "rx": 0.092, "rz": 0.093, "cx": 0.002, "mat": "pants_cuff"},
			{"y": -0.302, "rx": 0.086, "rz": 0.087, "cx": 0.001, "mat": "pants"},
			{"y": -0.265, "rx": 0.084, "rz": 0.085, "cx": 0.000, "mat": "pants"},
			{"y": -0.210, "rx": 0.085, "rz": 0.084, "cx": -0.004, "mat": "pants"},
			{"y": -0.150, "rx": 0.087, "rz": 0.085, "cx": -0.006, "mat": "pants"},
			{"y": -0.090, "rx": 0.088, "rz": 0.085, "cx": -0.004, "mat": "pants"},
			{"y": -0.035, "rx": 0.086, "rz": 0.084, "cx": -0.002, "mat": "pants"},
			{"y": 0.020, "rx": 0.084, "rz": 0.083, "cx": 0.0, "mat": "pants"},
			{"y": 0.045, "rx": 0.074, "rz": 0.074, "cx": 0.0, "mat": "pants"},
		]
		_loft_into(sb, shin_rings, 24, true, true)
		# 护膝 / 加固片（略凸起的深色贴片）
		_super_into(sb, "pants_dark", Vector3(0.036, 0.078, 0.060), Vector3(0.056, -0.018, 0.0), 0.62, 0.62, Basis.IDENTITY, 9, 18)
		_super_into(sb, "pants_dark", Vector3(0.016, 0.024, 0.040), Vector3(0.086, -0.060, 0.0), 0.55, 0.55, Basis.IDENTITY, 6, 14)
		# 小腿外侧拉链 / 橙色小拉头
		var szi: Array = []
		for k in 9:
			var yy2: float = lerpf(-0.285, -0.07, float(k) / 8.0)
			szi.append(Vector3(-0.004, yy2, sd * 0.0855))
		_sweep_into(sb, "pants_cuff", szi, 0.0026, 0.0042, [], 0.6, 6, false, true)
		_super_into(sb, "metal_orange", Vector3(0.006, 0.011, 0.006), Vector3(-0.002, -0.070, sd * 0.090), 0.5, 0.5, Basis.IDENTITY, 5, 10)
		_finish_mesh(sb, ll, "Shin")

		# ---------------- 上臂（肩球 + 橙色肩袖 + 袖筒） ----------------
		var au := Node3D.new()
		au.name = "ArmUpper" + ln
		_rig.add_child(au)
		_arm_upper.append(au)
		var ub: Dictionary = {}
		var ua_rings: Array = [
			{"y": -0.306, "rx": 0.050, "rz": 0.050, "cx": -0.004, "mat": "jacket"},
			{"y": -0.270, "rx": 0.056, "rz": 0.056, "cx": -0.004, "mat": "jacket"},
			{"y": -0.210, "rx": 0.062, "rz": 0.062, "cx": -0.006, "mat": "jacket"},
			{"y": -0.150, "rx": 0.068, "rz": 0.068, "cx": -0.005, "mat": "jacket"},
			{"y": -0.100, "rx": 0.074, "rz": 0.076, "cx": -0.003, "mat": "jacket"},
			{"y": -0.045, "rx": 0.079, "rz": 0.082, "cx": 0.0, "mat": "jacket"},
			{"y": -0.008, "rx": 0.079, "rz": 0.082, "cx": 0.0, "mat": "orange"},
			{"y": 0.000, "rx": 0.079, "rz": 0.082, "cx": 0.0, "mat": "orange"},
			{"y": 0.032, "rx": 0.068, "rz": 0.071, "cx": 0.0, "mat": "orange"},
			{"y": 0.050, "rx": 0.048, "rz": 0.050, "cx": 0.0, "mat": "orange"},
			{"y": 0.062, "rx": 0.028, "rz": 0.030, "cx": 0.0, "mat": "orange"},
		]
		_loft_into(ub, ua_rings, 22, true, true)
		# 袖山橙色拼缝线 + 上臂小标
		var us_pts: Array = _circle_pts(Vector3(-0.001, -0.047, 0.0), 0.081, 0.084, 26)
		_sweep_into(ub, "jacket_dark", us_pts, 0.0035, 0.006, _ring_normals(Vector3(-0.001, -0.047, 0.0), 0.081, 0.084, 26), 0.65, 6, true, false)
		_super_into(ub, "cream", Vector3(0.018, 0.022, 0.005), Vector3(0.000, -0.165, out_arm * 0.066), 0.5, 0.5, Basis(Vector3.UP, out_arm * 0.2), 6, 12)
		_super_into(ub, "orange", Vector3(0.010, 0.012, 0.004), Vector3(0.000, -0.192, out_arm * 0.065), 0.5, 0.5, Basis.IDENTITY, 5, 10)
		_finish_mesh(ub, au, "SleeveUpper")

		# ---------------- 前臂 ----------------
		var al := Node3D.new()
		al.name = "ArmLower" + ln
		_rig.add_child(al)
		_arm_lower.append(al)
		var fb: Dictionary = {}
		_super_into(fb, "jacket", Vector3(0.061, 0.061, 0.061), Vector3(0.0, 0.0, 0.0), 0.92, 0.92, Basis.IDENTITY, 9, 20)
		var fa_rings: Array = [
			{"y": -0.290, "rx": 0.038, "rz": 0.038, "cx": 0.0, "mat": "jacket_dark"},
			{"y": -0.276, "rx": 0.044, "rz": 0.044, "cx": 0.0, "mat": "jacket_dark"},
			{"y": -0.250, "rx": 0.047, "rz": 0.047, "cx": 0.001, "mat": "jacket"},
			{"y": -0.190, "rx": 0.052, "rz": 0.052, "cx": 0.002, "mat": "jacket"},
			{"y": -0.120, "rx": 0.058, "rz": 0.058, "cx": 0.002, "mat": "jacket"},
			{"y": -0.055, "rx": 0.062, "rz": 0.062, "cx": 0.0, "mat": "jacket"},
			{"y": -0.005, "rx": 0.060, "rz": 0.060, "cx": 0.0, "mat": "jacket"},
			{"y": 0.030, "rx": 0.052, "rz": 0.052, "cx": 0.0, "mat": "jacket"},
		]
		_loft_into(fb, fa_rings, 22, true, true)
		# 袖口魔术贴 + 反光条
		var rs: Array = _circle_pts(Vector3(0.001, -0.208, 0.0), 0.0555, 0.0555, 24)
		_sweep_into(fb, "line_light", rs, 0.0022, 0.0052, _ring_normals(Vector3(0.001, -0.208, 0.0), 0.0555, 0.0555, 24), 0.6, 6, true, false)
		_super_into(fb, "strap_orange", Vector3(0.026, 0.013, 0.007), Vector3(0.020, -0.258, out_arm * 0.044), 0.5, 0.5, Basis.IDENTITY, 6, 12)
		_super_into(fb, "strap", Vector3(0.028, 0.019, 0.006), Vector3(0.004, -0.258, out_arm * 0.046), 0.5, 0.5, Basis.IDENTITY, 6, 12)
		_finish_mesh(fb, al, "SleeveLower")

		# ---------------- 手套（袖口 + 掌 + 指节护片 + 四指 + 拇指） ----------------
		var hn := Node3D.new()
		hn.name = "Hand" + ln
		_rig.add_child(hn)
		_hand.append(hn)
		var gb: Dictionary = {}
		var thumb_side: float = -out_arm
		# 手套袖口（包住袖口末端）
		var gc_rings: Array = [
			{"y": -0.020, "rx": 0.048, "rz": 0.051, "cx": 0.0, "mat": "glove"},
			{"y": 0.020, "rx": 0.050, "rz": 0.053, "cx": 0.0, "mat": "glove"},
			{"y": 0.052, "rx": 0.053, "rz": 0.056, "cx": 0.0, "mat": "glove_panel"},
			{"y": 0.072, "rx": 0.046, "rz": 0.050, "cx": 0.0, "mat": "glove_panel"},
			{"y": 0.081, "rx": 0.034, "rz": 0.040, "cx": 0.0, "mat": "glove_panel"},
		]
		_loft_into(gb, gc_rings, 20, true, true)
		var gs: Array = _circle_pts(Vector3(0.0, 0.036, 0.0), 0.055, 0.058, 24)
		_sweep_into(gb, "strap", gs, 0.0048, 0.012, _ring_normals(Vector3(0.0, 0.036, 0.0), 0.055, 0.058, 24), 0.55, 8, true, false)
		_super_into(gb, "strap_orange", Vector3(0.008, 0.014, 0.022), Vector3(0.048, 0.038, 0.024), 0.5, 0.5, Basis.IDENTITY, 5, 10)
		# 手掌
		_super_into(gb, "glove", Vector3(0.033, 0.072, 0.050), Vector3(0.0, -0.065, 0.0), 0.72, 0.68, Basis.IDENTITY, 10, 22)
		_super_into(gb, "glove_panel", Vector3(0.012, 0.050, 0.038), Vector3(-0.024, -0.070, 0.0), 0.65, 0.65, Basis.IDENTITY, 8, 16)
		# 指节护片 + 橙色条
		_super_into(gb, "glove_panel", Vector3(0.017, 0.048, 0.044), Vector3(0.027, -0.062, 0.0), 0.5, 0.55, Basis.IDENTITY, 8, 18)
		_super_into(gb, "glove_orange", Vector3(0.005, 0.032, 0.034), Vector3(0.040, -0.060, 0.0), 0.5, 0.5, Basis.IDENTITY, 6, 14)
		# 四指（略微弯曲）
		var fz: Array[float] = [-0.034, -0.011, 0.012, 0.035]
		var fy: Array[float] = [-0.196, -0.208, -0.202, -0.184]
		var fr: Array[float] = [0.0110, 0.0118, 0.0112, 0.0098]
		for k in 4:
			var zc: float = fz[k]
			var ytip: float = fy[k]
			var pts: Array = [
				Vector3(-0.002, -0.118, zc),
				Vector3(-0.010, lerpf(-0.118, ytip, 0.36), zc),
				Vector3(-0.027, lerpf(-0.118, ytip, 0.70), zc),
				Vector3(-0.047, lerpf(-0.118, ytip, 0.94), zc),
				Vector3(-0.057, ytip, zc),
			]
			_sweep_into(gb, "glove", pts, fr[k] * 0.96, fr[k], [], 1.0, 8, false, true)
			_super_into(gb, "glove_panel", Vector3(0.008, 0.008, fr[k] * 0.82), Vector3(-0.057, ytip - 0.001, zc), 0.7, 0.7, Basis.IDENTITY, 5, 10)
		# 拇指
		var tp: Array = [
			Vector3(-0.006, -0.028, thumb_side * 0.038),
			Vector3(-0.022, -0.058, thumb_side * 0.064),
			Vector3(-0.046, -0.086, thumb_side * 0.062),
			Vector3(-0.062, -0.104, thumb_side * 0.052),
		]
		_sweep_into(gb, "glove", tp, 0.0138, 0.0138, [], 1.0, 8, false, true)
		_super_into(gb, "glove_panel", Vector3(0.010, 0.010, 0.010), Vector3(-0.064, -0.106, thumb_side * 0.050), 0.7, 0.7, Basis.IDENTITY, 5, 10)
		# 手背缝线
		var gseam: Array = [Vector3(0.032, -0.010, -0.028), Vector3(0.035, -0.040, -0.032), Vector3(0.036, -0.078, -0.034), Vector3(0.032, -0.112, -0.032)]
		_sweep_into(gb, "glove_panel", gseam, 0.0020, 0.0032, [], 0.6, 6, false, true)
		_finish_mesh(gb, hn, "Glove")

# ============================================================================
#  双骨 IK 与朝向工具
# ============================================================================
func _aim_basis(dir_down: Vector3, front_hint: Vector3) -> Basis:
	var y: Vector3 = -dir_down.normalized()
	var x: Vector3 = front_hint - y * front_hint.dot(y)
	if x.length_squared() < 1e-6:
		var alt := Vector3.BACK
		if absf(y.z) > 0.9:
			alt = Vector3.RIGHT
		x = alt - y * alt.dot(y)
	x = x.normalized()
	return Basis(x, y, x.cross(y))

func _aim_xf(origin: Vector3, dir_down: Vector3, front_hint: Vector3) -> Transform3D:
	if dir_down.length_squared() < 1e-10:
		return Transform3D(Basis.IDENTITY, origin)
	return Transform3D(_aim_basis(dir_down, front_hint), origin)

func _two_bone(root: Vector3, target: Vector3, l1: float, l2: float, pole: Vector3) -> Dictionary:
	var d: Vector3 = target - root
	var dist: float = d.length()
	var dir: Vector3 = d / maxf(dist, 0.0001)
	var max_d: float = l1 + l2 - 0.008
	var min_d: float = absf(l1 - l2) + 0.02
	dist = clampf(dist, min_d, max_d)
	var a: float = (l1 * l1 - l2 * l2 + dist * dist) / (2.0 * dist)
	var h: float = sqrt(maxf(0.0, l1 * l1 - a * a))
	var pd: Vector3 = pole - dir * pole.dot(dir)
	if pd.length_squared() < 1e-6:
		pd = Vector3.UP - dir * dir.y
	if pd.length_squared() < 1e-6:
		pd = Vector3.BACK
	pd = pd.normalized()
	return {"mid": root + dir * a + pd * h, "end": root + dir * dist}

# ============================================================================
#  每帧姿态求解（平滑状态 -> 关节变换）
# ============================================================================
func _apply_pose(_delta: float) -> void:
	if not _built:
		return
	var t: float = _time
	var s: float = smoothstep(0.0, 1.0, _s_seat)
	var brk: float = smoothstep(0.0, 1.0, _s_brake)
	var air: float = _s_air * (1.0 - s)
	var rec: float = _s_recover * (1.0 - s) * (1.0 - brk)
	var keep: float = (1.0 - brk) * (1.0 - s)
	var lean: float = _s_lean * keep
	var steer: float = _s_steer * keep
	var crouch: float = _s_crouch * keep
	var speed: float = _s_speed * (1.0 - s) * (1.0 - 0.5 * brk)
	var idle: float = (1.0 - speed) * keep
	var breath: float = sin(t * 1.55)
	var sway: float = sin(t * 0.68)
	var sway2: float = sin(t * 0.68 + 1.1)
	var seat_swing: float = sin(t * 1.05)
	var seat_swing2: float = sin(t * 0.82 + 0.5)

	# ---------------- 单板整体姿态 ----------------
	var roll_std: float = -lean * 0.56
	var yaw_std: float = -lean * 0.13 - steer * 0.08
	var roll: float = lerpf(roll_std, 0.30, brk)
	var yaw_b: float = lerpf(yaw_std, -1.20, brk)
	var lift: float = 0.146 * absf(sin(roll)) + 0.0015
	var stand_pos := Vector3(0.0, lift, 0.0)
	var stand_b := Basis(Vector3.UP, yaw_b) * Basis(Vector3.BACK, roll)
	if air > 0.001:
		stand_pos.y += 0.075 * air
		stand_b = stand_b * Basis(Vector3.RIGHT, 0.10 * air * sin(t * 4.0))
	var seat_pos := Vector3(0.022 * seat_swing2, -0.455 + 0.012 * sin(t * 1.25), -0.415 + 0.012 * seat_swing2)
	var seat_b := Basis(Vector3.UP, PI * 0.5 + 0.055 * seat_swing) * Basis(Vector3.BACK, -0.15 + 0.06 * sin(t * 1.25 + 0.6)) * Basis(Vector3.RIGHT, 0.10 + 0.03 * seat_swing)
	var bpos: Vector3 = stand_pos.lerp(seat_pos, s)
	var bq: Quaternion = stand_b.get_rotation_quaternion().slerp(seat_b.get_rotation_quaternion(), s)
	_board_root.transform = Transform3D(Basis(bq), bpos)

	# 脚踝目标（模型空间；随单板滚转 / 横板 / 悬挂而移动）
	for i in 2:
		_ankle_world[i] = _board_root.transform * _foot_root[i].transform * ANKLE_LOCAL

	# ---------------- 髋部 / 身体根 ----------------
	var hip_std := Vector3(
		0.018 + lean * 0.175 - brk * 0.095 + 0.008 * sway * idle + 0.035 * sin(t * 6.0) * rec,
		HIP_STAND_Y - crouch * 0.215 - 0.030 * speed - 0.095 * absf(lean) - brk * 0.235 + 0.006 * breath * idle + 0.004 * sin(t * 4.6) * speed + 0.040 * air,
		0.004 + steer * 0.012 + 0.007 * sway2 * idle + 0.020 * sin(t * 5.2) * rec + brk * 0.03
	)
	var hip_seat := Vector3(0.012 + 0.018 * seat_swing2, 0.150 + 0.004 * breath, 0.035 + 0.008 * sin(t * 0.55))
	var hip: Vector3 = hip_std.lerp(hip_seat, s)
	var yaw_std_b: float = 0.30 - lean * 0.11 - steer * 0.07
	var yaw_b_brk: float = -0.66
	var yaw_b_seat: float = PI * 0.5 + 0.05 * sin(t * 0.50)
	var yaw_b2: float = lerpf(yaw_std_b, yaw_b_brk, brk)
	yaw_b2 = lerpf(yaw_b2, yaw_b_seat, s)
	var pitch_std: float = lean * 0.39 + crouch * 0.07 - 0.025 * speed + 0.012 * breath * idle
	var pitch_brk: float = -0.28
	var pitch_seat: float = 0.10 + 0.015 * breath
	var pitch_b: float = lerpf(pitch_std, pitch_brk, brk)
	pitch_b = lerpf(pitch_b, pitch_seat, s)
	pitch_b += 0.06 * sin(t * 5.3) * rec
	var roll_b: float = 0.02 * sway * idle + 0.028 * sin(t * 0.9) * s + 0.15 * sin(t * 6.2) * rec
	var body_b := Basis(Vector3.UP, yaw_b2) * Basis(Vector3.BACK, -pitch_b) * Basis(Vector3.RIGHT, roll_b)
	var body_xf := Transform3D(body_b, hip)
	_body_root.transform = body_xf

	# ---------------- 脊柱 / 躯干 ----------------
	var sp_std: float = crouch * 0.30 + 0.022 * breath * idle + 0.035 * speed + 0.02 * absf(lean)
	var sp_brk: float = 0.19
	var sp_seat: float = 0.27 + 0.012 * breath
	var spitch: float = lerpf(lerpf(sp_std, sp_brk, brk), sp_seat, s)
	spitch += 0.06 * sin(t * 4.8 + 0.5) * rec
	var tw_std: float = 0.12 - lean * 0.06 + steer * 0.11
	var tw_brk: float = 0.16 + 0.04 * sin(t * 3.1) * brk
	var tw_seat: float = 0.02 * sin(t * 0.5 + 0.3)
	var twist: float = lerpf(lerpf(tw_std, tw_brk, brk), tw_seat, s)
	var sp_roll: float = -lean * 0.07 + 0.015 * sway * idle
	var spine_b := Basis(Vector3.UP, twist) * Basis(Vector3.BACK, -spitch) * Basis(Vector3.RIGHT, sp_roll)
	var spine_xf := body_xf * Transform3D(spine_b, Vector3(0.0, WAIST_Y, 0.0))
	_spine.transform = spine_xf

	# ---------------- 头部 ----------------
	var hy_std: float = 0.34 - steer * 0.15 - lean * 0.07
	var hy_brk: float = 0.26
	var hy_seat: float = 0.08 * sin(t * 0.48) + 0.04 * sin(t * 0.83)
	var hyaw: float = lerpf(lerpf(hy_std, hy_brk, brk), hy_seat, s)
	hyaw += 0.07 * sin(t * 5.6) * rec
	var hp_std: float = 0.08 + lean * 0.035 + 0.015 * breath * idle
	var hp_brk: float = 0.035
	var hp_seat: float = 0.035 + 0.02 * sin(t * 0.6)
	var hpitch: float = lerpf(lerpf(hp_std, hp_brk, brk), hp_seat, s)
	var hroll: float = 0.03 * sin(t * 0.42) * (idle + s) + 0.08 * sin(t * 6.0) * rec + lean * 0.07
	var head_b := Basis(Vector3.UP, hyaw) * Basis(Vector3.BACK, -hpitch) * Basis(Vector3.RIGHT, hroll)
	_head.transform = spine_xf * Transform3D(head_b, Vector3(0.03, HEAD_Y, 0.0))

	# ---------------- 双腿双骨 IK ----------------
	var body_fwd: Vector3 = body_b.x
	var body_right: Vector3 = body_b.z
	for i in 2:
		var sdi: float = -1.0 if i == 0 else 1.0
		var hip_joint: Vector3 = body_xf * Vector3(HIP_X, -0.012, sdi * HIP_HALF)
		var pole: Vector3 = body_fwd * 1.0 + body_right * (sdi * 0.36) + Vector3.UP * (0.07 + 0.10 * s)
		var sol: Dictionary = _two_bone(hip_joint, _ankle_world[i], THIGH_LEN, SHIN_LEN, pole)
		var knee: Vector3 = sol.mid
		var ankle: Vector3 = sol.end
		_knee_world[i] = knee
		_leg_upper[i].transform = _aim_xf(hip_joint, knee - hip_joint, pole)
		_leg_lower[i].transform = _aim_xf(knee, ankle - knee, pole)

	# ---------------- 双臂双骨 IK ----------------
	var shoulders: Array[Vector3] = [
		spine_xf * Vector3(0.012, SHOULDER_Y, -SHOULDER_Z),
		spine_xf * Vector3(0.012, SHOULDER_Y, SHOULDER_Z),
	]
	# 身体局部手部目标（相对髋中心；+X 前，+Z 右）
	var hl := Vector3(0.185 + 0.025 * speed - 0.030 * crouch, 0.105 - 0.060 * crouch - 0.035 * speed, -0.355 - 0.030 * speed + 0.035 * crouch)
	var hr := Vector3(0.165 + 0.025 * speed - 0.030 * crouch, 0.090 - 0.060 * crouch - 0.035 * speed, 0.355 + 0.030 * speed - 0.035 * crouch)
	# 压刃：内侧手前探压低，外侧手外展上扬（右倾=前刃 +X，左倾=后刃 -X）
	var p_l: float = maxf(lean, 0.0)
	var n_l: float = maxf(-lean, 0.0)
	hl = hl.lerp(Vector3(-0.08, 0.37, -0.67), p_l)
	hr = hr.lerp(Vector3(0.37, 0.00, 0.14), p_l)
	hl = hl.lerp(Vector3(0.33, 0.02, -0.40), n_l)
	hr = hr.lerp(Vector3(-0.07, 0.35, 0.54), n_l)
	# 下压：双手前探收拢
	hl += Vector3(0.085, -0.075, 0.060) * crouch
	hr += Vector3(0.085, -0.075, -0.060) * crouch
	# 刹车：双臂大幅张开保持平衡
	hl = hl.lerp(Vector3(-0.05, 0.30 + 0.03 * sin(t * 2.6), -0.60), brk)
	hr = hr.lerp(Vector3(0.09, 0.00 + 0.03 * sin(t * 2.6 + 1.0), 0.58), brk)
	# 失衡：双臂乱摆
	hl += Vector3(0.05 * sin(t * 7.0), 0.22, -0.15) * rec
	hr += Vector3(0.05 * sin(t * 7.0 + 1.3), 0.22, 0.15) * rec
	var stand_hl: Vector3 = body_xf * hl
	var stand_hr: Vector3 = body_xf * hr
	# 坐姿：双手轻搭大腿
	var seat_hl: Vector3 = body_xf * Vector3(0.190 + 0.018 * sin(t * 0.8), -0.012 + 0.008 * breath, -0.165 + 0.010 * seat_swing)
	var seat_hr: Vector3 = body_xf * Vector3(0.190 + 0.018 * sin(t * 0.8 + 0.7), -0.012 + 0.008 * breath, 0.165 + 0.008 * seat_swing)
	var hands: Array[Vector3] = [stand_hl.lerp(seat_hl, s), stand_hr.lerp(seat_hr, s)]
	for i in 2:
		var sdi2: float = -1.0 if i == 0 else 1.0
		var pole_l := Vector3(-0.34, -0.18, sdi2 * 0.86).normalized()
		pole_l = pole_l.lerp(Vector3(-0.40, -0.28, sdi2 * 0.80).normalized(), brk)
		pole_l = pole_l.lerp(Vector3(-0.15, -0.42, sdi2 * 0.86).normalized(), s)
		var elbow_pole: Vector3 = body_b * pole_l
		var sol2: Dictionary = _two_bone(shoulders[i], hands[i], UPPER_ARM, FOREARM, elbow_pole)
		var elbow: Vector3 = sol2.mid
		var wrist: Vector3 = sol2.end
		var d_local := Vector3(0.32, 0.20, sdi2 * 0.92)
		var dorsal: Vector3 = (body_b * d_local).lerp(Vector3(0.0, 1.0, 0.08), s).normalized()
		_arm_upper[i].transform = _aim_xf(shoulders[i], elbow - shoulders[i], dorsal)
		_arm_lower[i].transform = _aim_xf(elbow, wrist - elbow, dorsal)
		_hand[i].transform = _aim_xf(wrist, wrist - elbow, dorsal)
