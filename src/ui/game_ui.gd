class_name GameUI
extends CanvasLayer
## Alpine Snowboard — 极简高山风格中文 HUD 与暂停菜单。
##
## 设计：雪白 / 冰蓝 / 深岩灰 + 少量暖橙；全部界面由代码矢量自绘，
## 仅使用项目内置字体，不依赖任何外部图片。
##
## 与主控制器的边界：
## - 数据通过 set_hud(data) 写入；暂停由 set_paused(bool) 开合。
## - Esc 的开合由主控制器处理；本类只处理暂停菜单内的鼠标点击、
##   悬停与键盘导航（Tab / 方向键 / Enter / Space）。
## - 暂停时本类会把鼠标设为可见，并恢复默认指针；恢复时鼠标隐藏
##   由主控制器负责。
## - 交互通过信号回传：resume_requested / restart_requested / quit_requested /
##   quality_changed(level) / volume_changed(value)。本类不会自行退出、
##   重开或解除暂停。

signal resume_requested
signal restart_requested
signal quit_requested
signal quality_changed(level: int)
signal volume_changed(value: float)

const NOTO_FONT_PATH := "res://assets/fonts/NotoSansSC-Variable.ttf"
const BARLOW_FONT_PATH := "res://assets/fonts/BarlowCondensed-SemiBold.ttf"

# —— 调色板（雪白 / 冰蓝 / 深岩灰 + 少量暖橙）——
const COL_SNOW := Color("f5f9fc")
const COL_ICE := Color("a9d4f0")
const COL_ICE_BRIGHT := Color("d8edfb")
const COL_ORANGE := Color("ff7b3f")
const COL_ORANGE_LIGHT := Color("ff9a66")
const COL_ORANGE_DEEP := Color("ef6a2e")
const COL_INK := Color("15212c")
const COL_INK_SOFT := Color("5e7080")
const COL_PAPER := Color("f2f7fa")
const COL_BLUE := Color("2f8cff")
const COL_RED := Color("e5483d")
const COL_BLACK := Color("141a22")
const COL_PANEL := Color(0.031, 0.060, 0.091, 1.0)

# —— 菜单焦点 / 按钮编号 ——
const FOCUS_CONTINUE := 0
const FOCUS_RESTART := 1
const FOCUS_QUALITY := 2
const FOCUS_VOLUME := 3
const FOCUS_QUIT := 4
const FOCUS_COUNT := 5

const QUALITY_NAMES: Array[String] = ["低", "中", "高", "极高"]
const QUALITY_DESC: Array[String] = ["省电优先", "流畅优先", "平衡推荐", "极致细节"]

const HUD_SPEED_MAX := 100.0
const HUD_ALT_MIN := 800.0
const HUD_ALT_MAX := 3200.0

const INTRO_IN := 0.55
const INTRO_HOLD := 2.10
const INTRO_OUT := 0.85

const PAUSE_BLUR_SHADER := """shader_type canvas_item;
uniform sampler2D screen_texture : hint_screen_texture, filter_linear_mipmap, repeat_disable;

void fragment() {
	vec2 uv = SCREEN_UV;
	vec2 px = SCREEN_PIXEL_SIZE;
	vec3 c = textureLod(screen_texture, uv, 2.3).rgb * 0.36;
	c += textureLod(screen_texture, uv + vec2(7.0, 0.0) * px, 2.3).rgb * 0.16;
	c += textureLod(screen_texture, uv - vec2(7.0, 0.0) * px, 2.3).rgb * 0.16;
	c += textureLod(screen_texture, uv + vec2(0.0, 7.0) * px, 2.3).rgb * 0.16;
	c += textureLod(screen_texture, uv - vec2(0.0, 7.0) * px, 2.3).rgb * 0.16;
	float luma = dot(c, vec3(0.2126, 0.7152, 0.0722));
	c = mix(c, vec3(luma), 0.20);
	c = mix(c, vec3(0.036, 0.062, 0.096), 0.48);
	float d = distance(uv, vec2(0.5, 0.47));
	c *= 1.0 - smoothstep(0.36, 0.90, d) * 0.34;
	COLOR = vec4(c, 1.0);
}
"""


class PaintControl extends Control:
	var paint_callable: Callable = Callable()
	var gui_callable: Callable = Callable()

	func _draw() -> void:
		if paint_callable.is_valid():
			paint_callable.call(self)

	func _gui_input(event: InputEvent) -> void:
		if gui_callable.is_valid():
			gui_callable.call(event)

	func _notification(what: int) -> void:
		if what == NOTIFICATION_RESIZED:
			queue_redraw()


# —— 构建状态 ——
var _built := false
var _hud_layer: PaintControl
var _blur_rect: ColorRect
var _pause_layer: PaintControl
var _toast_layer: PaintControl

# —— 字体 ——
var _noto_src: Font
var _barlow_src: Font
var _wght_tag: int = 0
var _font_cache: Dictionary = {}
var _soft_dark_tex: GradientTexture2D

# —— 设置 ——
var _quality: int = 2
var _volume: float = 0.8

# —— 暂停 / 动画 ——
var _paused := false
var _hud_alpha := 1.0
var _pause_anim := 0.0

# —— HUD 数据与平滑值 ——
var _hud: Dictionary = {}
var _hud_started := false
var _speed_disp := 0.0
var _speed_target := 0.0
var _alt_disp := 0.0
var _alt_target := 0.0

# —— 雪道切换交叉淡化 ——
var _trail_key := ""
var _trail_old: Dictionary = {}
var _trail_blend := 1.0

# —— 上下文提示 ——
var _hint_alpha := 0.0
var _hint_shown := ""

# —— 顶部通知队列 ——
var _toast_queue: Array[Dictionary] = []
var _toast_active := false
var _toast_text := ""
var _toast_t := 0.0
var _toast_dur := 0.0
var _toast_alpha := 0.0

# —— 开场标题卡 ——
var _intro_active := false
var _intro_t := 0.0
var _intro_title := ""
var _intro_subtitle := ""

# —— 暂停菜单交互 ——
var _hover := -1
var _focus := FOCUS_CONTINUE
var _keyboard_focus := false
var _pressed := -1
var _slider_drag := false
var _quality_hover_seg := -1


func _init() -> void:
	layer = 20
	process_mode = Node.PROCESS_MODE_ALWAYS
	_hud = _default_hud()
	_trail_key = _make_trail_key(_hud)


func _ready() -> void:
	process_mode = Node.PROCESS_MODE_ALWAYS
	_ensure_built()
	if _paused:
		_show_pause()
	set_process(true)


# =============================================================================
#  公共接口
# =============================================================================

## 写入 HUD 数据。允许只传部分键（未传的键沿用上一次的值）；可每帧调用。
func set_hud(data: Dictionary) -> void:
	if data == null:
		return
	var d: Dictionary = _hud.duplicate()
	for key in data.keys():
		d[key] = data[key]

	d["speed_kmh"] = clampf(float(d.get("speed_kmh", 0.0)), 0.0, 999.0)
	d["altitude"] = float(d.get("altitude", 0.0))
	d["trail_number"] = int(d.get("trail_number", 0))
	var tn := str(d.get("trail_name", "")).strip_edges()
	if tn == "":
		tn = "阿尔卑斯雪道"
	d["trail_name"] = tn
	d["trail_en"] = str(d.get("trail_en", "")).strip_edges()
	var dk := str(d.get("difficulty_key", "blue")).to_lower().strip_edges()
	if not dk in ["blue", "red", "black"]:
		dk = "blue"
	d["difficulty_key"] = dk
	var diff := str(d.get("difficulty", "")).strip_edges()
	if diff == "":
		diff = _default_difficulty(dk)
	d["difficulty"] = diff
	d["on_trail"] = bool(d.get("on_trail", true))
	d["lift_name"] = str(d.get("lift_name", "")).strip_edges()
	var md := str(d.get("mode", "ski")).to_lower().strip_edges()
	if not md in ["ski", "lift_wait", "lift_ride", "recover"]:
		md = "ski"
	d["mode"] = md
	d["hint"] = str(d.get("hint", "")).strip_edges()
	d["hint_visible"] = bool(d.get("hint_visible", false))
	d["fps"] = maxi(0, int(d.get("fps", 0)))
	d["auto_recover_text"] = str(d.get("auto_recover_text", "")).strip_edges()

	var trail_key := _make_trail_key(d)
	if _built and _hud_started and trail_key != _trail_key:
		_trail_old = _trail_snapshot(_hud)
		_trail_blend = 0.0
	_trail_key = trail_key

	_hud = d
	_speed_target = float(d["speed_kmh"])
	_alt_target = float(d["altitude"])
	if not _hud_started:
		_hud_started = true
		_speed_disp = _speed_target
		_alt_disp = _alt_target
	elif not _built:
		_speed_disp = _speed_target
		_alt_disp = _alt_target


## 显示 / 隐藏暂停菜单；带淡入淡出，HUD 同步淡出。
func set_paused(paused: bool) -> void:
	paused = paused == true
	if _paused == paused:
		# 重复设置同一状态时保持幂等；若已暂停但层尚未显示则补齐。
		if _built and paused and not _pause_layer.visible:
			_show_pause()
		return
	_paused = paused
	if not _built:
		return
	if paused:
		_show_pause()
	else:
		_pause_layer.mouse_filter = Control.MOUSE_FILTER_IGNORE
		_pressed = -1
		_slider_drag = false
		_keyboard_focus = false
		_hover = -1
		_quality_hover_seg = -1
		Input.set_default_cursor_shape(Input.CURSOR_ARROW)
		# 主控制器会隐藏鼠标；这里只清理交互状态。
		if _pause_anim <= 0.0001:
			_pause_layer.visible = false
			_blur_rect.visible = false
			_pause_layer.modulate.a = 0.0
			_blur_rect.modulate.a = 0.0


## 启动 / 转场时的开场标题卡：自动淡入、停留、淡出，不拦截任何输入。
func show_intro(title: String, subtitle: String) -> void:
	var tt := title.strip_edges()
	if tt == "":
		tt = "ALPINE SNOWBOARD"
	_intro_title = tt
	_intro_subtitle = subtitle.strip_edges()
	_intro_active = true
	_intro_t = 0.0
	if _built:
		_hud_layer.queue_redraw()


## 轻量顶部通知；多次调用按队列依次展示。seconds 为停留时长（含淡出）。
func notify(text: String, seconds: float = 2.5) -> void:
	var tt := text.strip_edges()
	if tt == "":
		return
	var dur := clampf(seconds, 0.8, 12.0)
	if _toast_active and _toast_text == tt:
		_toast_t = 0.0
		_toast_dur = dur
		return
	if _toast_queue.size() >= 6:
		_toast_queue.pop_front()
	_toast_queue.append({"text": tt, "seconds": dur})


## 当前画质档位：0 低 / 1 中 / 2 高（默认）/ 3 极高。
func get_quality() -> int:
	return _quality


## 当前主音量：0..1（默认 0.8）。
func get_volume() -> float:
	return _volume


## 从存档 / 主控制器同步设置，不触发信号。
func apply_settings(quality: int, volume: float) -> void:
	_quality = clampi(int(quality), 0, 3)
	_volume = clampf(float(volume), 0.0, 1.0)
	if _built and _pause_layer != null:
		_pause_layer.queue_redraw()


# =============================================================================
#  每帧动画
# =============================================================================

func _process(delta: float) -> void:
	if not _built:
		return
	delta = clampf(delta, 0.0, 0.1)

	# 暂停层淡入淡出 + 轻微上浮
	var p_target := 1.0 if _paused else 0.0
	if not is_equal_approx(_pause_anim, p_target):
		_pause_anim = move_toward(_pause_anim, p_target, delta * 6.0)
		var eased := _ease_out_cubic(_pause_anim)
		_pause_layer.modulate.a = eased
		_blur_rect.modulate.a = eased
		if _pause_anim <= 0.0001 and not _paused:
			_pause_anim = 0.0
			_pause_layer.visible = false
			_blur_rect.visible = false
			_pause_layer.modulate.a = 0.0
			_blur_rect.modulate.a = 0.0

	# HUD 在暂停时淡出
	var h_target := 0.0 if _paused else 1.0
	if not is_equal_approx(_hud_alpha, h_target):
		_hud_alpha = move_toward(_hud_alpha, h_target, delta * 7.5)
	_hud_layer.modulate.a = _hud_alpha
	_hud_layer.visible = _hud_alpha > 0.001

	# 速度 / 海拔平滑
	_speed_disp = lerpf(_speed_disp, _speed_target, 1.0 - exp(-delta * 8.0))
	if absf(_speed_disp - _speed_target) < 0.04:
		_speed_disp = _speed_target
	_alt_disp = lerpf(_alt_disp, _alt_target, 1.0 - exp(-delta * 10.0))
	if absf(_alt_disp - _alt_target) < 0.75:
		_alt_disp = _alt_target

	# 雪道切换交叉淡化
	if _trail_blend < 1.0:
		_trail_blend = minf(1.0, _trail_blend + delta / 0.28)

	# 上下文提示：文案变化时先淡出再淡入
	var hint_text := str(_hud.get("hint", ""))
	var want_hint: bool = bool(_hud.get("hint_visible", false)) and hint_text != "" and not _paused
	if want_hint and _hint_shown != hint_text:
		if _hint_alpha <= 0.03:
			_hint_shown = hint_text
		else:
			want_hint = false
	_hint_alpha = move_toward(_hint_alpha, 1.0 if want_hint else 0.0, delta * (7.0 if want_hint else 10.0))

	# 开场标题卡计时
	if _intro_active:
		_intro_t += delta
		if _intro_t >= INTRO_IN + INTRO_HOLD + INTRO_OUT:
			_intro_active = false

	# 顶部通知
	_update_toast(delta)

	# 重绘
	if _hud_layer.visible:
		_hud_layer.queue_redraw()
	if _pause_layer.visible:
		_pause_layer.queue_redraw()
	if _toast_alpha > 0.001 and _toast_text != "":
		_toast_layer.visible = true
		_toast_layer.modulate.a = clampf(_toast_alpha, 0.0, 1.0)
		_toast_layer.queue_redraw()
	elif _toast_layer.visible:
		_toast_layer.visible = false
		_toast_layer.modulate.a = 0.0


