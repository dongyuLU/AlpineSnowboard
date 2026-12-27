class_name AlpineLiftSystem
extends Node3D
## 三条可实际乘坐的循环吊椅缆车：
## 钢索、塔架、滑轮组、持续运行的吊椅、上客/下客逻辑、自动上椅与自动下车。
## 玩家由 Snowboarder 控制器驱动；本系统负责几何、动画与乘坐状态。

signal ride_started(lift_index: int)
signal ride_finished(lift_index: int)
signal tower_passed(lift_index: int)

const HANGER := 2.45
const RIDER_SEAT_X := -0.28
const FPS_ASSUME := 60.0

var terrain: AlpineTerrain
var data: Array = []
var quality := 2
var _up: Array = []
var _down: Array = []
var _loops: Array = []
var _stations: Array = []
var _speeds: Array = []
var _chair_s: Array = []
var _chair_counts: Array = []
var _chair_mmis: Array = []
var _chair_meshes: Array = []
var _chair_phase: Array = []
var _chair_time := 0.0

# 乘坐状态机
var waiting := false
var wait_lift := -1
var wait_chair := -1
var _wait_ready := false
var _boarding_ready := false
var riding := false
var ride_lift := -1
var ride_chair := -1
var ride_s := 0.0
var ride_done := false
var _next_tower := 0
var _tower_s: Array = []

# 材质
var _vc_mat: StandardMaterial3D
var _cable_mat: StandardMaterial3D
var _built := false
var _chair_cast := true


func setup(p_terrain: AlpineTerrain, lifts_data: Array, q: int = 2) -> void:
	terrain = p_terrain
	data = lifts_data
	quality = q
	_vc_mat = StandardMaterial3D.new()
	_vc_mat.vertex_color_use_as_albedo = true
	_vc_mat.vertex_color_is_srgb = true
	_vc_mat.roughness = 0.52
	_vc_mat.metallic = 0.35
	_vc_mat.metallic_specular = 0.55
	_vc_mat.cull_mode = BaseMaterial3D.CULL_DISABLED
	_cable_mat = StandardMaterial3D.new()
	_cable_mat.albedo_color = Color(0.12, 0.135, 0.155)
	_cable_mat.metallic = 0.85
	_cable_mat.roughness = 0.36
	_cable_mat.cull_mode = BaseMaterial3D.CULL_DISABLED
	_parse_paths()
	_build_cables()
	_build_towers()
	_build_chairs()
	_built = true
	set_physics_process(true)
	set_process(true)


func _parse_paths() -> void:
	for li in range(data.size()):
		var lf: Dictionary = data[li]
		var up: Array = []
		for p in lf["up_path"]:
			up.append(Vector3(float(p[0]), float(p[1]), float(p[2])))
		var down: Array = []
		for p in lf["down_path"]:
			down.append(Vector3(float(p[0]), float(p[1]), float(p[2])))
		_up.append(up)
		_down.append(down)
		_loops.append(float(lf["loop_len"]))
		_speeds.append(float(lf["speed"]))
		var sts: Array = []
		for st in lf.get("stations", []):
			sts.append(st)
		_stations.append(sts)
		var tws: Array = []
		for tw in lf.get("towers", []):
			tws.append(float(tw["s"]))
		_tower_s.append(tws)
		var n: int = int(round(float(lf["loop_len"]) / float(lf["chair_spacing"])))
		n = maxi(n, 12)
		_chair_counts.append(n)
		var spacing: float = float(lf["loop_len"]) / float(n)
		var arr := PackedFloat32Array()
		arr.resize(n)
		var phase: float = 0.37 * spacing
		for i in range(n):
			arr[i] = fposmod(float(i) * spacing + phase, float(lf["loop_len"]))
		_chair_s.append(arr)


# ===========================================================================
#  路径采样
# ===========================================================================
func _sample_up(li: int, s: float) -> Dictionary:
	var pts: Array = _up[li]
	var n: int = pts.size()
	var L: float = float(data[li]["length"])
	var u: float = clampf(s / L, 0.0, 1.0) * float(n - 1)
	var i: int = clampi(int(floor(u)), 0, n - 2)
	var f: float = u - float(i)
	var pos: Vector3 = pts[i].lerp(pts[i + 1], f)
	var j0: int = maxi(i - 1, 0)
	var j1: int = mini(i + 2, n - 1)
	var d: Vector3 = pts[j1] - pts[j0]
	var fwd := Vector2(d.x, d.z)
	if fwd.length() < 1e-5:
		fwd = Vector2(0.0, -1.0)
	fwd = fwd.normalized()
	return {"pos": pos, "fwd": fwd}


