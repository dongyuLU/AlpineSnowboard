class_name Snowboarder
extends Node3D
## 单板滑雪者 — 固定 60Hz 物理、WASD 四键操控、自动保持平衡、自动恢复、缆车自动乘坐。
## 物理模型：坡度重力分量 + 雪面摩擦 + 空气阻力 + 压刃侧向抓雪 + 高速转弯半径增大 + W 低俗蹬雪 + S 横向制动。

signal lift_started(lift_index: int)
signal lift_finished(lift_index: int)
signal obstacle_hit(kind: String, impact_speed: float)
signal recovery_started(reason: String)
signal recovered(reason: String)
signal state_changed(new_state: int)

enum State { SKI = 0, LIFT_WAIT = 1, LIFT_RIDE = 2, RECOVER = 3 }
const GRAVITY := 9.81
const START_X := -61.0
const START_Z := -756.0
const START_YAW := -2.33  # 沿 6 号雪道切线下坡（向南偏东）
const ACCEL_DRAG := 0.0062

var world: AlpineWorld
var lifts: AlpineLiftSystem
var camera_rig: Node = null
var rider: RiderModel
var tracks: AlpineSnowTracks
var spray: GPUParticles3D
var spray_mat: StandardMaterial3D

var state: int = State.SKI
var heading: float = START_YAW
var vel: Vector2 = Vector2.ZERO
var speed: float = 0.0
var stopped_hold := true
var wait_lift := -1
var wait_time_est := 0.0
var ride_lift := -1
var last_trail := 6
var forced_trail := 6
var forced_trail_timer := 0.0
var _state_time := 0.0
var _hit_cooldown := 0.0
var _stuck_timer := 0.0
var _was_stopped := true
var _recover_target: Dictionary = {}
var _recover_reason := ""
var _wait_yaw := PI
var _initialized := false
var _steer_input := 0.0
var _throttle_input := 0.0
var _brake_input := 0.0
var _in_w := false
var _in_s := false
var _in_a := false
var _in_d := false
var _lean_vis := 0.0
var _crouch_vis := 0.0
var _brake_vis := 0.0
var _steer_vis := 0.0
var _recover_count := 0
var _last_safe_pos := Vector3.ZERO

# 调试 / 自动化测试
var debug_input_enabled := false
var debug_input := {"W": false, "S": false, "A": false, "D": false}
var input_enabled := true


func _ready() -> void:
	process_mode = Node.PROCESS_MODE_PAUSABLE
	_build_rider()
	_build_spray()
	if world != null:
		tracks = AlpineSnowTracks.new()
		tracks.name = "SnowTracks"
		add_child(tracks)
		tracks.setup(world.terrain)
	_initialized = true
	spawn_at_summit(false)


func set_camera(cam: Node) -> void:
	camera_rig = cam


func _build_rider() -> void:
	rider = RiderModel.new()
	rider.name = "RiderModel"
	add_child(rider)


func _build_spray() -> void:
	spray = GPUParticles3D.new()
	spray.name = "SnowSpray"
	spray.amount = 112
	spray.lifetime = 1.15
	spray.preprocess = 0.3
	spray.local_coords = false
	spray.emitting = false
	spray.visibility_aabb = AABB(Vector3(-9.0, -5.0, -9.0), Vector3(18.0, 12.0, 18.0))
	spray.position = Vector3(0.0, 0.08, 0.56)
	spray.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	var pm := ParticleProcessMaterial.new()
	pm.emission_shape = ParticleProcessMaterial.EMISSION_SHAPE_BOX
	pm.emission_box_extents = Vector3(0.28, 0.04, 0.26)
	pm.direction = Vector3(0.0, 0.38, 1.0)
	pm.spread = 38.0
	pm.initial_velocity_min = 2.4
	pm.initial_velocity_max = 6.6
	pm.gravity = Vector3(0.0, -5.4, 0.0)
	pm.damping_min = 1.0
	pm.damping_max = 2.4
	pm.angular_velocity_min = -110.0
	pm.angular_velocity_max = 110.0
	pm.angle_min = -180.0
	pm.angle_max = 180.0
	pm.scale_min = 0.55
	pm.scale_max = 1.35
	pm.scale_curve = _make_scale_curve()
	pm.color = Color(0.82, 0.88, 0.98, 0.96)
	pm.color_ramp = _make_color_ramp()
	spray.process_material = pm
	var quad := QuadMesh.new()
	quad.size = Vector2(0.46, 0.46)
	spray_mat = StandardMaterial3D.new()
	spray_mat.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
	spray_mat.billboard_mode = BaseMaterial3D.BILLBOARD_PARTICLES
	spray_mat.billboard_keep_scale = true
	spray_mat.transparency = BaseMaterial3D.TRANSPARENCY_ALPHA
	spray_mat.albedo_texture = _make_puff_texture()
	spray_mat.vertex_color_use_as_albedo = true
	spray_mat.albedo_color = Color(1.0, 1.0, 1.0, 1.0)
	spray_mat.cull_mode = BaseMaterial3D.CULL_DISABLED
	spray_mat.no_depth_test = false
	spray_mat.depth_draw_mode = BaseMaterial3D.DEPTH_DRAW_DISABLED
	quad.material = spray_mat
	spray.draw_pass_1 = quad
	add_child(spray)


