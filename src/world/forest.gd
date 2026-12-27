class_name AlpineForest
extends Node3D
## 雪松林与山野巨石。树木使用分块 MultiMesh + 近/远两级 LOD；
## 全部几何程序化生成（带积雪的云杉枝条、树干、树冠核心）。

const CELL := 256.0
const VARIANTS := 4
const TREE_PARAMS := [
	{"h": 18.5, "r": 3.7, "tiers": 10, "branches": 9, "seed": 1107, "droop": 0.72},
	{"h": 15.6, "r": 4.5, "tiers": 9, "branches": 10, "seed": 2203, "droop": 0.66},
	{"h": 21.2, "r": 3.15, "tiers": 11, "branches": 8, "seed": 3301, "droop": 0.78},
	{"h": 8.6, "r": 2.55, "tiers": 7, "branches": 8, "seed": 4409, "droop": 0.58},
]
const NEAR_DIST := [150.0, 200.0, 265.0, 340.0]
const FAR_DIST := [900.0, 1150.0, 1450.0, 1850.0]

var terrain: AlpineTerrain
var trees: Array = []
var rocks: Array = []
var quality := 2
var near_mat: StandardMaterial3D
var rock_mat: StandardMaterial3D
var snow_cap_mat: StandardMaterial3D
var near_meshes: Array = []
var far_meshes: Array = []
var _cells: Array = []
var _tree_count := 0
var _last_cam := Vector3(1e9, 0.0, 0.0)
var _built := false
var _near_visible_count := 0


func setup(p_terrain: AlpineTerrain, veg: Dictionary, q: int = 2) -> void:
	terrain = p_terrain
	quality = q
	trees = veg.get("trees", [])
	rocks = veg.get("rocks", [])
	_make_materials()
	for i in range(VARIANTS):
		near_meshes.append(_make_tree_mesh(i, false))
		far_meshes.append(_make_tree_mesh(i, true))
	_build_tree_cells()
	_build_rocks()
	_built = true
	_last_cam = Vector3(1e9, 0.0, 0.0)


func _make_materials() -> void:
	near_mat = StandardMaterial3D.new()
	near_mat.vertex_color_use_as_albedo = true
	near_mat.vertex_color_is_srgb = true
	near_mat.roughness = 0.86
	near_mat.metallic = 0.0
	near_mat.metallic_specular = 0.35
	near_mat.cull_mode = BaseMaterial3D.CULL_DISABLED
	near_mat.shading_mode = BaseMaterial3D.SHADING_MODE_PER_PIXEL
	near_mat.albedo_color = Color(1, 1, 1, 1)

	# 岩石：三平面投影贴图 + 轻微雪顶
	rock_mat = StandardMaterial3D.new()
	rock_mat.roughness = 0.88
	rock_mat.albedo_color = Color(0.82, 0.86, 0.92)
	rock_mat.metallic_specular = 0.3
	var ra := _tex("rock_albedo.png")
	if ra != null:
		rock_mat.albedo_texture = ra
		rock_mat.uv1_triplanar = true
		rock_mat.uv1_world_triplanar = true
		rock_mat.uv1_scale = Vector3(0.22, 0.22, 0.22)
		rock_mat.uv1_triplanar_sharpness = 4.0
	var rn := _tex("rock_normal.png")
	if rn != null:
		rock_mat.normal_enabled = true
		rock_mat.normal_texture = rn
		rock_mat.normal_scale = 1.1
	var rr := _tex("rock_roughness.png")
	if rr != null:
		rock_mat.roughness_texture = rr
		rock_mat.roughness = 1.0

	snow_cap_mat = StandardMaterial3D.new()
	snow_cap_mat.roughness = 0.72
	snow_cap_mat.albedo_color = Color(0.82, 0.88, 0.95)
	snow_cap_mat.metallic_specular = 0.42
	var sa := _tex("snow_albedo.png")
	if sa != null:
		snow_cap_mat.albedo_texture = sa
		snow_cap_mat.uv1_triplanar = true
		snow_cap_mat.uv1_world_triplanar = true
		snow_cap_mat.uv1_scale = Vector3(0.35, 0.35, 0.35)