func _sample_down(li: int, s_local: float) -> Dictionary:
	var pts: Array = _down[li]
	var n: int = pts.size()
	var L: float = float(data[li]["length"])
	var u: float = clampf(s_local / L, 0.0, 1.0) * float(n - 1)
	var i: int = clampi(int(floor(u)), 0, n - 2)
	var f: float = u - float(i)
	var pos: Vector3 = pts[i].lerp(pts[i + 1], f)
	var j0: int = maxi(i - 1, 0)
	var j1: int = mini(i + 2, n - 1)
	var d: Vector3 = pts[j1] - pts[j0]
	var fwd := Vector2(d.x, d.z)
	if fwd.length() < 1e-5:
		fwd = Vector2(0.0, 1.0)
	fwd = fwd.normalized()
	return {"pos": pos, "fwd": fwd}


func _sample_loop(li: int, s: float) -> Dictionary:
	var L: float = float(data[li]["length"])
	var loop: float = _loops[li]
	var ss: float = fposmod(s, loop)
	if ss <= L:
		return _sample_up(li, ss)
	return _sample_down(li, ss - L)


func _fwd_to_basis(fwd: Vector2) -> Basis:
	var yaw: float = atan2(-fwd.x, -fwd.y)
	return Basis(Vector3.UP, yaw)


func _fwd_to_yaw(fwd: Vector2) -> float:
	return atan2(-fwd.x, -fwd.y)


# ===========================================================================
#  几何工具（顶点色合并网格）
# ===========================================================================
func _push_quad(v: PackedVector3Array, n: PackedVector3Array, c: PackedColorArray, idx: PackedInt32Array, a: Vector3, b: Vector3, cc: Vector3, d: Vector3, nrm: Vector3, col: Color) -> void:
	var base: int = v.size()
	v.append_array([a, b, cc, d])
	n.append_array([nrm, nrm, nrm, nrm])
	c.append_array([col, col, col, col])
	idx.append_array([base, base + 1, base + 2, base, base + 2, base + 3])


func _add_box(v: PackedVector3Array, n: PackedVector3Array, c: PackedColorArray, idx: PackedInt32Array, center: Vector3, size: Vector3, basis: Basis, col: Color) -> void:
	var hx: Vector3 = basis.x * (size.x * 0.5)
	var hy: Vector3 = basis.y * (size.y * 0.5)
	var hz: Vector3 = basis.z * (size.z * 0.5)
	var p000: Vector3 = center - hx - hy - hz
	var p100: Vector3 = center + hx - hy - hz
	var p010: Vector3 = center - hx + hy - hz
	var p110: Vector3 = center + hx + hy - hz
	var p001: Vector3 = center - hx - hy + hz
	var p101: Vector3 = center + hx - hy + hz
	var p011: Vector3 = center - hx + hy + hz
	var p111: Vector3 = center + hx + hy + hz
	_push_quad(v, n, c, idx, p000, p100, p110, p010, -basis.z, col)
	_push_quad(v, n, c, idx, p001, p101, p111, p011, basis.z, col)
	_push_quad(v, n, c, idx, p000, p100, p101, p001, -basis.y, col)
	_push_quad(v, n, c, idx, p010, p110, p111, p011, basis.y, col.lightened(0.08))
	_push_quad(v, n, c, idx, p000, p010, p011, p001, -basis.x, col)
	_push_quad(v, n, c, idx, p100, p110, p111, p101, basis.x, col)


