extends Node3D
## Alpine Snowboard — 《晶峰雪场》主控制器。
## 负责串联世界、单板角色、摄像机、UI、动态音频、暂停与画质/音量设置。
## 游戏没有剧情、任务、积分或强制结束；进入游戏即可自由滑行与乘坐缆车。

const SETTINGS_PATH := "user://alpine_snowboard.cfg"

var world: AlpineWorld
var player: Snowboarder
var camera_rig: AlpineCameraRig
var ui: GameUI
var audio: AudioManager
var quality := 2
var volume := 0.8
var paused := false
var _started := false
var _fps_smooth := 60.0
var _intro_done := false
var _zone_hint_text := ""
var _toast_last := ""
var _toast_time := 0.0


func _ready() -> void:
	process_mode = Node.PROCESS_MODE_ALWAYS
	_load_settings()
	var win := get_window()
	if win != null:
		win.title = "Alpine Snowboard — 晶峰雪场"
		win.min_size = Vector2i(1120, 630)
	print("[AlpineSnowboard] booting world…")
	var t0 := Time.get_ticks_msec()
	world = AlpineWorld.new()
	world.name = "World"
	add_child(world)
	player = Snowboarder.new()
	player.name = "Snowboarder"
	player.world = world
	player.lifts = world.lift_system
	add_child(player)
	camera_rig = AlpineCameraRig.new()
	camera_rig.name = "CameraRig"
	add_child(camera_rig)
	camera_rig.setup(world, world.lift_system, player)
	player.set_camera(camera_rig)
	audio = AudioManager.new()
	audio.name = "AudioManager"
	add_child(audio)
	audio.set_quality(quality)
	audio.set_volume(volume)
	ui = GameUI.new()
	ui.name = "GameUI"
	add_child(ui)
	_connect_ui()
	_connect_gameplay()
	ui.apply_settings(quality, volume)
	world.set_quality(quality)
	player.set_quality(quality)
	audio.set_quality(quality)
	world.terrain.prebuild_near(player.global_position)
	camera_rig.snap_to_player()
	_started = true
	Input.mouse_mode = Input.MOUSE_MODE_HIDDEN
	print("[AlpineSnowboard] ready in %d ms · quality=%s volume=%.2f" % [Time.get_ticks_msec() - t0, world._quality_labels[quality], volume])
	call_deferred("_post_start")


func _post_start() -> void:
	await get_tree().process_frame
	if ui != null:
		ui.apply_settings(quality, volume)
		ui.show_intro("ALPINE SNOWBOARD", "晶峰雪场 · KRISTALLHORN · 海拔 2 805 m")
		ui.notify("W 前倾加速 · S 横板刹车 · A / D 压刃转向", 4.8)
	if audio != null:
		audio.play_ui("notify")
	_intro_done = true


func _connect_ui() -> void:
	ui.resume_requested.connect(_on_resume_requested)
	ui.restart_requested.connect(_on_restart_requested)
	ui.quit_requested.connect(_on_quit_requested)
	ui.quality_changed.connect(_on_quality_changed)
	ui.volume_changed.connect(_on_volume_changed)


func _connect_gameplay() -> void:
	player.lift_started.connect(_on_lift_started)
	player.lift_finished.connect(_on_lift_finished)
	player.recovery_started.connect(_on_recovery_started)
	player.recovered.connect(_on_recovered)
	player.obstacle_hit.connect(_on_obstacle_hit)
	world.lift_system.tower_passed.connect(_on_tower_passed)


# ===========================================================================
#  输入 / 暂停
# ===========================================================================
func _unhandled_input(event: InputEvent) -> void:
	if event is InputEventKey and event.pressed and not event.echo:
		var ke: InputEventKey = event
		if ke.keycode == KEY_ESCAPE:
			_toggle_pause()
			get_viewport().set_input_as_handled()
		elif ke.keycode == KEY_F11:
			_toggle_fullscreen()
			get_viewport().set_input_as_handled()


func _toggle_pause() -> void:
	if not _started:
		return
	if paused:
		_resume_game()
	else:
		_pause_game()


func _pause_game() -> void:
	if paused:
		return
	paused = true
	get_tree().paused = true
	if ui != null:
		ui.set_paused(true)
	if audio != null:
		audio.play_ui("pause")
	Input.mouse_mode = Input.MOUSE_MODE_VISIBLE


func _resume_game() -> void:
	if not paused:
		return
	paused = false
	get_tree().paused = false
	if ui != null:
		ui.set_paused(false)
	if audio != null:
		audio.play_ui("resume")
	Input.mouse_mode = Input.MOUSE_MODE_HIDDEN


func _on_resume_requested() -> void:
	_resume_game()


func _on_restart_requested() -> void:
	if paused:
		_resume_game()
	if player != null:
		player.spawn_at_summit(true)
	if world != null:
		world.terrain.prebuild_near(player.global_position)
	if camera_rig != null:
		camera_rig.snap_to_player()
	if ui != null:
		ui.notify("已返回峰顶出发区 · 海拔 2 805 m", 2.8)
	if audio != null:
		audio.play_ui("confirm")


