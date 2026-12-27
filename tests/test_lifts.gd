extends Node

var main
var tower_events := 0
var completed: Array = []


func _ready() -> void:
	main = load("res://src/main.tscn").instantiate()
	add_child(main)
	await get_tree().create_timer(1.0).timeout
	main.player.debug_input_enabled = true
	main.world.lift_system.tower_passed.connect(_on_tower)
	await get_tree().create_timer(5.0).timeout
	for li in range(3):
		await _test_lift(li)
	print("LIFT_TEST_RESULTS ", JSON.stringify(completed))
	print("LIFT_TOWER_EVENTS ", tower_events)
	get_tree().quit()


func _on_tower(li: int) -> void:
	tower_events += 1


func _test_lift(li: int) -> void:
	var lf: Dictionary = main.world.lift_system.get_lift(li)
	var zone: Dictionary = lf["load_zone"]
	var p0: Array = lf["p0"]
	var p1: Array = lf["p1"]
	var upx: float = float(p1[0]) - float(p0[0])
	var upz: float = float(p1[2]) - float(p0[2])
	var yaw: float = atan2(-upx, -upz)
	print("--- LIFT ", li, " ", lf["en"], " zone=", zone["x"], ",", zone["z"], " ---")
	main.player.debug_teleport(float(zone["x"]), float(zone["z"]), yaw)
	await get_tree().create_timer(0.5).timeout
	var s1: Dictionary = main.player.get_debug_state()
	print("after_teleport ", JSON.stringify(s1))
	await get_tree().create_timer(2.6).timeout
	var s2: Dictionary = main.player.get_debug_state()
	print("after_wait ", JSON.stringify(s2))
	if s2["state"] == "lift_ride":
		await RenderingServer.frame_post_draw
		get_viewport().get_texture().get_image().save_png("res://screenshots/lift_%d_ride.png" % li)
		print("SHOT lift_%d_ride" % li)
		# 加速乘坐
		Engine.time_scale = 12.0
		var t0 := Time.get_ticks_msec()
		var finished := false
		while Time.get_ticks_msec() - t0 < 55000:
			await get_tree().create_timer(0.25).timeout
			var st: Dictionary = main.player.get_debug_state()
			if st["state"] == "ski":
				finished = true
				break
		Engine.time_scale = 1.0
		await get_tree().create_timer(0.5).timeout
		await RenderingServer.frame_post_draw
		get_viewport().get_texture().get_image().save_png("res://screenshots/lift_%d_unload.png" % li)
		var s3: Dictionary = main.player.get_debug_state()
		print("after_ride finished=", finished, " ", JSON.stringify(s3))
		completed.append({"lift": lf["en"], "state_before": s1["state"], "ride": s2["state"], "finished": finished, "after": s3})
	else:
		print("LIFT_FAILED state=", s2["state"])
		completed.append({"lift": lf["en"], "state_before": s1["state"], "ride": s2["state"], "finished": false})
		main.player.spawn_at_summit(false)
		await get_tree().create_timer(0.5).timeout


func _shot(name: String) -> void:
	await RenderingServer.frame_post_draw
	get_viewport().get_texture().get_image().save_png("res://screenshots/%s.png" % name)
