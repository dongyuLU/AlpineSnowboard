extends Node
## 画质档位 + 性能采样。建议：--resolution 1920x1080

var main
var player
var world
var frames := 0
var results: Array = []


func _process(_delta: float) -> void:
	frames += 1


func _ready() -> void:
	main = load("res://src/main.tscn").instantiate()
	add_child(main)
	await get_tree().create_timer(1.0).timeout
	player = main.player
	world = main.world
	player.debug_input_enabled = true
	await get_tree().create_timer(5.2).timeout
	# 尝试真正设置到 1920×1080（部分桌面逻辑分辨率不足时会被系统/引擎限制，如实记录）
	if not DisplayServer.window_get_mode() == DisplayServer.WINDOW_MODE_FULLSCREEN:
		get_window().size = Vector2i(1920, 1080)
		await get_tree().process_frame
		await get_tree().create_timer(0.4).timeout
	var res := get_viewport().get_visible_rect().size
	print("PERF resolution=", res, " window=", DisplayServer.window_get_size(), " screen=", DisplayServer.screen_get_size(), " mode=", DisplayServer.window_get_mode(), " adapter=", RenderingServer.get_video_adapter_name())
	for q in [0, 1, 2, 3]:
		main.debug_quality(q)
		await get_tree().create_timer(1.2).timeout
		# 视点 A：山腰（森林 + 餐厅 + 雪道）
		player.debug_teleport(690.0, 532.0, 2.10)
		await get_tree().create_timer(1.6).timeout
		var fps_hub := await _measure(3.0)
		await RenderingServer.frame_post_draw
		get_viewport().get_texture().get_image().save_png("res://screenshots/final_quality_%d_hub.png" % q)
		# 视点 B：林间雪道（密集针叶林）
		player.debug_teleport(560.0, 650.0, 2.10)
		await get_tree().create_timer(1.4).timeout
		var fps_forest := await _measure(3.0)
		# 视点 C：峰顶（远景/岩石地形）
		player.debug_teleport(-61.0, -756.0, -2.33)
		await get_tree().create_timer(1.4).timeout
		var fps_summit := await _measure(2.5)
		var st: Dictionary = main.debug_summary()
		var rec := {
			"quality": q, "label": ["低", "中", "高", "极高"][q],
			"fps_hub": snappedf(fps_hub, 0.1), "fps_forest": snappedf(fps_forest, 0.1), "fps_summit": snappedf(fps_summit, 0.1),
			"msaa": get_viewport().msaa_3d, "scale": get_viewport().scaling_3d_scale,
			"shadow_dist": world.sun.directional_shadow_max_distance,
			"lod4_requests": int(st["terrain"].get("lod4_built", 0)),
		}
		results.append(rec)
		print("PERF ", JSON.stringify(rec))
	main.debug_quality(2)
	await get_tree().create_timer(0.5).timeout
	print("PERF_RESULTS ", JSON.stringify(results))
	get_tree().quit()


func _measure(sec: float) -> float:
	frames = 0
	var t0 := Time.get_ticks_usec()
	await get_tree().create_timer(sec).timeout
	var dt := float(Time.get_ticks_usec() - t0) / 1000000.0
	return float(frames) / maxf(dt, 0.001)