func _add_cyl(v: PackedVector3Array, n: PackedVector3Array, c: PackedColorArray, idx: PackedInt32Array, a: Vector3, b: Vector3, r0: float, r1: float, sides: int, col: Color, caps: bool = true) -> void:
	var axis: Vector3 = b - a
	var al: float = axis.length()
	if al < 1e-5:
		return
	var az: Vector3 = axis / al
	var ref: Vector3 = Vector3.UP if absf(az.y) < 0.92 else Vector3.RIGHT
	var ax: Vector3 = ref.cross(az).normalized()
	var ay: Vector3 = az.cross(ax).normalized()
	var base: int = v.size()
	for ring in range(2):
		var p: Vector3 = a if ring == 0 else b
		var rr: float = r0 if ring == 0 else r1
		for s in range(sides + 1):
			var ang: float = TAU * float(s) / float(sides)
			var dir: Vector3 = ax * cos(ang) + ay * sin(ang)
			v.append(p + dir * rr)
			n.append(dir)
			c.append(col)
	for s in range(sides):
		var i0: int = base + s
		var i1: int = base + s + 1
		var i2: int = base + sides + 1 + s
		var i3: int = i2 + 1
		idx.append_array([i0, i1, i2, i1, i3, i2])
	if caps:
		# 端盖（中心扇面）
		for ring in range(2):
			var p: Vector3 = a if ring == 0 else b
			var rr: float = r0 if ring == 0 else r1
			var ci: int = v.size()
			var nn: Vector3 = -az if ring == 0 else az
			v.append(p)
			n.append(nn)
			c.append(col)
			for s in range(sides + 1):
				var ang: float = TAU * float(s) / float(sides)
				var dir: Vector3 = ax * cos(ang) + ay * sin(ang)
				v.append(p + dir * rr + nn * 0.005)
				n.append(nn)
				c.append(col)
			for s in range(sides):
				if ring == 0:
					idx.append_array([ci, ci + 1 + s + 1, ci + 1 + s])
				else:
					idx.append_array([ci, ci + 1 + s, ci + 1 + s + 1])


func _add_tube(v: PackedVector3Array, n: PackedVector3Array, c: PackedColorArray, idx: PackedInt32Array, pts: Array, radius: float, sides: int, col: Color) -> void:
	# 沿路径生成连续圆管（钢索）；路径点为座面高度，需 + HANGER
	if pts.size() < 2:
		return
	var base: int = v.size()
	var count: int = pts.size()
	var prev_side: Vector3 = Vector3(0.0, 1.0, 0.0)
	for i in range(count):
		var p: Vector3 = pts[i] + Vector3(0.0, HANGER, 0.0)
		var a: Vector3 = pts[maxi(i - 1, 0)] + Vector3(0.0, HANGER, 0.0)
		var b: Vector3 = pts[mini(i + 1, count - 1)] + Vector3(0.0, HANGER, 0.0)
		var tan: Vector3 = b - a
		tan.y *= 0.25
		if tan.length() < 1e-5:
			tan = Vector3(0, 0, -1)
		tan = tan.normalized()
		var side: Vector3 = tan.cross(Vector3.UP)
		if side.length() < 1e-4:
			side = prev_side
		side = side.normalized()
		var upv: Vector3 = side.cross(tan).normalized()
		prev_side = side
		for s in range(sides):
			var ang: float = TAU * float(s) / float(sides)
			var dir: Vector3 = side * cos(ang) + upv * sin(ang)
			v.append(p + dir * radius)
			n.append(dir)
			c.append(col)
	for i in range(count - 1):
		for s in range(sides):
			var i0: int = base + i * sides + s
			var i1: int = base + i * sides + (s + 1) % sides
			var i2: int = i0 + sides
			var i3: int = i1 + sides
			idx.append_array([i0, i1, i2, i1, i3, i2])


func _new_arrays() -> Dictionary:
	return {"v": PackedVector3Array(), "n": PackedVector3Array(), "c": PackedColorArray(), "idx": PackedInt32Array()}


func _commit(a: Dictionary, nm: String, mat: Material, shadows: bool) -> MeshInstance3D:
	var arrays: Array = []
	arrays.resize(Mesh.ARRAY_MAX)
	arrays[Mesh.ARRAY_VERTEX] = a["v"]
	arrays[Mesh.ARRAY_NORMAL] = a["n"]
	arrays[Mesh.ARRAY_COLOR] = a["c"]
	arrays[Mesh.ARRAY_INDEX] = a["idx"]
	var mesh := ArrayMesh.new()
	mesh.add_surface_from_arrays(Mesh.PRIMITIVE_TRIANGLES, arrays)
	mesh.surface_set_material(0, mat)
	var mi := MeshInstance3D.new()
	mi.name = nm
	mi.mesh = mesh
	mi.material_override = mat
	mi.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_ON if shadows else GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	mi.extra_cull_margin = 12.0
	add_child(mi)
	return mi