func _update_toast(delta: float) -> void:
	if not _toast_active:
		if not _toast_queue.is_empty():
			var item: Dictionary = _toast_queue.pop_front()
			_toast_text = str(item.get("text", ""))
			_toast_dur = float(item.get("seconds", 2.5))
			_toast_t = 0.0
			_toast_active = _toast_text != ""
			_toast_alpha = 0.0
	if not _toast_active:
		_toast_alpha = 0.0
		return
	_toast_t += delta
	var fin := 0.26
	var fout := 0.36
	if _toast_t < fin:
		_toast_alpha = smoothstep(0.0, fin, _toast_t)
	elif _toast_t > _toast_dur:
		_toast_alpha = 1.0 - smoothstep(_toast_dur, _toast_dur + fout, _toast_t)
	else:
		_toast_alpha = 1.0
	if _toast_t >= _toast_dur + fout:
		_toast_active = false
		_toast_alpha = 0.0
		_toast_text = ""


# =============================================================================
#  构建界面层
# =============================================================================

func _ensure_built() -> void:
	if _built or not is_inside_tree():
		return
	_load_fonts()
	_build_soft_texture()
	_build_layers()
	_built = true
	if _paused:
		_show_pause()


func _load_fonts() -> void:
	if _noto_src != null and _barlow_src != null:
		return
	_wght_tag = TextServerManager.get_primary_interface().name_to_tag("wght")
	var n := load(NOTO_FONT_PATH)
	if n is Font:
		_noto_src = n
	if _noto_src == null:
		_noto_src = ThemeDB.fallback_font
	var b := load(BARLOW_FONT_PATH)
	if b is Font:
		_barlow_src = b
	if _barlow_src == null:
		_barlow_src = _noto_src
	_font_cache.clear()


func _build_layers() -> void:
	_hud_layer = PaintControl.new()
	_hud_layer.name = "HudLayer"
	_hud_layer.mouse_filter = Control.MOUSE_FILTER_IGNORE
	_hud_layer.paint_callable = Callable(self, "_draw_hud")
	add_child(_hud_layer)
	_hud_layer.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)

	_blur_rect = ColorRect.new()
	_blur_rect.name = "PauseBackdrop"
	_blur_rect.mouse_filter = Control.MOUSE_FILTER_IGNORE
	_blur_rect.visible = false
	_blur_rect.modulate.a = 0.0
	var shader := Shader.new()
	shader.code = PAUSE_BLUR_SHADER
	var mat := ShaderMaterial.new()
	mat.shader = shader
	_blur_rect.material = mat
	add_child(_blur_rect)
	_blur_rect.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)

	_pause_layer = PaintControl.new()
	_pause_layer.name = "PauseLayer"
	# 暂停层显式声明 ALWAYS：即使 SceneTree.paused = true，菜单动画与输入仍然生效。
	_pause_layer.process_mode = Node.PROCESS_MODE_ALWAYS
	_pause_layer.mouse_filter = Control.MOUSE_FILTER_IGNORE
	_pause_layer.visible = false
	_pause_layer.paint_callable = Callable(self, "_draw_pause")
	_pause_layer.gui_callable = Callable(self, "_on_pause_gui")
	add_child(_pause_layer)
	_pause_layer.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)

	_toast_layer = PaintControl.new()
	_toast_layer.name = "ToastLayer"
	_toast_layer.mouse_filter = Control.MOUSE_FILTER_IGNORE
	_toast_layer.visible = false
	_toast_layer.paint_callable = Callable(self, "_draw_toast")
	add_child(_toast_layer)
	_toast_layer.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)

	_hud_layer.modulate.a = _hud_alpha
	_hud_layer.visible = _hud_alpha > 0.001


## HUD 右下角用于托住速度读数的柔和暗角（径向渐变贴图，纯代码生成）。
func _build_soft_texture() -> void:
	if _soft_dark_tex != null:
		return
	var g := Gradient.new()
	g.offsets = PackedFloat32Array([0.0, 0.42, 0.78, 1.0])
	g.colors = PackedColorArray([
		Color(1, 1, 1, 1.0), Color(1, 1, 1, 0.60), Color(1, 1, 1, 0.15), Color(1, 1, 1, 0.0),
	])
	_soft_dark_tex = GradientTexture2D.new()
	_soft_dark_tex.gradient = g
	_soft_dark_tex.width = 256
	_soft_dark_tex.height = 256
	_soft_dark_tex.fill = GradientTexture2D.FILL_RADIAL
	_soft_dark_tex.fill_from = Vector2(0.5, 0.5)
	_soft_dark_tex.fill_to = Vector2(1.0, 0.5)


func _show_pause() -> void:
	if _pause_layer == null:
		return
	_pause_layer.visible = true
	_blur_rect.visible = true
	_pause_layer.mouse_filter = Control.MOUSE_FILTER_STOP
	_hover = -1
	_quality_hover_seg = -1
	_pressed = -1
	_slider_drag = false
	_keyboard_focus = false
	_focus = FOCUS_CONTINUE
	Input.mouse_mode = Input.MOUSE_MODE_VISIBLE
	Input.set_default_cursor_shape(Input.CURSOR_ARROW)


# =============================================================================
#  暂停菜单交互
# =============================================================================

func _on_pause_gui(event: InputEvent) -> void:
	if not _paused or _pause_layer == null:
		return
	if event is InputEventMouseMotion:
		var mm := event as InputEventMouseMotion
		_keyboard_focus = false
		_update_hover(mm.position)
		if _slider_drag:
			_set_volume_from_x(mm.position.x)
		_pause_layer.queue_redraw()
		_pause_layer.accept_event()
	elif event is InputEventMouseButton:
		var mb := event as InputEventMouseButton
		if mb.button_index != MOUSE_BUTTON_LEFT:
			return
		_keyboard_focus = false
		if mb.pressed:
			_update_hover(mb.position)
			_handle_pointer_down(mb.position)
		else:
			_handle_pointer_up(mb.position)
			if _paused:
				_update_hover(mb.position)
		_pause_layer.queue_redraw()
		_pause_layer.accept_event()


func _unhandled_input(event: InputEvent) -> void:
	if not _paused or not _built:
		return
	if not (event is InputEventKey):
		return
	var ke := event as InputEventKey
	if not ke.pressed or ke.echo:
		return
	var handled := true
	match ke.keycode:
		KEY_TAB:
			_move_focus(-1 if ke.shift_pressed else 1)
		KEY_DOWN:
			_move_focus(1)
		KEY_UP:
			_move_focus(-1)
		KEY_LEFT:
			if _focus == FOCUS_QUALITY:
				_select_quality(_quality - 1)
			elif _focus == FOCUS_VOLUME:
				_commit_volume(_volume - 0.05)
			else:
				handled = false
		KEY_RIGHT:
			if _focus == FOCUS_QUALITY:
				_select_quality(_quality + 1)
			elif _focus == FOCUS_VOLUME:
				_commit_volume(_volume + 0.05)
			else:
				handled = false
		KEY_ENTER, KEY_KP_ENTER, KEY_SPACE:
			match _focus:
				FOCUS_CONTINUE:
					_activate(FOCUS_CONTINUE)
				FOCUS_RESTART:
					_activate(FOCUS_RESTART)
				FOCUS_QUIT:
					_activate(FOCUS_QUIT)
				FOCUS_QUALITY:
					_select_quality((_quality + 1) % 4)
				_:
					pass
		_:
			handled = false
	if handled:
		_keyboard_focus = true
		_hover = -1
		_quality_hover_seg = -1
		Input.set_default_cursor_shape(Input.CURSOR_ARROW)
		_pause_layer.queue_redraw()
		get_viewport().set_input_as_handled()


func _move_focus(dir: int) -> void:
	_focus = posmod(_focus + dir, FOCUS_COUNT)


func _update_hover(mp: Vector2) -> void:
	var L: Dictionary = _pause_layout()
	_quality_hover_seg = -1
	var new_hover := -1
	var cont: Rect2 = L["continue"]
	var rest: Rect2 = L["restart"]
	var quit: Rect2 = L["quit"]
	var vhit: Rect2 = L["volume_hit"]
	var qtrack: Rect2 = L["quality_track"]
	if cont.has_point(mp):
		new_hover = FOCUS_CONTINUE
	elif rest.has_point(mp):
		new_hover = FOCUS_RESTART
	elif quit.has_point(mp):
		new_hover = FOCUS_QUIT
	elif vhit.has_point(mp):
		new_hover = FOCUS_VOLUME
	elif qtrack.grow(5.0 * float(L["s"])).has_point(mp):
		new_hover = FOCUS_QUALITY
		var segs: Array = L["quality_segs"]
		for i in segs.size():
			var seg: Rect2 = segs[i]
			if seg.has_point(mp):
				_quality_hover_seg = i
	_hover = new_hover
	Input.set_default_cursor_shape(Input.CURSOR_POINTING_HAND if new_hover != -1 else Input.CURSOR_ARROW)


func _handle_pointer_down(mp: Vector2) -> void:
	var L: Dictionary = _pause_layout()
	_pressed = -1
	_slider_drag = false
	var cont: Rect2 = L["continue"]
	var rest: Rect2 = L["restart"]
	var quit: Rect2 = L["quit"]
	var qtrack: Rect2 = L["quality_track"]
	var vhit: Rect2 = L["volume_hit"]
	if cont.has_point(mp):
		_pressed = FOCUS_CONTINUE
		_focus = FOCUS_CONTINUE
	elif rest.has_point(mp):
		_pressed = FOCUS_RESTART
		_focus = FOCUS_RESTART
	elif quit.has_point(mp):
		_pressed = FOCUS_QUIT
		_focus = FOCUS_QUIT
	elif qtrack.grow(5.0 * float(L["s"])).has_point(mp):
		_pressed = FOCUS_QUALITY
		_focus = FOCUS_QUALITY
		var segs: Array = L["quality_segs"]
		for i in segs.size():
			var seg: Rect2 = segs[i]
			if seg.has_point(mp):
				_select_quality(i)
	elif vhit.has_point(mp):
		_pressed = FOCUS_VOLUME
		_focus = FOCUS_VOLUME
		_slider_drag = true
		_set_volume_from_x(mp.x)


func _handle_pointer_up(mp: Vector2) -> void:
	var was_pressed := _pressed
	if _slider_drag:
		_slider_drag = false
		_pressed = -1
		return
	_pressed = -1
	if was_pressed < 0:
		return
	var L: Dictionary = _pause_layout()
	var hit := false
	match was_pressed:
		FOCUS_CONTINUE:
			var r: Rect2 = L["continue"]
			hit = r.has_point(mp)
		FOCUS_RESTART:
			var r: Rect2 = L["restart"]
			hit = r.has_point(mp)
		FOCUS_QUIT:
			var r: Rect2 = L["quit"]
			hit = r.has_point(mp)
		FOCUS_QUALITY:
			var r: Rect2 = L["quality_track"]
			hit = r.grow(5.0 * float(L["s"])).has_point(mp)
		FOCUS_VOLUME:
			var r: Rect2 = L["volume_hit"]
			hit = r.has_point(mp)
	if hit:
		_activate(was_pressed)


func _activate(id: int) -> void:
	match id:
		FOCUS_CONTINUE:
			resume_requested.emit()
		FOCUS_RESTART:
			restart_requested.emit()
		FOCUS_QUIT:
			quit_requested.emit()
		_:
			pass


func _select_quality(idx: int) -> void:
	idx = clampi(idx, 0, 3)
	if idx == _quality:
		return
	_quality = idx
	if _built and _pause_layer != null:
		_pause_layer.queue_redraw()
	quality_changed.emit(idx)


func _set_volume_from_x(x: float) -> void:
	var L: Dictionary = _pause_layout()
	var tr: Rect2 = L["volume_track"]
	var t := clampf((x - tr.position.x) / maxf(tr.size.x, 1.0), 0.0, 1.0)
	_commit_volume(roundf(t * 100.0) / 100.0)