func _tex(file: String) -> Texture2D:
	var p: String = "res://assets/textures/" + file
	if ResourceLoader.exists(p):
		var r: Variant = load(p)
		if r is Texture2D:
			return r
	return null


func set_quality(q: int) -> void:
	quality = clampi(q, 0, 3)
	_last_cam = Vector3(1e9, 0.0, 0.0)
	for c in _cells:
		for e in c["entries"]:
			if e["near"] != null:
				e["near"].cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_ON if quality >= 1 else GeometryInstance3D.SHADOW_CASTING_SETTING_OFF


# ===========================================================================
#  云杉网格
# ===========================================================================
func _make_tree_mesh(variant: int, far: bool) -> ArrayMesh:
	var P: Dictionary = TREE_PARAMS[variant]
	var rng := RandomNumberGenerator.new()
	rng.seed = int(P["seed"]) + (777 if far else 0)
	if far:
		return _make_far_tree_mesh(P, rng)
	var h: float = P["h"]
	var base_r: float = P["r"]
	var tiers: int = P["tiers"]
	var n_branch: int = P["branches"]
	var droop_base: float = P["droop"]
	var verts := PackedVector3Array()
	var cols := PackedColorArray()
	var norms := PackedVector3Array()
	var idx := PackedInt32Array()

	# ---- 树干 ----
	var sides := 8
	var trunk_top := h * 0.94
	var levels := 7
	var ring_start := verts.size()
	for li in range(levels + 1):
		var u: float = float(li) / float(levels)
		var y: float = u * trunk_top
		var rad: float = lerpf(0.34, 0.045, pow(u, 0.72)) * (h / 15.0)
		for s in range(sides):
			var a: float = TAU * float(s) / float(sides) + u * 1.7
			var nx: float = cos(a)
			var nz: float = sin(a)
			verts.append(Vector3(nx * rad, y, nz * rad))
			var bark_tone: float = 0.85 + 0.25 * rng.randf()
			cols.append(Color(0.215 * bark_tone, 0.16 * bark_tone, 0.115 * bark_tone))
			norms.append(Vector3(nx, 0.12, nz).normalized())
	for li in range(levels):
		for s in range(sides):
			var a: int = ring_start + li * sides + s
			var b: int = ring_start + li * sides + (s + 1) % sides
			var c: int = a + sides
			var d: int = b + sides
			idx.append_array([a, b, c, b, d, c])

	# ---- 树冠核心（深绿不规则锥层），让远看轮廓饱满 ----
	for k in range(tiers):
		var t: float = float(k) / float(maxi(tiers - 1, 1))
		var y0: float = h * (0.12 + 0.76 * t)
		var rr: float = base_r * pow(maxf(1.0 - t * 0.95, 0.08), 0.86) * 0.72
		var segs := 11
		var apex_y: float = y0 + lerpf(2.1, 0.9, t)
		var rim_y: float = y0 - lerpf(0.55, 0.15, t)
		var base_i: int = verts.size()
		# 中心尖
		verts.append(Vector3(0.0, apex_y, 0.0))
		cols.append(Color(0.055, 0.115, 0.070))
		norms.append(Vector3(0.0, 1.0, 0.0))
		for s in range(segs):
			var a: float = TAU * float(s) / float(segs) + float(k) * 0.47
			var spike: float = 1.0 if (s % 2 == 0) else 0.72
			var rad: float = rr * spike * rng.randf_range(0.88, 1.12)
			verts.append(Vector3(cos(a) * rad, rim_y + rng.randf_range(-0.12, 0.12), sin(a) * rad))
			var gt: float = rng.randf_range(0.78, 1.18)
			cols.append(Color(0.060 * gt, 0.125 * gt, 0.075 * gt))
			norms.append(Vector3(cos(a) * 0.55, 0.82, sin(a) * 0.55).normalized())
		for s in range(segs):
			idx.append_array([base_i, base_i + 1 + s, base_i + 1 + (s + 1) % segs])

	# ---- 雪压枝条：径向下垂的针叶枝束 + 顶部积雪带 ----
	for k in range(tiers):
		var t: float = float(k) / float(maxi(tiers - 1, 1))
		var y0: float = h * (0.115 + 0.775 * t)
		var tier_r: float = base_r * pow(maxf(1.0 - t * 0.96, 0.06), 0.84) * 0.97 + 0.16
		var nb: int = n_branch - (1 if t > 0.72 else 0)
		var droop: float = droop_base * lerpf(1.0, 0.45, t)
		for b in range(nb):
			var ang: float = TAU * (float(b) + 0.5 * float(k % 2)) / float(nb) + rng.randf_range(-0.16, 0.16)
			var dir: Vector2 = Vector2(cos(ang), sin(ang))
			var perp: Vector2 = Vector2(-dir.y, dir.x)
			var L: float = tier_r * rng.randf_range(0.82, 1.16)
			var segs_b := 4
			var base_w: float = (0.46 + 0.13 * L) * lerpf(1.0, 0.72, t)
			var start_r: float = L * 0.06
			var b_start: int = verts.size()
			# 针叶枝束正反两面均可见（材质关闭背面剔除）
			for s_i in range(segs_b + 1):
				var u: float = float(s_i) / float(segs_b)
				var rad: float = start_r + (L - start_r) * u
				var yy: float = y0 + 0.06 - droop * (pow(u, 1.65) * 1.25) + 0.14 * sin(u * PI)
				var w: float = base_w * (0.35 + 0.65 * sin(clampf(u * 0.93 + 0.04, 0.0, 1.0) * PI))
				var c: Vector3 = Vector3(dir.x * rad, yy, dir.y * rad)
				for side in [-1.0, 1.0]:
					var p: Vector3 = c + Vector3(perp.x, 0.0, perp.y) * (w * 0.5 * side)
					verts.append(p)
					var gt: float = rng.randf_range(0.72, 1.22) * (0.78 + 0.32 * u)
					var tone: Color = Color(0.074 * gt, 0.152 * gt, 0.098 * gt)
					if side > 0.0:
						tone = tone * 1.08
					cols.append(tone)
					var nvec: Vector3 = Vector3(dir.x * 0.32, 0.9, dir.y * 0.32).normalized()
					norms.append(nvec)
			for s_i in range(segs_b):
				var a0: int = b_start + s_i * 2
				var a1: int = a0 + 1
				var c0: int = a0 + 2
				var c1: int = a0 + 3
				idx.append_array([a0, a1, c0, a1, c1, c0])

			# 枝条上表面覆雪带（从枝条中段一直盖到枝梢）
			var s_start: int = 2
			var snow_start: int = verts.size()
			for s_i in range(s_start, segs_b + 1):
				var u: float = float(s_i) / float(segs_b)
				var rad: float = start_r + (L - start_r) * u
				var yy: float = y0 + 0.06 - droop * (pow(u, 1.65) * 1.25) + 0.14 * sin(u * PI) + 0.095 + 0.035 * (1.0 - u)
				var w: float = base_w * (0.35 + 0.65 * sin(clampf(u * 0.93 + 0.04, 0.0, 1.0) * PI)) * 0.64
				var c: Vector3 = Vector3(dir.x * rad, yy, dir.y * rad)
				for side in [-1.0, 1.0]:
					var p: Vector3 = c + Vector3(perp.x, 0.0, perp.y) * (w * 0.5 * side)
					verts.append(p)
					var st: float = rng.randf_range(0.86, 1.0)
					cols.append(Color(0.82 * st, 0.88 * st, 0.955 * st))
					norms.append(Vector3(dir.x * 0.22, 0.97, dir.y * 0.22).normalized())
			for s_i in range(segs_b - s_start):
				var a0: int = snow_start + s_i * 2
				var a1: int = a0 + 1
				var c0: int = a0 + 2
				var c1: int = a0 + 3
				idx.append_array([a0, a1, c0, a1, c1, c0])

			# 枝梢雪团（一个稍厚的白色小菱形）
			var tip: Vector3 = Vector3(dir.x * L, y0 + 0.06 - droop * 1.25 + 0.13, dir.y * L)
			var tip_s: int = verts.size()
			var w_tip: float = 0.22 + 0.07 * L
			verts.append(tip + Vector3(0, 0.20, 0) + Vector3(dir.x, 0, dir.y) * 0.12)
			verts.append(tip + Vector3(perp.x, 0, perp.y) * w_tip)
			verts.append(tip - Vector3(perp.x, 0, perp.y) * w_tip)
			verts.append(tip + Vector3(dir.x, 0, dir.y) * 0.28 + Vector3(0, 0.06, 0))
			for _j in range(4):
				cols.append(Color(0.90, 0.94, 0.985))
				norms.append(Vector3(dir.x * 0.2, 0.97, dir.y * 0.2).normalized())
			idx.append_array([tip_s, tip_s + 1, tip_s + 2, tip_s, tip_s + 2, tip_s + 3])

	# ---- 顶梢 ----
	var tip_y: float = h * 0.955
	var top_i: int = verts.size()
	var top_droop: float = 1.0
	for s in range(6):
		var a: float = TAU * float(s) / 6.0
		verts.append(Vector3(cos(a) * 0.26, tip_y - 0.5, sin(a) * 0.26))
		cols.append(Color(0.064, 0.13, 0.08))
		norms.append(Vector3(cos(a) * 0.4, 0.8, sin(a) * 0.4).normalized())
	verts.append(Vector3(0.0, h + 0.15, 0.0))
	cols.append(Color(0.72, 0.80, 0.90))
	norms.append(Vector3.UP)
	for s in range(6):
		idx.append_array([top_i + 6, top_i + s, top_i + (s + 1) % 6])
	# 顶梢积雪
	var snow_tip: int = verts.size()
	for s in range(6):
		var a: float = TAU * float(s + 0.5) / 6.0
		verts.append(Vector3(cos(a) * 0.16, tip_y - 0.05, sin(a) * 0.16))
		cols.append(Color(0.90, 0.94, 0.985))
		norms.append(Vector3(cos(a) * 0.3, 0.92, sin(a) * 0.3).normalized())
	verts.append(Vector3(0.0, h + 0.22, 0.0))
	cols.append(Color(0.96, 0.98, 1.0))
	norms.append(Vector3.UP)
	for s in range(6):
		idx.append_array([snow_tip + 6, snow_tip + s, snow_tip + (s + 1) % 6])

	# ---- 树根积雪裙 ----
	var skirt_i: int = verts.size()
	for s in range(12):
		var a: float = TAU * float(s) / 12.0
		var rad: float = (0.72 + 0.25 * rng.randf()) * (base_r / 3.2)
		verts.append(Vector3(cos(a) * rad, 0.02 + 0.09 * rng.randf(), sin(a) * rad))
		cols.append(Color(0.86, 0.91, 0.97))
		norms.append(Vector3(cos(a) * 0.35, 0.9, sin(a) * 0.35).normalized())
	verts.append(Vector3(0.0, 0.34, 0.0))
	cols.append(Color(0.92, 0.95, 0.99))
	norms.append(Vector3.UP)
	for s in range(12):
		idx.append_array([skirt_i + 12, skirt_i + (s + 1) % 12, skirt_i + s])

	var arrays: Array = []
	arrays.resize(Mesh.ARRAY_MAX)
	arrays[Mesh.ARRAY_VERTEX] = verts
	arrays[Mesh.ARRAY_NORMAL] = norms
	arrays[Mesh.ARRAY_COLOR] = cols
	arrays[Mesh.ARRAY_INDEX] = idx
	var mesh := ArrayMesh.new()
	mesh.add_surface_from_arrays(Mesh.PRIMITIVE_TRIANGLES, arrays)
	mesh.surface_set_material(0, near_mat)
	return mesh


