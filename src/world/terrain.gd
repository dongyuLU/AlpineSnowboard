class_name AlpineTerrain
extends Node3D
## 高度场采样、分块 LOD 地形网格、远景群山与雪面材质。
## 高度场以 4m 网格存储，世界 y 即海拔（米）。

const RES := 1025
const HALF := 2048.0
const SIZE := 4096.0
const STEP := 4.0
const CHUNK_COUNT := 8
const CHUNK_SIZE := 512.0
const FAR_N := 257
const FAR_HALF := 8192.0
const FAR_STEP := 64.0

var heights := PackedFloat32Array()
var trail_labels := PackedByteArray()
var far_heights := PackedFloat32Array()
var material: ShaderMaterial
var far_material: ShaderMaterial
var chunks: Array = []
var far_node: MeshInstance3D
var quality := 2
var _last_cam := Vector3(1e9, 0.0, 0.0)
var _lod_thresholds := [150.0, 360.0, 720.0]
var _lod4_requests := 0
var _lod4_build_ms := 0.0
var _built := false


func setup(mat: ShaderMaterial, q: int = 2) -> void:
	quality = q
	material = mat
	_load_height_data()
	_apply_quality(q)
	_build_chunks()
	_build_far()
	_built = true


func _load_u32_file(path: String, expected: int) -> PackedFloat32Array:
	var f := FileAccess.open(path, FileAccess.READ)
	if f == null:
		push_error("AlpineTerrain: cannot open %s" % path)
		return PackedFloat32Array()
	var raw := f.get_buffer(expected * 4)
	if raw.size() != expected * 4:
		push_error("AlpineTerrain: unexpected size for %s (%d)" % [path, raw.size()])
		return PackedFloat32Array()
	var arr := raw.to_float32_array()
	return arr


func _load_height_data() -> void:
	heights = _load_u32_file("res://data/heightmap.bin", RES * RES)
	var fallback := PackedFloat32Array()
	fallback.resize(RES * RES)
	for i in range(RES * RES):
		fallback[i] = 1500.0 + sin(float(i % RES) * 0.05) * 10.0
	if heights.size() != RES * RES:
		push_error("AlpineTerrain: heightmap invalid, using fallback")
		heights = fallback
	var tf := FileAccess.open("res://data/trail_id.bin", FileAccess.READ)
	if tf != null:
		var bytes := tf.get_buffer(RES * RES)
		if bytes.size() == RES * RES:
			trail_labels = bytes
	if trail_labels.size() != RES * RES:
		trail_labels.resize(RES * RES)
		trail_labels.fill(0)
	far_heights = _load_u32_file("res://data/far_height.bin", FAR_N * FAR_N)
	if far_heights.size() != FAR_N * FAR_N:
		far_heights.resize(FAR_N * FAR_N)
		far_heights.fill(1800.0)


func set_quality(q: int) -> void:
	quality = clampi(q, 0, 3)
	_apply_quality(quality)
	# 强制 LOD 重新计算
	_last_cam = Vector3(1e9, 0.0, 0.0)
	if material != null:
		var ns: float = float([0.45, 0.60, 0.72, 0.82][quality])
		material.set_shader_parameter("normal_strength", ns)


func _apply_quality(q: int) -> void:
	match q:
		0:
			_lod_thresholds = [130.0, 310.0, 640.0]
		1:
			_lod_thresholds = [180.0, 430.0, 850.0]
		2:
			_lod_thresholds = [250.0, 560.0, 1080.0]
		_:
			_lod_thresholds = [340.0, 720.0, 1400.0]


# ---------------------------------------------------------------------------
# 高度查询
# ---------------------------------------------------------------------------
func height(x: float, z: float) -> float:
	var fx: float = clampf((x + HALF) / STEP, 0.0, float(RES - 1) - 0.0001)
	var fz: float = clampf((z + HALF) / STEP, 0.0, float(RES - 1) - 0.0001)
	var ix: int = int(fx)
	var iz: int = int(fz)
	var u: float = fx - float(ix)
	var v: float = fz - float(iz)
	var i0: int = iz * RES + ix
	var h00: float = heights[i0]
	var h10: float = heights[i0 + 1]
	var h01: float = heights[i0 + RES]
	var h11: float = heights[i0 + RES + 1]
	return lerpf(lerpf(h00, h10, u), lerpf(h01, h11, u), v)


func normal(x: float, z: float, eps: float = 1.6) -> Vector3:
	var hl := height(x - eps, z)
	var hr := height(x + eps, z)
	var hd := height(x, z - eps)
	var hu := height(x, z + eps)
	var dx: float = (hr - hl) / (2.0 * eps)
	var dz: float = (hu - hd) / (2.0 * eps)
	return Vector3(-dx, 1.0, -dz).normalized()


func slope_deg(x: float, z: float) -> float:
	var n := normal(x, z, 2.5)
	return rad_to_deg(acos(clampf(n.y, 0.0, 1.0)))