func _commit_volume(v: float) -> void:
	v = clampf(v, 0.0, 1.0)
	v = roundf(v * 100.0) / 100.0
	if absf(v - _volume) < 0.0005:
		return
	_volume = v
	if _built and _pause_layer != null:
		_pause_layer.queue_redraw()
	volume_changed.emit(_volume)


# =============================================================================
#  布局（以 1600x900 为设计基准，按 min(w/1600, h/900) 等比缩放）
# =============================================================================

func _pause_layout() -> Dictionary:
	var w := 1600.0
	var h := 900.0
	if _pause_layer != null:
		w = maxf(_pause_layer.size.x, 1.0)
		h = maxf(_pause_layer.size.y, 1.0)
	var s := _ui_scale(w, h)
	var cw := 1000.0 * s
	var ch := 516.0 * s
	var slide := (1.0 - _ease_out_cubic(_pause_anim)) * 18.0 * s
	var cx := (w - cw) * 0.5
	var cy := (h - ch) * 0.5 + slide

	var left_w := 356.0 * s
	var pad_r := 46.0 * s
	var rx := cx + left_w + pad_r
	var rr := cx + cw - pad_r
	var rw := rr - rx

	var seg_total := 272.0 * s
	var seg_x := rr - seg_total
	var seg_y := cy + 260.0 * s
	var seg_h := 40.0 * s
	var seg_w := 66.0 * s
	var segs: Array[Rect2] = []
	for i in 4:
		segs.append(Rect2(seg_x + 4.0 * s + i * seg_w, seg_y + 4.0 * s, seg_w, seg_h - 8.0 * s))

	var slider_top := cy + 350.0 * s
	var track_y := cy + 369.0 * s

	return {
		"s": s, "w": w, "h": h,
		"card": Rect2(cx, cy, cw, ch),
		"left": Rect2(cx, cy, left_w, ch),
		"left_x": cx, "left_right": cx + left_w,
		"rx": rx, "rr": rr, "rw": rw,
		"continue": Rect2(rx, cy + 92.0 * s, rw, 58.0 * s),
		"restart": Rect2(rx, cy + 162.0 * s, rw, 46.0 * s),
		"div1_y": cy + 234.0 * s,
		"quality_row": Rect2(rx, cy + 256.0 * s, rw, 44.0 * s),
		"quality_track": Rect2(seg_x, seg_y, seg_total, seg_h),
		"quality_segs": segs,
		"volume_row_y": cy + 322.0 * s,
		"volume_track": Rect2(rx, track_y, rw, 6.0 * s),
		"volume_hit": Rect2(rx - 8.0 * s, slider_top, rw + 16.0 * s, 42.0 * s),
		"div2_y": cy + 414.0 * s,
		"footer_y": cy + 438.0 * s,
		"quit": Rect2(rr - 106.0 * s, cy + 438.0 * s, 106.0 * s, 36.0 * s),
	}


# =============================================================================
#  字体与绘制工具
# =============================================================================

func _f(family: StringName, weight: int = 400, spacing: float = 0.0) -> Font:
	var key := "%s|%d|%.2f" % [family, weight, spacing]
	if _font_cache.has(key):
		return _font_cache[key]
	var fv := FontVariation.new()
	if family == &"barlow":
		fv.base_font = _barlow_src
	else:
		fv.base_font = _noto_src
		if _wght_tag != 0:
			fv.variation_opentype = {_wght_tag: weight}
	if absf(spacing) > 0.001:
		fv.spacing_glyph = int(round(spacing))
	_font_cache[key] = fv
	return fv


func _ui_scale(w: float, h: float) -> float:
	return clampf(minf(w / 1600.0, h / 900.0), 0.55, 2.5)


func _ease_out_cubic(x: float) -> float:
	x = clampf(x, 0.0, 1.0)
	var f := 1.0 - x
	return 1.0 - f * f * f


func _alpha(c: Color, a: float) -> Color:
	return Color(c.r, c.g, c.b, c.a * clampf(a, 0.0, 1.0))


func _radii(r: Variant) -> Array:
	if r is Array:
		var arr: Array = r
		if arr.size() >= 4:
			return [int(round(float(arr[0]))), int(round(float(arr[1]))), int(round(float(arr[2]))), int(round(float(arr[3])))]
		if arr.size() == 1:
			var v0 := int(round(float(arr[0])))
			return [v0, v0, v0, v0]
		return [0, 0, 0, 0]
	var v := int(round(float(r)))
	return [v, v, v, v]


func _paint_box(ci: CanvasItem, rect: Rect2, radii: Variant, fill: Color, border: Color = Color(0, 0, 0, 0), bw: int = 0, shadow_color: Color = Color(0, 0, 0, 0), shadow_size: int = 0, shadow_offset: Vector2 = Vector2.ZERO) -> void:
	if rect.size.x <= 0.0 or rect.size.y <= 0.0:
		return
	var sb := StyleBoxFlat.new()
	sb.bg_color = fill
	var rr := _radii(radii)
	sb.corner_radius_top_left = rr[0]
	sb.corner_radius_top_right = rr[1]
	sb.corner_radius_bottom_right = rr[2]
	sb.corner_radius_bottom_left = rr[3]
	if bw > 0:
		sb.border_color = border
		sb.border_width_left = bw
		sb.border_width_top = bw
		sb.border_width_right = bw
		sb.border_width_bottom = bw
	if shadow_size > 0 and shadow_color.a > 0.0:
		sb.shadow_color = shadow_color
		sb.shadow_size = shadow_size
		sb.shadow_offset = shadow_offset
	sb.anti_aliasing = true
	sb.anti_aliasing_size = 0.9
	ci.draw_style_box(sb, rect)


func _circle(ci: CanvasItem, center: Vector2, radius: float, color: Color) -> void:
	if radius <= 0.0:
		return
	_paint_box(ci, Rect2(center - Vector2(radius, radius), Vector2(radius * 2.0, radius * 2.0)), radius, color)


func _grad(ci: CanvasItem, rect: Rect2, top: Color, bottom: Color) -> void:
	var pts := PackedVector2Array([rect.position, Vector2(rect.end.x, rect.position.y), rect.end, Vector2(rect.position.x, rect.end.y)])
	ci.draw_polygon(pts, PackedColorArray([top, top, bottom, bottom]))


func _grad_h(ci: CanvasItem, rect: Rect2, left: Color, right: Color) -> void:
	var pts := PackedVector2Array([rect.position, Vector2(rect.end.x, rect.position.y), rect.end, Vector2(rect.position.x, rect.end.y)])
	ci.draw_polygon(pts, PackedColorArray([left, right, right, left]))


func _tw(font: Font, size: float, text: String) -> float:
	if text == "":
		return 0.0
	return font.get_string_size(text, HORIZONTAL_ALIGNMENT_LEFT, -1, int(round(size))).x


func _mid_baseline(font: Font, size: float, center_y: float) -> float:
	var fs := int(round(size))
	return center_y + (font.get_ascent(fs) - font.get_descent(fs)) * 0.5


func _txt_l(ci: CanvasItem, font: Font, x: float, baseline: float, text: String, size: float, color: Color, shadow: Color = Color(0, 0, 0, 0), shadow_offset: Vector2 = Vector2.ZERO) -> float:
	if text == "":
		return 0.0
	var fs := int(round(size))
	if shadow.a > 0.0:
		ci.draw_string(font, Vector2(x, baseline) + shadow_offset, text, HORIZONTAL_ALIGNMENT_LEFT, -1, fs, shadow)
	ci.draw_string(font, Vector2(x, baseline), text, HORIZONTAL_ALIGNMENT_LEFT, -1, fs, color)
	return _tw(font, size, text)


func _txt_r(ci: CanvasItem, font: Font, right_x: float, baseline: float, text: String, size: float, color: Color, shadow: Color = Color(0, 0, 0, 0), shadow_offset: Vector2 = Vector2.ZERO) -> float:
	var w := _tw(font, size, text)
	if w <= 0.0:
		return 0.0
	_txt_l(ci, font, right_x - w, baseline, text, size, color, shadow, shadow_offset)
	return w


func _txt_c(ci: CanvasItem, font: Font, center_x: float, baseline: float, text: String, size: float, color: Color, shadow: Color = Color(0, 0, 0, 0), shadow_offset: Vector2 = Vector2.ZERO) -> float:
	var w := _tw(font, size, text)
	if w <= 0.0:
		return 0.0
	_txt_l(ci, font, center_x - w * 0.5, baseline, text, size, color, shadow, shadow_offset)
	return w


func _draw_spans_right(ci: CanvasItem, right_x: float, baseline: float, spans: Array, gap: float, leading_dot: Color = Color(0, 0, 0, 0), dot_r: float = 3.0, shadow_color: Color = Color(0, 0, 0, 0), shadow_offset: Vector2 = Vector2.ZERO) -> void:
	var total := 0.0
	if leading_dot.a > 0.0:
		total += dot_r * 2.0 + gap
	for i in spans.size():
		var sp: Dictionary = spans[i]
		total += _tw(sp["font"], float(sp["size"]), str(sp["text"]))
		if i < spans.size() - 1:
			total += gap
	var x := right_x - total
	if leading_dot.a > 0.0:
		_circle(ci, Vector2(x + dot_r, baseline - dot_r - 1.8), dot_r + 3.5, Color(leading_dot.r, leading_dot.g, leading_dot.b, leading_dot.a * 0.16))
		_circle(ci, Vector2(x + dot_r, baseline - dot_r - 1.8), dot_r, leading_dot)
		x += dot_r * 2.0 + gap
	for i in spans.size():
		var sp: Dictionary = spans[i]
		var f: Font = sp["font"]
		var txt := str(sp["text"])
		var fs := float(sp["size"])
		_txt_l(ci, f, x, baseline, txt, fs, sp["color"], shadow_color, shadow_offset)
		x += _tw(f, fs, txt)
		if i < spans.size() - 1:
			x += gap


func _fmt_int(n: int) -> String:
	var raw := str(absi(n))
	var out := ""
	var count := 0
	for i in range(raw.length() - 1, -1, -1):
		out = raw[i] + out
		count += 1
		if count % 3 == 0 and i > 0:
			out = "," + out
	return ("-" if n < 0 else "") + out


func _has_cjk(text: String) -> bool:
	for i in text.length():
		if text.unicode_at(i) >= 0x2E80:
			return true
	return false


func _default_difficulty(key: String) -> String:
	match key:
		"black":
			return "高级"
		"red":
			return "中级"
		_:
			return "初级"


func _difficulty_color(key: String) -> Color:
	match key:
		"red":
			return COL_RED
		"black":
			return COL_BLACK
		_:
			return COL_BLUE


func _default_hud() -> Dictionary:
	return {
		"speed_kmh": 0.0,
		"altitude": 0.0,
		"trail_name": "阿尔卑斯雪道",
		"trail_number": 1,
		"trail_en": "ALPINE RUN",
		"difficulty": "初级",
		"difficulty_key": "blue",
		"on_trail": true,
		"lift_name": "",
		"mode": "ski",
		"hint": "",
		"hint_visible": false,
		"fps": 0,
		"auto_recover_text": "",
	}


func _make_trail_key(d: Dictionary) -> String:
	return "%d|%s|%s|%s|%s" % [int(d.get("trail_number", 0)), str(d.get("trail_name", "")), str(d.get("trail_en", "")), str(d.get("difficulty_key", "blue")), str(d.get("on_trail", true))]


func _trail_snapshot(d: Dictionary) -> Dictionary:
	return {
		"trail_number": d.get("trail_number", 0),
		"trail_name": d.get("trail_name", ""),
		"trail_en": d.get("trail_en", ""),
		"difficulty": d.get("difficulty", ""),
		"difficulty_key": d.get("difficulty_key", "blue"),
		"on_trail": d.get("on_trail", true),
	}


# =============================================================================
#  矢量图标
# =============================================================================

func _emblem(ci: CanvasItem, c: Vector2, r: float, col: Color, accent: Color) -> void:
	ci.draw_arc(c, r, 0.0, TAU, 56, Color(col.r, col.g, col.b, col.a * 0.52), maxf(1.0, r * 0.085), true)
	var pts := PackedVector2Array([
		c + Vector2(-0.55, 0.30) * r,
		c + Vector2(-0.17, -0.16) * r,
		c + Vector2(0.01, 0.08) * r,
		c + Vector2(0.21, -0.10) * r,
		c + Vector2(0.55, 0.30) * r,
	])
	ci.draw_polyline(pts, col, maxf(1.2, r * 0.10), true)
	ci.draw_line(c + Vector2(-0.50, 0.42) * r, c + Vector2(0.50, 0.42) * r, Color(col.r, col.g, col.b, col.a * 0.45), maxf(1.0, r * 0.07), true)
	_circle(ci, c + Vector2(0.29, -0.34) * r, r * 0.135, accent)


