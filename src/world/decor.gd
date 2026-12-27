class_name AlpineDecor
extends Node3D
## 雪道边界标杆与橙色安全防护网（程序化 MultiMesh / 网格）。

var terrain: AlpineTerrain
var trails: Array = []
var nets: Array = []
var quality := 2
var _pole_mat: StandardMaterial3D
var _net_mat: StandardMaterial3D
var _post_mat: StandardMaterial3D
var _marker_count := 0
var _net_segments := 0
var _built := false


func setup(p_terrain: AlpineTerrain, world_data: Dictionary, q: int = 2) -> void:
	terrain = p_terrain
	trails = world_data.get("trails", [])
	nets = world_data.get("nets", [])
	quality = q
	_pole_mat = StandardMaterial3D.new()
	_pole_mat.vertex_color_use_as_albedo = true
	_pole_mat.vertex_color_is_srgb = true
	_pole_mat.roughness = 0.58
	_pole_mat.metallic = 0.05
	_pole_mat.metallic_specular = 0.45
	_post_mat = StandardMaterial3D.new()
	_post_mat.vertex_color_use_as_albedo = true
	_post_mat.vertex_color_is_srgb = true
	_post_mat.roughness = 0.72
	_net_mat = _make_net_material()
	_build_markers()
	_build_nets()
	_built = true


func _make_net_material() -> StandardMaterial3D:
	var m := StandardMaterial3D.new()
	m.transparency = BaseMaterial3D.TRANSPARENCY_ALPHA
	m.cull_mode = BaseMaterial3D.CULL_DISABLED
	m.albedo_color = Color(1.0, 1.0, 1.0)
	m.roughness = 0.78
	m.metallic = 0.0
	m.texture_filter = BaseMaterial3D.TEXTURE_FILTER_LINEAR_WITH_MIPMAPS
	var size := 64
	var img := Image.create(size, size, false, Image.FORMAT_RGBA8)
	for y in range(size):
		for x in range(size):
			var u: float = float(x) / float(size)
			var v: float = float(y) / float(size)
			var alpha: float = 0.0
			var col := Color(0.96, 0.36, 0.075)
			# 菱形网眼
			var d1: float = fposmod((u + v) * 5.0, 1.0)
			var d2: float = fposmod((u - v) * 5.0, 1.0)
			if d1 < 0.15 or d2 < 0.15:
				alpha = 0.93
				col = Color(0.97, 0.38, 0.08)
			# 顶部与底部加固织带
			if v < 0.10 or v > 0.90:
				alpha = 1.0
				col = Color(0.96, 0.33, 0.06)
			elif v < 0.16 or v > 0.84:
				alpha = 0.95
				col = Color(0.97, 0.86, 0.72)
			# 中间隐约的反光条
			if absf(v - 0.56) < 0.016:
				alpha = 0.58
				col = Color(1.0, 0.82, 0.55)
			img.set_pixel(x, y, Color(col.r, col.g, col.b, alpha))
	img.generate_mipmaps()
	m.albedo_texture = ImageTexture.create_from_image(img)
	m.texture_repeat = true
	return m


# ===========================================================================
#  雪道边界标杆
# ===========================================================================
func _make_marker_mesh(c: Color) -> ArrayMesh:
	var verts := PackedVector3Array()
	var cols := PackedColorArray()
	var norms := PackedVector3Array()
	var idx := PackedInt32Array()
	var sides := 7
	# y 分段：底套、木杆、色带、反光白、橙色杆帽、积雪
	var segs := [
		[0.00, 0.12, Color(0.16, 0.18, 0.20)],
		[0.12, 0.92, Color(0.32, 0.27, 0.22)],
		[0.92, 1.38, c],
		[1.38, 1.52, Color(0.93, 0.95, 0.98)],
		[1.52, 1.74, c.darkened(0.05)],
	]
	var rad: float = 0.046
	for sg in segs:
		var y0: float = sg[0]
		var y1: float = sg[1]
		var col: Color = sg[2]
		var base_i: int = verts.size()
		for li in range(2):
			var y: float = y0 if li == 0 else y1
			for s in range(sides + 1):
				var a: float = TAU * float(s) / float(sides)
				var nx: float = cos(a)
				var nz: float = sin(a)
				var rr: float = rad * (1.0 if li == 0 else 0.88)
				verts.append(Vector3(nx * rr, y, nz * rr))
				cols.append(col)
				norms.append(Vector3(nx, 0.08, nz).normalized())
		for s in range(sides):
			var a: int = base_i + s
			var b: int = a + 1
			var c2: int = a + sides + 1
			var d: int = b + sides + 1
			idx.append_array([a, b, c2, b, d, c2])
	# 顶部小圆帽（白色雪团）
	var cap_i: int = verts.size()
	var top: float = 1.74
	for s in range(sides + 1):
		var a: float = TAU * float(s) / float(sides)
		verts.append(Vector3(cos(a) * 0.06, top, sin(a) * 0.06))
		cols.append(Color(0.88, 0.93, 0.98))
		norms.append(Vector3(cos(a) * 0.5, 0.85, sin(a) * 0.5).normalized())
	verts.append(Vector3(0.0, top + 0.085, 0.0))
	cols.append(Color(0.96, 0.98, 1.0))
	norms.append(Vector3.UP)
	for s in range(sides):
		idx.append_array([cap_i + sides + 1, cap_i + s, cap_i + s + 1])
	var arrays: Array = []
	arrays.resize(Mesh.ARRAY_MAX)
	arrays[Mesh.ARRAY_VERTEX] = verts
	arrays[Mesh.ARRAY_NORMAL] = norms
	arrays[Mesh.ARRAY_COLOR] = cols
	arrays[Mesh.ARRAY_INDEX] = idx
	var mesh := ArrayMesh.new()
	mesh.add_surface_from_arrays(Mesh.PRIMITIVE_TRIANGLES, arrays)
	mesh.surface_set_material(0, _pole_mat)
	return mesh