func _make_scale_curve() -> CurveTexture:
	var c := Curve.new()
	c.add_point(Vector2(0.0, 0.45))
	c.add_point(Vector2(0.3, 0.9))
	c.add_point(Vector2(1.0, 1.35))
	var ct := CurveTexture.new()
	ct.curve = c
	return ct


func _make_color_ramp() -> GradientTexture1D:
	var g := Gradient.new()
	g.set_color(0, Color(0.83, 0.89, 0.98, 0.94))
	g.set_color(1, Color(0.92, 0.96, 1.0, 0.0))
	g.add_point(0.45, Color(0.89, 0.94, 1.0, 0.78))
	var gt := GradientTexture1D.new()
	gt.gradient = g
	return gt


func _make_puff_texture() -> ImageTexture:
	var size := 64
	var img := Image.create(size, size, false, Image.FORMAT_RGBA8)
	for y in range(size):
		for x in range(size):
			var u: float = (float(x) + 0.5) / float(size) * 2.0 - 1.0
			var v: float = (float(y) + 0.5) / float(size) * 2.0 - 1.0
			var r: float = sqrt(u * u + v * v)
			var a: float = clampf(1.0 - r, 0.0, 1.0)
			a = a * a * (3.0 - 2.0 * a)
			a *= 0.78 + 0.22 * sin(u * 9.1 + v * 7.3) * cos(v * 8.7 - u * 4.1)
			var c: float = 0.92 + 0.08 * (1.0 - r)
			img.set_pixel(x, y, Color(c, c, 1.0, clampf(a, 0.0, 1.0)))
	img.generate_mipmaps()
	return ImageTexture.create_from_image(img)


# ===========================================================================
#  出生 / 传送 / 重置
# ===========================================================================
func spawn_at_summit(with_camera: bool = true) -> void:
	if world == null or world.terrain == null:
		return
	if lifts != null:
		lifts.cancel_all()
	state = State.SKI
	heading = START_YAW
	vel = Vector2.ZERO
	speed = 0.0
	stopped_hold = true
	wait_lift = -1
	ride_lift = -1
	last_trail = 6
	forced_trail = 6
	forced_trail_timer = 8.0
	_state_time = 0.0
	_hit_cooldown = 0.0
	_stuck_timer = 0.0
	_lean_vis = 0.0
	_crouch_vis = 0.16
	_brake_vis = 0.0
	_steer_vis = 0.0
	global_position = Vector3(START_X, world.get_height(START_X, START_Z) + 0.025, START_Z)
	_update_ground_transform()
	_reset_rider_pose(false)
	if tracks != null:
		tracks.reset()
	_set_spray(false, 0.0)
	if with_camera and camera_rig != null and camera_rig.has_method("snap_to_player"):
		camera_rig.call("snap_to_player")