# ===========================================================================
#  钢索 / 塔架 / 吊椅
# ===========================================================================
func _build_cables() -> void:
	var a := _new_arrays()
	for li in range(data.size()):
		_add_tube(a["v"], a["n"], a["c"], a["idx"], _up[li], 0.042, 5, Color(0.78, 0.80, 0.82))
		_add_tube(a["v"], a["n"], a["c"], a["idx"], _down[li], 0.042, 5, Color(0.78, 0.80, 0.82))
	var mi := _commit(a, "LiftCables", _vc_mat, false)
	mi.extra_cull_margin = 400.0


func _build_towers() -> void:
	var a := _new_arrays()
	var v: PackedVector3Array = a["v"]
	var n: PackedVector3Array = a["n"]
	var c: PackedColorArray = a["c"]
	var idx: PackedInt32Array = a["idx"]
	var steel := Color(0.55, 0.59, 0.62)
	var steel_dark := Color(0.29, 0.32, 0.35)
	var steel_light := Color(0.68, 0.71, 0.73)
	var concrete := Color(0.48, 0.47, 0.44)
	var orange := Color(0.95, 0.42, 0.09)
	var snow := Color(0.89, 0.93, 0.97)
	for li in range(data.size()):
		var lift: Dictionary = data[li]
		# 各塔架位置处的朝向由路径决定
		for tw in lift.get("towers", []):
			var s: float = float(tw["s"])
			var x: float = float(tw["x"])
			var z: float = float(tw["z"])
			var gy: float = float(tw["ground_y"])
			var cy: float = float(tw["cable_y"])
			var sp: Dictionary = _sample_up(li, s)
			var fwd: Vector2 = sp["fwd"]
			var right2 := Vector2(-fwd.y, fwd.x)
			var right3 := Vector3(right2.x, 0.0, right2.y)
			var fwd3 := Vector3(fwd.x, 0.0, fwd.y)
			var B := Basis(right3, Vector3.UP, right3.cross(Vector3.UP).normalized())
			var Bf := Basis(right3, Vector3.UP, -fwd3)
			var base := Vector3(x, gy, z)
			# 混凝土基座 + 积雪
			_add_cyl(v, n, c, idx, base + Vector3(0, -0.35, 0), base + Vector3(0, 0.55, 0), 1.05, 0.86, 10, concrete, true)
			_add_cyl(v, n, c, idx, base + Vector3(0, 0.53, 0), base + Vector3(0, 0.68, 0), 0.95, 0.82, 10, snow, true)
			# 主立柱（锥形）
			_add_cyl(v, n, c, idx, base + Vector3(0, 0.55, 0), base + Vector3(0, cy - 0.62, 0), 0.36, 0.22, 10, steel, true)
			# 立柱箍环
			for hy in [cy * 0.25, cy * 0.55, cy - 1.5]:
				_add_cyl(v, n, c, idx, Vector3(x, hy, z), Vector3(x, hy + 0.16, z), 0.36, 0.35, 10, steel_dark, false)
			# 横臂
			_add_box(v, n, c, idx, Vector3(x, cy - 0.62, z), Vector3(4.55, 0.19, 0.22), B, steel_light)
			for sx in [-1.0, 1.0]:
				_add_box(v, n, c, idx, Vector3(x, cy - 0.62, z) + right3 * sx * 2.25, Vector3(0.16, 0.30, 0.32), B, orange)
				_add_box(v, n, c, idx, Vector3(x, cy - 0.46, z) + right3 * sx * 2.25, Vector3(0.30, 0.08, 0.44), B, snow)
			# 斜撑
			for sx in [-1.0, 1.0]:
				_add_cyl(v, n, c, idx, Vector3(x, cy - 2.1, z), Vector3(x, cy - 0.62, z) + right3 * sx * 1.72, 0.07, 0.055, 6, steel, true)
			# 滑轮梁与滑轮组（两侧各 4 个）
			for side_i in [-1.0, 1.0]:
				var cside: Vector3 = Vector3(x, cy - 0.44, z) + right3 * side_i * 1.15
				_add_box(v, n, c, idx, cside + Vector3(0, -0.01, 0), Vector3(0.32, 0.12, 2.75), Bf, steel_dark)
				for k in [-0.9, -0.3, 0.3, 0.9]:
					var wc: Vector3 = cside + fwd3 * k + Vector3(0.0, -0.01, 0.0)
					# 轮轴沿横臂方向（right3）
					_add_cyl(v, n, c, idx, wc - right3 * 0.10, wc + right3 * 0.10, 0.20, 0.20, 12, Color(0.16, 0.17, 0.19), true)
					_add_cyl(v, n, c, idx, wc - right3 * 0.12, wc + right3 * 0.12, 0.065, 0.065, 8, Color(0.72, 0.74, 0.76), true)
			# 塔顶航标 / 雪帽
			_add_cyl(v, n, c, idx, Vector3(x, cy - 0.25, z), Vector3(x, cy + 0.55, z), 0.07, 0.055, 7, steel_dark, true)
			_add_box(v, n, c, idx, Vector3(x, cy + 0.62, z), Vector3(0.34, 0.22, 0.34), B, orange)
			_add_box(v, n, c, idx, Vector3(x, cy + 0.78, z), Vector3(0.24, 0.08, 0.24), B, snow)
			# 检修梯（简化的两根立杆 + 横档）
			for sx in [-1.0, 1.0]:
				_add_cyl(v, n, c, idx, Vector3(x, gy + 1.0, z) + right3 * sx * 0.36 + fwd3 * 0.36, Vector3(x, cy - 1.3, z) + right3 * sx * 0.36 + fwd3 * 0.36, 0.028, 0.026, 5, steel_dark, false)
			for rung in range(1, 7):
				var ry: float = gy + 1.0 + (cy - 2.3 - gy) * float(rung) / 7.0
				_add_cyl(v, n, c, idx, Vector3(x, ry, z) - right3 * 0.36 + fwd3 * 0.36, Vector3(x, ry, z) + right3 * 0.36 + fwd3 * 0.36, 0.025, 0.025, 5, steel_dark, false)
	var mi := _commit(a, "LiftTowers", _vc_mat, true)
	mi.extra_cull_margin = 120.0