func _icon_mountain(ci: CanvasItem, c: Vector2, size: float, col: Color, w: float = 1.6) -> void:
	var pts := PackedVector2Array([
		c + Vector2(-0.50, 0.38) * size,
		c + Vector2(-0.14, -0.28) * size,
		c + Vector2(0.06, 0.08) * size,
		c + Vector2(0.27, -0.12) * size,
		c + Vector2(0.52, 0.38) * size,
	])
	ci.draw_polyline(pts, col, w, true)
	ci.draw_line(c + Vector2(-0.28, 0.02) * size, c + Vector2(-0.13, 0.17) * size, Color(col.r, col.g, col.b, col.a * 0.85), w * 0.82, true)


func _icon_arrow(ci: CanvasItem, c: Vector2, size: float, col: Color, w: float = 2.0) -> void:
	ci.draw_line(c + Vector2(-0.5, 0.0) * size, c + Vector2(0.42, 0.0) * size, col, w, true)
	ci.draw_polyline(PackedVector2Array([
		c + Vector2(0.08, -0.38) * size,
		c + Vector2(0.46, 0.0) * size,
		c + Vector2(0.08, 0.38) * size,
	]), col, w, true)


func _icon_exit(ci: CanvasItem, c: Vector2, size: float, col: Color, w: float = 1.6) -> void:
	ci.draw_polyline(PackedVector2Array([
		c + Vector2(0.18, -0.42) * size,
		c + Vector2(-0.40, -0.42) * size,
		c + Vector2(-0.40, 0.42) * size,
		c + Vector2(0.18, 0.42) * size,
	]), col, w, true)
	ci.draw_line(c + Vector2(-0.08, 0.0) * size, c + Vector2(0.48, 0.0) * size, col, w, true)
	ci.draw_polyline(PackedVector2Array([
		c + Vector2(0.22, -0.27) * size,
		c + Vector2(0.49, 0.0) * size,
		c + Vector2(0.22, 0.27) * size,
	]), col, w, true)


func _focus_ring(ci: CanvasItem, rect: Rect2, radius: float, s: float, color: Color) -> void:
	var grow := 4.0 * s
	var r2 := Rect2(rect.position - Vector2(grow, grow), rect.size + Vector2(grow * 2.0, grow * 2.0))
	_paint_box(ci, r2, radius + grow, Color(0, 0, 0, 0), Color(color.r, color.g, color.b, 0.96), maxi(2, int(round(2.0 * s))))


# =============================================================================
#  HUD 绘制
# =============================================================================

func _draw_hud(ci: Control) -> void:
	if not _built:
		return
	var w := ci.size.x
	var h := ci.size.y
	if w < 16.0 or h < 16.0:
		return
	var s := _ui_scale(w, h)
	_draw_hud_ambient(ci, w, h, s)
	_draw_trail_card(ci, w, h, s)
	_draw_speed_cluster(ci, w, h, s)
	_draw_key_legend(ci, w, h, s)
	_draw_fps(ci, w, h, s)
	_draw_hint(ci, w, h, s)
	_draw_intro(ci, w, h, s)


func _draw_hud_ambient(ci: CanvasItem, w: float, h: float, s: float) -> void:
	var d := Color(0.012, 0.026, 0.045, 1.0)
	_grad(ci, Rect2(0.0, 0.0, w, 168.0 * s), Color(d, 0.26), Color(d, 0.0))
	_grad_h(ci, Rect2(0.0, 0.0, 300.0 * s, h), Color(d, 0.10), Color(d, 0.0))
	_grad_h(ci, Rect2(w - 360.0 * s, 0.0, 360.0 * s, h), Color(d, 0.0), Color(d, 0.13))
	_grad(ci, Rect2(0.0, h - 260.0 * s, w, 260.0 * s), Color(d, 0.0), Color(d, 0.32))
	# 右下角速度区域的柔和暗角：托住白字、细刻度与状态眉题
	if _soft_dark_tex != null:
		ci.draw_texture_rect(_soft_dark_tex, Rect2(w - 560.0 * s, h - 420.0 * s, 660.0 * s, 520.0 * s), false, Color(0.010, 0.022, 0.040, 0.44))


func _draw_trail_card(ci: CanvasItem, w: float, h: float, s: float) -> void:
	var x := 52.0 * s
	var y := 40.0 * s
	var ww := 356.0 * s
	var hh := 158.0 * s
	if w < ww + x * 2.0:
		x = maxf(20.0 * s, (w - ww) * 0.5)
	var rect := Rect2(x, y, ww, hh)
	_paint_box(ci, rect, 20.0 * s, Color(0.030, 0.058, 0.088, 0.74), Color(1, 1, 1, 0.11), maxi(1, int(round(1.0 * s))), Color(0.0, 0.0, 0.0, 0.32), int(round(26.0 * s)), Vector2(0.0, 9.0 * s))
	# 顶部一道极淡的冰蓝高光
	_grad_h(ci, Rect2(rect.position.x + 22.0 * s, rect.position.y + 1.0 * s, ww - 44.0 * s, 1.5 * s), Color(1, 1, 1, 0.0), Color(1, 1, 1, 0.0))

	var col_x := rect.position.x + 96.0 * s
	var col_r := rect.end.x - 20.0 * s
	if _trail_blend < 1.0 and not _trail_old.is_empty():
		_draw_trail_fg(ci, rect, col_x, col_r, _trail_old, 1.0 - _trail_blend, -6.0 * s * (1.0 - _trail_blend), s)
		_draw_trail_fg(ci, rect, col_x, col_r, _hud, _trail_blend, 6.0 * s * (1.0 - _trail_blend), s)
	else:
		_draw_trail_fg(ci, rect, col_x, col_r, _hud, 1.0, 0.0, s)
	_draw_trail_altitude(ci, rect, col_x, col_r, s)


func _draw_trail_fg(ci: CanvasItem, rect: Rect2, col_x: float, col_r: float, d: Dictionary, alpha: float, dy: float, s: float) -> void:
	if alpha <= 0.002:
		return
	var key := str(d.get("difficulty_key", "blue"))
	var dcol := _difficulty_color(key)
	var is_black := key == "black"

	# —— 雪道编号徽标 ——
	var badge := Rect2(rect.position.x + 20.0 * s, rect.position.y + 20.0 * s + dy, 58.0 * s, 78.0 * s)
	var badge_border := Color(1, 1, 1, 0.34 * alpha) if is_black else Color(1, 1, 1, 0.18 * alpha)
	_paint_box(ci, badge, 15.0 * s, Color(dcol.r, dcol.g, dcol.b, alpha), badge_border, maxi(1, int(round(1.0 * s))), Color(0.0, 0.0, 0.0, 0.26 * alpha), int(round(12.0 * s)), Vector2(0.0, 4.0 * s))
	_txt_c(ci, _f(&"barlow", 600, 1.9), badge.position.x + badge.size.x * 0.5, badge.position.y + 20.0 * s, "PISTE", 8.5 * s, Color(1, 1, 1, 0.80 * alpha))
	var num := maxi(0, int(d.get("trail_number", 0)))
	var num_txt := "%02d" % num
	var num_size := 39.0 * s if num < 100 else 27.0 * s
	_txt_c(ci, _f(&"barlow", 600, 0.4), badge.position.x + badge.size.x * 0.5, badge.position.y + 63.0 * s, num_txt, num_size, Color(1, 1, 1, 0.98 * alpha), Color(0.0, 0.0, 0.0, 0.18 * alpha), Vector2(0.0, 1.2 * s))

	# —— 眉题：雪道 / 野雪 ——
	var on_trail := bool(d.get("on_trail", true))
	var eyebrow := "雪道  ·  PISTE" if on_trail else "野雪  ·  FREERIDE"
	_txt_l(ci, _f(&"noto", 600, 1.6), col_x, rect.position.y + 35.0 * s + dy, eyebrow, 11.0 * s, Color(COL_ICE_BRIGHT.r, COL_ICE_BRIGHT.g, COL_ICE_BRIGHT.b, (0.84 if on_trail else 0.94) * alpha))
	# 难度圆标 + 名称
	var f_diff := _f(&"noto", 600, 0.6)
	var diff := str(d.get("difficulty", ""))
	var diff_w := _tw(f_diff, 12.5 * s, diff)
	var diff_right := col_r
	var dot_c := Vector2(diff_right - diff_w - 12.0 * s, rect.position.y + 31.5 * s + dy)
	if is_black:
		_circle(ci, dot_c, 5.4 * s, Color(1, 1, 1, 0.62 * alpha))
		_circle(ci, dot_c, 4.0 * s, Color(0.045, 0.058, 0.074, alpha))
	else:
		_circle(ci, dot_c, 4.0 * s, Color(dcol.r, dcol.g, dcol.b, alpha))
	_txt_r(ci, f_diff, diff_right, rect.position.y + 35.0 * s + dy, diff, 12.5 * s, Color(COL_SNOW.r, COL_SNOW.g, COL_SNOW.b, 0.94 * alpha))

	# —— 雪道名 ——
	var tname := str(d.get("trail_name", ""))
	var f_name := _f(&"noto", 700, 0.8)
	var name_size := 30.0 * s
	var max_name_w := col_r - col_x
	var nw := _tw(f_name, name_size, tname)
	if nw > max_name_w and nw > 0.0:
		name_size = maxf(18.0 * s, name_size * max_name_w / nw)
	_txt_l(ci, f_name, col_x, rect.position.y + 73.0 * s + dy, tname, name_size, Color(COL_SNOW.r, COL_SNOW.g, COL_SNOW.b, 0.98 * alpha))

	# —— 英文名 ——
	var en := str(d.get("trail_en", ""))
	if en != "":
		var f_en := _f(&"noto", 500, 1.8) if _has_cjk(en) else _f(&"barlow", 600, 2.0)
		var en_size := 13.0 * s if _has_cjk(en) else 14.5 * s
		var eww := _tw(f_en, en_size, en)
		if eww > max_name_w and eww > 0.0:
			en_size = maxf(10.0 * s, en_size * max_name_w / eww)
		_txt_l(ci, f_en, col_x, rect.position.y + 95.0 * s + dy, en, en_size, Color(COL_ICE.r, COL_ICE.g, COL_ICE.b, 0.66 * alpha))


func _draw_trail_altitude(ci: CanvasItem, rect: Rect2, col_x: float, col_r: float, s: float) -> void:
	var div_y := rect.position.y + 110.0 * s
	ci.draw_line(Vector2(col_x, div_y), Vector2(col_r, div_y), Color(1, 1, 1, 0.10), maxf(1.0, s), true)
	var cy := rect.position.y + 130.0 * s
	var f_cn := _f(&"noto", 500, 0.9)
	var f_num := _f(&"barlow", 600, 0.5)
	# 山形小图标
	_icon_mountain(ci, Vector2(col_x + 7.0 * s, cy + 0.5 * s), 14.0 * s, Color(COL_ICE_BRIGHT.r, COL_ICE_BRIGHT.g, COL_ICE_BRIGHT.b, 0.86), maxf(1.3, 1.5 * s))
	var tx := col_x + 20.0 * s
	tx += _txt_l(ci, f_cn, tx, _mid_baseline(f_cn, 11.5 * s, cy), "海拔", 11.5 * s, Color(COL_ICE.r, COL_ICE.g, COL_ICE.b, 0.76)) + 8.0 * s
	var alt_txt := _fmt_int(int(round(_alt_disp)))
	tx += _txt_l(ci, f_num, tx, _mid_baseline(f_num, 24.0 * s, cy) + 0.5 * s, alt_txt, 24.0 * s, Color(COL_SNOW.r, COL_SNOW.g, COL_SNOW.b, 0.97)) + 5.0 * s
	_txt_l(ci, f_cn, tx, _mid_baseline(f_cn, 11.0 * s, cy) + 1.0 * s, "m", 11.0 * s, Color(COL_ICE.r, COL_ICE.g, COL_ICE.b, 0.70))

	# 右侧微型海拔刻度：800 m..3200 m
	var rw := 74.0 * s
	var rx0 := col_r - rw
	var frac := clampf((_alt_disp - HUD_ALT_MIN) / (HUD_ALT_MAX - HUD_ALT_MIN), 0.0, 1.0)
	_paint_box(ci, Rect2(rx0, cy - 1.0 * s, rw, 2.0 * s), 1.0 * s, Color(1, 1, 1, 0.16))
	_paint_box(ci, Rect2(rx0, cy - 1.0 * s, maxf(2.0 * s, rw * frac), 2.0 * s), 1.0 * s, Color(COL_ICE_BRIGHT.r, COL_ICE_BRIGHT.g, COL_ICE_BRIGHT.b, 0.74))
	for i in 3:
		var txx := rx0 + rw * float(i) / 2.0
		ci.draw_line(Vector2(txx, cy + 4.0 * s), Vector2(txx, cy + 7.0 * s), Color(1, 1, 1, 0.24), maxf(1.0, s), true)
	var mx := rx0 + rw * frac
	_circle(ci, Vector2(mx, cy), 6.0 * s, Color(COL_ORANGE.r, COL_ORANGE.g, COL_ORANGE.b, 0.22))
	_circle(ci, Vector2(mx, cy), 3.0 * s, COL_ORANGE)
	_circle(ci, Vector2(mx, cy), 1.2 * s, Color(1, 1, 1, 0.92))