func _make_far_tree_mesh(P: Dictionary, rng: RandomNumberGenerator) -> ArrayMesh:
	var h: float = P["h"]
	var r: float = P["r"]
	var verts := PackedVector3Array()
	var cols := PackedColorArray()
	var norms := PackedVector3Array()
	var idx := PackedInt32Array()
	# 简化树干
	var ts: int = 5
	for s in range(ts):
		var a: float = TAU * float(s) / ts
		verts.append(Vector3(cos(a) * 0.28, 0.0, sin(a) * 0.28))
		cols.append(Color(0.20, 0.15, 0.105))
		norms.append(Vector3(cos(a), 0.1, sin(a)).normalized())
		verts.append(Vector3(cos(a) * 0.16, h * 0.45, sin(a) * 0.16))
		cols.append(Color(0.18, 0.14, 0.10))
		norms.append(Vector3(cos(a), 0.1, sin(a)).normalized())
	for s in range(ts):
		var a0: int = s * 2
		var a1: int = (s + 1) % ts * 2
		idx.append_array([a0, a1, a0 + 1, a1, a1 + 1, a0 + 1])
	# 4–5 层锯齿雪松裙
	var layers := 5
	for k in range(layers):
		var t: float = float(k) / float(layers - 1)
		var y0: float = h * (0.16 + 0.70 * t)
		var rr: float = r * pow(maxf(1.0 - t * 0.92, 0.10), 0.82)
		var segs := 9
		var apex_y: float = y0 + lerpf(2.6, 0.85, t)
		var bottom_y: float = y0 - lerpf(0.8, 0.1, t)
		# 绿色层
		var gi: int = verts.size()
		verts.append(Vector3(0.0, apex_y - 0.4, 0.0))
		cols.append(Color(0.042, 0.095, 0.058))
		norms.append(Vector3(0, 1, 0))
		for s in range(segs):
			var a: float = TAU * float(s) / segs + k * 0.31
			var spike: float = 1.0 if s % 2 == 0 else 0.68
			verts.append(Vector3(cos(a) * rr * spike, bottom_y + 0.18 * rng.randf(), sin(a) * rr * spike))
			cols.append(Color(0.052, 0.112, 0.068))
			norms.append(Vector3(cos(a) * 0.5, 0.86, sin(a) * 0.5).normalized())
		for s in range(segs):
			idx.append_array([gi, gi + 1 + s, gi + 1 + (s + 1) % segs])
		# 雪顶
		var si: int = verts.size()
		var sr: float = rr * 0.68
		verts.append(Vector3(0.0, apex_y, 0.0))
		cols.append(Color(0.86, 0.91, 0.97))
		norms.append(Vector3(0, 1, 0))
		for s in range(segs):
			var a: float = TAU * float(s) / segs + k * 0.31
			var spike: float = 1.0 if s % 2 == 0 else 0.74
			verts.append(Vector3(cos(a) * sr * spike, lerpf(apex_y, bottom_y, 0.42) + 0.12 * rng.randf(), sin(a) * sr * spike))
			cols.append(Color(0.86, 0.915, 0.975))
			norms.append(Vector3(cos(a) * 0.36, 0.93, sin(a) * 0.36).normalized())
		for s in range(segs):
			idx.append_array([si, si + 1 + s, si + 1 + (s + 1) % segs])
	# 顶梢积雪
	var ti: int = verts.size()
	verts.append(Vector3(0.0, h + 0.1, 0.0))
	cols.append(Color(0.90, 0.94, 0.985))
	norms.append(Vector3.UP)
	for s in range(6):
		var a: float = TAU * float(s) / 6.0
		verts.append(Vector3(cos(a) * 0.65, h * 0.88, sin(a) * 0.65))
		cols.append(Color(0.82, 0.89, 0.96))
		norms.append(Vector3(cos(a) * 0.4, 0.88, sin(a) * 0.4).normalized())
	for s in range(6):
		idx.append_array([ti, ti + 1 + s, ti + 1 + (s + 1) % 6])
	var arrays: Array = []
	arrays.resize(Mesh.ARRAY_MAX)
	arrays[Mesh.ARRAY_VERTEX] = verts
	arrays[Mesh.ARRAY_NORMAL] = norms
	arrays[Mesh.ARRAY_COLOR] = cols
	arrays[Mesh.ARRAY_INDEX] = idx
	var mesh := ArrayMesh.new()
	mesh.add_surface_from_arrays(Mesh.PRIMITIVE_TRIANGLES, arrays)
	mesh.surface_set_material(0, near_mat)
	return mesh