func _make_chair_mesh(seats: int) -> ArrayMesh:
	var v := PackedVector3Array()
	var n := PackedVector3Array()
	var c := PackedColorArray()
	var idx := PackedInt32Array()
	var steel := Color(0.47, 0.51, 0.54)
	var steel_dark := Color(0.20, 0.23, 0.26)
	var pad := Color(0.60, 0.19, 0.075)
	var pad_dark := Color(0.44, 0.12, 0.055)
	var black := Color(0.085, 0.095, 0.105)
	var snow := Color(0.89, 0.93, 0.98)
	var cream := Color(0.95, 0.88, 0.74)
	var orange := Color(0.95, 0.42, 0.09)
	var spacing: float = 0.56
	var half_span: float = float(seats - 1) * spacing * 0.5
	var B0 := Basis.IDENTITY
	# 底架主梁
	_add_box(v, n, c, idx, Vector3(0.0, -0.165, 0.02), Vector3(half_span * 2.0 + 0.72, 0.095, 0.18), B0, steel_dark)
	_add_box(v, n, c, idx, Vector3(0.0, -0.105, 0.06), Vector3(half_span * 2.0 + 0.30, 0.07, 0.42), B0, steel)
	for i in range(seats):
		var sx: float = -half_span + float(i) * spacing
		# 座垫与靠背
		_add_box(v, n, c, idx, Vector3(sx, -0.065, -0.02), Vector3(0.48, 0.115, 0.47), B0, pad)
		_add_box(v, n, c, idx, Vector3(sx, -0.01, -0.22), Vector3(0.50, 0.055, 0.035), B0, pad_dark)
		var back := Basis(Vector3.RIGHT, -0.14)
		_add_box(v, n, c, idx, Vector3(sx, 0.255, 0.265), Vector3(0.48, 0.56, 0.095), back, pad)
		_add_box(v, n, c, idx, Vector3(sx, 0.52, 0.30), Vector3(0.50, 0.045, 0.12), back, snow)
		# 靠背暖橙细边
		_add_box(v, n, c, idx, Vector3(sx, 0.30, 0.315), Vector3(0.44, 0.035, 0.02), back, cream)
		# 座下支架
		_add_box(v, n, c, idx, Vector3(sx, -0.155, 0.14), Vector3(0.08, 0.16, 0.32), B0, steel_dark)
	# 座位两侧扶手管
	for s_i in [-1.0, 1.0]:
		var ax: float = s_i * (half_span + 0.27)
		_add_cyl(v, n, c, idx, Vector3(ax, -0.14, 0.0), Vector3(ax, 0.45, 0.05), 0.038, 0.034, 8, steel, true)
		_add_cyl(v, n, c, idx, Vector3(ax, 0.45, 0.05), Vector3(ax, 0.45, 0.38), 0.034, 0.032, 8, steel, true)
	# 吊杆 / 弯臂 / 抱索器（座面原点在 y=0，钢索在 y=+HANGER）
	_add_cyl(v, n, c, idx, Vector3(0.0, 0.62, 0.33), Vector3(0.0, 1.86, 0.18), 0.072, 0.060, 10, steel, true)
	_add_cyl(v, n, c, idx, Vector3(0.0, 1.86, 0.18), Vector3(0.0, 2.22, 0.04), 0.060, 0.052, 10, steel, true)
	_add_cyl(v, n, c, idx, Vector3(0.0, 2.22, 0.04), Vector3(0.0, HANGER + 0.02, 0.0), 0.052, 0.066, 10, steel_dark, true)
	# 抱索器夹块 + 避雷/安全标
	_add_box(v, n, c, idx, Vector3(0.0, HANGER, 0.0), Vector3(0.46, 0.15, 0.24), B0, steel_dark)
	_add_box(v, n, c, idx, Vector3(0.0, HANGER + 0.10, 0.0), Vector3(0.28, 0.10, 0.34), B0, orange)
	# 吊杆上编号小牌
	_add_box(v, n, c, idx, Vector3(0.0, 1.46, 0.235), Vector3(0.27, 0.36, 0.045), B0, cream)
	_add_box(v, n, c, idx, Vector3(0.0, 1.53, 0.262), Vector3(0.19, 0.07, 0.02), B0, pad_dark)
	_add_box(v, n, c, idx, Vector3(0.0, 1.40, 0.262), Vector3(0.19, 0.07, 0.02), B0, pad_dark)
	# 脚踏横杆（单板可自然悬在上方）
	_add_cyl(v, n, c, idx, Vector3(-half_span - 0.18, -0.57, -0.46), Vector3(half_span + 0.18, -0.57, -0.46), 0.046, 0.046, 8, steel_dark, true)
	for s_i in [-1.0, 1.0]:
		_add_cyl(v, n, c, idx, Vector3(s_i * (half_span + 0.20), -0.17, 0.02), Vector3(s_i * (half_span + 0.20), -0.57, -0.46), 0.038, 0.034, 8, steel, true)
		_add_box(v, n, c, idx, Vector3(s_i * (half_span + 0.20), -0.575, -0.47), Vector3(0.30, 0.07, 0.20), B0, snow)
	# 中央安全压杆（位于坐姿膝前上方，视觉提示）
	_add_cyl(v, n, c, idx, Vector3(-half_span - 0.15, 0.48, -0.35), Vector3(half_span + 0.15, 0.48, -0.35), 0.035, 0.035, 8, steel_dark, true)
	for s_i in [-1.0, 1.0]:
		_add_cyl(v, n, c, idx, Vector3(s_i * (half_span + 0.22), 0.10, 0.03), Vector3(s_i * (half_span + 0.17), 0.48, -0.35), 0.030, 0.028, 7, steel, true)
	var arrays: Array = []
	arrays.resize(Mesh.ARRAY_MAX)
	arrays[Mesh.ARRAY_VERTEX] = v
	arrays[Mesh.ARRAY_NORMAL] = n
	arrays[Mesh.ARRAY_COLOR] = c
	arrays[Mesh.ARRAY_INDEX] = idx
	var mesh := ArrayMesh.new()
	mesh.add_surface_from_arrays(Mesh.PRIMITIVE_TRIANGLES, arrays)
	mesh.surface_set_material(0, _vc_mat)
	return mesh