func _build_markers() -> void:
	var colors := {
		"blue": Color(0.16, 0.50, 0.93),
		"red": Color(0.90, 0.22, 0.16),
		"black": Color(0.08, 0.09, 0.11),
	}
	var meshes := {}
	var buckets := {"blue": [], "red": [], "black": []}
	for t in trails:
		var sm: Array = t.get("samples", [])
		var n: int = sm.size()
		if n < 10:
			continue
		var key: String = str(t.get("key", "blue"))
		if not buckets.has(key):
			key = "blue"
		var half: float = float(t["width"]) * 0.5
		var step_i: int = 12  # 4m × 12 = 48m
		var i: int = 4
		while i < n - 4:
			var p: Array = sm[i]
			var q: Array = sm[mini(i + 2, n - 1)]
			var r: Array = sm[maxi(i - 2, 0)]
			var tx: float = float(q[0]) - float(r[0])
			var tz: float = float(q[2]) - float(r[2])
			var l: float = sqrt(tx * tx + tz * tz)
			if l > 1e-5:
				tx /= l
				tz /= l
				# 下坡方向的左侧 = (tz, -tx)
				var nx: float = tz
				var nz: float = -tx
				for side in [-1.0, 1.0]:
					var mx: float = float(p[0]) + nx * side * (half + 1.15)
					var mz: float = float(p[2]) + nz * side * (half + 1.15)
					var my: float = terrain.height(mx, mz)
					# 若标杆落进其它雪道，跳过
					var lbl: int = terrain.trail_number(mx, mz)
					if lbl != 0 and lbl != int(t["number"]):
						continue
					var b := Basis(Vector3.UP, float((i * 37 + (7 if side > 0 else 0)) % 360) * 0.01745)
					var sc: float = 0.93 + 0.12 * _hash01(mx, mz)
					b = b.scaled(Vector3(sc, sc, sc))
					buckets[key].append(Transform3D(b, Vector3(mx, my - 0.04, mz)))
			i += step_i
	for key in buckets.keys():
		var arr: Array = buckets[key]
		if arr.is_empty():
			continue
		meshes[key] = _make_marker_mesh(colors[key])
		var mm := MultiMesh.new()
		mm.transform_format = MultiMesh.TRANSFORM_3D
		mm.mesh = meshes[key]
		mm.instance_count = arr.size()
		for j in range(arr.size()):
			mm.set_instance_transform(j, arr[j])
		var mi := MultiMeshInstance3D.new()
		mi.name = "PisteMarkers_%s" % key
		mi.multimesh = mm
		mi.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_ON
		mi.extra_cull_margin = 2.0
		add_child(mi)
		_marker_count += arr.size()


func _hash01(x: float, z: float) -> float:
	var v: float = sin(x * 12.9898 + z * 78.233 + 4.1) * 43758.5453
	return v - floor(v)


