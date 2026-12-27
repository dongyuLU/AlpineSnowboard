extends Control
## Alpine Snowboard — UI 独立展示与自测。
##
## 本场景仅用于验证 src/ui/game_ui.gd：
##   · 自绘一张“高山黎明”测试背景，用来检验 HUD 与磨砂暂停层在真实亮暗画面上的可读性；
##   · 依次展示开场标题卡、HUD + 通知、暂停菜单、缆车状态并自动截图；
##   · 自动点击画质分段 / 音量滑块 / 按钮 / 键盘导航，验证信号与公开接口；
##   · 暂停阶段会真正 paused = true，以验证 GameUI 的 PROCESS_MODE_ALWAYS。
##
## 运行（非 headless）：
##   Godot --path . --resolution 1600x900 res://tests/test_ui.tscn
##   Godot --path . --resolution 1920x1080 res://tests/test_ui.tscn -- --out=hd
##   （加 `-- --out=raw --noscale` 可关闭项目 canvas_items 拉伸，验证 1920x1080 逻辑尺寸自适应）
## 截图输出：screenshots/ui_hud_test.png / ui_pause_test.png（--out=hd 时带 _hd）。

const UI_SCRIPT = preload("res://src/ui/game_ui.gd")

var _ui
var _out_suffix := ""
var _soft_tex: GradientTexture2D
var _sky_tex: GradientTexture2D
var _fails: Array[String] = []
var _checks := 0
var _resume_count := 0
var _restart_count := 0
var _quit_count := 0
var _quality_log: Array[int] = []
var _volume_log: Array[float] = []


func _ready() -> void:
	process_mode = Node.PROCESS_MODE_ALWAYS
	Input.mouse_mode = Input.MOUSE_MODE_VISIBLE
	for a in OS.get_cmdline_user_args():
		if a.begins_with("--out="):
			_out_suffix = a.substr(6).strip_edges()
		elif a == "--noscale":
			# 验证：即使项目关闭 canvas_items 拉伸，UI 仍能按 1920x1080 逻辑尺寸自适应。
			get_window().content_scale_mode = Window.CONTENT_SCALE_MODE_DISABLED
	_build_textures()
	resized.connect(queue_redraw)
	_ui = UI_SCRIPT.new()
	_ui.name = "GameUI"
	add_child(_ui)
	_ui.resume_requested.connect(_on_resume_requested)
	_ui.restart_requested.connect(_on_restart_requested)
	_ui.quit_requested.connect(_on_quit_requested)
	_ui.quality_changed.connect(_on_quality_changed)
	_ui.volume_changed.connect(_on_volume_changed)
	await get_tree().process_frame
	await get_tree().process_frame
	await _run()


func _on_resume_requested() -> void:
	_resume_count += 1
	get_tree().paused = false
	_ui.set_paused(false)


func _on_restart_requested() -> void:
	_restart_count += 1


func _on_quit_requested() -> void:
	_quit_count += 1


func _on_quality_changed(level: int) -> void:
	_quality_log.append(level)


func _on_volume_changed(value: float) -> void:
	_volume_log.append(value)


# =============================================================================
#  自测流程
# =============================================================================