# ===========================================================================
#  树木实例化（256m 分块 + 近/远 LOD）
# ===========================================================================
func _build_tree_cells() -> void:
	var buckets: Dictionary = {}
	for tr in trees:
		var x: float = float(tr["x"])
		var z: float = float(tr["z"])
		var ci: int = int(floor((x + 2048.0) / CELL))
		var cj: int = int(floor((z + 2048.0) / CELL))
		var key: int = ci + cj * 64
		if not buckets.has(key):
			buckets[key] = {"ci": ci, "cj": cj, "variant": {}}
		var v: int = int(tr["variant"])
		if not buckets[key]["variant"].has(v):
			buckets[key]["variant"][v] = []
		buckets[key]["variant"][v].append(tr)
	_tree_count = trees.size()

	# 固定顺序，便于调试
	var keys: Array = buckets.keys()
	keys.sort()
	for key in keys:
		var b: Dictionary = buckets[key]
		var x0: float = -2048.0 + float(b["ci"]) * CELL
		var z0: float = -2048.0 + float(b["cj"]) * CELL
		var cell := {"x0": x0, "z0": z0, "cx": x0 + CELL * 0.5, "cz": z0 + CELL * 0.5, "entries": []}
		for v in b["variant"].keys():
			var list: Array = b["variant"][v]
			var xforms: Array = []
			for tr in list:
				var x: float = float(tr["x"])
				var z: float = float(tr["z"])
				var sc: float = float(tr["scale"])
				var hsc: float = sc * (0.9 + 0.2 * _hash01(tr["x"], tr["z"]))
				var y: float = terrain.height(x, z) - 0.16 - 0.12 * sc
				var basis := Basis(Vector3.UP, float(tr["rot"])).scaled(Vector3(sc, hsc, sc))
				xforms.append(Transform3D(basis, Vector3(x, y, z)))
			var near_mi := _make_mmi(near_meshes[v], xforms, true, "TreesNear_%d_%d_v%d" % [b["ci"], b["cj"], v])
			var far_mi := _make_mmi(far_meshes[v], xforms, false, "TreesFar_%d_%d_v%d" % [b["ci"], b["cj"], v])
			add_child(near_mi)
			add_child(far_mi)
			near_mi.visible = false
			far_mi.visible = false
			near_mi.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_ON if quality >= 1 else GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
			cell["entries"].append({"near": near_mi, "far": far_mi})
		_cells.append(cell)