func debug_teleport(x: float, z: float, yaw: float = PI, new_vel: Vector2 = Vector2.ZERO) -> void:
	if world == null:
		return
	if lifts != null:
		lifts.cancel_all()
	state = State.SKI
	heading = yaw
	global_position = Vector3(x, world.get_height(x, z) + 0.025, z)
	vel = new_vel
	speed = vel.length()
	stopped_hold = (speed < 0.1)
	_state_time = 0.0
	_stuck_timer = 0.0
	_reset_rider_pose(false)
	_update_ground_transform()
	if tracks != null:
		tracks.reset()
	if camera_rig != null and camera_rig.has_method("snap_to_player"):
		camera_rig.call("snap_to_player")


func _reset_rider_pose(seated: bool) -> void:
	if rider == null:
		return
	rider.seated = seated
	rider.lean = 0.0
	rider.crouch = 0.15 if not seated else 0.0
	rider.brake = 0.0
	rider.speed_factor = 0.0
	rider.steer = 0.0
	rider.recovering = false
	rider.snap_pose()


func _set_state(s: int) -> void:
	if state == s:
		return
	state = s
	_state_time = 0.0
	state_changed.emit(s)


# ===========================================================================
#  输入
# ===========================================================================
func _read_inputs() -> void:
	if not input_enabled:
		_in_w = false
		_in_s = false
		_in_a = false
		_in_d = false
		return
	if debug_input_enabled:
		_in_w = bool(debug_input.get("W", false))
		_in_s = bool(debug_input.get("S", false))
		_in_a = bool(debug_input.get("A", false))
		_in_d = bool(debug_input.get("D", false))
	else:
		_in_w = Input.is_key_pressed(KEY_W) or Input.is_physical_key_pressed(KEY_W)
		_in_s = Input.is_key_pressed(KEY_S) or Input.is_physical_key_pressed(KEY_S)
		_in_a = Input.is_key_pressed(KEY_A) or Input.is_physical_key_pressed(KEY_A)
		_in_d = Input.is_key_pressed(KEY_D) or Input.is_physical_key_pressed(KEY_D)


func _fwd2(yaw: float) -> Vector2:
	return Vector2(-sin(yaw), -cos(yaw))


func _right2(yaw: float) -> Vector2:
	return Vector2(cos(yaw), -sin(yaw))


# ===========================================================================
#  物理主循环
# ===========================================================================
func _physics_process(delta: float) -> void:
	if not _initialized or world == null or world.terrain == null:
		return
	var dt: float = clampf(delta, 0.0, 0.05)
	_state_time += dt
	_hit_cooldown = maxf(_hit_cooldown - dt, 0.0)
	if forced_trail_timer > 0.0:
		forced_trail_timer = maxf(forced_trail_timer - dt, 0.0)
	_read_inputs()
	match state:
		State.SKI:
			_tick_ski(dt)
		State.LIFT_WAIT:
			_tick_lift_wait(dt)
		State.LIFT_RIDE:
			_tick_lift_ride(dt)
		State.RECOVER:
			_tick_recover(dt)