func _draw_speed_cluster(ci: CanvasItem, w: float, h: float, s: float) -> void:
	var r := w - 52.0 * s
	var mode := str(_hud.get("mode", "ski"))
	var active := mode == "ski" or mode == "recover"
	var num_alpha := 1.0 if active else 0.62

	# —— 状态眉题 ——
	var f_cn := _f(&"noto", 600, 1.4)
	var f_en := _f(&"barlow", 600, 2.2)
	var spans: Array = []
	var lead_dot := Color(0, 0, 0, 0)
	if mode == "lift_wait" or mode == "lift_ride" or mode == "recover":
		lead_dot = COL_ORANGE
		var primary := "等待缆车"
		var secondary := str(_hud.get("lift_name", ""))
		if mode == "lift_ride":
			primary = "缆车乘坐中"
		elif mode == "recover":
			primary = "调整重心"
			secondary = str(_hud.get("auto_recover_text", ""))
		if mode == "lift_wait" and secondary == "":
			secondary = str(_hud.get("lift_name", ""))
		spans.append({"font": f_cn, "text": primary, "size": 12.5 * s, "color": Color(COL_SNOW.r, COL_SNOW.g, COL_SNOW.b, 0.99)})
		if secondary != "":
			spans.append({"font": _f(&"noto", 500, 0.5), "text": secondary, "size": 12.0 * s, "color": Color(COL_ICE_BRIGHT.r, COL_ICE_BRIGHT.g, COL_ICE_BRIGHT.b, 0.92)})
		_draw_spans_right(ci, r, h - 202.0 * s, spans, 10.0 * s, lead_dot, 3.2 * s, Color(0.0, 0.015, 0.03, 0.55), Vector2(0.0, 1.5 * s))
	else:
		spans.append({"font": f_cn, "text": "滑行速度", "size": 11.5 * s, "color": Color(COL_ICE_BRIGHT.r, COL_ICE_BRIGHT.g, COL_ICE_BRIGHT.b, 0.97)})
		spans.append({"font": f_en, "text": "SPEED", "size": 11.5 * s, "color": Color(COL_ICE.r, COL_ICE.g, COL_ICE.b, 0.88)})
		_draw_spans_right(ci, r, h - 202.0 * s, spans, 10.0 * s, Color(0, 0, 0, 0), 3.0, Color(0.0, 0.015, 0.03, 0.55), Vector2(0.0, 1.5 * s))

	# —— 大号速度数字 ——
	var speed_i := clampi(int(round(_speed_disp)), 0, 999)
	var num_text := str(speed_i)
	var f_num := _f(&"barlow", 600, 0.0)
	var f_unit := _f(&"barlow", 600, 0.9)
	var num_size := 132.0 * s
	var unit_size := 18.0 * s
	var unit_w := _tw(f_unit, unit_size, "km/h")
	var num_w := _tw(f_num, num_size, num_text)
	var num_base := h - 92.0 * s
	var num_right := r - unit_w - 13.0 * s
	var shadow_c := Color(0.0, 0.018, 0.035, 0.44 * num_alpha)
	# 柔和投影 + 主数字
	_txt_r(ci, f_num, num_right, num_base, num_text, num_size, Color(COL_SNOW.r, COL_SNOW.g, COL_SNOW.b, 0.985 * num_alpha), shadow_c, Vector2(0.0, 3.0 * s))
	_txt_r(ci, f_unit, r, h - 97.0 * s, "km/h", unit_size, Color(COL_ICE_BRIGHT.r, COL_ICE_BRIGHT.g, COL_ICE_BRIGHT.b, 0.96 * num_alpha), Color(0.0, 0.018, 0.035, 0.42 * num_alpha), Vector2(0.0, 1.8 * s))
	# —— 细刻度速度尺 ——
	var gx0 := r - 300.0 * s
	var gx1 := r
	var gy := h - 58.0 * s
	var track_h := maxf(2.0, 2.0 * s)
	var frac := clampf(_speed_disp / HUD_SPEED_MAX, 0.0, 1.0)
	var mx := lerpf(gx0, gx1, frac)
	_paint_box(ci, Rect2(gx0, gy - track_h * 0.5, gx1 - gx0, track_h), track_h * 0.5, Color(1, 1, 1, 0.30))
	if mx > gx0 + 0.5:
		_paint_box(ci, Rect2(gx0, gy - track_h * 0.5, mx - gx0, track_h), track_h * 0.5, Color(COL_ICE_BRIGHT.r, COL_ICE_BRIGHT.g, COL_ICE_BRIGHT.b, 0.92))
	for i in range(21):
		var t := float(i) / 20.0
		var tx := lerpf(gx0, gx1, t)
		var major := i % 10 == 0
		var medium := (not major) and i % 5 == 0
		var tl := (8.0 if major else (5.6 if medium else 3.4)) * s
		var passed := t <= frac + 0.001
		var tick_col := Color(1, 1, 1, 0.62 if major else (0.46 if medium else 0.34))
		if passed:
			tick_col = Color(COL_ICE_BRIGHT.r, COL_ICE_BRIGHT.g, COL_ICE_BRIGHT.b, 0.96 if major else (0.84 if medium else 0.66))
		ci.draw_line(Vector2(tx, gy + 4.0 * s), Vector2(tx, gy + 4.0 * s + tl), tick_col, maxf(1.0, (1.4 if major else 1.0) * s), true)
	# 刻度数字 0 / 50 / 100
	var f_tick := _f(&"barlow", 600, 1.2)
	var tick_col2 := Color(COL_ICE_BRIGHT.r, COL_ICE_BRIGHT.g, COL_ICE_BRIGHT.b, 0.80)
	var tick_sh := Color(0.0, 0.015, 0.03, 0.50)
	_txt_l(ci, f_tick, gx0, h - 34.0 * s, "0", 11.0 * s, tick_col2, tick_sh, Vector2(0.0, 1.3 * s))
	_txt_c(ci, f_tick, (gx0 + gx1) * 0.5, h - 34.0 * s, "50", 11.0 * s, tick_col2, tick_sh, Vector2(0.0, 1.3 * s))
	_txt_r(ci, f_tick, gx1, h - 34.0 * s, "100", 11.0 * s, tick_col2, tick_sh, Vector2(0.0, 1.3 * s))
	# 游标
	_circle(ci, Vector2(mx, gy), 9.0 * s, Color(COL_ORANGE.r, COL_ORANGE.g, COL_ORANGE.b, 0.20 * num_alpha))
	_circle(ci, Vector2(mx, gy), 4.4 * s, Color(COL_ORANGE.r, COL_ORANGE.g, COL_ORANGE.b, 0.98 * num_alpha))
	_circle(ci, Vector2(mx, gy), 1.7 * s, Color(1, 1, 1, 0.92 * num_alpha))

	# 极淡的左侧装饰刻度（只在高分辨率 / 宽屏不拥挤时存在）
	var tiny_a := 0.26 * num_alpha
	var tick_x := num_right - num_w - 16.0 * s
	if tick_x > w * 0.46:
		for i in 5:
			var tl2 := (10.0 if i == 2 else 6.0) * s
			ci.draw_line(Vector2(tick_x, num_base - 12.0 * s - i * 14.0 * s), Vector2(tick_x + tl2, num_base - 12.0 * s - i * 14.0 * s), Color(COL_ICE_BRIGHT.r, COL_ICE_BRIGHT.g, COL_ICE_BRIGHT.b, tiny_a), maxf(1.0, s), true)


func _draw_key_legend(ci: CanvasItem, w: float, h: float, s: float) -> void:
	var keys := [["W", "加速"], ["S", "刹车"], ["A", "左转"], ["D", "右转"]]
	var f_key := _f(&"barlow", 600, 0.0)
	var f_lbl := _f(&"noto", 500, 0.4)
	var key_size := 24.0 * s
	var lbl_size := 12.0 * s
	var gap_key := 7.0 * s
	var gap_pair := 18.0 * s
	var pad_x := 14.0 * s
	var height := 38.0 * s
	var total := pad_x * 2.0
	for p in keys:
		total += key_size + gap_key + _tw(f_lbl, lbl_size, p[1])
	total += gap_pair * (keys.size() - 1)
	var x0 := 52.0 * s
	var y0 := h - 47.0 * s - height * 0.5
	_paint_box(ci, Rect2(x0, y0, total, height), 12.0 * s, Color(0.026, 0.050, 0.078, 0.58), Color(1, 1, 1, 0.10), maxi(1, int(round(s))), Color(0.0, 0.0, 0.0, 0.30), int(round(16.0 * s)), Vector2(0.0, 6.0 * s))
	var x := x0 + pad_x
	var cy := y0 + height * 0.5
	for p in keys:
		_paint_box(ci, Rect2(x, cy - key_size * 0.5, key_size, key_size), 6.5 * s, Color(1, 1, 1, 0.10), Color(1, 1, 1, 0.27), maxi(1, int(round(s))))
		_txt_c(ci, f_key, x + key_size * 0.5, _mid_baseline(f_key, 13.5 * s, cy), p[0], 13.5 * s, Color(COL_SNOW.r, COL_SNOW.g, COL_SNOW.b, 0.97))
		x += key_size + gap_key
		_txt_l(ci, f_lbl, x, _mid_baseline(f_lbl, lbl_size, cy), p[1], lbl_size, Color(COL_SNOW.r, COL_SNOW.g, COL_SNOW.b, 0.86))
		x += _tw(f_lbl, lbl_size, p[1]) + gap_pair


func _draw_fps(ci: CanvasItem, w: float, h: float, s: float) -> void:
	var fps := int(_hud.get("fps", 0))
	var txt := ("%d FPS" % fps) if fps > 0 else "-- FPS"
	var f := _f(&"barlow", 600, 1.5)
	var size := 13.0 * s
	var tw := _tw(f, size, txt)
	var right := w - 52.0 * s
	var base := 49.0 * s
	_txt_r(ci, f, right, base, txt, size, Color(COL_ICE_BRIGHT.r, COL_ICE_BRIGHT.g, COL_ICE_BRIGHT.b, 0.66), Color(0.0, 0.015, 0.03, 0.32), Vector2(0.0, 1.5 * s))
	var bx := right - tw - 18.0 * s
	for i in 3:
		var bh := (4.0 + 3.0 * i) * s
		_paint_box(ci, Rect2(bx + i * 4.8 * s, base - 1.0 * s - bh, 2.8 * s, bh), 1.3 * s, Color(COL_ICE_BRIGHT.r, COL_ICE_BRIGHT.g, COL_ICE_BRIGHT.b, 0.50 + 0.11 * i))


func _draw_hint(ci: CanvasItem, w: float, h: float, s: float) -> void:
	if _hint_alpha <= 0.002 or _hint_shown == "":
		return
	var f := _f(&"noto", 500, 0.5)
	var size := 13.0 * s
	var tw := _tw(f, size, _hint_shown)
	var height := 36.0 * s
	var dot := 3.4 * s
	var gap := 9.0 * s
	var pad_l := 18.0 * s
	var pad_r := 20.0 * s
	var total := pad_l + dot * 2.0 + gap + tw + pad_r
	var y0 := h - 104.0 * s + (1.0 - _hint_alpha) * 7.0 * s
	var x0 := (w - total) * 0.5
	_paint_box(ci, Rect2(x0, y0, total, height), height * 0.5, Color(0.026, 0.050, 0.078, 0.68), Color(1, 1, 1, 0.11), maxi(1, int(round(s))), Color(0.0, 0.0, 0.0, 0.30), int(round(16.0 * s)), Vector2(0.0, 6.0 * s))
	var cy := y0 + height * 0.5
	_circle(ci, Vector2(x0 + pad_l + dot, cy), dot + 3.6 * s, Color(COL_ORANGE.r, COL_ORANGE.g, COL_ORANGE.b, 0.20))
	_circle(ci, Vector2(x0 + pad_l + dot, cy), dot, Color(COL_ORANGE.r, COL_ORANGE.g, COL_ORANGE.b, 0.98))
	_txt_l(ci, f, x0 + pad_l + dot * 2.0 + gap, _mid_baseline(f, size, cy), _hint_shown, size, Color(COL_SNOW.r, COL_SNOW.g, COL_SNOW.b, 0.94))


