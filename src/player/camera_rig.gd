class_name AlpineCameraRig
extends Node3D
## 第三人称跟随摄像机：
## 后方上仰视角、速度自适应 FOV、转向惯性、坡度自适应俯仰、地形/树木/建筑避障、
## 缆车乘坐时自动切到侧后上方观景机位。摄像机完全自动，无需鼠标。

var camera: Camera3D
var player = null
var world: AlpineWorld
var lifts: AlpineLiftSystem
var _cam_yaw := PI
var _pos := Vector3(0.0, 2800.0, 0.0)
var _look := Vector3(0.0, 2800.0, 0.0)
var _fov := 68.0
var _initialized := false
var _mode_prev := 0
var _last_player_pos := Vector3.ZERO
var _debug := {}


func _ready() -> void:
	process_mode = Node.PROCESS_MODE_PAUSABLE
	camera = Camera3D.new()
	camera.name = "MainCamera"
	camera.near = 0.14
	camera.far = 11000.0
	camera.fov = 67.0
	camera.current = true
	camera.keep_aspect = Camera3D.KEEP_HEIGHT
	add_child(camera)
	set_process(true)


func setup(p_world: AlpineWorld, p_lifts: AlpineLiftSystem, p_player) -> void:
	world = p_world
	lifts = p_lifts
	player = p_player
	if world != null and camera != null:
		snap_to_player()


func snap_to_player() -> void:
	if player == null or world == null or camera == null:
		return
	var p: Vector3 = player.global_position
	var st: int = int(player.state)
	_mode_prev = st
	_last_player_pos = p
	_cam_yaw = _target_yaw(st)
	var fwd := Vector3(-sin(_cam_yaw), 0.0, -cos(_cam_yaw))
	var right := Vector3(cos(_cam_yaw), 0.0, -sin(_cam_yaw))
	var desired := Vector3.ZERO
	var look := Vector3.ZERO
	var fov_t := 66.0
	if st == 2:
		# 缆车侧后上方观景机位
		var pb: Basis = player.global_basis
		var cf := Vector3(-pb.z.x, 0.0, -pb.z.z)
		if cf.length() < 0.01:
			cf = Vector3(0.0, 0.0, -1.0)
		cf = cf.normalized()
		var cr := Vector3(pb.x.x, 0.0, pb.x.z).normalized()
		desired = p - cf * 4.3 + cr * 3.0 + Vector3(0.0, 2.55, 0.0)
		look = p + cf * 11.0 - cr * 0.5 + Vector3(0.0, 2.15, 0.0)
		fov_t = 62.0
		desired = _resolve_camera(desired, look, p + Vector3(0.0, 1.2, 0.0), 0.85)
	elif st == 1:
		desired = p - fwd * 5.6 + right * 1.2 + Vector3(0.0, 3.0, 0.0)
		look = p + fwd * 4.0 + Vector3(0.0, 1.8, 0.0)
		fov_t = 66.0
		desired = _resolve_camera(desired, look, p + Vector3(0.0, 1.15, 0.0), 0.85)
	else:
		var sn: float = clampf(float(player.speed) / 36.0, 0.0, 1.0)
		desired = p - fwd * (4.35 + 1.0 * sn) + Vector3(0.0, 2.35 + 0.35 * sn, 0.0)
		var ahead: Vector3 = p + fwd * (6.3 + 1.8 * sn)
		var ay: float = world.get_height(ahead.x, ahead.z)
		look = Vector3(ahead.x, maxf(p.y + 0.8, lerpf(p.y + 1.0, ay + 1.25, 0.78)), ahead.z)
		fov_t = 64.0 + 10.0 * sn
		desired = _resolve_camera(desired, look, p + Vector3(0.0, 1.15, 0.0), 0.9)
	_pos = desired
	_look = look
	_fov = fov_t
	_initialized = true
	_apply_camera()


func _target_yaw(st: int) -> float:
	if st == 2:
		var pb: Basis = player.global_basis
		var cf := Vector3(-pb.z.x, 0.0, -pb.z.z)
		if cf.length() > 0.01:
			return atan2(-cf.x, -cf.z)
		return float(player.heading)
	if st == 0:
		var sp: float = float(player.speed)
		if sp > 2.0:
			var vv: Vector2 = player.vel
			return atan2(-vv.x, -vv.y)
	return float(player.heading)


