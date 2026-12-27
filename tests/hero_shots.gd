extends Node
## 最终展示截图（真实运行画面，非合成）。1600×900 默认窗口、高画质。

var main
var player
var world


func _ready() -> void:
	main = load("res://src/main.tscn").instantiate()
	add_child(main)
	await get_tree().create_timer(1.0).timeout
	player = main.player
	world = main.world
	player.debug_input_enabled = true
	# 介绍标题卡（世界约 4s 就绪后显示）
	await get_tree().create_timer(3.85).timeout
	await _shot("final_intro")
	await get_tree().create_timer(1.7).timeout
	print("HERO summit ", _brief())
	await _shot("final_summit")

	# 高山高速道压刃（含雪痕/雪粉/树影）
	player.debug_teleport(555.0, -100.0, -2.65, Vector2(-0.42, 0.91) * 11.0)
	player.debug_input["W"] = true
	player.debug_input["A"] = true
	await get_tree().create_timer(1.95).timeout
	await _shot("final_carve")
	print("HERO carve ", _brief())
	player.debug_input["W"] = false
	player.debug_input["A"] = false

	# 林间雪道：8 号冷杉秘径中段（冷杉密林段）
	var t2: Dictionary = world.get_trail(8)
	var sm2: Array = t2["samples"]
	var i2: int = int(sm2.size() * 0.47)
	var p2: Array = sm2[i2]
	var q2: Array = sm2[i2 + 2]
	var yaw2: float = atan2(-(float(q2[0]) - float(p2[0])), -(float(q2[2]) - float(p2[2])))
	player.debug_teleport(float(p2[0]), float(p2[2]), yaw2, Vector2(float(q2[0]) - float(p2[0]), float(q2[2]) - float(p2[2])).normalized() * 7.0)
	player.debug_input["W"] = true
	await get_tree().create_timer(1.7).timeout
	await _shot("final_forest")
	print("HERO forest ", _brief())
	player.debug_input["W"] = false

	# 山腰枢纽：从 4 号道下段接近阿德勒霍斯特
	var t4: Dictionary = world.get_trail(4)
	var sm4: Array = t4["samples"]
	var i4: int = maxi(0, sm4.size() - 40)
	var p4: Array = sm4[i4]
	var q4: Array = sm4[i4 + 2]
	var yaw4: float = atan2(-(float(q4[0]) - float(p4[0])), -(float(q4[2]) - float(p4[2])))
	player.debug_teleport(float(p4[0]), float(p4[2]), yaw4)
	await get_tree().create_timer(2.6).timeout
	await _shot("hero_hub_arrive")
	print("HERO hub_arrive ", _brief())
	# 山腰餐厅/缆车方向
	player.debug_teleport(696.0, 522.0, 1.158)
	await get_tree().create_timer(2.4).timeout
	await _shot("hero_hub_look")
	print("HERO hub_look ", _brief())

	# 山脚：沿 4 号道看向主缆车站与村庄
	var i4b: int = maxi(0, sm4.size() - 34)
	var p4b: Array = sm4[i4b]
	var q4b: Array = sm4[i4b + 2]
	var yaw4b: float = atan2(-(float(q4b[0]) - float(p4b[0])), -(float(q4b[2]) - float(p4b[2])))
	player.debug_teleport(float(p4b[0]), float(p4b[2]), yaw4b)
	await get_tree().create_timer(2.6).timeout
	await _shot("final_base")
	print("HERO base ", _brief())
	# 村庄
	player.debug_teleport(292.0, 1544.0, PI + 0.08)
	await get_tree().create_timer(2.4).timeout
	await _shot("hero_village")
	print("HERO village ", _brief())

	# 主缆车半程观景
	player.debug_teleport(139.82, 1305.95, 0.111)
	await get_tree().create_timer(0.4).timeout
	var wait_t := 0
	while str(player.get_debug_state()["state"]) != "lift_ride" and wait_t < 600:
		await get_tree().physics_frame
		wait_t += 1
	Engine.time_scale = 8.0
	for _fi in range(230):
		await get_tree().physics_frame
	Engine.time_scale = 1.0
	await get_tree().create_timer(1.5).timeout
	await _shot("final_lift_ride")
	print("HERO lift ", _brief())
	# 缆车上暂停
	main.debug_pause(true)
	await get_tree().create_timer(1.2).timeout
	await _shot("final_pause")
	print("HERO pause done")
	get_tree().quit()


func _brief() -> String:
	var s: Dictionary = player.get_debug_state()
	return "state=%s trail=%s x=%.1f z=%.1f y=%.1f heading=%.2f on_trail=%s" % [s["state"], s["trail"], s["x"], s["z"], s["y"], s["heading"], s["on_trail"]]


func _shot(name: String) -> void:
	await RenderingServer.frame_post_draw
	get_viewport().get_texture().get_image().save_png("res://screenshots/%s.png" % name)