# ===========================================================================
#  安全防护网（橙色网面 + 木桩）
# ===========================================================================
func _build_nets() -> void:
	var rv := PackedVector3Array()
	var rn := PackedVector3Array()
	var ruv := PackedVector2Array()
	var ridx := PackedInt32Array()
	var post_xf: Array = []
	var top_h: float = 1.46
	var bot_h: float = 0.16
	for net in nets:
		var pts: Array = net.get("points", [])
		if pts.size() < 2:
			continue
		# 生成每个顶点的世界位置
		var world_pts: Array = []
		var dist_acc: float = 0.0
		var prev: Vector3 = Vector3.ZERO
		for pi in range(pts.size()):
			var p: Array = pts[pi]
			var x: float = float(p[0])
			var z: float = float(p[1])
			var gy: float = terrain.height(x, z)
			var wp: Vector3 = Vector3(x, gy, z)
			if pi > 0:
				dist_acc += Vector2(x - prev.x, z - prev.z).length()
			world_pts.append({"p": wp, "u": dist_acc})
			prev = wp
			if pi % 2 == 0:
				post_xf.append(Transform3D(Basis.IDENTITY, Vector3(x, gy, z)))
		var base_i: int = rv.size()
		for k in range(world_pts.size()):
			var wp2: Vector3 = world_pts[k]["p"]
			var uu: float = float(world_pts[k]["u"]) / 1.65
			var y_bot: float = wp2.y + bot_h
			var y_top: float = wp2.y + top_h
			# 每个截面 4 个顶点：底、中下、中上、顶（略微弧形）；简化 2 顶点竖带
			rv.append(Vector3(wp2.x, y_top, wp2.z))
			rv.append(Vector3(wp2.x, y_bot, wp2.z))
			ruv.append(Vector2(uu, 0.0))
			ruv.append(Vector2(uu, 1.0))
			rn.append(Vector3(-0.4, 0.7, 0.0).normalized())
			rn.append(Vector3(-0.4, 0.7, 0.0).normalized())
			# 倾斜一点，迎风摆动
		for k in range(world_pts.size() - 1):
			var a: int = base_i + k * 2
			var b: int = a + 1
			var c: int = a + 2
			var d: int = a + 3
			ridx.append_array([a, b, c, b, d, c])
		_net_segments += world_pts.size() - 1
	if rv.size() == 0:
		return
	var arrays: Array = []
	arrays.resize(Mesh.ARRAY_MAX)
	arrays[Mesh.ARRAY_VERTEX] = rv
	arrays[Mesh.ARRAY_NORMAL] = rn
	arrays[Mesh.ARRAY_TEX_UV] = ruv
	arrays[Mesh.ARRAY_INDEX] = ridx
	var mesh := ArrayMesh.new()
	mesh.add_surface_from_arrays(Mesh.PRIMITIVE_TRIANGLES, arrays)
	mesh.surface_set_material(0, _net_mat)
	var mi := MeshInstance3D.new()
	mi.name = "SafetyNets"
	mi.mesh = mesh
	mi.material_override = _net_mat
	mi.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	add_child(mi)
	# 网桩
	var post_mesh := _make_net_post_mesh()
	var mm := MultiMesh.new()
	mm.transform_format = MultiMesh.TRANSFORM_3D
	mm.mesh = post_mesh
	mm.instance_count = post_xf.size()
	for j in range(post_xf.size()):
		mm.set_instance_transform(j, post_xf[j])
	var pmi := MultiMeshInstance3D.new()
	pmi.name = "SafetyNetPosts"
	pmi.multimesh = mm
	pmi.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_ON
	add_child(pmi)


func _make_net_post_mesh() -> ArrayMesh:
	var verts := PackedVector3Array()
	var cols := PackedColorArray()
	var norms := PackedVector3Array()
	var idx := PackedInt32Array()
	var sides := 6
	var segs := [[0.0, 0.22, Color(0.15, 0.16, 0.17)], [0.22, 1.52, Color(0.36, 0.27, 0.18)], [1.52, 1.70, Color(0.94, 0.42, 0.09)]]
	for sg in segs:
		var y0: float = sg[0]
		var y1: float = sg[1]
		var col: Color = sg[2]
		var base: int = verts.size()
		for li in range(2):
			var y: float = y0 if li == 0 else y1
			for s in range(sides + 1):
				var a: float = TAU * float(s) / float(sides)
				verts.append(Vector3(cos(a) * 0.065, y, sin(a) * 0.065))
				cols.append(col)
				norms.append(Vector3(cos(a), 0.05, sin(a)).normalized())
		for s in range(sides):
			var a: int = base + s
			var b: int = a + 1
			var c: int = a + sides + 1
			var d: int = b + sides + 1
			idx.append_array([a, b, c, b, d, c])
	# 顶帽
	var ti: int = verts.size()
	for s in range(sides + 1):
		var a: float = TAU * float(s) / float(sides)
		verts.append(Vector3(cos(a) * 0.075, 1.70, sin(a) * 0.075))
		cols.append(Color(0.95, 0.44, 0.10))
		norms.append(Vector3(cos(a) * 0.3, 0.9, sin(a) * 0.3).normalized())
	verts.append(Vector3(0.0, 1.76, 0.0))
	cols.append(Color(0.98, 0.96, 0.92))
	norms.append(Vector3.UP)
	for s in range(sides):
		idx.append_array([ti + sides + 1, ti + s, ti + s + 1])
	var arrays: Array = []
	arrays.resize(Mesh.ARRAY_MAX)
	arrays[Mesh.ARRAY_VERTEX] = verts
	arrays[Mesh.ARRAY_NORMAL] = norms
	arrays[Mesh.ARRAY_COLOR] = cols
	arrays[Mesh.ARRAY_INDEX] = idx
	var mesh := ArrayMesh.new()
	mesh.add_surface_from_arrays(Mesh.PRIMITIVE_TRIANGLES, arrays)
	mesh.surface_set_material(0, _post_mat)
	return mesh


func stats() -> Dictionary:
	return {"markers": _marker_count, "net_segments": _net_segments}