func _process(delta: float) -> void:
	if player == null or world == null or camera == null or not is_instance_valid(player):
		return
	if world.terrain == null:
		return
	var dt: float = clampf(delta, 0.001, 0.05)
	var p: Vector3 = player.global_position
	var st: int = int(player.state)
	if not _initialized:
		snap_to_player()
		return
	# 大距离瞬移（自动恢复 / 返回山顶）→ 直接重新构图
	if p.distance_to(_last_player_pos) > 14.0:
		snap_to_player()
		return

	var desired := Vector3.ZERO
	var look := Vector3.ZERO
	var fov_t := 66.0
	var pos_damp := 7.5
	var look_damp := 10.0
	if st == 2:
		var pb: Basis = player.global_basis
		var cf := Vector3(-pb.z.x, 0.0, -pb.z.z)
		if cf.length() > 0.01:
			_cam_yaw = atan2(-cf.x, -cf.z)
		cf = Vector3(-sin(_cam_yaw), 0.0, -cos(_cam_yaw))
		var cr := Vector3(cos(_cam_yaw), 0.0, -sin(_cam_yaw))
		desired = p - cf * 4.3 + cr * 3.0 + Vector3(0.0, 2.55, 0.0)
		look = p + cf * 11.0 - cr * 0.5 + Vector3(0.0, 2.15, 0.0)
		fov_t = 62.0
		pos_damp = 3.8
		look_damp = 5.0
		desired = _resolve_camera(desired, look, p + Vector3(0.0, 1.2, 0.0), 0.9)
	elif st == 1:
		_cam_yaw = lerp_angle(_cam_yaw, float(player.heading), 1.0 - exp(-2.8 * dt))
		var fwd := Vector3(-sin(_cam_yaw), 0.0, -cos(_cam_yaw))
		var right := Vector3(cos(_cam_yaw), 0.0, -sin(_cam_yaw))
		desired = p - fwd * 5.5 + right * 1.2 + Vector3(0.0, 2.95, 0.0)
		look = p + fwd * 4.4 + Vector3(0.0, 1.85, 0.0)
		fov_t = 66.0
		pos_damp = 4.2
		look_damp = 6.0
		desired = _resolve_camera(desired, look, p + Vector3(0.0, 1.15, 0.0), 0.9)
	else:
		var spd: float = float(player.speed) if st == 0 else 0.0
		var tyaw: float = float(player.heading)
		if st == 0 and spd > 2.0:
			var vv: Vector2 = player.vel
			tyaw = atan2(-vv.x, -vv.y)
		if _mode_prev == 2 or _mode_prev == 1:
			_cam_yaw = tyaw
		else:
			_cam_yaw = lerp_angle(_cam_yaw, tyaw, 1.0 - exp(-(3.9 if st == 0 else 2.6) * dt))
		var fwd := Vector3(-sin(_cam_yaw), 0.0, -cos(_cam_yaw))
		var right := Vector3(cos(_cam_yaw), 0.0, -sin(_cam_yaw))
		var sn: float = clampf(spd / 36.0, 0.0, 1.0)
		var lean: float = float(player._lean_vis) if st == 0 else 0.0
		desired = p - fwd * (4.35 + 1.05 * sn) + Vector3(0.0, 2.35 + 0.38 * sn, 0.0) + right * (0.22 * lean)
		var ahead: Vector3 = p + fwd * (6.3 + 1.85 * sn)
		var ay: float = world.get_height(ahead.x, ahead.z)
		var look_y: float = maxf(p.y + 0.8, lerpf(p.y + 1.0, ay + 1.25, 0.78))
		look = Vector3(ahead.x, look_y, ahead.z)
		fov_t = 64.0 + 10.0 * sn
		if st == 0 and bool(player._in_w) and not bool(player._in_s):
			fov_t += 1.2
		if _mode_prev == 2 or _mode_prev == 1:
			pos_damp = 4.6
			look_damp = 7.5
		desired = _resolve_camera(desired, look, p + Vector3(0.0, 1.15, 0.0), 0.9)

	_pos = _pos.lerp(desired, 1.0 - exp(-pos_damp * dt))
	_look = _look.lerp(look, 1.0 - exp(-look_damp * dt))
	_fov = lerpf(_fov, fov_t, 1.0 - exp(-2.6 * dt))
	# 最终安全钳制：不钻入雪地
	var min_y: float = world.get_height(_pos.x, _pos.z) + 0.6
	if _pos.y < min_y:
		_pos.y = min_y
	_mode_prev = st
	_last_player_pos = p
	_apply_camera()
	_debug = {"cam_pos": _pos, "look": _look, "fov": _fov, "mode": st, "cam_yaw": _cam_yaw}


func _apply_camera() -> void:
	if camera == null:
		return
	camera.global_position = _pos
	if _pos.distance_to(_look) > 0.05:
		camera.look_at(_look, Vector3.UP)
	camera.fov = _fov


func _resolve_camera(desired: Vector3, look: Vector3, anchor: Vector3, clearance: float) -> Vector3:
	"""避障：先将机位抬离地形，再沿玩家→机位方向缩短以避开树木/岩石/建筑。"""
	var cam: Vector3 = desired
	# 1) 视线路径上的地形遮挡：抬高相机
	for t in [0.32, 0.52, 0.72, 0.86, 1.0]:
		var q: Vector3 = look.lerp(cam, float(t))
		var gy: float = world.get_height(q.x, q.z) + clearance
		if q.y < gy:
			cam.y += (gy - q.y) / maxf(float(t), 0.1) * 1.12
	# 2) 实体障碍：树木、巨石、建筑、塔架等
	var best: Vector3 = cam
	var has_free := false
	for f in [1.0, 0.84, 0.69, 0.55, 0.43, 0.34]:
		var cand: Vector3 = anchor.lerp(cam, float(f))
		var gy2: float = world.get_height(cand.x, cand.z) + clearance
		if cand.y < gy2:
			cand.y = gy2
		if not bool(world.collision_at(cand, 0.58).get("hit", false)):
			best = cand
			has_free = true
			break
	if not has_free:
		best = anchor + Vector3(0.0, 2.3, 0.0)
	return best


func debug_state() -> Dictionary:
	return _debug.duplicate()


func get_camera() -> Camera3D:
	return camera