func _draw_intro(ci: CanvasItem, w: float, h: float, s: float) -> void:
	if not _intro_active:
		return
	var t := _intro_t
	var a_in := smoothstep(0.0, INTRO_IN, t)
	var a_out := 1.0 - smoothstep(INTRO_IN + INTRO_HOLD, INTRO_IN + INTRO_HOLD + INTRO_OUT, t)
	var a := clampf(minf(a_in, a_out), 0.0, 1.0)
	if a <= 0.002:
		return
	var title := _intro_title
	var cjk := _has_cjk(title)
	var f_title := _f(&"noto", 700, 4.0) if cjk else _f(&"barlow", 600, 5.0)
	var t_size := 40.0 * s if cjk else 58.0 * s
	var f_sub := _f(&"noto", 500, 1.8)
	var sub_size := 15.5 * s
	var title_w := _tw(f_title, t_size, title)
	var sub_w := _tw(f_sub, sub_size, _intro_subtitle) if _intro_subtitle != "" else 0.0
	var panel_w := maxf(560.0 * s, maxf(title_w, sub_w) + 132.0 * s)
	var has_sub := _intro_subtitle != ""
	var panel_h := (206.0 if has_sub else 164.0) * s
	var slide := (1.0 - _ease_out_cubic(a_in)) * 16.0 * s
	var x0 := (w - panel_w) * 0.5
	var y0 := h * 0.5 - panel_h * 0.5 + slide
	var cx := w * 0.5

	# 磨砂暗玻璃标题卡
	_paint_box(ci, Rect2(x0, y0, panel_w, panel_h), 26.0 * s, Color(0.028, 0.052, 0.078, 0.72 * a), Color(1, 1, 1, 0.13 * a), maxi(1, int(round(s))), Color(0.0, 0.0, 0.0, 0.36 * a), int(round(36.0 * s)), Vector2(0.0, 14.0 * s))
	# 顶部一点暖橙
	_paint_box(ci, Rect2(cx - 16.0 * s, y0 - 1.6 * s, 32.0 * s, 3.2 * s), 1.6 * s, Color(COL_ORANGE.r, COL_ORANGE.g, COL_ORANGE.b, 0.96 * a))
	# 徽标
	_emblem(ci, Vector2(cx, y0 + 46.0 * s), 18.0 * s, Color(COL_SNOW.r, COL_SNOW.g, COL_SNOW.b, 0.95 * a), Color(COL_ORANGE.r, COL_ORANGE.g, COL_ORANGE.b, a))
	# 标题
	_txt_c(ci, f_title, cx, y0 + 113.0 * s, title, t_size, Color(COL_SNOW.r, COL_SNOW.g, COL_SNOW.b, 0.985 * a), Color(0.0, 0.0, 0.0, 0.30 * a), Vector2(0.0, 2.5 * s))
	# 细橙线
	_paint_box(ci, Rect2(cx - 16.0 * s, y0 + 135.0 * s, 32.0 * s, 2.4 * s), 1.2 * s, Color(COL_ORANGE.r, COL_ORANGE.g, COL_ORANGE.b, 0.95 * a))
	# 副标题
	if has_sub:
		_txt_c(ci, f_sub, cx, y0 + 172.0 * s, _intro_subtitle, sub_size, Color(COL_ICE_BRIGHT.r, COL_ICE_BRIGHT.g, COL_ICE_BRIGHT.b, 0.88 * a))


func _draw_toast(ci: Control) -> void:
	if not _built or _toast_text == "" or _toast_alpha <= 0.002:
		return
	var w := ci.size.x
	var s := _ui_scale(ci.size.x, ci.size.y)
	var f := _f(&"noto", 500, 0.5)
	var size := 13.5 * s
	var tw := _tw(f, size, _toast_text)
	var height := 40.0 * s
	var dot := 3.4 * s
	var gap := 10.0 * s
	var pad_l := 19.0 * s
	var pad_r := 22.0 * s
	var total := pad_l + dot * 2.0 + gap + tw + pad_r
	var a_in := clampf(_toast_alpha, 0.0, 1.0)
	var y0 := 34.0 * s - (1.0 - a_in) * 10.0 * s
	var x0 := (w - total) * 0.5
	_paint_box(ci, Rect2(x0, y0, total, height), height * 0.5, Color(0.026, 0.050, 0.078, 0.78), Color(1, 1, 1, 0.14), maxi(1, int(round(s))), Color(0.0, 0.0, 0.0, 0.34), int(round(20.0 * s)), Vector2(0.0, 8.0 * s))
	var cy := y0 + height * 0.5
	_circle(ci, Vector2(x0 + pad_l + dot, cy), dot + 4.0 * s, Color(COL_ORANGE.r, COL_ORANGE.g, COL_ORANGE.b, 0.20))
	_circle(ci, Vector2(x0 + pad_l + dot, cy), dot, Color(COL_ORANGE.r, COL_ORANGE.g, COL_ORANGE.b, 0.98))
	_txt_l(ci, f, x0 + pad_l + dot * 2.0 + gap, _mid_baseline(f, size, cy), _toast_text, size, Color(COL_SNOW.r, COL_SNOW.g, COL_SNOW.b, 0.96))
	# 顶部细小进度线（金色，贴近通知停留时长）
	var prog := clampf(_toast_t / maxf(_toast_dur, 0.01), 0.0, 1.0)
	if prog > 0.0 and prog < 1.0:
		var lw := (total - 40.0 * s) * (1.0 - prog)
		_paint_box(ci, Rect2(x0 + 20.0 * s, y0 + height - 1.8 * s, maxf(0.0, lw), 1.6 * s), 0.8 * s, Color(COL_ORANGE.r, COL_ORANGE.g, COL_ORANGE.b, 0.55))


# =============================================================================
#  暂停菜单绘制
# =============================================================================

func _draw_pause(ci: Control) -> void:
	if not _built:
		return
	var L: Dictionary = _pause_layout()
	var s: float = L["s"]
	var w: float = L["w"]
	var h: float = L["h"]
	var card: Rect2 = L["card"]
	var left: Rect2 = L["left"]

	# 画面上下压暗，聚焦卡片
	_grad(ci, Rect2(0.0, 0.0, w, 150.0 * s), Color(0.008, 0.016, 0.028, 0.30), Color(0.008, 0.016, 0.028, 0.0))
	_grad(ci, Rect2(0.0, h - 210.0 * s, w, 210.0 * s), Color(0.008, 0.016, 0.028, 0.0), Color(0.008, 0.016, 0.028, 0.42))

	# 卡片大阴影（深色） + 卡片纸白磨砂底
	_paint_box(ci, card, 28.0 * s, Color(0, 0, 0, 0), Color(0, 0, 0, 0), 0, Color(0.0, 0.008, 0.02, 0.52), int(round(64.0 * s)), Vector2(0.0, 26.0 * s))
	_paint_box(ci, card, 28.0 * s, Color(0.949, 0.969, 0.983, 0.945))
	# 左侧深岩面板
	_paint_box(ci, left, [int(round(28.0 * s)), 0, 0, int(round(28.0 * s))], Color(0.031, 0.060, 0.091, 0.975))

	_draw_pause_left(ci, L)
	_draw_pause_right(ci, L)

	# 整体细描边：让卡片边缘在模糊背景上更利落
	_paint_box(ci, card, 28.0 * s, Color(0, 0, 0, 0), Color(1, 1, 1, 0.24), maxi(1, int(round(1.0 * s))))
	# 左右面板接缝极细高光
	var seam_x := left.end.x
	ci.draw_line(Vector2(seam_x, card.position.y + 26.0 * s), Vector2(seam_x, card.end.y - 26.0 * s), Color(1, 1, 1, 0.07), maxf(1.0, s), true)


func _draw_pause_left(ci: CanvasItem, L: Dictionary) -> void:
	var s: float = L["s"]
	var lx: float = L["left_x"]
	var lr: float = L["left_right"]
	var card_rect: Rect2 = L["card"]
	var cy: float = card_rect.position.y

	# —— 品牌标 ——
	_emblem(ci, Vector2(lx + 48.0 * s, cy + 49.0 * s), 17.0 * s, Color(COL_SNOW.r, COL_SNOW.g, COL_SNOW.b, 0.95), COL_ORANGE)
	_txt_l(ci, _f(&"barlow", 600, 2.0), lx + 74.0 * s, cy + 47.0 * s, "ALPINE SNOWBOARD", 17.0 * s, Color(COL_SNOW.r, COL_SNOW.g, COL_SNOW.b, 0.95))
	_txt_l(ci, _f(&"noto", 500, 2.0), lx + 74.0 * s, cy + 64.0 * s, "雪境单板  ·  高山度假村", 9.5 * s, Color(COL_ICE.r, COL_ICE.g, COL_ICE.b, 0.60))

	# —— 当前状态 ——
	_txt_l(ci, _f(&"noto", 600, 1.8), lx + 32.0 * s, cy + 110.0 * s, "当前状态", 10.5 * s, Color(COL_ICE.r, COL_ICE.g, COL_ICE.b, 0.64))
	_txt_l(ci, _f(&"barlow", 600, 2.2), lx + 86.0 * s, cy + 110.0 * s, "/  STATUS", 10.5 * s, Color(COL_ICE.r, COL_ICE.g, COL_ICE.b, 0.42))

	var badge := Rect2(lx + 32.0 * s, cy + 125.0 * s, 38.0 * s, 38.0 * s)
	_paint_box(ci, badge, 11.0 * s, Color(COL_ORANGE.r, COL_ORANGE.g, COL_ORANGE.b, 0.98), Color(1, 1, 1, 0.24), maxi(1, int(round(s))), Color(COL_ORANGE.r, COL_ORANGE.g, COL_ORANGE.b, 0.26), int(round(14.0 * s)), Vector2(0.0, 6.0 * s))
	for bar_x in [-1.0, 1.0]:
		_paint_box(ci, Rect2(badge.position.x + 19.0 * s + bar_x * 5.0 * s - 1.7 * s, badge.position.y + 11.5 * s, 3.4 * s, 15.0 * s), 1.7 * s, Color(COL_INK.r, COL_INK.g, COL_INK.b, 0.98))
	var f_paused := _f(&"noto", 700, 1.0)
	_txt_l(ci, f_paused, lx + 86.0 * s, _mid_baseline(f_paused, 44.0 * s, cy + 144.0 * s), "已暂停", 44.0 * s, Color(COL_SNOW.r, COL_SNOW.g, COL_SNOW.b, 0.985), Color(0.0, 0.0, 0.0, 0.28), Vector2(0.0, 2.5 * s))

	var f_pa := _f(&"barlow", 600, 3.0)
	var pa_base := cy + 190.0 * s
	var pw := _txt_l(ci, f_pa, lx + 86.0 * s, pa_base, "PAUSED", 12.5 * s, Color(COL_ORANGE.r, COL_ORANGE.g, COL_ORANGE.b, 0.96))
	var line_x := lx + 86.0 * s + pw + 11.0 * s
	ci.draw_line(Vector2(line_x, pa_base - 4.0 * s), Vector2(line_x + 14.0 * s, pa_base - 4.0 * s), Color(COL_ICE.r, COL_ICE.g, COL_ICE.b, 0.36), maxf(1.0, s), true)
	_txt_l(ci, _f(&"noto", 500, 1.0), line_x + 24.0 * s, pa_base, "暂时离开雪道", 11.0 * s, Color(COL_ICE.r, COL_ICE.g, COL_ICE.b, 0.64))

	# 分隔线
	ci.draw_line(Vector2(lx + 32.0 * s, cy + 214.0 * s), Vector2(lr - 32.0 * s, cy + 214.0 * s), Color(1, 1, 1, 0.10), maxf(1.0, s), true)

	# —— 当前雪道 ——
	_txt_l(ci, _f(&"noto", 600, 1.8), lx + 32.0 * s, cy + 240.0 * s, "当前雪道", 10.5 * s, Color(COL_ICE.r, COL_ICE.g, COL_ICE.b, 0.64))
	_txt_l(ci, _f(&"barlow", 600, 2.2), lx + 86.0 * s, cy + 240.0 * s, "/  NOW RIDING", 10.5 * s, Color(COL_ICE.r, COL_ICE.g, COL_ICE.b, 0.42))

	var num_txt := "%02d" % maxi(0, int(_hud.get("trail_number", 0)))
	var f_num := _f(&"barlow", 600, 0.6)
	var nx := lx + 32.0 * s
	var nw := _txt_l(ci, f_num, nx, cy + 276.0 * s, num_txt, 25.0 * s, Color(COL_ICE_BRIGHT.r, COL_ICE_BRIGHT.g, COL_ICE_BRIGHT.b, 0.95))
	var tname := str(_hud.get("trail_name", ""))
	if tname == "":
		tname = "—"
	var f_tname := _f(&"noto", 700, 1.0)
	var tname_size := 21.0 * s
	var max_tw := lr - 32.0 * s - (nx + nw + 12.0 * s)
	var tww := _tw(f_tname, tname_size, tname)
	if tww > max_tw and tww > 0.0:
		tname_size = maxf(14.0 * s, tname_size * max_tw / tww)
	_txt_l(ci, f_tname, nx + nw + 12.0 * s, cy + 276.0 * s, tname, tname_size, Color(COL_SNOW.r, COL_SNOW.g, COL_SNOW.b, 0.97))

	var meta_y := cy + 300.0 * s
	var f_meta := _f(&"noto", 500, 0.8)
	var mx := lx + 32.0 * s
	var dkey := str(_hud.get("difficulty_key", "blue"))
	var dcol := _difficulty_color(dkey)
	var dot_c := Vector2(mx + 4.0 * s, meta_y - 4.2 * s)
	if dkey == "black":
		_circle(ci, dot_c, 5.2 * s, Color(1, 1, 1, 0.55))
		_circle(ci, dot_c, 3.8 * s, Color(0.06, 0.08, 0.10, 1.0))
	else:
		_circle(ci, dot_c, 4.0 * s, dcol)
	var dw := _txt_l(ci, f_meta, mx + 13.0 * s, meta_y, str(_hud.get("difficulty", "")), 12.0 * s, Color(COL_SNOW.r, COL_SNOW.g, COL_SNOW.b, 0.84))
	var ax := mx + 13.0 * s + dw + 14.0 * s
	ci.draw_line(Vector2(ax, meta_y - 9.0 * s), Vector2(ax, meta_y + 1.0 * s), Color(COL_ICE.r, COL_ICE.g, COL_ICE.b, 0.28), maxf(1.0, s), true)
	ax += 12.0 * s
	ax += _txt_l(ci, f_meta, ax, meta_y, "海拔", 11.0 * s, Color(COL_ICE.r, COL_ICE.g, COL_ICE.b, 0.64)) + 7.0 * s
	var alt_txt := _fmt_int(int(round(_alt_target)))
	ax += _txt_l(ci, _f(&"barlow", 600, 0.6), ax, meta_y + 1.0 * s, alt_txt, 16.0 * s, Color(COL_SNOW.r, COL_SNOW.g, COL_SNOW.b, 0.95)) + 4.0 * s
	_txt_l(ci, f_meta, ax, meta_y, "m", 11.0 * s, Color(COL_ICE.r, COL_ICE.g, COL_ICE.b, 0.64))

	# —— 底部山景插画（与面板融合）——
	_draw_left_art(ci, L)

	# —— 底部微文案 ——
	var fy := cy + 505.0 * s
	_txt_l(ci, _f(&"barlow", 600, 2.4), lx + 32.0 * s, fy, "ALPINE SNOWBOARD  ·  WINTER 26", 8.5 * s, Color(COL_ICE.r, COL_ICE.g, COL_ICE.b, 0.44))
	_txt_r(ci, _f(&"barlow", 600, 1.8), lr - 32.0 * s, fy, "46.53°N  ·  08.03°E", 8.5 * s, Color(COL_ICE.r, COL_ICE.g, COL_ICE.b, 0.44))