func gradient(x: float, z: float, eps: float = 2.0) -> Vector2:
	# 世界高度梯度 (dH/dx, dH/dz)，指向海拔升高方向
	var dx: float = (height(x + eps, z) - height(x - eps, z)) / (2.0 * eps)
	var dz: float = (height(x, z + eps) - height(x, z - eps)) / (2.0 * eps)
	return Vector2(dx, dz)


func downhill(x: float, z: float) -> Vector2:
	var g := gradient(x, z, 3.0)
	var l := g.length()
	if l < 1e-6:
		return Vector2(0.0, 1.0)
	return -g / l


func trail_number(x: float, z: float) -> int:
	var ix: int = clampi(int(round((x + HALF) / STEP)), 0, RES - 1)
	var iz: int = clampi(int(round((z + HALF) / STEP)), 0, RES - 1)
	return int(trail_labels[iz * RES + ix])


# ---------------------------------------------------------------------------
# 分块 LOD
# ---------------------------------------------------------------------------
func _build_chunks() -> void:
	for cz in range(CHUNK_COUNT):
		for cx in range(CHUNK_COUNT):
			var x0: float = -HALF + float(cx) * CHUNK_SIZE
			var z0: float = -HALF + float(cz) * CHUNK_SIZE
			var ch := {
				"x0": x0, "z0": z0, "cx": cx, "cz": cz,
				"nodes": {}, "built": {}, "cur": 0,
			}
			chunks.append(ch)
			for st in [8, 16, 32]:
				_ensure_chunk_lod(ch, st)


func _ensure_chunk_lod(ch: Dictionary, step: int) -> void:
	if ch["built"].has(step):
		return
	var t0 := Time.get_ticks_msec()
	var mesh := _build_chunk_mesh(ch["x0"], ch["z0"], step)
	var mi := MeshInstance3D.new()
	mi.name = "Terrain_%d_%d_L%d" % [ch["cx"], ch["cz"], step]
	mi.mesh = mesh
	mi.material_override = material
	mi.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	mi.extra_cull_margin = 0.0
	mi.visible = false
	add_child(mi)
	ch["nodes"][step] = mi
	ch["built"][step] = true
	if step == 4:
		_lod4_requests += 1
		_lod4_build_ms += float(Time.get_ticks_msec() - t0)


func _build_chunk_mesh(x0: float, z0: float, step: int) -> ArrayMesh:
	var n: int = int(round(CHUNK_SIZE / float(step)))
	var w: int = n + 1
	var count: int = w * w
	var verts := PackedVector3Array()
	var norms := PackedVector3Array()
	verts.resize(count)
	norms.resize(count)
	# 法线按高度场中心差分；为了 LOD 接缝处连续，统一以 1.6m 采样
	var eps: float = 1.6
	var k := 0
	for j in range(w):
		var z: float = z0 + float(j) * float(step)
		for i in range(w):
			var x: float = x0 + float(i) * float(step)
			var h: float = height(x, z)
			verts[k] = Vector3(x, h, z)
			var hl: float = height(x - eps, z)
			var hr: float = height(x + eps, z)
			var hd: float = height(x, z - eps)
			var hu: float = height(x, z + eps)
			var dx: float = (hr - hl) / (2.0 * eps)
			var dz: float = (hu - hd) / (2.0 * eps)
			norms[k] = Vector3(-dx, 1.0, -dz).normalized()
			k += 1
	var idx := PackedInt32Array()
	idx.resize(n * n * 6)
	var q := 0
	for j in range(n):
		var row: int = j * w
		for i in range(n):
			var a: int = row + i
			var b: int = a + 1
			var c: int = a + w
			var d: int = c + 1
			# Godot 正面为顺时针（从外侧看），与 AlpineProps 地面绕序一致
			idx[q] = a
			idx[q + 1] = b
			idx[q + 2] = c
			idx[q + 3] = b
			idx[q + 4] = d
			idx[q + 5] = c
			q += 6
	var arrays: Array = []
	arrays.resize(Mesh.ARRAY_MAX)
	arrays[Mesh.ARRAY_VERTEX] = verts
	arrays[Mesh.ARRAY_NORMAL] = norms
	arrays[Mesh.ARRAY_INDEX] = idx
	var mesh := ArrayMesh.new()
	mesh.add_surface_from_arrays(Mesh.PRIMITIVE_TRIANGLES, arrays)
	mesh.surface_set_material(0, material)
	return mesh


