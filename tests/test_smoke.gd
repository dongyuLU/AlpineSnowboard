extends Node

var main
var results: Array = []


func _ready() -> void:
	var scene: PackedScene = load("res://src/main.tscn")
	main = scene.instantiate()
	add_child(main)
	await _wait(1.0)
	main.player.debug_input_enabled = true
	await _wait(5.4)
	await _shot("game_start")
	_record("start")

	# W accelerate down trail 6
	main.player.debug_input["W"] = true
	await _wait(2.4)
	_record("after_W_2.4")
	await _shot("game_ski")

	# left carve while W
	main.player.debug_input["A"] = true
	await _wait(1.3)
	_record("after_WA")
	await _shot("game_carve")
	main.player.debug_input["A"] = false

	# brake S
	main.player.debug_input["W"] = false
	main.player.debug_input["S"] = true
	await _wait(3.0)
	_record("after_S_3.0")
	main.player.debug_input["S"] = false
	await _wait(0.8)
	_record("stopped_hold")
	await _shot("game_stop")

	# restart with W
	main.player.debug_input["W"] = true
	await _wait(1.2)
	_record("restart_W")
	main.player.debug_input["W"] = false
	print("SMOKE_STATES ", JSON.stringify(results))
	get_tree().quit()


func _wait(sec: float) -> void:
	await get_tree().create_timer(sec).timeout


func _record(tag: String) -> void:
	var d: Dictionary = main.player.get_debug_state()
	d["tag"] = tag
	results.append(d)
	print("STATE %s %s" % [tag, JSON.stringify(d)])


func _shot(name: String) -> void:
	await RenderingServer.frame_post_draw
	var img: Image = get_viewport().get_texture().get_image()
	img.save_png("res://screenshots/%s.png" % name)
	print("SHOT ", name)