func _run() -> void:
	print("[test_ui] viewport=", get_viewport().get_visible_rect().size, " window=", DisplayServer.window_get_size(), " renderer=", RenderingServer.get_current_rendering_method())
	_check(_ui.process_mode == Node.PROCESS_MODE_ALWAYS, "GameUI.process_mode 必须为 PROCESS_MODE_ALWAYS")
	_check(_ui._pause_layer.process_mode == Node.PROCESS_MODE_ALWAYS, "暂停层 PauseLayer.process_mode 必须为 PROCESS_MODE_ALWAYS")
	_check(_ui.get_quality() == 2, "默认画质应为 2（高）")
	_check(absf(_ui.get_volume() - 0.8) < 0.0001, "默认音量应为 0.8")

	var hud := {
		"speed_kmh": 46.0,
		"altitude": 2480.0,
		"trail_name": "冰川回廊",
		"trail_number": 7,
		"trail_en": "GLACIER PASS",
		"difficulty": "中级",
		"difficulty_key": "blue",
		"on_trail": true,
		"lift_name": "冰川快线",
		"mode": "ski",
		"hint": "缓坡结束 · 前方进入林线",
		"hint_visible": true,
		"fps": 60,
		"auto_recover_text": "",
	}
	_ui.set_hud(hud)
	await _frames(4)

	# —— ① 开场标题卡 ——
	_ui.show_intro("ALPINE SNOWBOARD", "在阿尔卑斯的雪线之上，自由滑行")
	_check(_ui._intro_active, "show_intro 后开场卡应处于激活状态")
	await _wait(1.0)
	await _capture("ui_intro_test.png")
	await _wait(3.0)
	_check(not _ui._intro_active, "开场标题卡应自动淡出结束")
	_check(_ui._hud_layer.mouse_filter == Control.MOUSE_FILTER_IGNORE, "HUD 层不应拦截输入")

	# —— ② HUD + 顶部通知 ——
	_ui.notify("已进入冰川回廊 · 雪况良好", 3.2)
	await _wait(0.55)
	_check(_ui._toast_alpha > 0.9, "notify 应淡入显示通知")
	await _capture("ui_hud_test.png")
	await _wait(3.35)
	_check(not _ui._toast_active, "通知应按 seconds 自动淡出")

	# —— ③ 暂停菜单（真正暂停 SceneTree，验证 PROCESS_MODE_ALWAYS）——
	get_tree().paused = true
	_ui.set_paused(true)
	_ui.set_paused(true)
	_check(_ui._paused, "set_paused(true) 后 _paused 应为 true")
	_check(Input.mouse_mode == Input.MOUSE_MODE_VISIBLE, "暂停时鼠标应可见")
	await _wait(0.75)
	_check(_ui._pause_anim > 0.99, "暂停层应在树暂停时仍完成淡入")
	_check(_ui._hud_alpha < 0.02, "暂停时 HUD 应淡出隐藏")
	await _capture("ui_pause_test.png")

	# —— ④ 鼠标悬停 / 画质分段 / 音量滑块 / 按钮 / 键盘导航 ——
	var L: Dictionary = _ui._pause_layout()
	var segs: Array = L["quality_segs"]
	var cont: Rect2 = L["continue"]
	var rest: Rect2 = L["restart"]
	var quit: Rect2 = L["quit"]
	var track: Rect2 = L["volume_track"]
	var vhit: Rect2 = L["volume_hit"]

	# 交互反馈可视化：悬停在“极高”未选段 + 键盘焦点在“返回山顶”
	_motion(segs[3].get_center())
	_key(KEY_DOWN)
	_check(_ui._focus == 1 and _ui._keyboard_focus, "↓ 应把键盘焦点移到“返回山顶”")
	_check(_ui._hover == -1 and _ui._quality_hover_seg == -1, "键盘焦点态应清除鼠标悬停")
	await _wait(0.12)
	await _capture("ui_focus_test.png")

	# 悬停反馈
	_motion(rest.get_center())
	_check(_ui._hover == 1, "鼠标移到“返回山顶”应触发悬停（实际 %d）" % _ui._hover)
	_motion(segs[3].get_center())
	_check(_ui._hover == 2 and _ui._quality_hover_seg == 3, "鼠标移到“极高”段应触发悬停")
	_motion(Vector2(20, 20))
	_check(_ui._hover == -1, "鼠标移出菜单应清除悬停")

	# 画质：点“极高”→ 低 → 高
	_click(segs[3].get_center())
	_check(_ui.get_quality() == 3, "点击“极高”后画质应为 3")
	_click(segs[0].get_center())
	_check(_ui.get_quality() == 0, "点击“低”后画质应为 0")
	_click(segs[2].get_center())
	_check(_ui.get_quality() == 2, "点击“高”后画质应回到 2")
	_check(_quality_log == [3, 0, 2], "quality_changed 信号序列应为 [3, 0, 2]，实际 %s" % str(_quality_log))

	# 音量：点击 50% → 拖动到 25% → 点击 80%
	var vy := track.get_center().y
	_press(Vector2(track.position.x + track.size.x * 0.5, vy))
	_motion(Vector2(track.position.x + track.size.x * 0.25, vy), MOUSE_BUTTON_MASK_LEFT)
	_check(absf(_ui.get_volume() - 0.25) < 0.005, "拖动音量到 25%% 后应为 0.25，实际 %.3f" % _ui.get_volume())
	_release(Vector2(track.position.x + track.size.x * 0.25, vy))
	_check(not _ui._slider_drag, "松开鼠标后应结束滑块拖动")
	_click(Vector2(track.position.x + track.size.x * 0.8, vy))
	_check(absf(_ui.get_volume() - 0.8) < 0.005, "点击 80%% 后音量应恢复 0.8，实际 %.3f" % _ui.get_volume())
	_check(_volume_log.size() == 3 and absf(_volume_log[0] - 0.5) < 0.005 and absf(_volume_log[1] - 0.25) < 0.005, "volume_changed 应随点击/拖动发出，实际 %s" % str(_volume_log))
	# 滑块边缘夹取
	_click(Vector2(track.position.x - 4.0, vy))
	_check(absf(_ui.get_volume() - 0.0) < 0.0001, "点击滑块左侧外缘应夹取到 0.0")
	_click(Vector2(track.position.x + track.size.x * 0.8, vy))
	_check(absf(_ui.get_volume() - 0.8) < 0.005, "音量应能恢复到 0.8")

	# apply_settings 同步值但不发信号
	var q_before := _quality_log.size()
	var v_before := _volume_log.size()
	_ui.apply_settings(1, 0.35)
	_check(_ui.get_quality() == 1 and absf(_ui.get_volume() - 0.35) < 0.0001, "apply_settings(1, 0.35) 应更新内部值")
	_check(_quality_log.size() == q_before and _volume_log.size() == v_before, "apply_settings 不应发出信号")
	_ui.apply_settings(2, 0.8)

	# 返回山顶 / 退出游戏：只发信号，不自行解除暂停
	_click(rest.get_center())
	_check(_restart_count == 1, "点击“返回山顶”应发出 restart_requested")
	_check(_ui._paused, "点击“返回山顶”后 UI 不应自行解除暂停")
	_click(quit.get_center())
	_check(_quit_count == 1, "点击“退出游戏”应发出 quit_requested")
	_check(_ui._paused, "点击“退出游戏”后 UI 不应自行解除暂停")

	# 键盘导航：Tab / ↓ / ← → / Enter（此刻焦点仍停在“退出游戏”，Tab 应循环回主按钮）
	_key(KEY_TAB)
	_check(_ui._focus == 0 and _ui._keyboard_focus, "Tab 应从“退出游戏”循环回“继续游戏”并进入键盘焦点态")
	_key(KEY_DOWN)
	_check(_ui._focus == 1 and _ui._keyboard_focus, "↓ 应把焦点移到“返回山顶”并进入键盘焦点态")
	_key(KEY_DOWN)
	_key(KEY_LEFT)
	_check(_ui.get_quality() == 1, "焦点在画质时按 ← 应切到“中”")
	_key(KEY_RIGHT)
	_check(_ui.get_quality() == 2, "焦点在画质时按 → 应切回“高”")
	_key(KEY_DOWN)
	_check(_ui._focus == 3, "焦点应移到音量")
	_key(KEY_LEFT)
	_check(absf(_ui.get_volume() - 0.75) < 0.0001, "焦点在音量时按 ← 应减 0.05（期望 0.75，实际 %.3f）" % _ui.get_volume())
	_key(KEY_RIGHT)
	_check(absf(_ui.get_volume() - 0.8) < 0.0001, "焦点在音量时按 → 应加 0.05（期望 0.8）")
	_key(KEY_DOWN)
	_check(_ui._focus == 4, "焦点应移到“退出游戏”")
	_key(KEY_TAB)
	_check(_ui._focus == 0, "Tab 应循环回“继续游戏”")

	# 继续游戏（鼠标点击主按钮）→ 主控制器式回调解除暂停
	_motion(cont.get_center())
	_press(cont.get_center())
	_check(_ui._pressed == 0, "按下“继续游戏”应进入按下态")
	_release(cont.get_center())
	_check(_resume_count == 1, "点击“继续游戏”应发出 resume_requested")
	_check(not _ui._paused, "回调后应恢复为未暂停")
	await _wait(0.55)
	_check(not _ui._pause_layer.visible, "恢复后暂停层应隐藏")
	_check(_ui._hud_alpha > 0.98 and _ui._hud_layer.visible, "恢复后 HUD 应重新显示")
	await _capture("ui_resumed_test.png")

	# —— ⑤ 缆车状态（mode / lift_name / hint）——
	_ui.set_hud({
		"speed_kmh": 0.0,
		"altitude": 2910.0,
		"lift_name": "冰川快线",
		"mode": "lift_ride",
		"hint": "扶好安全杆 · 即将到站",
		"hint_visible": true,
		"on_trail": true,
	})
	await _wait(0.95)
	_check(_ui._hud["trail_name"] == "冰川回廊", "set_hud 局部更新应保留未传字段")
	await _capture("ui_lift_test.png")

	# —— ⑥ 恢复 / 野雪 / 黑道：交叉淡化与鲁棒性 ——
	_ui.set_hud({
		"speed_kmh": 18.0,
		"altitude": 2360.0,
		"trail_name": "云杉林道",
		"trail_number": 12,
		"trail_en": "SPRUCE GLADE",
		"difficulty": "高级",
		"difficulty_key": "black",
		"on_trail": false,
		"mode": "recover",
		"auto_recover_text": "自动恢复 2.0 s",
		"hint": "",
		"hint_visible": false,
	})
	await _wait(0.12)
	_check(_ui._trail_blend < 0.9, "切换雪道应触发交叉淡化")
	_check(_ui._trail_old.get("trail_name", "") == "冰川回廊", "交叉淡化应保留旧雪道快照")
	await _wait(0.7)
	_check(_ui._trail_blend >= 1.0, "交叉淡化应在约 0.3s 内完成")
	await _capture("ui_offpiste_test.png")

	# 通知队列：两次连续 notify 不报错且会自动结束
	_ui.notify("测试通知一", 0.8)
	_ui.notify("测试通知二", 0.8)
	await _wait(0.25)
	_check(_ui._toast_active, "notify 队列应开始播放第一条")
	await _wait(2.4)
	_check(not _ui._toast_active and _ui._toast_queue.is_empty(), "通知队列应全部播放完并自动清空")

	# 清理与汇总
	get_tree().paused = false
	print("[test_ui] signals: resume=%d restart=%d quit=%d quality=%s volume=%s" % [_resume_count, _restart_count, _quit_count, str(_quality_log), str(_volume_log)])
	if _fails.is_empty():
		print("[test_ui] OK — %d checks passed, 0 failures" % _checks)
		get_tree().quit(0)
	else:
		print("[test_ui] FAILED — %d failures / %d checks" % [_fails.size(), _checks])
		for f in _fails:
			print("   ✗ ", f)
		get_tree().quit(1)