func _tick_ski(dt: float) -> void:
	var steer: float = (1.0 if _in_a else 0.0) - (1.0 if _in_d else 0.0)
	var throttle: float = 1.0 if _in_w else 0.0
	var brake: float = 1.0 if _in_s else 0.0
	_steer_input = steer
	_throttle_input = throttle
	_brake_input = brake

	if stopped_hold:
		# 静止保持：只有 W 能重新出发（S 保持制动静止）
		if _in_w and not _in_s:
			stopped_hold = false
			if vel.length() < 0.1:
				vel = _fwd2(heading) * 1.35
				speed = 1.35
		else:
			vel = Vector2.ZERO
			speed = 0.0
			_stuck_timer = 0.0
			_update_ski_visuals(dt, steer, 0.0, 1.0 if _in_s else 0.0)
			_update_ground_transform()
			_set_spray(false, 0.0)
			_check_lift_zone()
			return

	var sub: float = dt * 0.5
	var posx: float = global_position.x
	var posz: float = global_position.z
	var sp: float = vel.length()
	for step in range(2):
		sp = vel.length()
		var fwd := _fwd2(heading)
		var right := _right2(heading)
		# --- 压刃转向：速度越高，转弯半径越大 ---
		if sp > 0.28 and absf(steer) > 0.01:
			if brake > 0.5:
				var r_brake: float = 7.6 + 0.86 * sp + 0.074 * sp * sp
				heading += steer * (sp / r_brake) * 0.82 * sub
			else:
				var r_turn: float = 5.0 + 0.52 * sp + 0.050 * sp * sp
				var omega: float = sp / r_turn + 0.60 * exp(-sp / 4.0)
				heading += steer * omega * sub
		fwd = _fwd2(heading)
		right = _right2(heading)
		# --- 侧向抓雪：速度方向逐渐跟随板头，同时保留部分侧滑 ---
		var vf: float = vel.dot(fwd)
		var vl: float = vel.dot(right)
		var grip: float = lerpf(4.6, 2.15, clampf(sp / 38.0, 0.0, 1.0))
		if brake > 0.5:
			grip *= 0.48
		elif throttle > 0.5:
			grip *= 1.07
		var vl_new: float = vl * exp(-grip * sub)
		var nv: Vector2 = fwd * vf + right * vl_new
		var nvl: float = nv.length()
		if nvl > 0.12:
			vel = nv / nvl * sp

		# --- 地形法线、重力沿坡分量 ---
		var nrm: Vector3 = world.get_normal(posx, posz)
		var g3 := Vector3(0.0, -GRAVITY, 0.0)
		var ag: Vector3 = g3 - nrm * g3.dot(nrm)
		vel += Vector2(ag.x, ag.z) * sub

		# --- 雪面摩擦（压雪道较低，野雪较高）---
		sp = vel.length()
		var trail_num: int = world.get_trail_number(posx, posz)
		var on_trail: bool = trail_num > 0
		if sp > 0.02:
			var n_y: float = maxf(nrm.y, 0.3)
			var mu: float = 0.070 if on_trail else 0.108
			if throttle > 0.5 and brake < 0.5:
				mu *= 0.72
			mu += 0.020 * absf(steer) * clampf(sp / 26.0, 0.0, 1.0)
			var loss: float = minf(mu * GRAVITY * n_y * sub, sp)
			vel -= vel / sp * loss

		# --- 空气阻力 ---
		sp = vel.length()
		if sp > 0.02:
			var k: float = ACCEL_DRAG
			if throttle > 0.5 and brake < 0.5:
				k *= 0.84
			if not on_trail:
				k *= 1.13
			var loss_drag: float = minf(k * sp * sp * sub, sp)
			vel -= vel / sp * loss_drag

		# --- W：低速蹬雪推进（不是无限油门；陡坡上无法靠 W 逆行）---
		if throttle > 0.5 and brake < 0.5:
			sp = vel.length()
			if sp < 7.0:
				vel += fwd * (2.75 * (1.0 - sp / 7.0)) * sub

		# --- S：横板制动 ---
		if brake > 0.5:
			sp = vel.length()
			if sp > 0.01:
				var dec: float = 6.2 + 3.4 * clampf(sp / 24.0, 0.0, 1.0)
				var loss_b: float = minf(dec * sub, sp)
				vel -= vel / sp * loss_b

		# --- 积分位移 ---
		posx += vel.x * sub
		posz += vel.y * sub
		# 边界
		if absf(posx) > 1980.0 or absf(posz) > 1980.0:
			global_position.x = clampf(posx, -1978.0, 1978.0)
			global_position.z = clampf(posz, -1978.0, 1978.0)
			_start_recover("bounds")
			return

		# --- 碰撞 ---
		var col: Dictionary = world.collision_at(Vector3(posx, 0.0, posz), 0.42)
		if bool(col.get("hit", false)):
			var n2: Vector2 = col["normal"]
			var depth: float = float(col["depth"])
			posx += n2.x * (depth + 0.045)
			posz += n2.y * (depth + 0.045)
			var impact: float = sp
			_on_collision(col, impact)
			if state != State.SKI:
				global_position.x = posx
				global_position.z = posz
				return

		# --- 低速停稳 ---
		sp = vel.length()
		if brake > 0.5 and sp < 0.5:
			vel = Vector2.ZERO
			stopped_hold = true
			break
		if sp < 0.08 and throttle < 0.5:
			vel = Vector2.ZERO
			stopped_hold = true
			break

	global_position.x = posx
	global_position.z = posz
	speed = vel.length()
	# 恢复容错：若碰撞把位置推进障碍内部，再推一次
	_update_ground_transform()
	_update_ski_visuals(dt, steer, throttle, brake)
	_update_spray_and_tracks(dt)

	# --- 自动恢复：卡住检测 ---
	if stopped_hold:
		_stuck_timer = 0.0
	elif speed < 0.65:
		_stuck_timer += dt
		if _stuck_timer > 2.8:
			_start_recover("stuck")
			return
	else:
		_stuck_timer = 0.0

	# 记录轨迹所属雪道
	var cur_trail: int = world.get_trail_number(global_position.x, global_position.z)
	if cur_trail > 0:
		last_trail = cur_trail
		if forced_trail_timer > 0.0 and cur_trail == forced_trail:
			forced_trail_timer = 0.0

	# 缆车上客区：减速停稳后自动安排乘坐
	_check_lift_zone()