func _hash01(x: float, z: float) -> float:
	var v: float = sin(x * 12.9898 + z * 78.233) * 43758.5453
	return v - floor(v)


func _make_mmi(mesh: Mesh, xforms: Array, near: bool, nm: String) -> MultiMeshInstance3D:
	var mm := MultiMesh.new()
	mm.transform_format = MultiMesh.TRANSFORM_3D
	mm.mesh = mesh
	mm.instance_count = xforms.size()
	for i in range(xforms.size()):
		mm.set_instance_transform(i, xforms[i])
	var mi := MultiMeshInstance3D.new()
	mi.name = nm
	mi.multimesh = mm
	mi.extra_cull_margin = 2.0
	mi.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_ON if near and quality >= 1 else GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	return mi


func update_lod(cam_pos: Vector3) -> void:
	if not _built:
		return
	if cam_pos.distance_squared_to(_last_cam) < 36.0:
		return
	_last_cam = cam_pos
	var nd: float = NEAR_DIST[quality]
	var fd: float = FAR_DIST[quality]
	var near_count := 0
	for c in _cells:
		var x0: float = c["x0"]
		var z0: float = c["z0"]
		var dx: float = maxf(maxf(x0 - cam_pos.x, cam_pos.x - (x0 + CELL)), 0.0)
		var dz: float = maxf(maxf(z0 - cam_pos.z, cam_pos.z - (z0 + CELL)), 0.0)
		var dist: float = sqrt(dx * dx + dz * dz)
		if dist < nd:
			near_count += 1
			for e in c["entries"]:
				e["near"].visible = true
				e["far"].visible = false
		elif dist < fd:
			for e in c["entries"]:
				e["near"].visible = false
				e["far"].visible = true
		else:
			for e in c["entries"]:
				e["near"].visible = false
				e["far"].visible = false
	_near_visible_count = near_count