# =============================================================================
#  测试工具：事件模拟 / 断言 / 截图
# =============================================================================

func _check(cond: bool, msg: String) -> void:
	_checks += 1
	if not cond:
		_fails.append(msg)
		print("[test_ui] FAIL: ", msg)


func _frames(n: int) -> void:
	for i in n:
		await get_tree().process_frame


func _wait(sec: float) -> void:
	await get_tree().create_timer(sec, true, false, true).timeout


func _tag(base_name: String) -> String:
	if _out_suffix == "":
		return base_name
	return base_name.replace("_test.png", "_%s_test.png" % _out_suffix)


func _capture(base_name: String) -> void:
	await RenderingServer.frame_post_draw
	var img := get_viewport().get_texture().get_image()
	var fname := _tag(base_name)
	var path := "res://screenshots/" + fname
	var err := img.save_png(path)
	_check(err == OK, "截图保存失败: %s" % path)
	print("[test_ui] saved ", path, " ", img.get_size())


func _gui(ev: InputEvent) -> void:
	# 直接走 PauseLayer 的 _gui_input，确定性验证命中测试与交互状态机。
	_ui._pause_layer._gui_input(ev)


func _motion(pos: Vector2, mask: int = 0, rel: Vector2 = Vector2.ZERO) -> void:
	var e := InputEventMouseMotion.new()
	e.position = pos
	e.global_position = pos
	e.relative = rel
	e.button_mask = mask
	_gui(e)


func _press(pos: Vector2) -> void:
	var e := InputEventMouseButton.new()
	e.button_index = MOUSE_BUTTON_LEFT
	e.pressed = true
	e.position = pos
	e.global_position = pos
	e.button_mask = MOUSE_BUTTON_MASK_LEFT
	_gui(e)