func _on_collision(col: Dictionary, impact: float) -> void:
	var kind: String = str(col.get("kind", "rock"))
	var normal: Vector2 = col["normal"]
	obstacle_hit.emit(kind, impact)
	var into: float = -vel.dot(normal)
	var hard: bool = kind == "net" or into > 1.65 or impact > 5.6
	if hard and _hit_cooldown <= 0.0:
		_hit_cooldown = 0.9
		_start_recover(kind)
		return
	# 轻擦：弹开并大幅减速
	var vn: float = vel.dot(normal)
	if vn < 0.0:
		vel -= normal * vn * 1.25
	vel *= 0.42 if kind == "net" else 0.52
	if vel.length() < 0.45:
		vel = Vector2.ZERO
		stopped_hold = true
		_stuck_timer = 0.0


func _start_recover(reason: String) -> void:
	if state != State.SKI or world == null:
		return
	var pref: int = last_trail if last_trail > 0 else 0
	var nt: Dictionary = world.nearest_trail_point(global_position, pref)
	if nt.is_empty():
		nt = world.nearest_trail_point(Vector3(START_X, 0.0, START_Z), 6)
	_recover_target = nt
	_recover_reason = reason
	_set_state(State.RECOVER)
	vel = Vector2.ZERO
	speed = 0.0
	stopped_hold = true
	_stuck_timer = 0.0
	if tracks != null:
		tracks.reset()
	_set_spray(false, 0.0)
	recovery_started.emit(reason)


func _tick_recover(dt: float) -> void:
	# 短暂失衡 → 自动回到附近雪道中心线
	speed = 0.0
	_lean_vis = lerpf(_lean_vis, 0.0, 1.0 - exp(-7.0 * dt))
	_crouch_vis = lerpf(_crouch_vis, 0.42, 1.0 - exp(-7.0 * dt))
	_brake_vis = lerpf(_brake_vis, 0.0, 1.0 - exp(-6.0 * dt))
	_steer_vis = 0.0
	if rider != null:
		rider.seated = false
		rider.lean = _lean_vis
		rider.crouch = _crouch_vis
		rider.brake = 0.0
		rider.steer = 0.0
		rider.speed_factor = 0.0
		rider.recovering = true
	_update_ground_transform()
	_set_spray(false, 0.0)
	if _state_time >= 0.66 and not _recover_target.is_empty():
		var p: Vector3 = _recover_target["position"]
		var tang: Vector2 = _recover_target["tangent"]
		global_position = Vector3(p.x, world.get_height(p.x, p.z) + 0.025, p.z)
		heading = atan2(-tang.x, -tang.y)
		vel = tang * 2.6
		speed = vel.length()
		stopped_hold = false
		_hit_cooldown = 0.7
		_stuck_timer = 0.0
		var tn: int = int(_recover_target.get("trail", 0))
		if tn > 0:
			last_trail = tn
			forced_trail = tn
			forced_trail_timer = 5.5
		_reset_rider_pose(false)
		_update_ground_transform()
		if tracks != null:
			tracks.reset()
		_set_state(State.SKI)
		_recover_count += 1
		recovered.emit(_recover_reason)
		if camera_rig != null and camera_rig.has_method("snap_to_player"):
			camera_rig.call("snap_to_player")


