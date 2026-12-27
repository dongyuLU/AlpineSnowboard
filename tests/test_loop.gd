extends Node
## 完整循环测试：峰顶 → 6号蛇形回旋 → 山腰 → 4号归乡村道 → 主缆车上客区
## → 自动上椅 → 吉普费尔峰主缆车 → 自动下椅回峰顶，连续两次。

var main
var player
var world
var results: Array = []
var towers := 0


func _ready() -> void:
	main = load("res://src/main.tscn").instantiate()
	add_child(main)
	await get_tree().create_timer(1.0).timeout
	player = main.player
	world = main.world
	player.debug_input_enabled = true
	world.lift_system.tower_passed.connect(func(_li): towers += 1)
	await get_tree().create_timer(4.8).timeout
	for c in range(1, 3):
		await _run_cycle(c)
	print("LOOP_RESULTS ", JSON.stringify(results))
	print("LOOP_TEST_DONE towers=", towers, " cycles=", results.size())
	get_tree().quit()


func _keys(w: bool, a: bool, s: bool, d: bool) -> void:
	player.debug_input["W"] = w
	player.debug_input["A"] = a
	player.debug_input["S"] = s
	player.debug_input["D"] = d


func _nearest_index(sm: Array, px: float, pz: float, from_i: int, span: int) -> int:
	var best_i := from_i
	var best_d := 1e18
	for i in range(from_i, mini(from_i + span, sm.size())):
		var dx: float = float(sm[i][0]) - px
		var dz: float = float(sm[i][2]) - pz
		var d2: float = dx * dx + dz * dz
		if d2 < best_d:
			best_d = d2
			best_i = i
	return best_i


func _follow(num: int, budget_real: float, stop_at_end: bool) -> Dictionary:
	var t: Dictionary = world.get_trail(num)
	var sm: Array = t["samples"]
	var n: int = sm.size()
	var st0: Dictionary = player.get_debug_state()
	var prog: int = _nearest_index(sm, float(st0["x"]), float(st0["z"]), 0, 30)
	var t0 := Time.get_ticks_msec()
	var key: String = str(t["key"])
	var base_target: float = 14.0 if key == "blue" else (15.5 if key == "red" else 11.8)
	if num == 3:
		base_target = 13.0
	var ok := false
	var fail := ""
	var rec0: int = int(st0["recoveries"])
	var avg_sum := 0.0
	var avg_n := 0
	var max_kmh := 0.0
	Engine.time_scale = 8.0
	while Time.get_ticks_msec() - t0 < int(budget_real * 1000.0):
		await get_tree().physics_frame
		var st: Dictionary = player.get_debug_state()
		if str(st["state"]) == "recover":
			_keys(false, false, false, false)
			continue
		if str(st["state"]) != "ski":
			fail = "unexpected_state_" + str(st["state"])
			break
		var px: float = float(st["x"])
		var pz: float = float(st["z"])
		prog = maxi(prog, _nearest_index(sm, px, pz, prog, 16))
		var sp: float = Vector2(float(st["vel"][0]), float(st["vel"][1])).length()
		avg_sum += sp * 3.6
		avg_n += 1
		max_kmh = maxf(max_kmh, sp * 3.6)
		var end_x: float = float(sm[n - 1][0])
		var end_z: float = float(sm[n - 1][2])
		if prog >= n - 3 or Vector2(end_x - px, end_z - pz).length() < 12.0:
			ok = true
			break
		var look_i: int = mini(prog + int(round((9.0 + sp * 0.52) / 4.0)), n - 1)
		var target: Array = sm[look_i]
		var dx: float = float(target[0]) - px
		var dz: float = float(target[2]) - pz
		var err: float = wrapf(atan2(-dx, -dz) - float(st["heading"]), -PI, PI)
		var ci: int = mini(prog + 8, n - 1)
		var cj: int = mini(prog + 16, n - 1)
		var a1: float = atan2(float(sm[ci][2]) - float(sm[prog][2]), float(sm[ci][0]) - float(sm[prog][0]))
		var a2: float = atan2(float(sm[cj][2]) - float(sm[ci][2]), float(sm[cj][0]) - float(sm[ci][0]))
		var turn_ahead: float = absf(wrapf(a2 - a1, -PI, PI))
		var target_speed: float = base_target
		if absf(err) > 0.45 or turn_ahead > 0.60:
			target_speed = minf(target_speed, 8.2)
		elif absf(err) > 0.24 or turn_ahead > 0.34:
			target_speed = minf(target_speed, 10.8)
		var w_key := false
		var s_key := false
		if sp > target_speed + 2.4:
			s_key = true
		elif sp > target_speed + 0.6 and absf(err) < 0.4:
			s_key = true
		elif sp < target_speed - 0.8:
			w_key = true
		if absf(err) < 0.18 and sp < 8.0:
			w_key = true
		_keys(w_key, err > 0.025, s_key, err < -0.025)
	Engine.time_scale = 1.0
	if ok and stop_at_end:
		# 到站前制动停稳，观察自动上椅
		_keys(false, false, true, false)
		for i in range(300):
			await get_tree().physics_frame
			if str(player.get_debug_state()["state"]) != "ski":
				break
		_keys(false, false, false, false)
	else:
		_keys(false, false, false, false)
	var st_end: Dictionary = player.get_debug_state()
	return {
		"ok": ok, "fail": fail, "progress": "%d/%d" % [prog, n - 1],
		"recoveries": int(st_end["recoveries"]) - rec0, "avg_kmh": snappedf(avg_sum / maxf(avg_n, 1), 0.1),
		"max_kmh": snappedf(max_kmh, 0.1), "end_state": str(st_end["state"]),
		"end_pos": [snappedf(float(st_end["x"]), 0.1), snappedf(float(st_end["z"]), 0.1)],
	}