func _build_chairs() -> void:
	for li in range(data.size()):
		var seats: int = 6 if li == 0 else 4
		var mesh := _make_chair_mesh(seats)
		_chair_meshes.append(mesh)
		var mm := MultiMesh.new()
		mm.transform_format = MultiMesh.TRANSFORM_3D
		mm.mesh = mesh
		mm.instance_count = _chair_counts[li]
		var mi := MultiMeshInstance3D.new()
		mi.name = "LiftChairs_%s" % str(data[li]["id"])
		mi.multimesh = mm
		mi.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_ON if quality >= 1 else GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
		mi.extra_cull_margin = 6.0
		add_child(mi)
		_chair_mmis.append(mi)
		_update_chair_mmi(li)


func _update_chair_mmi(li: int) -> void:
	if li >= _chair_mmis.size():
		return
	var mm: MultiMesh = _chair_mmis[li].multimesh
	var arr: PackedFloat32Array = _chair_s[li]
	for i in range(arr.size()):
		var sample: Dictionary = _sample_loop(li, float(arr[i]))
		var pos: Vector3 = sample["pos"]
		var fwd: Vector2 = sample["fwd"]
		var basis := _fwd_to_basis(fwd)
		# 轻微的吊椅摆动（不摇到角色，仅视觉）
		var sway: float = sin(_chair_time * 0.95 + float(i) * 0.61 + float(li) * 1.7) * 0.012
		basis = basis * Basis(Vector3.FORWARD, sway)
		mm.set_instance_transform(i, Transform3D(basis, pos + Vector3(0.0, sin(_chair_time * 0.8 + float(i) * 0.9) * 0.012, 0.0)))