func _art_ridge(ci: CanvasItem, lx: float, lr: float, top: float, bottom: float, s: float, pts: Array, fill: Color, crest: Color) -> void:
	var base: Array[Vector2] = []
	for p in pts:
		base.append(Vector2(lx + float(p[0]) * s, top + float(p[1]) * s))
	# Catmull-Rom 平滑，让山脊呈现柔和的高山曲线而非折线锯齿
	var crest_pts := PackedVector2Array()
	var steps := 10
	for i in range(base.size() - 1):
		var p0: Vector2 = base[maxi(i - 1, 0)]
		var p1: Vector2 = base[i]
		var p2: Vector2 = base[i + 1]
		var p3: Vector2 = base[mini(i + 2, base.size() - 1)]
		for j in steps:
			var t := float(j) / float(steps)
			var t2 := t * t
			var t3 := t2 * t
			crest_pts.append(0.5 * ((2.0 * p1) + (-p0 + p2) * t + (2.0 * p0 - 5.0 * p1 + 4.0 * p2 - p3) * t2 + (-p0 + 3.0 * p1 - 3.0 * p2 + p3) * t3))
	crest_pts.append(base[base.size() - 1])
	var poly := PackedVector2Array()
	poly.append_array(crest_pts)
	poly.append(Vector2(lr, bottom))
	poly.append(Vector2(lx, bottom))
	ci.draw_colored_polygon(poly, fill)
	ci.draw_polyline(crest_pts, crest, maxf(1.0, 1.2 * s), true)


func _draw_left_art(ci: CanvasItem, L: Dictionary) -> void:
	var s: float = L["s"]
	var lx: float = L["left_x"]
	var lr: float = L["left_right"]
	var card_rect: Rect2 = L["card"]
	var cy: float = card_rect.position.y
	var top := cy + 316.0 * s
	var bottom := cy + 488.0 * s

	# 暖色朝阳 + 光晕
	var sun_c := Vector2(lx + 246.0 * s, top + 42.0 * s)
	for i in 7:
		var rr := (60.0 - i * 7.5) * s
		_circle(ci, sun_c, rr, Color(1.0, 0.60, 0.34, 0.024 + i * 0.010))
	_circle(ci, sun_c, 13.0 * s, Color(1.0, 0.76, 0.52, 0.96))
	_circle(ci, sun_c, 7.2 * s, Color(1.0, 0.89, 0.72, 0.66))

	# 稀疏的雪粒 / 星点
	var specks := [
		[34, 22, 1.2, 0.40], [78, 12, 1.0, 0.30], [118, 30, 1.3, 0.24], [160, 16, 1.0, 0.34],
		[200, 33, 0.9, 0.24], [292, 18, 1.2, 0.32], [318, 40, 0.9, 0.28], [336, 26, 1.0, 0.22],
		[56, 52, 0.9, 0.20], [148, 48, 0.8, 0.22],
	]
	for sp in specks:
		_circle(ci, Vector2(lx + float(sp[0]) * s, top + float(sp[1]) * s), float(sp[2]) * s, Color(COL_ICE_BRIGHT.r, COL_ICE_BRIGHT.g, COL_ICE_BRIGHT.b, float(sp[3])))

	# 远山：柔和雪脊 + 一抹冷白雪面
	var far_pts := [[0, 68], [26, 62], [52, 65], [76, 54], [98, 44], [118, 38], [140, 45], [160, 58], [184, 56], [206, 60], [230, 64], [252, 60], [276, 66], [298, 62], [320, 67], [338, 62], [356, 65]]
	_art_ridge(ci, lx, lr, top, bottom, s, far_pts, Color(0.44, 0.62, 0.80, 0.30), Color(0.84, 0.93, 0.99, 0.38))

	# 中景山脊
	var mid_pts := [[0, 92], [30, 84], [56, 88], [84, 76], [112, 84], [138, 94], [168, 86], [196, 94], [224, 88], [252, 96], [280, 88], [306, 96], [330, 88], [346, 94], [356, 92]]
	_art_ridge(ci, lx, lr, top, bottom, s, mid_pts, Color(0.14, 0.27, 0.39, 0.88), Color(0.66, 0.82, 0.93, 0.46))

	# 近景山脊（深色剪影）
	var near_pts := [[0, 122], [36, 114], [68, 118], [98, 108], [132, 116], [164, 110], [198, 120], [232, 112], [264, 120], [294, 112], [322, 118], [344, 112], [356, 116]]
	_art_ridge(ci, lx, lr, top, bottom, s, near_pts, Color(0.028, 0.058, 0.090, 0.995), Color(0.78, 0.90, 0.98, 0.38))

	# 缆线与小吊厢（极简剪影）
	var c_a := Vector2(lx + 8.0 * s, top + 60.0 * s)
	var c_b := Vector2(lx + 348.0 * s, top + 26.0 * s)
	ci.draw_line(c_a, c_b, Color(COL_ICE_BRIGHT.r, COL_ICE_BRIGHT.g, COL_ICE_BRIGHT.b, 0.24), maxf(1.0, 1.0 * s), true)
	ci.draw_line(Vector2(lx + 204.0 * s, top + 40.0 * s), Vector2(lx + 204.0 * s, top + 74.0 * s), Color(COL_ICE_BRIGHT.r, COL_ICE_BRIGHT.g, COL_ICE_BRIGHT.b, 0.22), maxf(1.0, 1.0 * s), true)
	for cb in [[128.0, 0.353], [286.0, 0.818]]:
		var cxx: float = lx + float(cb[0]) * s
		var cyy: float = top + (60.0 - 34.0 * float(cb[1])) * s
		ci.draw_line(Vector2(cxx, cyy), Vector2(cxx, cyy + 5.0 * s), Color(COL_ICE_BRIGHT.r, COL_ICE_BRIGHT.g, COL_ICE_BRIGHT.b, 0.40), maxf(1.0, s), true)
		_paint_box(ci, Rect2(cxx - 4.0 * s, cyy + 4.4 * s, 8.0 * s, 6.0 * s), 2.0 * s, Color(0.065, 0.12, 0.18, 0.98), Color(COL_ICE_BRIGHT.r, COL_ICE_BRIGHT.g, COL_ICE_BRIGHT.b, 0.30), maxi(1, int(round(s))))
		_paint_box(ci, Rect2(cxx - 2.2 * s, cyy + 6.2 * s, 3.6 * s, 2.6 * s), 1.0 * s, Color(COL_ORANGE.r, COL_ORANGE.g, COL_ORANGE.b, 0.95))

	# 雪雾/暖霞横向柔光
	_grad(ci, Rect2(lx, top + 56.0 * s, lr - lx, 36.0 * s), Color(1.0, 0.68, 0.46, 0.11), Color(1.0, 0.68, 0.46, 0.0))

	# 上下边缘融入面板
	_grad(ci, Rect2(lx, top - 2.0 * s, lr - lx, 22.0 * s), Color(COL_PANEL.r, COL_PANEL.g, COL_PANEL.b, 1.0), Color(COL_PANEL.r, COL_PANEL.g, COL_PANEL.b, 0.0))
	_grad(ci, Rect2(lx, bottom - 30.0 * s, lr - lx, 30.0 * s), Color(COL_PANEL.r, COL_PANEL.g, COL_PANEL.b, 0.0), Color(COL_PANEL.r, COL_PANEL.g, COL_PANEL.b, 1.0))