func _build_far() -> void:
	var w: int = FAR_N
	var verts := PackedVector3Array()
	var norms := PackedVector3Array()
	verts.resize(w * w)
	norms.resize(w * w)
	var hh := PackedFloat32Array()
	hh.resize(w * w)
	# 节点实际高度：本地地图内略下沉（-0.35m），让本地精细网格覆盖在远山网格之上；
	# 其余区域使用 far_height.bin。
	for j in range(w):
		var z: float = -FAR_HALF + float(j) * FAR_STEP
		for i in range(w):
			var x: float = -FAR_HALF + float(i) * FAR_STEP
			var k: int = j * w + i
			if absf(x) <= HALF and absf(z) <= HALF:
				hh[k] = height(clampf(x, -HALF, HALF), clampf(z, -HALF, HALF)) - 0.35
			else:
				hh[k] = far_heights[k]
			verts[k] = Vector3(x, hh[k], z)
	for j in range(w):
		for i in range(w):
			var k: int = j * w + i
			var il: int = maxi(i - 1, 0)
			var ir: int = mini(i + 1, w - 1)
			var jd: int = maxi(j - 1, 0)
			var ju: int = mini(j + 1, w - 1)
			var dx: float = (hh[j * w + ir] - hh[j * w + il]) / (float(ir - il) * FAR_STEP)
			var dz: float = (hh[ju * w + i] - hh[jd * w + i]) / (float(ju - jd) * FAR_STEP)
			norms[k] = Vector3(-dx, 1.0, -dz).normalized()
	var idx := PackedInt32Array()
	for j in range(w - 1):
		for i in range(w - 1):
			# 跳过完全位于 [-1984,1984]^2 内部的格子（这些由本地精细地形覆盖）
			if i >= 97 and i <= 158 and j >= 97 and j <= 158:
				continue
			var a: int = j * w + i
			var b: int = a + 1
			var c: int = a + w
			var d: int = c + 1
			idx.append(a)
			idx.append(b)
			idx.append(c)
			idx.append(b)
			idx.append(d)
			idx.append(c)
	var arrays: Array = []
	arrays.resize(Mesh.ARRAY_MAX)
	arrays[Mesh.ARRAY_VERTEX] = verts
	arrays[Mesh.ARRAY_NORMAL] = norms
	arrays[Mesh.ARRAY_INDEX] = idx
	var mesh := ArrayMesh.new()
	mesh.add_surface_from_arrays(Mesh.PRIMITIVE_TRIANGLES, arrays)
	mesh.surface_set_material(0, material)
	far_node = MeshInstance3D.new()
	far_node.name = "FarMountains"
	far_node.mesh = mesh
	far_node.material_override = material
	far_node.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	far_node.extra_cull_margin = 10000.0
	add_child(far_node)


func update_lod(cam_pos: Vector3, force: bool = false) -> void:
	if not _built:
		return
	if not force and cam_pos.distance_squared_to(_last_cam) < 64.0:
		return
	_last_cam = cam_pos
	var th4: float = _lod_thresholds[0]
	var th8: float = _lod_thresholds[1]
	var th16: float = _lod_thresholds[2]
	for ch in chunks:
		var x0: float = ch["x0"]
		var z0: float = ch["z0"]
		var dx: float = maxf(maxf(x0 - cam_pos.x, cam_pos.x - (x0 + CHUNK_SIZE)), 0.0)
		var dz: float = maxf(maxf(z0 - cam_pos.z, cam_pos.z - (z0 + CHUNK_SIZE)), 0.0)
		var dist: float = sqrt(dx * dx + dz * dz)
		var step: int = 32
		if dist < th4:
			step = 4
		elif dist < th8:
			step = 8
		elif dist < th16:
			step = 16
		if step == 4 and not ch["built"].has(4):
			_ensure_chunk_lod(ch, 4)
		if int(ch["cur"]) != step:
			for s in ch["nodes"].keys():
				ch["nodes"][s].visible = (int(s) == step)
			ch["cur"] = step


func prebuild_near(cam_pos: Vector3) -> void:
	"""在传送/开局后立刻建好近处 LOD0，避免行进中卡顿。"""
	for ch in chunks:
		var dx: float = maxf(maxf(float(ch["x0"]) - cam_pos.x, cam_pos.x - (float(ch["x0"]) + CHUNK_SIZE)), 0.0)
		var dz: float = maxf(maxf(float(ch["z0"]) - cam_pos.z, cam_pos.z - (float(ch["z0"]) + CHUNK_SIZE)), 0.0)
		if sqrt(dx * dx + dz * dz) < _lod_thresholds[0] + 40.0:
			if not ch["built"].has(4):
				_ensure_chunk_lod(ch, 4)
	update_lod(cam_pos, true)


func stats() -> Dictionary:
	return {
		"height_min": _min_of(heights), "height_max": _max_of(heights),
		"lod4_built": _lod4_requests, "lod4_ms": snappedf(_lod4_build_ms, 0.1),
		"chunks": chunks.size(),
	}


func _min_of(a: PackedFloat32Array) -> float:
	var m: float = 1e9
	for v in a:
		if v < m:
			m = v
	return m


func _max_of(a: PackedFloat32Array) -> float:
	var m: float = -1e9
	for v in a:
		if v > m:
			m = v
	return m
