extends Node

var main


func _ready() -> void:
	main = load("res://src/main.tscn").instantiate()
	add_child(main)
	await get_tree().create_timer(1.0).timeout
	main.player.debug_input_enabled = true
	await get_tree().create_timer(5.0).timeout
	# 放在 5 号红道中段（较宽），以 11m/s 初速进入左压刃
	main.player.debug_teleport(555.0, -100.0, -2.65, Vector2(-0.42, 0.91) * 11.0)
	main.player.debug_input["W"] = true
	main.player.debug_input["A"] = true
	await get_tree().create_timer(2.0).timeout
	await RenderingServer.frame_post_draw
	get_viewport().get_texture().get_image().save_png("res://screenshots/fx_carve.png")
	print("FX_CARVE ", JSON.stringify(main.player.get_debug_state()))
	print("FX_TRACK ", JSON.stringify(main.player.tracks.debug_state()))
	print("FX_SPRAY ", main.player.spray.emitting, " ratio=", main.player.spray.amount_ratio, " amount=", main.player.spray.amount, " visible=", main.player.spray.visible, " emitting=", main.player.spray.emitting)
	# 刹车
	main.player.debug_input["W"] = false
	main.player.debug_input["A"] = false
	main.player.debug_input["S"] = true
	await get_tree().create_timer(1.1).timeout
	await RenderingServer.frame_post_draw
	get_viewport().get_texture().get_image().save_png("res://screenshots/fx_brake.png")
	print("FX_BRAKE ", JSON.stringify(main.player.get_debug_state()))
	print("FX_TRACK2 ", JSON.stringify(main.player.tracks.debug_state()))
	print("FX_SPRAY2 ", main.player.spray.emitting, " ratio=", main.player.spray.amount_ratio)
	await get_tree().create_timer(0.6).timeout
	main.player.debug_input["S"] = false
	await get_tree().create_timer(1.0).timeout
	await RenderingServer.frame_post_draw
	get_viewport().get_texture().get_image().save_png("res://screenshots/fx_after.png")
	main.player.spawn_at_summit(false)
	get_tree().quit()