func stats() -> Dictionary:
	return {"trees": _tree_count, "cells": _cells.size(), "near_cells": _near_visible_count, "rocks": rocks.size()}


# ===========================================================================
#  岩石（多面体巨石 + 雪帽，MultiMesh）
# ===========================================================================
func _build_rocks() -> void:
	var rock_meshes: Array = []
	for v in range(4):
		rock_meshes.append(_make_rock_mesh(v))
	var buckets: Array = [[], [], [], []]
	for rk in rocks:
		var v: int = int(rk.get("variant", 0)) % 4
		var x: float = float(rk["x"])
		var z: float = float(rk["z"])
		var r: float = float(rk["scale"])
		var gy: float = terrain.height(x, z)
		# 岩石大部分埋入雪中，仅露出上半部
		var basis := Basis(Vector3.UP, float(rk["rot"])) * Basis(Vector3.RIGHT, 0.22) * Basis(Vector3.FORWARD, 0.16)
		basis = basis.scaled(Vector3(r * 1.15, r * 0.82, r * 0.95))
		buckets[v].append(Transform3D(basis, Vector3(x, gy + r * 0.42, z)))
	for v in range(4):
		if buckets[v].is_empty():
			continue
		var mm := MultiMesh.new()
		mm.transform_format = MultiMesh.TRANSFORM_3D
		mm.mesh = rock_meshes[v]
		mm.instance_count = buckets[v].size()
		for i in range(buckets[v].size()):
			mm.set_instance_transform(i, buckets[v][i])
		var mi := MultiMeshInstance3D.new()
		mi.name = "Boulders_%d" % v
		mi.multimesh = mm
		mi.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_ON
		mi.extra_cull_margin = 4.0
		add_child(mi)


