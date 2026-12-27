extends Node3D

var world: AlpineWorld
var cam: Camera3D
var shots := [
	[Vector3(-86, 0, -744), Vector3(25, 0, -645), 68.0, "summit_trail", "ground"],
	[Vector3(-108, 0, -758), Vector3(400, 0, 800), 62.0, "summit_vista", "horizon"],
	[Vector3(140, 0, 1280), Vector3(-100, 0, -800), 66.0, "base"],
	[Vector3(715, 0, 535), Vector3(520, 0, -400), 66.0, "hub"],
	[Vector3(895, 0, 1285), Vector3(780, 0, 480), 68.0, "wald_trail", "ground"],
]


func _ready() -> void:
	var t0 := Time.get_ticks_msec()
	world = AlpineWorld.new()
	world.name = "World"
	add_child(world)
	cam = Camera3D.new()
	cam.fov = 68.0
	cam.near = 0.15
	cam.far = 11000.0
	add_child(cam)
	cam.current = true
	print("PREVIEW_BUILD_MS ", Time.get_ticks_msec() - t0)
	await get_tree().process_frame
	for s in shots:
		var p: Vector3 = s[0]
		var target: Vector3 = s[1]
		p.y = world.get_height(p.x, p.z) + 3.2
		if s.size() > 4 and s[4] == "horizon":
			target.y = p.y - 55.0
		else:
			target.y = world.get_height(target.x, target.z) + 1.5
		cam.global_position = p
		cam.look_at(target, Vector3.UP)
		cam.fov = s[2]
		world.terrain.prebuild_near(p)
		await get_tree().process_frame
		await get_tree().process_frame
		await RenderingServer.frame_post_draw
		var img := get_viewport().get_texture().get_image()
		img.save_png("res://screenshots/terrain_%s.png" % s[3])
		print("SAVED ", s[3])
	await get_tree().process_frame
	print("PREVIEW_DONE")
	get_tree().quit()
