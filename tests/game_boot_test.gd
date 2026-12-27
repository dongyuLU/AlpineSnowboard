extends Node

var main
var out_path := "res://screenshots/game_boot.png"


func _ready() -> void:
	var scene: PackedScene = load("res://src/main.tscn")
	main = scene.instantiate()
	add_child(main)
	print("BOOT_TEST: main added")
	for i in range(8):
		await get_tree().process_frame
	await get_tree().create_timer(5.6).timeout
	await RenderingServer.frame_post_draw
	var img: Image = get_viewport().get_texture().get_image()
	img.save_png(out_path)
	print("BOOT_TEST: screenshot saved ", out_path)
	print("BOOT_SUMMARY: ", JSON.stringify(main.debug_summary()))
	print("BOOT_HUD: ", JSON.stringify(main.debug_hud()))
	get_tree().quit()