func _check_lift_zone() -> void:
	if state != State.SKI or world == null or lifts == null:
		return
	var zh: Dictionary = world.get_zone_hint(global_position)
	if zh.is_empty():
		return
	if not bool(zh.get("in_zone", false)):
		return
	var sp: float = vel.length()
	var brake_on: bool = _in_s
	if stopped_hold or sp < 0.55 or (brake_on and sp < 2.4):
		var li: int = int(zh.get("lift_index", -1))
		if li >= 0:
			_begin_lift_wait(li)


func _begin_lift_wait(li: int) -> void:
	if state != State.SKI or lifts == null:
		return
	var res: Dictionary = lifts.request_boarding(li, global_position)
	if not bool(res.get("ok", false)):
		return
	wait_lift = li
	wait_time_est = float(res.get("wait_time", 0.0))
	vel = Vector2.ZERO
	speed = 0.0
	stopped_hold = true
	_stuck_timer = 0.0
	_set_state(State.LIFT_WAIT)
	_set_spray(false, 0.0)
	if tracks != null:
		tracks.reset()
	# 面向缆车上行方向（吊椅与角色会面向山上）
	var lf: Dictionary = lifts.get_lift(li)
	var p0: Array = lf["p0"]
	var p1: Array = lf["p1"]
	var ux: float = float(p1[0]) - float(p0[0])
	var uz: float = float(p1[2]) - float(p0[2])
	_wait_yaw = atan2(-ux, -uz)
	_brake_vis = 0.0
	_lean_vis = 0.0
	_steer_vis = 0.0
	_crouch_vis = 0.16
	if rider != null:
		rider.seated = false
		rider.brake = 0.0
		rider.lean = 0.0
		rider.steer = 0.0
		rider.crouch = 0.16
		rider.speed_factor = 0.0


func _tick_lift_wait(dt: float) -> void:
	if lifts == null or wait_lift < 0:
		_set_state(State.SKI)
		return
	speed = 0.0
	vel = Vector2.ZERO
	var info: Dictionary = lifts.poll_boarding()
	if bool(info.get("ready", false)):
		var st: Transform3D = info["seat"]
		global_transform = st
		heading = _wait_yaw
		ride_lift = int(info.get("lift_index", wait_lift))
		wait_lift = -1
		_set_state(State.LIFT_RIDE)
		if rider != null:
			rider.seated = true
			rider.lean = 0.0
			rider.crouch = 0.0
			rider.brake = 0.0
			rider.steer = 0.0
			rider.speed_factor = 0.0
			rider.recovering = false
			rider.snap_pose()
		lift_started.emit(ride_lift)
		return
	# 自动滑向站台上客闸口
	var lf: Dictionary = lifts.get_lift(wait_lift)
	var zone: Dictionary = lf["load_zone"]
	var gx: float = float(zone["gate_x"])
	var gz: float = float(zone["gate_z"])
	var k: float = 1.0 - exp(-4.2 * dt)
	global_position.x = lerpf(global_position.x, gx, k)
	global_position.z = lerpf(global_position.z, gz, k)
	heading = lerp_angle(heading, _wait_yaw, 1.0 - exp(-5.0 * dt))
	_update_ground_transform()
	_crouch_vis = lerpf(_crouch_vis, 0.14, 1.0 - exp(-5.0 * dt))
	if rider != null:
		rider.seated = false
		rider.lean = 0.0
		rider.steer = 0.0
		rider.brake = 0.0
		rider.speed_factor = 0.0
		rider.crouch = _crouch_vis
	_set_spray(false, 0.0)


func _tick_lift_ride(dt: float) -> void:
	if lifts == null or not lifts.riding:
		_set_state(State.SKI)
		return
	speed = 0.0
	vel = Vector2.ZERO
	global_transform = lifts.get_ride_transform()
	heading = global_transform.basis.get_euler().y
	if rider != null:
		rider.seated = true
		rider.lean = 0.0
		rider.crouch = 0.0
		rider.brake = 0.0
		rider.steer = 0.0
		rider.speed_factor = 0.0
		rider.recovering = false
	_set_spray(false, 0.0)
	if lifts.is_ride_finished():
		var li: int = lifts.ride_lift
		var lf: Dictionary = lifts.end_ride()
		if lf.is_empty():
			return
		_finish_lift_ride(lf, li)