func _release(pos: Vector2) -> void:
	var e := InputEventMouseButton.new()
	e.button_index = MOUSE_BUTTON_LEFT
	e.pressed = false
	e.position = pos
	e.global_position = pos
	e.button_mask = 0
	_gui(e)


func _click(pos: Vector2) -> void:
	_motion(pos)
	_press(pos)
	_release(pos)


func _key(keycode: int, shift: bool = false) -> void:
	var e := InputEventKey.new()
	e.keycode = keycode
	e.physical_keycode = keycode
	e.pressed = true
	e.shift_pressed = shift
	_ui._unhandled_input(e)


# =============================================================================
#  测试背景：自绘高山黎明（仅用于展示 UI；不参与游戏本体）
# =============================================================================

func _build_textures() -> void:
	# 柔光贴图（径向）
	var sg := Gradient.new()
	sg.offsets = PackedFloat32Array([0.0, 0.30, 0.62, 1.0])
	sg.colors = PackedColorArray([
		Color(1, 1, 1, 1.0), Color(1, 1, 1, 0.58), Color(1, 1, 1, 0.16), Color(1, 1, 1, 0.0),
	])
	_soft_tex = GradientTexture2D.new()
	_soft_tex.gradient = sg
	_soft_tex.width = 256
	_soft_tex.height = 256
	_soft_tex.fill = GradientTexture2D.FILL_RADIAL
	_soft_tex.fill_from = Vector2(0.5, 0.5)
	_soft_tex.fill_to = Vector2(1.0, 0.5)

	# 天空纵向渐变
	var sky := Gradient.new()
	sky.offsets = PackedFloat32Array([0.0, 0.20, 0.42, 0.60, 0.72, 0.82, 0.92, 1.0])
	sky.colors = PackedColorArray([
		Color("0d2847"), Color("1f456c"), Color("456f93"), Color("82a6be"),
		Color("c3cfd2"), Color("ecd3bc"), Color("f8dfc8"), Color("f5e8d8"),
	])
	_sky_tex = GradientTexture2D.new()
	_sky_tex.gradient = sky
	_sky_tex.width = 8
	_sky_tex.height = 1024
	_sky_tex.fill = GradientTexture2D.FILL_LINEAR
	_sky_tex.fill_from = Vector2(0.5, 0.0)
	_sky_tex.fill_to = Vector2(0.5, 1.0)


func _soft(rect: Rect2, tint: Color) -> void:
	draw_texture_rect(_soft_tex, rect, false, tint)


func _range(pts: Array, bottom_y: float, top_col: Color, bottom_col: Color) -> void:
	var poly := PackedVector2Array()
	var cols := PackedColorArray()
	for p in pts:
		poly.append(Vector2(float(p[0]), float(p[1])))
		cols.append(top_col)
	poly.append(Vector2(1600.0, bottom_y))
	cols.append(bottom_col)
	poly.append(Vector2(0.0, bottom_y))
	cols.append(bottom_col)
	draw_polygon(poly, cols)


func _ridge_line(pts: Array, color: Color, width: float, y_offset: float = 0.0) -> void:
	var line := PackedVector2Array()
	for p in pts:
		line.append(Vector2(float(p[0]), float(p[1]) + y_offset))
	draw_polyline(line, color, width, true)


func _poly(pts: Array, color: Color) -> void:
	var p := PackedVector2Array()
	for it in pts:
		p.append(Vector2(float(it[0]), float(it[1])))
	draw_colored_polygon(p, color)


func _draw() -> void:
	var w := size.x
	var h := size.y
	if w < 8.0 or h < 8.0:
		return
	draw_set_transform(Vector2.ZERO, 0.0, Vector2(w / 1600.0, h / 900.0))
	_draw_sky()
	_draw_mountains()
	_draw_snowfield()
	_draw_piste()
	_draw_trees()
	_draw_atmosphere()


func _draw_sky() -> void:
	# 天空（到 y=700 为止，下方被雪坡覆盖）
	draw_texture_rect(_sky_tex, Rect2(0, 0, 1600, 700), false)

	# 太阳光晕
	_soft(Rect2(650, 150, 880, 700), Color(1.0, 0.70, 0.44, 0.38))
	_soft(Rect2(860, 270, 470, 400), Color(1.0, 0.80, 0.56, 0.55))
	_soft(Rect2(960, 330, 260, 250), Color(1.0, 0.88, 0.68, 0.68))
	# 太阳本体
	draw_circle(Vector2(1088, 452), 43.0, Color(1.0, 0.92, 0.78, 0.95))
	draw_circle(Vector2(1088, 452), 35.0, Color(1.0, 0.965, 0.87, 0.98))
	_soft(Rect2(990, 354, 196, 196), Color(1.0, 0.94, 0.80, 0.72))

	# 高空卷云
	_soft(Rect2(-80, 120, 760, 150), Color(0.92, 0.86, 0.88, 0.20))
	_soft(Rect2(250, 170, 520, 100), Color(0.95, 0.87, 0.86, 0.18))
	_soft(Rect2(1040, 90, 640, 130), Color(0.95, 0.88, 0.86, 0.18))
	_soft(Rect2(1150, 200, 480, 120), Color(1.0, 0.84, 0.70, 0.28))
	_soft(Rect2(760, 330, 700, 120), Color(1.0, 0.80, 0.62, 0.30))
	_soft(Rect2(60, 330, 600, 110), Color(0.90, 0.82, 0.82, 0.14))

	# 地平线暖雾
	_grad_y(Rect2(0, 470, 1600, 170), Color(1.0, 0.82, 0.64, 0.0), Color(1.0, 0.84, 0.68, 0.42))