func _make_rock_mesh(variant: int) -> ArrayMesh:
	var rng := RandomNumberGenerator.new()
	rng.seed = 9001 + variant * 173
	# 以细分二十面体为基础，随机挤压成棱角分明的漂砾
	var t: float = (1.0 + sqrt(5.0)) * 0.5
	var base_v: Array = [
		Vector3(-1, t, 0), Vector3(1, t, 0), Vector3(-1, -t, 0), Vector3(1, -t, 0),
		Vector3(0, -1, t), Vector3(0, 1, t), Vector3(0, -1, -t), Vector3(0, 1, -t),
		Vector3(t, 0, -1), Vector3(t, 0, 1), Vector3(-t, 0, -1), Vector3(-t, 0, 1),
	]
	for i in range(base_v.size()):
		base_v[i] = base_v[i].normalized()
	var base_f: Array = [
		[0, 11, 5], [0, 5, 1], [0, 1, 7], [0, 7, 10], [0, 10, 11],
		[1, 5, 9], [5, 11, 4], [11, 10, 2], [10, 7, 6], [7, 1, 8],
		[3, 9, 4], [3, 4, 2], [3, 2, 6], [3, 6, 8], [3, 8, 9],
		[4, 9, 5], [2, 4, 11], [6, 2, 10], [8, 6, 7], [9, 8, 1],
	]
	# 一次中点细分 → 80 面
	var cache: Dictionary = {}
	var verts_all: Array = base_v.duplicate()
	var faces: Array = []
	for f in base_f:
		var a: int = f[0]
		var b: int = f[1]
		var c: int = f[2]
		var ab: int = _midpoint(verts_all, cache, a, b)
		var bc: int = _midpoint(verts_all, cache, b, c)
		var ca: int = _midpoint(verts_all, cache, c, a)
		faces.append_array([[a, ab, ca], [b, bc, ab], [c, ca, bc], [ab, bc, ca]])
	# 径向扰动
	var noisy: Array = []
	for p in verts_all:
		var n: float = 0.72 + 0.34 * rng.randf() + 0.16 * sin(p.x * 3.1 + p.z * 2.3 + float(variant))
		noisy.append(Vector3(p.x * n * 1.15, p.y * n * 0.92, p.z * n * 1.0))
	# 岩面（平面着色，重复顶点）
	var rv := PackedVector3Array()
	var rn := PackedVector3Array()
	var sv := PackedVector3Array()
	var sn := PackedVector3Array()
	for f in faces:
		var p0: Vector3 = noisy[f[0]]
		var p1: Vector3 = noisy[f[1]]
		var p2: Vector3 = noisy[f[2]]
		var fn: Vector3 = (p1 - p0).cross(p2 - p0)
		if fn.length() < 1e-6:
			continue
		fn = fn.normalized()
		# 保证法线朝外
		var cen: Vector3 = (p0 + p1 + p2) / 3.0
		if fn.dot(cen) < 0.0:
			fn = -fn
			var tmp: Vector3 = p1
			p1 = p2
			p2 = tmp
		rv.append_array([p0, p1, p2])
		rn.append_array([fn, fn, fn])
		# 顶面积雪（面朝上或近朝上）
		if (fn.y > 0.42 or cen.y > 0.46) and rng.randf() < 0.86:
			var off: float = 0.045 + 0.02 * rng.randf()
			var sp0: Vector3 = p0 + fn * off
			var sp1: Vector3 = p1 + fn * off
			var sp2: Vector3 = p2 + fn * off
			sv.append_array([sp0, sp1, sp2])
			sn.append_array([fn, fn, fn])
	# 底部压平一些 → 更稳地坐在雪里
	# 生成 ArrayMesh（岩石 surface + 雪 surface）
	var arrays: Array = []
	arrays.resize(Mesh.ARRAY_MAX)
	arrays[Mesh.ARRAY_VERTEX] = rv
	arrays[Mesh.ARRAY_NORMAL] = rn
	var mesh := ArrayMesh.new()
	mesh.add_surface_from_arrays(Mesh.PRIMITIVE_TRIANGLES, arrays)
	mesh.surface_set_material(0, rock_mat)
	if sv.size() > 0:
		var snow_arrays: Array = []
		snow_arrays.resize(Mesh.ARRAY_MAX)
		snow_arrays[Mesh.ARRAY_VERTEX] = sv
		snow_arrays[Mesh.ARRAY_NORMAL] = sn
		mesh.add_surface_from_arrays(Mesh.PRIMITIVE_TRIANGLES, snow_arrays)
		mesh.surface_set_material(1, snow_cap_mat)
	return mesh


func _midpoint(verts: Array, cache: Dictionary, a: int, b: int) -> int:
	var key: int = mini(a, b) * 100000 + maxi(a, b)
	if cache.has(key):
		return int(cache[key])
	var m: Vector3 = (verts[a] + verts[b]) * 0.5
	m = m.normalized()
	verts.append(m)
	var i: int = verts.size() - 1
	cache[key] = i
	return i