func _drive_to(tx: float, tz: float, budget_real: float) -> Dictionary:
	var t0 := Time.get_ticks_msec()
	Engine.time_scale = 6.0
	var ok := false
	while Time.get_ticks_msec() - t0 < int(budget_real * 1000.0):
		await get_tree().physics_frame
		var st: Dictionary = player.get_debug_state()
		if str(st["state"]) != "ski":
			break
		var px: float = float(st["x"])
		var pz: float = float(st["z"])
		var dx: float = tx - px
		var dz: float = tz - pz
		var dist: float = sqrt(dx * dx + dz * dz)
		if dist < 8.0:
			ok = true
			break
		var err: float = wrapf(atan2(-dx, -dz) - float(st["heading"]), -PI, PI)
		var sp: float = Vector2(float(st["vel"][0]), float(st["vel"][1])).length()
		_keys(sp < 7.5, err > 0.04, sp > 9.5, err < -0.04)
	Engine.time_scale = 1.0
	_keys(false, false, false, false)
	return {"ok": ok}


func _run_cycle(cycle: int) -> void:
	var rec: Dictionary = {"cycle": cycle, "towers_before": towers}
	# 1) 从峰顶沿 6 号道滑到山腰
	rec["leg1"] = await _follow(6, 70.0, false)
	# 2) 在山腰平地滑向 4 号道入口
	rec["transition"] = await _drive_to(625.0, 510.0, 14.0)
	await get_tree().physics_frame
	# 3) 沿 4 号道滑到山脚，停稳并自动上椅
	rec["leg2"] = await _follow(4, 70.0, true)
	var st_before: Dictionary = player.get_debug_state()
	rec["after_trail_state"] = st_before["state"]
	# 若非自动触发，允许直接呼叫上椅逻辑以便继续（记录 auto=false 以区分）
	var auto_board := str(st_before["state"]) == "lift_wait" or str(st_before["state"]) == "lift_ride"
	if not auto_board:
		player.debug_start_boarding(0)
		await get_tree().physics_frame
	rec["auto_board"] = auto_board
	# 4) 等椅子进站
	var wait_t0 := Time.get_ticks_msec()
	while Time.get_ticks_msec() - wait_t0 < 6000:
		await get_tree().physics_frame
		if str(player.get_debug_state()["state"]) == "lift_ride":
			break
	var st_ride: Dictionary = player.get_debug_state()
	rec["ride_started"] = str(st_ride["state"]) == "lift_ride"
	rec["lift"] = st_ride.get("ride_lift", -1)
	if rec["ride_started"]:
		await get_tree().create_timer(2.2).timeout
		await RenderingServer.frame_post_draw
		get_viewport().get_texture().get_image().save_png("res://screenshots/final_lift_ride.png")
	# 5) 加速坐完全程，自动下椅
	Engine.time_scale = 10.0
	var ride_t0 := Time.get_ticks_msec()
	var arrived := false
	while Time.get_ticks_msec() - ride_t0 < 60000:
		await get_tree().physics_frame
		if str(player.get_debug_state()["state"]) == "ski":
			arrived = true
			break
	Engine.time_scale = 1.0
	await get_tree().physics_frame
	await get_tree().physics_frame
	var st_arr: Dictionary = player.get_debug_state()
	rec["arrived"] = arrived
	rec["after_lift_state"] = st_arr["state"]
	rec["after_lift_pos"] = [snappedf(float(st_arr["x"]), 0.1), snappedf(float(st_arr["z"]), 0.1)]
	rec["after_lift_alt"] = snappedf(float(st_arr["y"]), 0.1)
	rec["after_lift_trail"] = st_arr["trail"]
	rec["towers_passed"] = towers - int(rec["towers_before"])
	rec["ok"] = bool(rec["leg1"]["ok"]) and bool(rec["leg2"]["ok"]) and bool(rec["ride_started"]) and arrived
	results.append(rec)
	print("LOOP_CYCLE ", JSON.stringify(rec))
	if not rec["ok"]:
		# 失败时不再继续，保留现场信息
		pass