func _grad_y(rect: Rect2, top: Color, bottom: Color) -> void:
	draw_polygon(
		PackedVector2Array([rect.position, Vector2(rect.end.x, rect.position.y), rect.end, Vector2(rect.position.x, rect.end.y)]),
		PackedColorArray([top, top, bottom, bottom])
	)


func _draw_mountains() -> void:
	# —— 远山（大气透视，浅蓝灰）——
	var far := [
		[0, 508], [38, 492], [76, 498], [112, 478], [156, 488], [196, 468], [232, 478],
		[270, 436], [300, 456], [330, 432], [362, 404], [388, 424], [414, 400], [444, 428],
		[478, 462], [512, 482], [552, 470], [588, 490], [628, 478], [668, 498], [704, 484],
		[748, 504], [792, 490], [834, 510], [872, 494], [914, 510], [952, 490], [996, 512],
		[1036, 496], [1072, 513], [1106, 504], [1140, 518], [1180, 503], [1220, 520],
		[1258, 496], [1298, 512], [1338, 470], [1372, 486], [1408, 446], [1442, 468],
		[1476, 456], [1512, 484], [1548, 472], [1582, 492], [1600, 484],
	]
	_range(far, 680, Color("8ba7be"), Color("c9c8c0"))
	_ridge_line(far, Color(1.0, 0.94, 0.86, 0.42), 1.6, -0.5)

	# 远山雪面
	_poly([[362, 404], [382, 420], [373, 437], [391, 452], [373, 469], [352, 458], [341, 471], [331, 451], [343, 434], [334, 422]], Color(0.93, 0.965, 0.99, 0.84))
	_poly([[362, 404], [382, 420], [373, 437], [391, 452], [373, 469], [360, 458], [370, 440], [356, 424]], Color(0.80, 0.89, 0.95, 0.45))
	_poly([[270, 436], [287, 452], [279, 467], [261, 471], [250, 454], [259, 445]], Color(0.93, 0.965, 0.99, 0.78))
	_poly([[414, 400], [429, 420], [420, 434], [438, 448], [424, 464], [410, 450], [400, 460], [394, 437]], Color(0.92, 0.96, 0.99, 0.64))
	_poly([[1408, 446], [1428, 463], [1418, 480], [1402, 488], [1388, 472], [1396, 458]], Color(0.93, 0.96, 0.99, 0.80))
	_poly([[1338, 470], [1353, 484], [1344, 497], [1330, 493], [1322, 480]], Color(0.92, 0.96, 0.99, 0.72))
	_poly([[1298, 512], [1312, 499], [1308, 489], [1320, 498], [1326, 512]], Color(0.91, 0.95, 0.98, 0.52))
	_poly([[552, 470], [566, 483], [558, 493], [548, 485]], Color(0.91, 0.95, 0.98, 0.52))
	# 雪峰受光边
	draw_polyline(PackedVector2Array([Vector2(362, 404), Vector2(388, 424), Vector2(414, 400)]), Color(1.0, 0.90, 0.78, 0.52), 2.0, true)
	draw_polyline(PackedVector2Array([Vector2(1408, 446), Vector2(1442, 468), Vector2(1476, 456)]), Color(1.0, 0.90, 0.78, 0.52), 2.0, true)

	# —— 索道（远距离、低对比）——
	_draw_lift()

	# —— 中景山脊（更深的蓝灰）——
	var mid := [
		[0, 574], [36, 552], [78, 562], [124, 530], [166, 548], [212, 510], [252, 532],
		[292, 506], [328, 530], [362, 518], [404, 548], [452, 552], [498, 530], [548, 552],
		[592, 540], [640, 564], [694, 552], [742, 568], [796, 554], [844, 570], [896, 552],
		[948, 568], [1002, 554], [1054, 570], [1110, 558], [1162, 574], [1218, 556],
		[1272, 572], [1324, 540], [1372, 556], [1420, 522], [1464, 544], [1512, 528],
		[1556, 550], [1600, 538],
	]
	_range(mid, 730, Color("4f6e88"), Color("8e9fa9"))
	_ridge_line(mid, Color(1.0, 0.86, 0.72, 0.45), 1.8, 0.0)
	_poly([[212, 510], [229, 527], [220, 542], [204, 553], [193, 540], [202, 526], [196, 518]], Color(0.86, 0.91, 0.94, 0.74))
	_poly([[292, 506], [310, 524], [299, 540], [281, 549], [270, 533], [281, 519], [275, 510]], Color(0.87, 0.92, 0.95, 0.74))
	_poly([[1420, 522], [1438, 540], [1427, 554], [1410, 562], [1400, 546], [1409, 535]], Color(0.87, 0.92, 0.95, 0.70))
	_poly([[1324, 540], [1339, 554], [1330, 566], [1314, 572], [1306, 558]], Color(0.85, 0.90, 0.94, 0.62))
	_poly([[124, 530], [140, 545], [132, 558], [118, 564], [108, 551], [116, 540]], Color(0.84, 0.90, 0.94, 0.60))
	# 中景山体的暗面
	_poly([[212, 510], [204, 553], [252, 585], [322, 598], [292, 506], [252, 532]], Color(0.16, 0.25, 0.35, 0.24))
	_poly([[1420, 522], [1410, 562], [1370, 590], [1324, 600], [1372, 556], [1324, 540]], Color(0.16, 0.25, 0.35, 0.22))

	# —— 近景林线山脊 ——
	var near := [
		[0, 648], [40, 626], [86, 634], [140, 610], [196, 626], [250, 604], [302, 622],
		[352, 602], [408, 620], [466, 606], [526, 624], [588, 612], [648, 628], [712, 616],
		[778, 630], [842, 614], [900, 628], [960, 614], [1024, 626], [1086, 612], [1148, 624],
		[1208, 606], [1268, 622], [1324, 606], [1380, 620], [1440, 598], [1496, 614],
		[1548, 602], [1600, 616],
	]
	_range(near, 800, Color("2a475b"), Color("3a5668"))
	_ridge_line(near, Color(1.0, 0.84, 0.68, 0.28), 1.8, 0.0)

	# 远岸小树（沿着亮色雪线）
	var rng := RandomNumberGenerator.new()
	rng.seed = 20261227
	for i in 34:
		var tx := 20.0 + i * 46.5 + rng.randf_range(-14.0, 14.0)
		if tx > 460.0 and tx < 1180.0 and i % 2 == 0:
			continue
		var ty := 616.0 + 10.0 * sin(tx * 0.021) + rng.randf_range(-4.0, 6.0)
		_pine(Vector2(tx, ty), rng.randf_range(16.0, 30.0), 0.46, Color(0.10, 0.20, 0.24, 0.90), Color(0.80, 0.88, 0.93, 0.34))