func _finish_lift_ride(lf: Dictionary, li: int) -> void:
	var u: Dictionary = lf["unload"]
	var ux: float = float(u["x"])
	var uz: float = float(u["z"])
	global_position = Vector3(ux, world.get_height(ux, uz) + 0.025, uz)
	heading = float(u.get("yaw", PI))
	var fwd: Vector2 = _fwd2(heading)
	vel = fwd * 3.4
	speed = 3.4
	stopped_hold = false
	ride_lift = -1
	wait_lift = -1
	_state_time = 0.0
	_stuck_timer = 0.0
	_hit_cooldown = 0.8
	var ft: int = int(lf.get("unload_trail", 0))
	if ft > 0:
		forced_trail = ft
		forced_trail_timer = 7.5
		last_trail = ft
	_reset_rider_pose(false)
	_update_ground_transform()
	if tracks != null:
		tracks.reset()
	_set_state(State.SKI)
	_update_ski_visuals(0.016, 0.0, 0.0, 0.0)
	_set_spray(false, 0.0)
	lift_finished.emit(li)


# ===========================================================================
#  姿态 / 特效
# ===========================================================================
func _update_ski_visuals(dt: float, steer: float, throttle: float, brake: float) -> void:
	speed = vel.length()
	var sn: float = clampf(speed / 32.0, 0.0, 1.0)
	var moving_fast: bool = speed > 0.45
	var lean_t: float = steer * (0.24 + 0.76 * clampf(speed / 22.0, 0.0, 1.0))
	var crouch_t: float = 0.16 + 0.20 * sn
	var brake_t: float = 0.0
	if brake > 0.5:
		brake_t = 1.0 if moving_fast else 0.0
		lean_t = steer * 0.34
		crouch_t = 0.42 if moving_fast else 0.28
	elif throttle > 0.5:
		crouch_t = 0.50 + 0.32 * clampf(speed / 30.0, 0.0, 1.0)
	var k: float = 1.0 - exp(-9.0 * dt)
	_lean_vis = lerpf(_lean_vis, lean_t, k)
	_crouch_vis = lerpf(_crouch_vis, crouch_t, k)
	_brake_vis = lerpf(_brake_vis, brake_t, 1.0 - exp(-8.0 * dt))
	_steer_vis = lerpf(_steer_vis, steer, 1.0 - exp(-8.0 * dt))
	if rider != null:
		rider.seated = false
		rider.lean = _lean_vis
		rider.crouch = _crouch_vis
		rider.brake = _brake_vis
		rider.speed_factor = clampf(speed / 30.0, 0.0, 1.0)
		rider.steer = _steer_vis
		rider.recovering = false


func _update_spray_and_tracks(dt: float) -> void:
	var sp: float = vel.length()
	if sp < 0.9:
		_set_spray(false, 0.0)
		return
	var brake_amt: float = _brake_vis
	var steer_amt: float = absf(_steer_vis)
	var on_trail: bool = world.get_trail_number(global_position.x, global_position.z) > 0
	var base: float = clampf((sp - 5.0) / 18.0, 0.0, 1.0)
	var intensity: float = 0.10 + 0.22 * base + 0.52 * steer_amt * clampf(sp / 14.0, 0.0, 1.0) * base
	if brake_amt > 0.15:
		intensity = maxf(intensity, 0.55 + 0.42 * clampf(sp / 16.0, 0.0, 1.0))
	if not on_trail:
		intensity += 0.10
	intensity = clampf(intensity, 0.0, 1.0)
	var emit: bool = sp > 1.6 and (brake_amt > 0.2 or steer_amt > 0.15 or sp > 13.0)
	_set_spray(emit, intensity if emit else 0.0)
	if tracks != null and sp > 0.9:
		var d: Vector2 = vel / sp
		var hw: float = lerpf(0.14, 0.39, brake_amt)
		var st: float = lerpf(0.64, 1.0, brake_amt)
		tracks.add_point(global_position.x - d.x * 0.22, global_position.z - d.y * 0.22, d, hw, st)