func _on_quit_requested() -> void:
	_save_settings()
	Input.mouse_mode = Input.MOUSE_MODE_VISIBLE
	get_tree().quit()


func _on_quality_changed(level: int) -> void:
	quality = clampi(level, 0, 3)
	_apply_quality(quality)
	_save_settings()
	if audio != null:
		audio.play_ui("confirm")
	if ui != null:
		ui.notify("画质已切换为「%s」" % world._quality_labels[quality], 2.2)


func _on_volume_changed(value: float) -> void:
	volume = clampf(value, 0.0, 1.0)
	audio.set_volume(volume)
	_save_settings()
	audio.play_ui("volume")


func _apply_quality(q: int) -> void:
	quality = clampi(q, 0, 3)
	if world != null:
		world.set_quality(quality)
	if player != null:
		player.set_quality(quality)
	if audio != null:
		audio.set_quality(quality)
	if ui != null:
		ui.apply_settings(quality, volume)
	if world != null and player != null:
		world.terrain.prebuild_near(player.global_position)
	if camera_rig != null and camera_rig.camera != null:
		camera_rig.camera.far = 11000.0


func _toggle_fullscreen() -> void:
	var win := get_window()
	if win == null:
		return
	var mode := win.mode
	if mode == Window.MODE_WINDOWED or mode == Window.MODE_MAXIMIZED:
		win.mode = Window.MODE_FULLSCREEN
	else:
		win.mode = Window.MODE_WINDOWED


# ===========================================================================
#  设置持久化
# ===========================================================================
func _load_settings() -> void:
	var cf := ConfigFile.new()
	var err := cf.load(SETTINGS_PATH)
	if err == OK:
		quality = clampi(int(cf.get_value("display", "quality", 2)), 0, 3)
		volume = clampf(float(cf.get_value("audio", "volume", 0.8)), 0.0, 1.0)


func _save_settings() -> void:
	var cf := ConfigFile.new()
	cf.set_value("display", "quality", quality)
	cf.set_value("audio", "volume", volume)
	cf.save(SETTINGS_PATH)


# ===========================================================================
#  每帧：HUD / 动态音频 / 事件
# ===========================================================================
func _process(delta: float) -> void:
	if not _started:
		return
	if delta > 0.0001:
		_fps_smooth = lerpf(_fps_smooth, 1.0 / delta, 0.06)
	if paused:
		return
	_update_hud(delta)
	_update_audio(delta)


func _make_hud_data() -> Dictionary:
	var trail_num: int = player.get_active_trail_number()
	var t: Dictionary = world.get_trail(trail_num)
	if t.is_empty():
		t = world.get_trail(6)
	var mode: String = player.state_name()
	var on_trail: bool = player.is_on_trail()
	if mode != "ski":
		on_trail = true
	var hint := ""
	var hint_visible := false
	var auto_text := ""
	if mode == "ski":
		var zh: Dictionary = player.get_zone_state()
		if not zh.is_empty():
			var lf: Dictionary = zh["lift"]
			var d: float = float(zh["distance"])
			var r: float = float(zh["radius"])
			if bool(zh["in_zone"]):
				hint = "按住 S 减速停稳 · 自动乘坐「%s」" % str(lf["name"])
				hint_visible = true
			elif d < r + 34.0:
				hint = "前方「%s」上客区 · 滑入并减速停稳即可自动乘坐" % str(lf["name"])
				hint_visible = true
	elif mode == "lift_wait":
		hint = "下一班吊椅即将进站 · 请稍候"
		hint_visible = true
	elif mode == "lift_ride":
		var left: float = world.lift_system.get_ride_remaining()
		hint = "缆车乘坐中 · 欣赏雪山风景 · 约 %d 秒后自动下椅" % int(round(left))
		hint_visible = player._state_time < 8.0 or left < 6.0
	elif mode == "recover":
		hint = "正在自动恢复至附近安全雪道…"
		hint_visible = true
		auto_text = player.get_recover_text()
	var diff_key: String = str(t.get("key", "blue"))
	return {
		"speed_kmh": player.get_speed_kmh(),
		"altitude": player.get_altitude(),
		"trail_name": str(t.get("name", "蛇形回旋")),
		"trail_number": int(t.get("number", trail_num)),
		"trail_en": str(t.get("en", "Serpentine")),
		"difficulty": str(t.get("difficulty", "中级")),
		"difficulty_key": diff_key,
		"on_trail": on_trail,
		"lift_name": player.get_lift_name(),
		"mode": mode,
		"hint": hint,
		"hint_visible": hint_visible,
		"fps": int(round(_fps_smooth)),
		"auto_recover_text": auto_text,
	}


func _update_hud(_delta: float) -> void:
	if ui == null:
		return
	ui.set_hud(_make_hud_data())


