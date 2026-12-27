extends Node
## 自动驾驶滑雪测试：沿每条雪道中心线，仅用 W/A/S/D 输入实际滑完全程。
## 验证 12 条雪道可滑行、物理转向/速度控制、碰撞/卡死自动恢复、HUD 雪道识别。

var main
var player
var world
var results: Array = []
var selected: Array = []
var timeout_real := 75.0
var recover_counts: Array = []


func _ready() -> void:
	for a in OS.get_cmdline_user_args():
		if a.begins_with("--trails="):
			for tok in a.substr(9).split(","):
				if tok.is_valid_int():
					selected.append(int(tok))
	if selected.is_empty():
		for i in range(1, 13):
			selected.append(i)
	main = load("res://src/main.tscn").instantiate()
	add_child(main)
	await get_tree().create_timer(1.0).timeout
	player = main.player
	world = main.world
	player.debug_input_enabled = true
	await get_tree().create_timer(4.8).timeout
	var total_t0 := Time.get_ticks_msec()
	for num in selected:
		await _run_trail(num)
	print("TRAIL_RESULTS ", JSON.stringify(results))
	print("TRAIL_TEST_DONE ", results.size(), " passed=", results.filter(func(r): return bool(r.get("ok", false))).size(), " elapsed=", snappedf((Time.get_ticks_msec() - total_t0) / 1000.0, 0.1))
	get_tree().quit()


func _set_keys(w: bool, a: bool, s: bool, d: bool) -> void:
	player.debug_input["W"] = w
	player.debug_input["A"] = a
	player.debug_input["S"] = s
	player.debug_input["D"] = d


