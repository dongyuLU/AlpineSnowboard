class_name AlpineSnowTracks
extends Node3D
## 单板在雪面留下的即时压痕带（ImmediateMesh 动态 Ribbon，逐渐淡出）。

const MAX_POINTS := 96

var terrain: AlpineTerrain
var _mesh: ImmediateMesh
var _mi: MeshInstance3D
var _mat: ShaderMaterial
var _points: Array = []
var _dirty := false


func setup(p_terrain: AlpineTerrain) -> void:
	terrain = p_terrain
	top_level = true
	_mat = ShaderMaterial.new()
	_mat.shader = load("res://src/shaders/snow_track.gdshader")
	_mat.set_shader_parameter("track_color", Color(0.29, 0.41, 0.57))
	_mat.set_shader_parameter("opacity", 0.62)
	_mesh = ImmediateMesh.new()
	_mi = MeshInstance3D.new()
	_mi.name = "BoardTrack"
	_mi.mesh = _mesh
	_mi.material_override = _mat
	_mi.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	_mi.extra_cull_margin = 8.0
	add_child(_mi)


func reset() -> void:
	_points.clear()
	if _mesh != null:
		_mesh.clear_surfaces()
	_dirty = false


func add_point(x: float, z: float, dir: Vector2, half_width: float, strength: float) -> void:
	if terrain == null:
		return
	if _points.size() > 0:
		var last: Dictionary = _points.back()
		var dx: float = x - float(last["x"])
		var dz: float = z - float(last["z"])
		if dx * dx + dz * dz < 0.085:
			return
	var dl: float = dir.length()
	if dl < 1e-4:
		return
	dir /= dl
	_points.append({"x": x, "z": z, "dx": dir.x, "dz": dir.y, "hw": half_width, "st": strength})
	while _points.size() > MAX_POINTS:
		_points.pop_front()
	_dirty = true


func _process(_delta: float) -> void:
	if _dirty:
		_dirty = false
		_rebuild()


func _rebuild() -> void:
	_mesh.clear_surfaces()
	var n: int = _points.size()
	if n < 2:
		return
	_mesh.surface_begin(Mesh.PRIMITIVE_TRIANGLES)
	for i in range(n - 1):
		var a: Dictionary = _points[i]
		var b: Dictionary = _points[i + 1]
		# 右侧向量 = 行进方向顺时针 90°
		var arx: float = -float(a["dz"])
		var arz: float = float(a["dx"])
		var brx: float = -float(b["dz"])
		var brz: float = float(b["dx"])
		var ahw: float = float(a["hw"])
		var bhw: float = float(b["hw"])
		var alx: float = float(a["x"]) + arx * ahw
		var alz: float = float(a["z"]) + arz * ahw
		var arx2: float = float(a["x"]) - arx * ahw
		var arz2: float = float(a["z"]) - arz * ahw
		var blx: float = float(b["x"]) + brx * bhw
		var blz: float = float(b["z"]) + brz * bhw
		var brx2: float = float(b["x"]) - brx * bhw
		var brz2: float = float(b["z"]) - brz * bhw
		var fade_a: float = pow(float(i) / float(n - 1), 1.8) * float(a["st"])
		var fade_b: float = pow(float(i + 1) / float(n - 1), 1.8) * float(b["st"])
		var y_a: float = terrain.height(float(a["x"]), float(a["z"])) + 0.17
		var y_b: float = terrain.height(float(b["x"]), float(b["z"])) + 0.17
		# 四个角：左A,右A,左B,右B
		_add_vert(alx, y_a, alz, 0.0, fade_a)
		_add_vert(arx2, y_a, arz2, 1.0, fade_a)
		_add_vert(blx, y_b, blz, 0.0, fade_b)
		_add_vert(arx2, y_a, arz2, 1.0, fade_a)
		_add_vert(brx2, y_b, brz2, 1.0, fade_b)
		_add_vert(blx, y_b, blz, 0.0, fade_b)
	_mesh.surface_end()


func _add_vert(x: float, y: float, z: float, u: float, v: float) -> void:
	_mesh.surface_set_normal(Vector3.UP)
	_mesh.surface_set_uv(Vector2(u, v))
	_mesh.surface_add_vertex(Vector3(x, y, z))


func debug_state() -> Dictionary:
	return {
		"points": _points.size(),
		"surfaces": _mesh.get_surface_count() if _mesh != null else -1,
		"visible": _mi.visible if _mi != null else false,
		"origin": global_position,
	}
