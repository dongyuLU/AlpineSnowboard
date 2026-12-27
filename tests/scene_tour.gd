extends Node

var main
var stops := [
	["hub", 690.0, 532.0, 2.10],
	["main_base", 135.0, 1262.0, 3.14159],
	["village", 270.0, 1500.0, 3.14159],
	["wald_trail", 646.0, 525.0, 2.10],
	["adler_top", 525.0, -454.0, 3.14159],
	["gratblick", -940.0, -130.0, -2.61],
	["sonnenwiese", 62.0, 978.0, -1.78],
	["hochgrat", 555.0, -100.0, -2.65],
]


func _ready() -> void:
	main = load("res://src/main.tscn").instantiate()
	add_child(main)
	await get_tree().create_timer(1.0).timeout
	main.player.debug_input_enabled = true
	await get_tree().create_timer(5.2).timeout
	for s in stops:
		main.player.debug_teleport(s[1], s[2], s[3])
		# 看向下坡方向时给一点点初速度，便于镜头对正
		await get_tree().create_timer(0.85).timeout
		await RenderingServer.frame_post_draw
		var img: Image = get_viewport().get_texture().get_image()
		img.save_png("res://screenshots/tour_%s.png" % s[0])
		print("TOUR ", s[0], " ", JSON.stringify(main.player.get_debug_state()))
	get_tree().quit()