func _run_trail(num: int) -> void:
	var t: Dictionary = world.get_trail(num)
	var sm: Array = t["samples"]
	var n: int = sm.size()
	if n < 3:
		return
	var p0: Array = sm[0]
	var p1: Array = sm[1]
	var tx0: float = float(p1[0]) - float(p0[0])
	var tz0: float = float(p1[2]) - float(p0[2])
	var tl0: float = sqrt(tx0 * tx0 + tz0 * tz0)
	tx0 /= tl0
	tz0 /= tl0
	var start_yaw: float = atan2(-tx0, -tz0)
	player.debug_teleport(float(p0[0]), float(p0[2]), start_yaw, Vector2(tx0, tz0) * 4.0)
	_set_keys(false, false, false, false)
	await get_tree().physics_frame
	await get_tree().physics_frame

	var key: String = str(t["key"])
	var base_target := 14.0
	if key == "red":
		base_target = 15.5
	elif key == "black":
		base_target = 11.8
	if num == 1 or num == 3:
		base_target = 14.0
	var prog := 0
	var t0 := Time.get_ticks_msec()
	var rec0: int = int(player.get_debug_state()["recoveries"])
	var sim_t0 := Time.get_ticks_msec()
	var max_speed := 0.0
	var sum_speed := 0.0
	var ticks := 0
	var trail_ids := {}
	var end_i := n - 1
	var end_x := float(sm[end_i][0])
	var end_z := float(sm[end_i][2])
	var ok := false
	var fail := ""
	var last_state := "ski"
	Engine.time_scale = 8.0
	while Time.get_ticks_msec() - t0 < int(timeout_real * 1000.0):
		await get_tree().physics_frame
		var st: Dictionary = player.get_debug_state()
		last_state = str(st["state"])
		if last_state != "ski":
			# 缆车状态在雪道测试中不应出现；恢复状态继续等待
			if last_state == "recover":
				_set_keys(false, false, false, false)
				continue
			fail = "unexpected_state:" + last_state
			break
		var px: float = float(st["x"])
		var pz: float = float(st["z"])
		# 局部搜索最近采样点
		var best_i := prog
		var best_d := 1e18
		for i in range(prog, mini(prog + 16, n)):
			var dx: float = float(sm[i][0]) - px
			var dz: float = float(sm[i][2]) - pz
			var d2: float = dx * dx + dz * dz
			if d2 < best_d:
				best_d = d2
				best_i = i
		prog = maxi(prog, best_i)
		var sp: float = Vector2(float(st["vel"][0]), float(st["vel"][1])).length()
		max_speed = maxf(max_speed, sp * 3.6)
		sum_speed += sp * 3.6
		ticks += 1
		var al: int = int(st["trail"])
		trail_ids[al] = int(trail_ids.get(al, 0)) + 1
		if prog >= n - 4:
			ok = true
			break
		var d_end := Vector2(end_x - px, end_z - pz).length()
		if d_end < 14.0:
			ok = true
			break
		# 目标点：随速度增加前视距离
		var look_m: float = 9.0 + sp * 0.52
		var look_i: int = mini(prog + int(round(look_m / 4.0)), n - 1)
		var target: Array = sm[look_i]
		var dx2: float = float(target[0]) - px
		var dz2: float = float(target[2]) - pz
		var desired_yaw: float = atan2(-dx2, -dz2)
		var err: float = wrapf(desired_yaw - float(st["heading"]), -PI, PI)
		# 前方弯道曲率
		var ci: int = mini(prog + 8, n - 1)
		var cj: int = mini(prog + 16, n - 1)
		var bi: int = maxi(prog - 2, 0)
		var a1: float = atan2(float(sm[ci][2]) - float(sm[prog][2]), float(sm[ci][0]) - float(sm[prog][0]))
		var a2: float = atan2(float(sm[cj][2]) - float(sm[ci][2]), float(sm[cj][0]) - float(sm[ci][0]))
		var turn_ahead: float = absf(wrapf(a2 - a1, -PI, PI))
		var target_speed: float = base_target
		if absf(err) > 0.45 or turn_ahead > 0.62:
			target_speed = minf(target_speed, 8.2)
		elif absf(err) > 0.24 or turn_ahead > 0.34:
			target_speed = minf(target_speed, 10.8)
		# 直道可以稍快（红/蓝）
		if absf(err) < 0.10 and turn_ahead < 0.16 and sp < base_target + 1.5:
			target_speed = base_target + 1.8
		var a_key := err > 0.025
		var d_key := err < -0.025
		var w_key := false
		var s_key := false
		if sp > target_speed + 2.4:
			s_key = true
		elif sp > target_speed + 0.6 and absf(err) < 0.4:
			s_key = true
		elif sp < target_speed - 0.8:
			w_key = true
		if absf(err) < 0.02 and sp < target_speed:
			w_key = true
		# 急弯中若已明显对准，轻给 W 保持抓地/加速恢复
		if absf(err) < 0.18 and sp < 8.0:
			w_key = true
		_set_keys(w_key, a_key, s_key, d_key)
	Engine.time_scale = 1.0
	_set_keys(false, false, false, false)
	await get_tree().physics_frame
	var st_end: Dictionary = player.get_debug_state()
	var rec_total: int = int(st_end["recoveries"]) - rec0
	var elapsed := (Time.get_ticks_msec() - sim_t0) / 1000.0
	if not ok and fail == "":
		fail = "timeout_or_stuck"
	var res := {
		"number": num, "name": t["name"], "key": key, "ok": ok, "fail": fail,
		"progress": "%d/%d" % [prog, n - 1], "elapsed_real": snappedf(elapsed, 0.1),
		"avg_kmh": snappedf(sum_speed / maxf(ticks, 1), 0.1), "max_kmh": snappedf(max_speed, 0.1),
		"recoveries": rec_total, "trails_seen": trail_ids, "state": last_state,
		"end_pos": [snappedf(float(st_end["x"]), 0.1), snappedf(float(st_end["z"]), 0.1)],
	}
	results.append(res)
	print("TRAIL ", JSON.stringify(res))


func _shot(name: String) -> void:
	await RenderingServer.frame_post_draw
	get_viewport().get_texture().get_image().save_png("res://screenshots/%s.png" % name)