func _physics_process(delta: float) -> void:
	if not _built:
		return
	var dt: float = minf(delta, 0.05)
	for li in range(data.size()):
		var sp: float = _speeds[li]
		var loop: float = _loops[li]
		var arr: PackedFloat32Array = _chair_s[li]
		for i in range(arr.size()):
			arr[i] = fposmod(float(arr[i]) + sp * dt, loop)
		_chair_s[li] = arr
	if waiting and wait_lift >= 0:
		var s: float = float(_chair_s[wait_lift][wait_chair])
		var d: float = 0.0 if s <= 0.9 else float(_loops[wait_lift]) - s
		if d <= 0.65:
			_begin_ride_from_wait()
	if riding and not ride_done and ride_lift >= 0:
		var prev_s: float = ride_s
		ride_s += _speeds[ride_lift] * dt
		# 过塔架音效事件
		var tws: Array = _tower_s[ride_lift]
		while _next_tower < tws.size() and prev_s < float(tws[_next_tower]) and ride_s >= float(tws[_next_tower]):
			tower_passed.emit(ride_lift)
			_next_tower += 1
		var trig: float = float(data[ride_lift]["unload_trigger_s"])
		if ride_s >= trig:
			ride_s = trig
			ride_done = true


func _process(delta: float) -> void:
	if not _built:
		return
	_chair_time += delta
	for li in range(_chair_mmis.size()):
		_update_chair_mmi(li)


func set_quality(q: int) -> void:
	quality = clampi(q, 0, 3)
	_chair_cast = quality >= 1
	for mi in _chair_mmis:
		mi.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_ON if _chair_cast else GeometryInstance3D.SHADOW_CASTING_SETTING_OFF


# ===========================================================================
#  玩家乘坐接口
# ===========================================================================
func get_lift_count() -> int:
	return data.size()


func get_lift(index: int) -> Dictionary:
	return data[index] if index >= 0 and index < data.size() else {}


func get_waiting_seconds() -> float:
	if not waiting or wait_lift < 0:
		return 0.0
	var s: float = float(_chair_s[wait_lift][wait_chair])
	var d: float = 0.0 if s <= 0.9 else float(_loops[wait_lift]) - s
	return d / maxf(float(_speeds[wait_lift]), 0.1)


func request_boarding(lift_index: int, _player_pos: Vector3) -> Dictionary:
	if waiting or riding or lift_index < 0 or lift_index >= data.size():
		return {"ok": false}
	_boarding_ready = false
	var loop: float = _loops[lift_index]
	var arr: PackedFloat32Array = _chair_s[lift_index]
	var best_i: int = 0
	var best_d: float = 1e18
	for i in range(arr.size()):
		var s: float = float(arr[i])
		# 已到上客点 / 正在进站的椅子优先；刚离开不到 1m 的算下一班
		var d: float = 0.0 if s <= 0.55 else loop - s
		if d < best_d:
			best_d = d
			best_i = i
	waiting = true
	wait_lift = lift_index
	wait_chair = best_i
	_wait_ready = best_d <= 0.7
	return {"ok": true, "wait_time": best_d / maxf(float(_speeds[lift_index]), 0.1), "chair": best_i, "lift_index": lift_index}