func _draw_lift() -> void:
	var a := Vector2(120.0, 534.0)
	var b := Vector2(1260.0, 386.0)
	# 缆线（微垂）
	var cable := PackedVector2Array()
	for i in 21:
		var t := float(i) / 20.0
		cable.append(Vector2(lerpf(a.x, b.x, t), lerpf(a.y, b.y, t) + 12.0 * sin(t * PI)))
	draw_polyline(cable, Color(0.11, 0.18, 0.26, 0.62), 1.6, true)
	draw_polyline(cable, Color(0.96, 0.88, 0.80, 0.18), 0.8, true)
	# 塔架
	for tx in [320.0, 590.0, 860.0, 1110.0]:
		var t: float = (float(tx) - a.x) / (b.x - a.x)
		var cy := lerpf(a.y, b.y, t) + 12.0 * sin(t * PI)
		draw_line(Vector2(tx, cy), Vector2(tx, cy + 86.0), Color(0.11, 0.18, 0.26, 0.68), 2.2, true)
		draw_line(Vector2(tx - 11.0, cy + 7.0), Vector2(tx, cy), Color(0.11, 0.18, 0.26, 0.68), 1.8, true)
		draw_line(Vector2(tx + 11.0, cy + 7.0), Vector2(tx, cy), Color(0.11, 0.18, 0.26, 0.68), 1.8, true)
		draw_line(Vector2(tx - 7.0, cy + 33.0), Vector2(tx + 7.0, cy + 33.0), Color(0.11, 0.18, 0.26, 0.55), 1.4, true)
	# 吊厢
	for cx in [430.0, 690.0, 960.0, 1180.0]:
		var t: float = (float(cx) - a.x) / (b.x - a.x)
		var cy := lerpf(a.y, b.y, t) + 12.0 * sin(t * PI)
		draw_line(Vector2(cx, cy), Vector2(cx, cy + 15.0), Color(0.10, 0.16, 0.23, 0.74), 1.6, true)
		_round_rect(Rect2(cx - 8.5, cy + 14.0, 17.0, 12.0), 3.0, Color(0.11, 0.17, 0.24, 0.94))
		_round_rect(Rect2(cx - 5.5, cy + 16.6, 7.5, 5.2), 1.2, Color(1.0, 0.76, 0.46, 0.95))
		draw_line(Vector2(cx + 4.5, cy + 16.6), Vector2(cx + 4.5, cy + 21.8), Color(0.06, 0.10, 0.14, 0.8), 1.0, true)


func _round_rect(rect: Rect2, radius: float, color: Color) -> void:
	var sb := StyleBoxFlat.new()
	sb.bg_color = color
	sb.set_corner_radius_all(int(round(radius)))
	sb.anti_aliasing = true
	draw_style_box(sb, rect)


func _draw_snowfield() -> void:
	# 雪面基底
	var snow_pts := [
		[0, 654], [100, 634], [240, 620], [400, 616], [560, 622], [720, 620], [880, 612],
		[1040, 600], [1200, 590], [1370, 578], [1500, 568], [1600, 562],
	]
	_range(snow_pts, 900, Color("e3edf4"), Color("aec6da"))

	# 晨光落在大片雪面上（中右暖、左侧冷）
	_soft(Rect2(560, 560, 1150, 390), Color(1.0, 0.82, 0.64, 0.48))
	_soft(Rect2(820, 610, 780, 280), Color(1.0, 0.90, 0.76, 0.50))
	_soft(Rect2(-260, 640, 960, 360), Color(0.22, 0.34, 0.49, 0.40))
	_soft(Rect2(1120, 760, 700, 240), Color(0.20, 0.32, 0.46, 0.36))
	_soft(Rect2(-160, 800, 780, 260), Color(0.14, 0.25, 0.38, 0.42))
	# 远处雪脊上的逆光高光
	_soft(Rect2(420, 584, 840, 110), Color(1.0, 0.95, 0.87, 0.46))

	# 雪面的柔和起伏（亮/暗块面）
	_soft(Rect2(310, 674, 560, 150), Color(1.0, 0.97, 0.93, 0.34))
	_soft(Rect2(470, 742, 500, 110), Color(0.28, 0.40, 0.55, 0.24))
	_soft(Rect2(1060, 700, 560, 140), Color(1.0, 0.94, 0.84, 0.30))
	_soft(Rect2(1240, 808, 500, 100), Color(0.26, 0.38, 0.52, 0.28))
	_soft(Rect2(70, 744, 430, 120), Color(0.9, 0.95, 0.99, 0.20))

	# 雪面上的滑行弧线（压雪纹/滑痕）
	_snow_curve([[418, 644], [514, 672], [600, 718], [654, 778], [682, 846], [690, 900]], Color(0.55, 0.70, 0.84, 0.32), 3.2)
	_snow_curve([[440, 640], [540, 670], [628, 718], [684, 780], [714, 848], [724, 900]], Color(0.96, 0.985, 1.0, 0.55), 2.4)
	_snow_curve([[392, 652], [486, 680], [566, 726], [616, 786], [640, 848], [648, 900]], Color(0.96, 0.985, 1.0, 0.42), 2.0)
	_snow_curve([[1290, 640], [1352, 670], [1410, 712], [1462, 760], [1510, 818], [1548, 900]], Color(0.50, 0.65, 0.80, 0.30), 3.0)
	_snow_curve([[1312, 634], [1378, 664], [1436, 706], [1490, 756], [1538, 814], [1576, 896]], Color(0.99, 0.98, 0.94, 0.46), 2.2)


