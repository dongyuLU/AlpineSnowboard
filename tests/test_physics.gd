extends Node
## 物理手感量化：黑道全速最高速、速度相关转弯半径、50km/h 横板制动距离。

var main
var player
var world
var out: Dictionary = {}


func _ready() -> void:
	main = load("res://src/main.tscn").instantiate()
	add_child(main)
	await get_tree().create_timer(1.0).timeout
	player = main.player
	world = main.world
	player.debug_input_enabled = true
	await get_tree().create_timer(5.0).timeout
	await _top_speed()
	await _turning()
	await _braking()
	print("PHYSICS ", JSON.stringify(out))
	get_tree().quit()


func _keys(w: bool, a: bool, s: bool, d: bool) -> void:
	player.debug_input["W"] = w
	player.debug_input["A"] = a
	player.debug_input["S"] = s
	player.debug_input["D"] = d


func _top_speed() -> void:
	# 10 号道「国王陡壁」：不设目标速度上限，只用 W 与必要的转向/保命刹车
	var t: Dictionary = world.get_trail(10)
	var sm: Array = t["samples"]
	var n: int = sm.size()
	var p0: Array = sm[0]
	var p1: Array = sm[1]
	var tx: float = float(p1[0]) - float(p0[0])
	var tz: float = float(p1[2]) - float(p0[2])
	var l: float = sqrt(tx * tx + tz * tz)
	player.debug_teleport(float(p0[0]), float(p0[2]), atan2(-tx, -tz), Vector2(tx / l, tz / l) * 5.0)
	var prog := 0
	var max_kmh := 0.0
	var rec0: int = int(player.get_debug_state()["recoveries"])
	var t0 := Time.get_ticks_msec()
	Engine.time_scale = 6.0
	var reached := false
	while Time.get_ticks_msec() - t0 < 45000:
		await get_tree().physics_frame
		var st: Dictionary = player.get_debug_state()
		if str(st["state"]) == "recover":
			_keys(false, false, false, false)
			continue
		if str(st["state"]) != "ski":
			break
		var px: float = float(st["x"])
		var pz: float = float(st["z"])
		var bi := prog
		var bd := 1e18
		for i in range(prog, mini(prog + 18, n)):
			var dx: float = float(sm[i][0]) - px
			var dz: float = float(sm[i][2]) - pz
			if dx * dx + dz * dz < bd:
				bd = dx * dx + dz * dz
				bi = i
		prog = maxi(prog, bi)
		var sp: float = Vector2(float(st["vel"][0]), float(st["vel"][1])).length()
		max_kmh = maxf(max_kmh, sp * 3.6)
		if prog >= n - 3 or Vector2(float(sm[n - 1][0]) - px, float(sm[n - 1][2]) - pz).length() < 14.0:
			reached = true
			break
		var li: int = mini(prog + int(round((10.0 + sp * 0.50) / 4.0)), n - 1)
		var err: float = wrapf(atan2(-(float(sm[li][0]) - px), -(float(sm[li][2]) - pz)) - float(st["heading"]), -PI, PI)
		var w := true
		var s := false
		if absf(err) > 0.55 and sp > 10.0:
			s = true
			w = false
		elif absf(err) > 0.9 and sp > 5.0:
			w = false
		_keys(w, err > 0.035, s, err < -0.035)
	Engine.time_scale = 1.0
	_keys(false, false, false, false)
	await get_tree().physics_frame
	var st_e: Dictionary = player.get_debug_state()
	out["top_speed"] = {
		"trail": "10 国王陡壁", "max_kmh": snappedf(max_kmh, 1.0), "reached_end": reached,
		"progress": "%d/%d" % [prog, n - 1], "recoveries": int(st_e["recoveries"]) - rec0,
		"realtime_s": snappedf((Time.get_ticks_msec() - t0) / 1000.0, 0.1),
	}
	print("PHYSICS_TOP ", JSON.stringify(out["top_speed"]))


func _turning() -> void:
	# 山腰平台开阔雪面：低速 vs 高速 相同 A 输入
	var res := {}
	for test in [{"v": 5.0, "dur": 0.9}, {"v": 20.0, "dur": 0.7}]:
		player.debug_teleport(735.0, 500.0, PI, Vector2(-sin(PI), -cos(PI)) * float(test["v"]))
		await get_tree().physics_frame
		var h0: float = float(player.get_debug_state()["heading"])
		var sp0: float = Vector2(float(player.get_debug_state()["vel"][0]), float(player.get_debug_state()["vel"][1])).length()
		_keys(false, true, false, false)
		var t0 := Time.get_ticks_msec()
		await get_tree().create_timer(float(test["dur"])).timeout
		_keys(false, false, false, false)
		var dt := (Time.get_ticks_msec() - t0) / 1000.0
		var st: Dictionary = player.get_debug_state()
		var dh: float = absf(wrapf(float(st["heading"]) - h0, -PI, PI))
		var om: float = dh / maxf(dt, 0.01)
		res[str(int(test["v"]))] = {"v0": snappedf(sp0, 0.1), "delta_heading_deg": snappedf(rad_to_deg(dh), 0.1), "omega_rad_s": snappedf(om, 0.01), "turn_radius_m": snappedf(sp0 / maxf(om, 0.001), 1), "state_after": str(st["state"])}
		await get_tree().physics_frame
	out["turning"] = res
	print("PHYSICS_TURN ", JSON.stringify(res))


func _braking() -> void:
	# 平地以 50.4km/h 进入，松开 W、按 S；测停止距离与时间（60Hz 物理步，按位移积分）
	player.debug_teleport(760.0, 500.0, PI, Vector2(-sin(PI), -cos(PI)) * 14.0)
	await get_tree().physics_frame
	var st0: Dictionary = player.get_debug_state()
	var x0: float = float(st0["x"])
	var z0: float = float(st0["z"])
	var t0 := Time.get_ticks_msec()
	var stopped := false
	_keys(false, false, true, false)
	for i in range(360):
		await get_tree().physics_frame
		var st: Dictionary = player.get_debug_state()
		if bool(st["stopped_hold"]) or float(st["speed_kmh"]) < 0.5:
			stopped = true
			break
	_keys(false, false, false, false)
	var st1: Dictionary = player.get_debug_state()
	var dist: float = Vector2(float(st1["x"]) - x0, float(st1["z"]) - z0).length()
	var dt := (Time.get_ticks_msec() - t0) / 1000.0
	out["braking"] = {"entry_kmh": 50.4, "stopped": stopped, "distance_m": snappedf(dist, 1.0), "time_s": snappedf(dt, 2), "state": str(st1["state"])}
	print("PHYSICS_BRAKE ", JSON.stringify(out["braking"]))