func poll_boarding() -> Dictionary:
	if _boarding_ready and riding:
		_boarding_ready = false
		var ready_lift: int = ride_lift
		wait_lift = -1
		wait_chair = -1
		return {"ready": true, "lift_index": ready_lift, "seat": get_ride_transform(), "wait_remaining": 0.0}
	if not waiting or wait_lift < 0:
		return {"ready": false}
	var s: float = float(_chair_s[wait_lift][wait_chair])
	var d: float = 0.0 if s <= 0.9 else float(_loops[wait_lift]) - s
	if not _wait_ready and d > 0.65:
		return {"ready": false, "wait_remaining": d / maxf(float(_speeds[wait_lift]), 0.1)}
	_begin_ride_from_wait()
	if _boarding_ready and riding:
		_boarding_ready = false
		var ready_lift2: int = ride_lift
		wait_lift = -1
		wait_chair = -1
		return {"ready": true, "lift_index": ready_lift2, "seat": get_ride_transform(), "wait_remaining": 0.0}
	return {"ready": false}


func _begin_ride_from_wait() -> void:
	if not waiting:
		return
	waiting = false
	_wait_ready = false
	riding = true
	ride_done = false
	ride_lift = wait_lift
	ride_chair = wait_chair
	_boarding_ready = true
	# 以当前椅子在循环中的实际位置作为起点，避免瞬移；通常接近 0
	var s: float = float(_chair_s[ride_lift][ride_chair])
	if s > float(data[ride_lift]["length"]):
		s = 0.0
	ride_s = s
	_next_tower = 0
	var tws: Array = _tower_s[ride_lift]
	while _next_tower < tws.size() and float(tws[_next_tower]) <= ride_s:
		_next_tower += 1
	ride_started.emit(ride_lift)


func is_ride_finished() -> bool:
	return riding and ride_done


func get_ride_transform() -> Transform3D:
	if not riding or ride_lift < 0:
		return Transform3D.IDENTITY
	var sample: Dictionary = _sample_up(ride_lift, ride_s)
	var pos: Vector3 = sample["pos"]
	var fwd: Vector2 = sample["fwd"]
	var right := Vector3(-fwd.y, 0.0, fwd.x)
	var yaw: float = _fwd_to_yaw(fwd)
	var basis := Basis(Vector3.UP, yaw)
	# 乘坐时轻微呼吸/摇荡，保持平稳
	var t: float = ride_s / maxf(float(_speeds[ride_lift]), 0.1)
	var sway: float = sin(t * 1.15) * 0.012
	basis = basis * Basis(Vector3.FORWARD, sway)
	var seat_pos: Vector3 = pos + right * RIDER_SEAT_X + Vector3(0.0, sin(t * 1.3) * 0.012, 0.0)
	return Transform3D(basis, seat_pos)


func get_ride_progress() -> float:
	if not riding or ride_lift < 0:
		return 0.0
	return clampf(ride_s / maxf(float(data[ride_lift]["unload_trigger_s"]), 1.0), 0.0, 1.0)


func get_ride_remaining() -> float:
	if not riding or ride_lift < 0:
		return 0.0
	return maxf(float(data[ride_lift]["unload_trigger_s"]) - ride_s, 0.0) / maxf(float(_speeds[ride_lift]), 0.1)


func end_ride() -> Dictionary:
	if not riding:
		return {}
	var lf: Dictionary = data[ride_lift]
	riding = false
	ride_done = false
	var li: int = ride_lift
	ride_lift = -1
	ride_chair = -1
	wait_lift = -1
	wait_chair = -1
	_boarding_ready = false
	ride_finished.emit(li)
	return lf


func cancel_all() -> void:
	waiting = false
	_wait_ready = false
	_boarding_ready = false
	riding = false
	ride_done = false
	wait_lift = -1
	wait_chair = -1
	ride_lift = -1
	ride_chair = -1


func get_chair_count(li: int) -> int:
	return _chair_counts[li] if li >= 0 and li < _chair_counts.size() else 0


func debug_state() -> Dictionary:
	return {
		"waiting": waiting, "wait_lift": wait_lift, "riding": riding, "ride_lift": ride_lift,
		"ride_s": snappedf(ride_s, 0.1), "ride_done": ride_done, "chairs": _chair_counts,
	}