func _snow_curve(points: Array, col: Color, width: float) -> void:
	# Catmull-Rom 采样，得到柔和雪痕
	var pts: Array = []
	for i in points.size():
		pts.append(Vector2(float(points[i][0]), float(points[i][1])))
	var sampled := PackedVector2Array()
	for i in range(pts.size() - 1):
		var p0: Vector2 = pts[maxi(i - 1, 0)]
		var p1: Vector2 = pts[i]
		var p2: Vector2 = pts[i + 1]
		var p3: Vector2 = pts[mini(i + 2, pts.size() - 1)]
		for j in 12:
			var t := float(j) / 12.0
			var t2 := t * t
			var t3 := t2 * t
			var q := 0.5 * ((2.0 * p1) + (-p0 + p2) * t + (2.0 * p0 - 5.0 * p1 + 4.0 * p2 - p3) * t2 + (-p0 + 3.0 * p1 - 3.0 * p2 + p3) * t3)
			sampled.append(q)
	sampled.append(pts[pts.size() - 1])
	draw_polyline(sampled, col, width, true)


func _draw_piste() -> void:
	# 主雪道：从远处山口向右下展开的亮色带
	var c := [
		Vector2(720, 618), Vector2(744, 632), Vector2(780, 648), Vector2(824, 668),
		Vector2(872, 692), Vector2(924, 720), Vector2(980, 754), Vector2(1038, 794),
		Vector2(1096, 840), Vector2(1154, 892), Vector2(1200, 930),
	]
	var half := [6.0, 11.0, 19.0, 30.0, 44.0, 61.0, 82.0, 108.0, 138.0, 174.0, 198.0]
	var left := PackedVector2Array()
	var right := PackedVector2Array()
	for i in c.size():
		var dir := Vector2(0, 1)
		if i == 0:
			dir = (c[1] - c[0]).normalized()
		elif i == c.size() - 1:
			dir = (c[i] - c[i - 1]).normalized()
		else:
			dir = (c[i + 1] - c[i - 1]).normalized()
		var nor := Vector2(-dir.y, dir.x) * -1.0
		left.append(c[i] - nor * half[i])
		right.append(c[i] + nor * half[i])
	var ribbon := PackedVector2Array()
	for p in left:
		ribbon.append(p)
	for i in range(right.size() - 1, -1, -1):
		ribbon.append(right[i])
	draw_colored_polygon(ribbon, Color(0.965, 0.982, 0.995, 0.80))
	# 边缘光照
	draw_polyline(left, Color(1.0, 0.985, 0.94, 0.72), 3.0, true)
	draw_polyline(right, Color(0.62, 0.76, 0.88, 0.55), 4.0, true)
	# 压雪纹：中线细纹
	var mid_line := PackedVector2Array()
	for i in c.size():
		mid_line.append(c[i] + Vector2(-2.0, 1.0))
	draw_polyline(mid_line, Color(0.78, 0.88, 0.95, 0.55), 2.0, true)
	# 两条浅压痕
	for off in [-0.32, 0.32]:
		var groove := PackedVector2Array()
		for i in c.size():
			var dir2 := Vector2(0, 1)
			if i > 0 and i < c.size() - 1:
				dir2 = (c[i + 1] - c[i - 1]).normalized()
			var n2 := Vector2(-dir2.y, dir2.x) * -1.0
			groove.append(c[i] + n2 * half[i] * off)
		draw_polyline(groove, Color(0.72, 0.84, 0.93, 0.42), 2.4, true)

	# 橙色雪道标杆（少量、进深感）
	var poles := [[1, -1.0, 15.0], [2, 1.0, 20.0], [3, 1.0, 20.0], [4, -1.0, 26.0], [5, 1.0, 32.0], [7, -1.0, 38.0]]
	for pl in poles:
		var idx: int = pl[0]
		var side: float = pl[1]
		var ph: float = pl[2]
		var pos: Vector2 = c[idx] + Vector2(1, 0) * (half[idx] * side * 1.06)
		# 雪堆
		_soft(Rect2(pos.x - 12.0, pos.y - 7.0, 24.0, 12.0), Color(0.35, 0.47, 0.60, 0.32))
		draw_line(pos + Vector2(0, 3.5), pos, Color(0.97, 0.99, 1.0, 0.95), 2.2, true)
		draw_line(pos, pos + Vector2(0, -ph), Color(0.95, 0.42, 0.18, 0.97), 2.2, true)
		draw_line(pos + Vector2(0, -ph), pos + Vector2(0, -ph - 4.0), Color(0.16, 0.20, 0.24, 0.95), 2.6, true)
		draw_line(pos + Vector2(0, -ph * 0.55), pos + Vector2(0, -ph * 0.55 - 4.0), Color(0.99, 0.95, 0.88, 0.95), 3.8, true)