func _draw_pause_right(ci: CanvasItem, L: Dictionary) -> void:
	var s: float = L["s"]
	var rx: float = L["rx"]
	var rr: float = L["rr"]
	var card_rect: Rect2 = L["card"]
	var cy: float = card_rect.position.y

	# —— 顶栏：选项 / OPTIONS + ESC 继续 ——
	var f_head := _f(&"noto", 700, 0.8)
	var head_cy := cy + 55.0 * s
	var hw := _txt_l(ci, f_head, rx, _mid_baseline(f_head, 16.0 * s, head_cy), "选项", 16.0 * s, Color(COL_INK.r, COL_INK.g, COL_INK.b, 0.96))
	_txt_l(ci, _f(&"barlow", 600, 2.6), rx + hw + 10.0 * s, _mid_baseline(f_head, 10.5 * s, head_cy) - 1.0 * s, "OPTIONS", 10.5 * s, Color(COL_INK_SOFT.r, COL_INK_SOFT.g, COL_INK_SOFT.b, 0.80))

	var f_esc := _f(&"barlow", 600, 1.5)
	var f_esc_cn := _f(&"noto", 600, 0.6)
	var esc_tw := _tw(f_esc, 11.5 * s, "ESC")
	var esc_cn_w := _tw(f_esc_cn, 11.5 * s, "继续")
	var chip_w := esc_tw + 8.0 * s + esc_cn_w + 24.0 * s
	var chip := Rect2(rr - chip_w, cy + 42.0 * s, chip_w, 26.0 * s)
	_paint_box(ci, chip, 8.0 * s, Color(COL_INK.r, COL_INK.g, COL_INK.b, 0.055), Color(COL_INK.r, COL_INK.g, COL_INK.b, 0.10), maxi(1, int(round(s))))
	var chip_cx := chip.position.x + 12.0 * s
	chip_cx += _txt_l(ci, f_esc, chip_cx, _mid_baseline(f_esc, 11.5 * s, head_cy), "ESC", 11.5 * s, Color(COL_INK.r, COL_INK.g, COL_INK.b, 0.74)) + 8.0 * s
	_txt_l(ci, f_esc_cn, chip_cx, _mid_baseline(f_esc_cn, 11.5 * s, head_cy), "继续", 11.5 * s, Color(COL_INK_SOFT.r, COL_INK_SOFT.g, COL_INK_SOFT.b, 0.95))

	# —— 主按钮：继续游戏 ——
	var cont: Rect2 = L["continue"]
	var hov_cont := _hover == FOCUS_CONTINUE
	var prs_cont := _pressed == FOCUS_CONTINUE
	var cont_fill := COL_ORANGE
	if hov_cont:
		cont_fill = Color("ff8a4e")
	if prs_cont:
		cont_fill = Color("f06c30")
	_paint_box(ci, cont, 16.0 * s, cont_fill, Color(1, 1, 1, 0.22), maxi(1, int(round(s))), Color(0.74, 0.28, 0.06, 0.25), int(round(18.0 * s)), Vector2(0.0, 8.0 * s))
	ci.draw_line(Vector2(cont.position.x + 22.0 * s, cont.position.y + 1.6 * s), Vector2(cont.end.x - 22.0 * s, cont.position.y + 1.6 * s), Color(1, 1, 1, 0.30), maxf(1.0, s), true)
	var f_cta := _f(&"noto", 700, 1.4)
	var cta_cy := cont.position.y + cont.size.y * 0.5
	_txt_l(ci, f_cta, cont.position.x + 26.0 * s, _mid_baseline(f_cta, 19.0 * s, cta_cy - 0.5 * s), "继续游戏", 19.0 * s, Color(0.075, 0.115, 0.16, 0.98))
	_txt_l(ci, _f(&"noto", 500, 0.9), cont.position.x + 26.0 * s + _tw(f_cta, 19.0 * s, "继续游戏") + 12.0 * s, _mid_baseline(_f(&"noto", 500, 0.9), 11.5 * s, cta_cy) + 1.0 * s, "回到雪道，继续滑行", 11.5 * s, Color(0.15, 0.10, 0.06, 0.62))
	var ar_c := Vector2(cont.end.x - 47.0 * s + (3.0 * s if hov_cont else 0.0), cta_cy + (1.0 * s if prs_cont else 0.0))
	_circle(ci, ar_c, 17.0 * s, Color(0.075, 0.115, 0.16, 0.98))
	_icon_arrow(ci, ar_c + Vector2(-0.6 * s, 0.0), 11.5 * s, Color(COL_SNOW.r, COL_SNOW.g, COL_SNOW.b, 0.96), 1.9 * s)
	if _keyboard_focus and _focus == FOCUS_CONTINUE:
		_focus_ring(ci, cont, 16.0 * s, s, Color(COL_INK.r, COL_INK.g, COL_INK.b, 0.94))

	# —— 次按钮：返回山顶 ——
	var rest: Rect2 = L["restart"]
	var hov_rest := _hover == FOCUS_RESTART
	var prs_rest := _pressed == FOCUS_RESTART
	var rest_fill := Color(1, 1, 1, 1.0 if hov_rest else 0.68)
	if prs_rest:
		rest_fill = Color(0.90, 0.94, 0.97, 0.96)
	_paint_box(ci, rest, 13.0 * s, rest_fill, Color(COL_INK.r, COL_INK.g, COL_INK.b, 0.20 if hov_rest else 0.09), maxi(1, int(round(s))), Color(0.0, 0.03, 0.06, 0.07), int(round(12.0 * s)), Vector2(0.0, 4.0 * s))
	var rcy := rest.position.y + rest.size.y * 0.5
	_icon_mountain(ci, Vector2(rest.position.x + 25.0 * s, rcy - 0.5 * s), 16.0 * s, Color(COL_INK.r, COL_INK.g, COL_INK.b, 0.84), maxf(1.3, 1.6 * s))
	var f_sec := _f(&"noto", 600, 0.9)
	_txt_l(ci, f_sec, rest.position.x + 43.0 * s, _mid_baseline(f_sec, 14.0 * s, rcy), "返回山顶", 14.0 * s, Color(COL_INK.r, COL_INK.g, COL_INK.b, 0.95))
	var f_sec2 := _f(&"noto", 500, 0.8)
	_txt_r(ci, f_sec2, rest.end.x - 22.0 * s, _mid_baseline(f_sec2, 11.5 * s, rcy) + 0.5 * s, "从山顶重新出发", 11.5 * s, Color(COL_INK_SOFT.r, COL_INK_SOFT.g, COL_INK_SOFT.b, 0.76))
	if _keyboard_focus and _focus == FOCUS_RESTART:
		_focus_ring(ci, rest, 13.0 * s, s, Color(COL_ORANGE_DEEP.r, COL_ORANGE_DEEP.g, COL_ORANGE_DEEP.b, 0.96))

	# —— 顶部分隔线 ——
	ci.draw_line(Vector2(rx, float(L["div1_y"])), Vector2(rr, float(L["div1_y"])), Color(COL_INK.r, COL_INK.g, COL_INK.b, 0.10), maxf(1.0, s), true)

	# —— 画质设置 ——
	var qrow: Rect2 = L["quality_row"]
	var qcy := qrow.position.y + qrow.size.y * 0.5
	var f_row := _f(&"noto", 600, 0.8)
	var qw := _txt_l(ci, f_row, rx, qcy - 3.0 * s, "画质", 14.5 * s, Color(COL_INK.r, COL_INK.g, COL_INK.b, 0.95))
	_txt_l(ci, _f(&"barlow", 600, 2.4), rx + qw + 9.0 * s, qcy - 3.0 * s, "QUALITY", 9.5 * s, Color(COL_INK_SOFT.r, COL_INK_SOFT.g, COL_INK_SOFT.b, 0.72))
	_txt_l(ci, _f(&"noto", 500, 0.6), rx, qcy + 14.0 * s, "当前：" + QUALITY_NAMES[_quality] + "  ·  " + QUALITY_DESC[_quality], 10.5 * s, Color(COL_INK_SOFT.r, COL_INK_SOFT.g, COL_INK_SOFT.b, 0.82))

	var track: Rect2 = L["quality_track"]
	_paint_box(ci, track, 12.0 * s, Color(COL_INK.r, COL_INK.g, COL_INK.b, 0.065), Color(COL_INK.r, COL_INK.g, COL_INK.b, 0.08), maxi(1, int(round(s))))
	var segs: Array = L["quality_segs"]
	var f_q := _f(&"noto", 600, 0.8)
	for i in 4:
		var seg: Rect2 = segs[i]
		var selected := i == _quality
		var seg_hover := _hover == FOCUS_QUALITY and _quality_hover_seg == i
		if selected:
			_paint_box(ci, seg, 9.0 * s, Color(0.075, 0.12, 0.165, 0.985), Color(1, 1, 1, 0.10), maxi(1, int(round(s))), Color(0.0, 0.02, 0.05, 0.22), int(round(8.0 * s)), Vector2(0.0, 3.0 * s))
		elif seg_hover:
			_paint_box(ci, seg, 9.0 * s, Color(1, 1, 1, 0.64), Color(COL_INK.r, COL_INK.g, COL_INK.b, 0.10), maxi(1, int(round(s))))
		var tc := Color(COL_SNOW.r, COL_SNOW.g, COL_SNOW.b, 0.97) if selected else Color(COL_INK_SOFT.r, COL_INK_SOFT.g, COL_INK_SOFT.b, 0.98 if seg_hover else 0.84)
		_txt_c(ci, f_q, seg.position.x + seg.size.x * 0.5, _mid_baseline(f_q, 13.0 * s, seg.position.y + seg.size.y * 0.5), QUALITY_NAMES[i], 13.0 * s, tc)
	if _keyboard_focus and _focus == FOCUS_QUALITY:
		_focus_ring(ci, track, 12.0 * s, s, Color(COL_ORANGE_DEEP.r, COL_ORANGE_DEEP.g, COL_ORANGE_DEEP.b, 0.96))

	# —— 音量设置 ——
	var vy: float = L["volume_row_y"]
	var vw := _txt_l(ci, f_row, rx, vy + 19.0 * s, "音量", 14.5 * s, Color(COL_INK.r, COL_INK.g, COL_INK.b, 0.95))
	_txt_l(ci, _f(&"barlow", 600, 2.4), rx + vw + 9.0 * s, vy + 19.0 * s, "VOLUME", 9.5 * s, Color(COL_INK_SOFT.r, COL_INK_SOFT.g, COL_INK_SOFT.b, 0.72))
	# 百分比
	var pct := int(round(_volume * 100.0))
	var f_pct := _f(&"barlow", 600, 0.5)
	var f_pct_s := _f(&"noto", 600, 0.4)
	var pct_s_w := _tw(f_pct_s, 11.5 * s, "%")
	_txt_r(ci, f_pct_s, rr, vy + 21.0 * s, "%", 11.5 * s, Color(COL_INK_SOFT.r, COL_INK_SOFT.g, COL_INK_SOFT.b, 0.88))
	_txt_r(ci, f_pct, rr - pct_s_w - 3.0 * s, vy + 23.0 * s, str(pct), 22.0 * s, Color(COL_INK.r, COL_INK.g, COL_INK.b, 0.96))

	var tr: Rect2 = L["volume_track"]
	var hov_vol := _hover == FOCUS_VOLUME
	var active_vol := _slider_drag or hov_vol
	var frac := clampf(_volume, 0.0, 1.0)
	var knob_x := tr.position.x + tr.size.x * frac
	var kcy := tr.position.y + tr.size.y * 0.5
	# 轨道
	_paint_box(ci, tr, 3.0 * s, Color(COL_INK.r, COL_INK.g, COL_INK.b, 0.12))
	var fill_w := knob_x - tr.position.x
	if fill_w > 0.5:
		_paint_box(ci, Rect2(tr.position.x, tr.position.y, fill_w, tr.size.y), 3.0 * s, COL_ORANGE_DEEP if active_vol else COL_ORANGE)
	# 刻度（细）
	for i in 11:
		var tx := tr.position.x + tr.size.x * float(i) / 10.0
		var is_major := i % 5 == 0
		var tick_h := (7.0 if is_major else 4.0) * s
		var ty := tr.end.y + 6.0 * s
		ci.draw_line(Vector2(tx, ty), Vector2(tx, ty + tick_h), Color(COL_INK.r, COL_INK.g, COL_INK.b, 0.24 if is_major else 0.12), maxf(1.0, s), true)
	# 手柄
	if active_vol:
		_circle(ci, Vector2(knob_x, kcy), (17.0 if _slider_drag else 15.0) * s, Color(COL_ORANGE.r, COL_ORANGE.g, COL_ORANGE.b, 0.16))
	var krad := 10.0 * s
	_paint_box(ci, Rect2(Vector2(knob_x, kcy) - Vector2(krad, krad), Vector2(krad * 2.0, krad * 2.0)), krad, Color(1, 1, 1, 1.0), COL_ORANGE_DEEP if active_vol else COL_ORANGE, maxi(2, int(round(2.0 * s))), Color(0.0, 0.03, 0.06, 0.24), int(round(8.0 * s)), Vector2(0.0, 3.0 * s))
	if _keyboard_focus and _focus == FOCUS_VOLUME:
		_focus_ring(ci, Rect2(tr.position.x - 10.0 * s, tr.position.y - 11.0 * s, tr.size.x + 20.0 * s, 44.0 * s), 14.0 * s, s, Color(COL_ORANGE_DEEP.r, COL_ORANGE_DEEP.g, COL_ORANGE_DEEP.b, 0.96))

	# —— 底部分隔线 ——
	ci.draw_line(Vector2(rx, float(L["div2_y"])), Vector2(rr, float(L["div2_y"])), Color(COL_INK.r, COL_INK.g, COL_INK.b, 0.10), maxf(1.0, s), true)

	# —— 页脚：四键说明 + 退出游戏 ——
	var fy: float = L["footer_y"]
	var fh := 36.0 * s
	var fcy := fy + fh * 0.5
	var keys := [["W", "加速"], ["S", "刹车"], ["A", "左转"], ["D", "右转"]]
	var f_key := _f(&"barlow", 600, 0.0)
	var f_kl := _f(&"noto", 500, 0.5)
	var kx := rx
	for kp in keys:
		var ks := 24.0 * s
		_paint_box(ci, Rect2(kx, fcy - ks * 0.5, ks, ks), 6.0 * s, Color(1, 1, 1, 0.86), Color(COL_INK.r, COL_INK.g, COL_INK.b, 0.16), maxi(1, int(round(s))), Color(0.0, 0.03, 0.06, 0.08), int(round(5.0 * s)), Vector2(0.0, 1.5 * s))
		_txt_c(ci, f_key, kx + ks * 0.5, _mid_baseline(f_key, 13.0 * s, fcy), kp[0], 13.0 * s, Color(COL_INK.r, COL_INK.g, COL_INK.b, 0.94))
		kx += ks + 6.0 * s
		kx += _txt_l(ci, f_kl, kx, _mid_baseline(f_kl, 11.5 * s, fcy) + 0.5 * s, kp[1], 11.5 * s, Color(COL_INK_SOFT.r, COL_INK_SOFT.g, COL_INK_SOFT.b, 0.97)) + 14.0 * s

	var quit: Rect2 = L["quit"]
	var hov_quit := _hover == FOCUS_QUIT
	var prs_quit := _pressed == FOCUS_QUIT
	var quit_col := Color(0.70, 0.25, 0.15, 0.98) if hov_quit else Color(COL_INK_SOFT.r, COL_INK_SOFT.g, COL_INK_SOFT.b, 0.94)
	var quit_fill := Color(0.90, 0.28, 0.24, 0.10) if hov_quit else Color(COL_INK.r, COL_INK.g, COL_INK.b, 0.035)
	if prs_quit:
		quit_fill = Color(0.90, 0.28, 0.24, 0.16)
	var quit_border := Color(0.90, 0.28, 0.24, 0.42) if hov_quit else Color(COL_INK.r, COL_INK.g, COL_INK.b, 0.12)
	_paint_box(ci, quit, 10.0 * s, quit_fill, quit_border, maxi(1, int(round(s))))
	var quit_cy := quit.position.y + quit.size.y * 0.5
	_icon_exit(ci, Vector2(quit.position.x + 20.0 * s, quit_cy), 13.5 * s, quit_col, maxf(1.3, 1.6 * s))
	_txt_l(ci, _f(&"noto", 600, 0.8), quit.position.x + 35.0 * s, _mid_baseline(_f(&"noto", 600, 0.8), 12.5 * s, quit_cy), "退出游戏", 12.5 * s, quit_col)
	if _keyboard_focus and _focus == FOCUS_QUIT:
		_focus_ring(ci, quit, 10.0 * s, s, Color(COL_ORANGE_DEEP.r, COL_ORANGE_DEEP.g, COL_ORANGE_DEEP.b, 0.96))