func _update_audio(_delta: float) -> void:
	if audio == null or player == null or world == null:
		return
	var mode: String = player.state_name()
	var sp: float = 0.0
	if player.state == Snowboarder.State.SKI:
		sp = player.vel.length()
	elif player.state == Snowboarder.State.LIFT_RIDE and world.lift_system.ride_lift >= 0:
		sp = float(world.lift_system.get_lift(world.lift_system.ride_lift).get("speed", 0.0))
	var tn: int = world.get_trail_number(player.global_position.x, player.global_position.z)
	var alt: float = player.get_altitude()
	var in_forest := 0.0
	if mode == "ski":
		if tn == 2 or tn == 8:
			in_forest = 0.82
		elif tn == 4 or tn == 9:
			in_forest = 0.40
		elif tn == 0:
			in_forest = clampf(1.0 - (alt - 1750.0) / 900.0, 0.2, 0.8) if alt < 2400.0 else 0.1
		elif tn == 1 or tn == 3:
			in_forest = 0.22
		else:
			in_forest = 0.12
	elif mode == "lift_ride" or mode == "lift_wait":
		in_forest = 0.34
	var zh: Dictionary = player.get_zone_state()
	var near_lift := 0.0
	if mode == "lift_wait" or mode == "lift_ride":
		near_lift = 1.0
	elif not zh.is_empty():
		near_lift = clampf(1.0 - float(zh["distance"]) / 65.0, 0.0, 1.0)
	var carving := 0.0
	if mode == "ski":
		carving = clampf(absf(player._steer_vis) * clampf(sp / 16.0, 0.0, 1.0), 0.0, 1.0)
	var state := {
		"speed_mps": sp,
		"braking": clampf(player._brake_vis, 0.0, 1.0) if mode == "ski" else 0.0,
		"carving": carving,
		"offpiste": 1.0 if (mode == "ski" and tn == 0 and player.forced_trail_timer <= 0.0) else 0.0,
		"grounded": mode == "ski" or mode == "lift_wait",
		"altitude": alt,
		"mode": mode,
		"lift_name": player.get_lift_name(),
		"in_forest": in_forest,
		"near_lift": near_lift,
	}
	audio.update_state(state)


func _on_obstacle_hit(kind: String, impact_speed: float) -> void:
	if impact_speed > 3.0 and audio != null:
		audio.play_ui("back")


func _on_recovery_started(reason: String) -> void:
	if ui == null:
		return
	var names := {
		"net": "安全防护网", "tree": "树木", "rock": "岩石", "tower": "缆车塔架",
		"building": "山间建筑", "cannon": "造雪机", "stuck": "受困地形", "bounds": "雪场边界",
	}
	var nm: String = str(names.get(reason, "障碍物"))
	if reason == "stuck" or reason == "bounds":
		ui.notify("检测到受困 · 正在返回附近安全雪道", 2.2)
	else:
		ui.notify("撞到%s · 已减速 · 正在返回安全雪道" % nm, 2.4)


func _on_recovered(reason: String) -> void:
	if ui == null:
		return
	var t: Dictionary = world.get_trail(player.last_trail)
	var nm: String = str(t.get("name", "安全雪道"))
	ui.notify("已恢复至「%s」 · 继续滑行" % nm, 2.2)
	if audio != null:
		audio.play_ui("notify")


func _on_lift_started(li: int) -> void:
	var lf: Dictionary = world.lift_system.get_lift(li)
	if audio != null:
		audio.on_lift_event("board")
		audio.on_lift_event("motor_start")
	if ui != null:
		ui.notify("已自动上椅 · %s · 到站后自动下椅" % str(lf.get("name", "缆车")), 2.8)


func _on_lift_finished(li: int) -> void:
	var lf: Dictionary = world.lift_system.get_lift(li)
	if audio != null:
		audio.on_lift_event("arrive")
	if ui != null:
		ui.notify("已到站 · %s · 请沿雪道继续滑行" % str(lf.get("name", "缆车")), 2.6)


func _on_tower_passed(li: int) -> void:
	if world == null or audio == null:
		return
	if world.lift_system.riding and world.lift_system.ride_lift == li:
		audio.on_lift_event("tower")


# ===========================================================================
#  测试 / 调试辅助
# ===========================================================================
func debug_pause(p: bool) -> void:
	if p:
		_pause_game()
	else:
		_resume_game()


func debug_quality(q: int) -> void:
	quality = clampi(q, 0, 3)
	_apply_quality(quality)
	ui.apply_settings(quality, volume)


func debug_hud() -> Dictionary:
	return _make_hud_data()


func debug_summary() -> Dictionary:
	return {
		"quality": quality, "volume": volume, "paused": paused,
		"build": world._build_times, "terrain": world.terrain.stats(),
		"forest": world.forest.stats() if world.forest != null and world.forest.has_method("stats") else {},
		"decor": world.decor.stats() if world.decor != null and world.decor.has_method("stats") else {},
		"lifts": world.lift_system.debug_state(),
		"player": player.get_debug_state(),
		"camera": camera_rig.debug_state(),
	}