func _draw_trees() -> void:
	# 中景针叶林：左侧
	var mid_trees := [
		[24, 724, 160, 0.46], [68, 710, 118, 0.46], [108, 726, 180, 0.50], [150, 704, 112, 0.44],
		[188, 716, 144, 0.48], [224, 700, 96, 0.44], [262, 712, 118, 0.46], [304, 692, 80, 0.44],
		[342, 704, 92, 0.44], [376, 688, 70, 0.42],
	]
	for t in mid_trees:
		_pine(Vector2(t[0], t[1]), t[2], t[3], Color(0.055, 0.16, 0.195, 1.0), Color(0.80, 0.87, 0.90, 0.33))
	# 中景针叶林：右侧
	var right_trees := [
		[1390, 682, 86, 0.44], [1428, 672, 104, 0.46], [1470, 686, 128, 0.47],
		[1512, 668, 98, 0.45], [1552, 684, 148, 0.48], [1590, 664, 112, 0.46],
	]
	for t in right_trees:
		_pine(Vector2(t[0], t[1]), t[2], t[3], Color(0.055, 0.15, 0.185, 1.0), Color(0.88, 0.82, 0.74, 0.34))

	# 左前景的大云杉（给 HUD 左下角做深色衬底）
	_pine(Vector2(22, 950), 372, 0.44, Color(0.030, 0.095, 0.125, 1.0), Color(0.94, 0.82, 0.68, 0.28))
	_pine(Vector2(84, 968), 440, 0.47, Color(0.026, 0.085, 0.113, 1.0), Color(0.94, 0.82, 0.68, 0.26))
	_pine(Vector2(150, 944), 320, 0.45, Color(0.032, 0.098, 0.128, 1.0), Color(0.94, 0.82, 0.68, 0.24))
	_pine(Vector2(204, 956), 270, 0.43, Color(0.036, 0.105, 0.135, 1.0), Color(0.94, 0.82, 0.68, 0.22))
	# 右侧画框边缘一株，避免右侧过空
	_pine(Vector2(1624, 962), 348, 0.43, Color(0.028, 0.09, 0.12, 1.0), Color(0.94, 0.82, 0.68, 0.26))


func _pine(base: Vector2, height: float, spread: float, dark: Color, snow: Color) -> void:
	# 树干
	draw_line(base, base - Vector2(0, height * 0.84), Color(0.085, 0.072, 0.06, dark.a), maxf(1.4, height * 0.026), true)
	var tiers := 7
	for i in tiers:
		var t := float(i) / float(tiers - 1)
		var y_center := base.y - height * (0.10 + 0.74 * t)
		var tier_h := height * (0.31 - 0.11 * t)
		var half_w := spread * height * (0.55 * (1.0 - 0.72 * t)) + height * 0.018
		var tip := Vector2(base.x + 0.03 * height * (1.0 - t), y_center - tier_h * 0.66)
		var pts := PackedVector2Array([
			tip,
			Vector2(base.x + half_w * 0.30, y_center - tier_h * 0.24),
			Vector2(base.x + half_w, y_center + tier_h * 0.20),
			Vector2(base.x + half_w * 0.46, y_center + tier_h * 0.14),
			Vector2(base.x + half_w * 0.62, y_center + tier_h * 0.44),
			Vector2(base.x, y_center + tier_h * 0.30),
			Vector2(base.x - half_w * 0.62, y_center + tier_h * 0.44),
			Vector2(base.x - half_w * 0.46, y_center + tier_h * 0.14),
			Vector2(base.x - half_w, y_center + tier_h * 0.20),
			Vector2(base.x - half_w * 0.30, y_center - tier_h * 0.24),
		])
		draw_colored_polygon(pts, dark)
		# 枝头受光 / 积雪（右侧为主）
		if snow.a > 0.0:
			draw_polyline(PackedVector2Array([
				tip,
				Vector2(base.x + half_w * 0.30, y_center - tier_h * 0.24),
				Vector2(base.x + half_w * 0.86, y_center + tier_h * 0.12),
			]), snow, maxf(1.0, height * 0.012), true)


func _draw_atmosphere() -> void:
	# 飘雪（远处细、近处大且虚）
	var rng := RandomNumberGenerator.new()
	rng.seed = 451
	for i in 46:
		var x := rng.randf_range(0.0, 1600.0)
		var y := rng.randf_range(0.0, 900.0)
		if y > 610.0 and y < 690.0:
			continue
		var r := rng.randf_range(0.9, 2.4)
		draw_circle(Vector2(x, y), r, Color(1.0, 0.98, 0.95, rng.randf_range(0.16, 0.46)))
	for i in 14:
		var x2 := rng.randf_range(0.0, 1600.0)
		var y2 := rng.randf_range(0.0, 900.0)
		_soft(Rect2(x2, y2, rng.randf_range(7.0, 15.0), rng.randf_range(7.0, 15.0)), Color(1.0, 0.97, 0.92, rng.randf_range(0.12, 0.26)))

	# 边角暗角 + 画面顶部压暗（让 HUD 更清晰，同时保留山景通透）
	_soft(Rect2(-460, -380, 1200, 1000), Color(0.02, 0.05, 0.10, 0.36))
	_soft(Rect2(1080, -360, 1000, 900), Color(0.02, 0.05, 0.10, 0.26))
	_soft(Rect2(-420, 500, 900, 700), Color(0.02, 0.045, 0.085, 0.30))
	_grad_y(Rect2(0, 0, 1600, 150), Color(0.015, 0.035, 0.07, 0.30), Color(0.015, 0.035, 0.07, 0.0))
	_grad_y(Rect2(0, 710, 1600, 190), Color(0.015, 0.03, 0.055, 0.0), Color(0.015, 0.03, 0.055, 0.42))
