extends Node
## 集成健壮性测试：暂停/继续/返回山顶、画质与音量、音频加载、碰撞与自动恢复、边界。

var main
var player
var world
var audio
var hits: Array = []
var rec_starts: Array = []
var rec_dones: Array = []
var checks: Array = []


func _ready() -> void:
	main = load("res://src/main.tscn").instantiate()
	add_child(main)
	await get_tree().create_timer(1.0).timeout
	player = main.player
	world = main.world
	audio = main.audio
	player.debug_input_enabled = true
	world.lift_system.tower_passed.connect(func(_li): pass)
	player.obstacle_hit.connect(func(kind, spd): hits.append([kind, spd]))
	player.recovery_started.connect(func(reason): rec_starts.append(reason))
	player.recovered.connect(func(reason): rec_dones.append(reason))
	await get_tree().create_timer(5.2).timeout

	# 1) 场景与资源
	var summary: Dictionary = main.debug_summary()
	_check("trails_12", world.trails.size() == 12, str(world.trails.size()))
	_check("lifts_3", world.lifts_data.size() == 3, str(world.lifts_data.size()))
	_check("trees_16500", int(summary["forest"].get("trees", 0)) == 16500, str(summary["forest"].get("trees", 0)))
	_check("rocks_gt_300", int(summary["forest"].get("rocks", 0)) > 300, str(summary["forest"].get("rocks", 0)))
	_check("chunks_64", int(summary["terrain"].get("chunks", 0)) == 64, str(summary["terrain"].get("chunks", 0)))
	_check("signposts_ge_12", world.signs_data.size() >= 12, str(world.signs_data.size()))
	_check("arches_3", world.arches_data.size() == 3, str(world.arches_data.size()))
	_check("landmarks_gt_20", world.landmarks_data.size() > 20, str(world.landmarks_data.size()))
	_check("nets_nonempty", world.nets_data.size() >= 5, str(world.nets_data.size()))
	var ad: Dictionary = audio.get_debug_state()
	print("AUDIO_DEBUG ", JSON.stringify(ad))
	_check("audio_loaded_22", int(ad.get("loaded", 0)) == 22, "loaded=%s expected=%s" % [ad.get("loaded", 0), ad.get("expected", 0)])
	_check("audio_missing_0", (ad.get("missing", []) as Array).size() == 0 and (ad.get("failed", []) as Array).size() == 0, str(ad.get("missing", [])))

	# 2) 暂停 / 继续
	main.debug_pause(true)
	await get_tree().create_timer(0.7).timeout
	_check("paused_tree", get_tree().paused, str(get_tree().paused))
	_check("paused_main", main.paused, str(main.paused))
	_check("pause_ui", main.ui._pause_layer.visible, str(main.ui._pause_layer.visible))
	await RenderingServer.frame_post_draw
	get_viewport().get_texture().get_image().save_png("res://screenshots/final_pause.png")
	main.ui.resume_requested.emit()
	await get_tree().create_timer(0.7).timeout
	_check("resumed_tree", not get_tree().paused, str(get_tree().paused))
	_check("resumed_ui_hidden", not main.ui._pause_layer.visible, str(main.ui._pause_layer.visible))

	# 3) 音量 / 画质
	main.ui.volume_changed.emit(0.35)
	await get_tree().physics_frame
	_check("volume_035", absf(float(main.volume) - 0.35) < 0.02 and absf(float(audio.get_volume()) - 0.35) < 0.02, "main=%s audio=%s" % [main.volume, audio.get_volume()])
	main.ui.volume_changed.emit(0.8)
	for q in [0, 1, 2, 3]:
		main.ui.quality_changed.emit(q)
		await get_tree().create_timer(0.5).timeout
		_check("quality_%d" % q, int(main.quality) == q and int(world.quality) == q and int(main.ui.get_quality()) == q, "main=%s world=%s ui=%s" % [main.quality, world.quality, main.ui.get_quality()])
	main.ui.quality_changed.emit(2)
	await get_tree().create_timer(0.6).timeout

	# 4) 返回山顶（暂停菜单信号路径）
	main.player.debug_teleport(300.0, 1100.0, PI)
	await get_tree().physics_frame
	main.debug_pause(true)
	await get_tree().create_timer(0.3).timeout
	main.ui.restart_requested.emit()
	await get_tree().create_timer(0.6).timeout
	var st0: Dictionary = player.get_debug_state()
	_check("restart_resumed", not get_tree().paused and not main.paused, "paused=%s/%s" % [get_tree().paused, main.paused])
	_check("restart_at_summit", absf(float(st0["x"]) - Snowboarder.START_X) < 2.0 and absf(float(st0["z"]) - Snowboarder.START_Z) < 2.0 and str(st0["state"]) == "ski", JSON.stringify(st0))

	# 5) 防护网碰撞 → 自动恢复
	var rec0: int = int(player.get_debug_state()["recoveries"])
	var target_net: Dictionary = {}
	for n in world.nets_data:
		if int(n.get("trail", 0)) == 10:
			target_net = n
			break
	if target_net.is_empty():
		target_net = world.nets_data[0]
	var pts: Array = target_net["points"]
	var np: Array = pts[mini(8, pts.size() - 2)]
	var trail_num: int = int(target_net.get("trail", 10))
	var tr: Dictionary = world.get_trail(trail_num)
	var sm: Array = tr["samples"]
	# 找最近雪道中心点
	var ci := 0
	var bd := 1e18
	for i in range(sm.size()):
		var dx0: float = float(sm[i][0]) - float(np[0])
		var dz0: float = float(sm[i][2]) - float(np[1])
		if dx0 * dx0 + dz0 * dz0 < bd:
			bd = dx0 * dx0 + dz0 * dz0
			ci = i
	var cx: float = float(sm[ci][0])
	var cz: float = float(sm[ci][2])
	var nvx: float = float(np[0]) - cx
	var nvz: float = float(np[1]) - cz
	var nl: float = sqrt(nvx * nvx + nvz * nvz)
	nvx /= nl
	nvz /= nl
	var sx: float = cx + nvx * 1.0
	var sz: float = cz + nvz * 1.0
	var yaw_n: float = atan2(-nvx, -nvz)
	player.debug_teleport(sx, sz, yaw_n, Vector2(nvx, nvz) * 9.0)
	player.debug_input["W"] = true
	await get_tree().create_timer(2.8).timeout
	player.debug_input["W"] = false
	var st_net: Dictionary = player.get_debug_state()
	_check("net_hit_and_recovered", int(st_net["recoveries"]) > rec0 and ("net" in rec_starts), "rec=%d events=%s reasons=%s state=%s" % [int(st_net["recoveries"]), JSON.stringify(hits), JSON.stringify(rec_starts), str(st_net["state"])])
	_check("after_recover_ski", str(st_net["state"]) == "ski", str(st_net["state"]))

	# 6) 树木碰撞 → 自动恢复（选择靠近雪道的树）
	hits.clear(); rec_starts.clear(); rec_dones.clear()
	var rec1: int = int(player.get_debug_state()["recoveries"])
	var chosen_tree: Dictionary = {}
	var chosen_trail: Dictionary = {}
	var chosen_i := 0
	for tr2 in world.trails:
		var sm2: Array = tr2["samples"]
		for k in range(0, sm2.size(), 12):
			var tp: Array = sm2[k]
			for tree in world.vegetation.get("trees", []):
				var dx: float = float(tree["x"]) - float(tp[0])
				var dz: float = float(tree["z"]) - float(tp[2])
				var dist: float = sqrt(dx * dx + dz * dz)
				if dist > float(tr2["width"]) * 0.5 + 3.5 and dist < float(tr2["width"]) * 0.5 + 10.0 and int(tree["variant"]) != 3:
					chosen_tree = tree
					chosen_trail = tr2
					chosen_i = k
					break
			if not chosen_tree.is_empty():
				break
		if not chosen_tree.is_empty():
			break
	if not chosen_tree.is_empty():
		var tsm: Array = chosen_trail["samples"]
		var bp: Array = tsm[chosen_i]
		var tx: float = float(chosen_tree["x"])
		var tz: float = float(chosen_tree["z"])
		var dvx: float = tx - float(bp[0])
		var dvz: float = tz - float(bp[2])
		var dl: float = sqrt(dvx * dvx + dvz * dvz)
		dvx /= dl
		dvz /= dl
		# 从树前 3.2m 处朝树干直线撞去
		var startx: float = tx - dvx * 3.2
		var startz: float = tz - dvz * 3.2
		player.debug_teleport(startx, startz, atan2(-dvx, -dvz), Vector2(dvx, dvz) * 7.5)
		player.debug_input["W"] = true
		await get_tree().create_timer(2.4).timeout
		player.debug_input["W"] = false
		var st_tree: Dictionary = player.get_debug_state()
		_check("tree_event", "tree" in rec_starts or "tree" in hits, "rec_starts=%s hits=%s" % [JSON.stringify(rec_starts), JSON.stringify(hits)])
		_check("tree_recovered", int(st_tree["recoveries"]) > rec1 and str(st_tree["state"]) == "ski", JSON.stringify(st_tree))
	else:
		_check("tree_found", false, "no trailside tree found")

	# 7) 卡死检测：从雪道朝陡坡上方持续按 W → 自动返回雪道
	var rec2: int = int(player.get_debug_state()["recoveries"])
	rec_starts.clear(); rec_dones.clear()
	# 用 9 号道 15.5° 坡段朝上坡持续按 W：蹬雪推力与重力+摩擦接近平衡，速度长时间低于 0.65m/s → 触发卡死恢复
	var steep: Dictionary = world.get_trail(9)
	var ssm: Array = steep["samples"]
	var sp_i: int = 30
	var spp: Array = ssm[sp_i]
	var sq: Array = ssm[sp_i + 2]
	var utx: float = float(sq[0]) - float(spp[0])
	var utz: float = float(sq[2]) - float(spp[2])
	var ul: float = sqrt(utx * utx + utz * utz)
	utx /= ul; utz /= ul
	# 面向来路（上坡）：fwd = -tangent → heading = atan2(utx, utz)
	player.debug_teleport(float(spp[0]), float(spp[2]), atan2(utx, utz), Vector2.ZERO)
	player.debug_input["W"] = true
	await get_tree().create_timer(6.0).timeout
	player.debug_input["W"] = false
	# 等待 0.66s 的失衡恢复动画完成并回到雪道
	await get_tree().create_timer(1.2).timeout
	var st_stuck: Dictionary = player.get_debug_state()
	_check("stuck_recovered", int(st_stuck["recoveries"]) > rec2, "rec=%d reasons=%s state=%s pos=(%.1f,%.1f) spd=%.1f" % [int(st_stuck["recoveries"]), JSON.stringify(rec_starts), str(st_stuck["state"]), float(st_stuck["x"]), float(st_stuck["z"]), float(st_stuck["speed_kmh"])])

	# 8) 边界自动恢复
	var rec3: int = int(player.get_debug_state()["recoveries"])
	rec_starts.clear()
	player.debug_teleport(1962.0, 1100.0, -PI * 0.5, Vector2(10.0, 0.0))
	player.debug_input["W"] = true
	await get_tree().create_timer(3.4).timeout
	player.debug_input["W"] = false
	var st_b: Dictionary = player.get_debug_state()
	_check("bounds_recovered", int(st_b["recoveries"]) > rec3 and absf(float(st_b["x"])) < 1970.0, "rec=%d state=%s pos=%s,%s" % [int(st_b["recoveries"]), str(st_b["state"]), str(st_b["x"]), str(st_b["z"])])

	# 9) 再次返回山顶后无输入静止保持
	player.spawn_at_summit(true)
	await get_tree().create_timer(1.0).timeout
	var st_final: Dictionary = player.get_debug_state()
	_check("idle_hold", str(st_final["state"]) == "ski" and bool(st_final["stopped_hold"]), JSON.stringify(st_final))
	print("ROBUSTNESS ", JSON.stringify(checks))
	var passed := 0
	for c in checks:
		if bool(c["ok"]):
			passed += 1
	print("ROBUSTNESS_DONE passed=%d/%d" % [passed, checks.size()])
	get_tree().quit()


func _check(name: String, ok: bool, detail: String = "") -> void:
	checks.append({"name": name, "ok": ok, "detail": detail})
	print("CHECK ", "PASS" if ok else "FAIL", " ", name, " ", detail)