func _set_spray(on: bool, ratio: float) -> void:
	if spray == null:
		return
	spray.emitting = on
	spray.amount_ratio = clampf(ratio, 0.0, 1.0)


func _update_ground_transform() -> void:
	if world == null or world.terrain == null:
		return
	var x: float = global_position.x
	var z: float = global_position.z
	var y: float = world.get_height(x, z) + 0.025
	var up: Vector3 = world.get_normal(x, z)
	var f: Vector2 = _fwd2(heading)
	var fw := Vector3(f.x, 0.0, f.y)
	var fs: Vector3 = fw - up * fw.dot(up)
	if fs.length() < 0.01:
		fs = fw
	fs = fs.normalized()
	var right: Vector3 = fs.cross(up).normalized()
	global_transform = Transform3D(Basis(right, up, -fs), Vector3(x, y, z))


func set_quality(q: int) -> void:
	if spray != null:
		spray.amount = [56, 80, 112, 144][clampi(q, 0, 3)]


# ===========================================================================
#  HUD / 外部查询
# ===========================================================================
func state_name() -> String:
	match state:
		State.LIFT_WAIT:
			return "lift_wait"
		State.LIFT_RIDE:
			return "lift_ride"
		State.RECOVER:
			return "recover"
		_:
			return "ski"


func is_on_trail() -> bool:
	if state != State.SKI:
		return true
	if forced_trail_timer > 0.0 and forced_trail > 0:
		return true
	return world.get_trail_number(global_position.x, global_position.z) > 0


func get_active_trail_number() -> int:
	if state == State.SKI:
		var n: int = world.get_trail_number(global_position.x, global_position.z)
		if n > 0:
			return n
		if forced_trail_timer > 0.0 and forced_trail > 0:
			return forced_trail
	return last_trail if last_trail > 0 else 6


func get_altitude() -> float:
	if state == State.LIFT_WAIT or state == State.LIFT_RIDE:
		return world.get_height(global_position.x, global_position.z)
	return maxf(global_position.y, world.get_height(global_position.x, global_position.z))


func get_speed_kmh() -> float:
	if state == State.LIFT_RIDE and lifts != null and lifts.ride_lift >= 0:
		return float(lifts.get_lift(lifts.ride_lift).get("speed", 0.0)) * 3.6
	return vel.length() * 3.6


func get_lift_name() -> String:
	if lifts == null:
		return ""
	if state == State.LIFT_WAIT and wait_lift >= 0:
		return str(lifts.get_lift(wait_lift).get("name", ""))
	if state == State.LIFT_RIDE and lifts.ride_lift >= 0:
		return str(lifts.get_lift(lifts.ride_lift).get("name", ""))
	return ""


func get_recover_text() -> String:
	match _recover_reason:
		"net":
			return "防护网缓冲 · 返回安全雪道"
		"tree":
			return "树木缓冲 · 返回安全雪道"
		"rock":
			return "岩石缓冲 · 返回安全雪道"
		"tower":
			return "塔架缓冲 · 返回安全雪道"
		"stuck":
			return "已离开受困区域 · 返回雪道"
		"bounds":
			return "已返回雪场安全区域"
		"building":
			return "建筑缓冲 · 返回安全雪道"
		_:
			return "调整重心 · 自动返回安全雪道"


func get_zone_state() -> Dictionary:
	if world == null:
		return {}
	return world.get_zone_hint(global_position)


func get_debug_state() -> Dictionary:
	return {
		"state": state_name(), "x": snappedf(global_position.x, 0.01), "y": snappedf(global_position.y, 0.01),
		"z": snappedf(global_position.z, 0.01), "heading": snappedf(heading, 0.001),
		"vel": [snappedf(vel.x, 0.01), snappedf(vel.y, 0.01)], "speed_kmh": snappedf(vel.length() * 3.6, 0.1),
		"stopped_hold": stopped_hold, "trail": get_active_trail_number(), "on_trail": is_on_trail(),
		"last_trail": last_trail, "forced_trail": forced_trail, "recoveries": _recover_count,
		"recover_reason": _recover_reason, "lift_wait": wait_lift, "ride_lift": ride_lift,
	}


func debug_start_boarding(li: int) -> void:
	_begin_lift_wait(li)
