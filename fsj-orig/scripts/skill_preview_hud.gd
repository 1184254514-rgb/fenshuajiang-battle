class_name SkillPreviewHud
extends Control

## Real-time 3D skill demonstration player embedded inside CSkillDevelopWnd.
## Renders an isolated 16x16 mini arena inside a SubViewport so every active
## and passive skill can be previewed with real 3D/EFT effects and playback controls.

const SCENE_VIEW_3D_SCRIPT = preload("res://scripts/scene_view_3d.gd")
const FONT_RES: Font = preload("res://fonts/ZCOOLKuaiLe-Regular.ttf")

const EMBED_POS := Vector2(796, 90)
const EMBED_SIZE := Vector2(468, 366)
const EXPAND_POS := Vector2(200, 90)
const EXPAND_SIZE := Vector2(880, 540)

const GRID_W := 16
const GRID_H := 16
const NODE_PX := 16.0

const DEMO_DURATIONS := {
	1: 4.0, 2: 4.4, 3: 5.5, 4: 6.0, 5: 5.4, 6: 6.0, 7: 5.8,
}
const DEMO_ACTIVE_WINDOWS := {
	1: Vector2(0.65, 1.45),
	2: Vector2(1.15, 2.15),
	3: Vector2(0.65, 4.65),
	4: Vector2(0.65, 5.15),
	5: Vector2(0.65, 4.35),
	6: Vector2(0.65, 5.15),
	7: Vector2(0.65, 4.95),
}

var host: LuaHost

var _backdrop: ColorRect
var _card: Panel
var _title_label: Label
var _tag_badge: Label
var _expand_btn: Button

var _vp_frame: Panel
var _vp_container: SubViewportContainer
var _viewport: SubViewport
var _view: SceneView3D

var _live_badge: PanelContainer
var _live_label: Label
var _state_pill: Label
var _caption_bg: ColorRect
var _caption_label: Label

var _progress_bg: ColorRect
var _active_bar: ColorRect
var _progress_fill: ColorRect
var _playhead: ColorRect
var _time_label: Label

var _play_btn: Button
var _replay_btn: Button
var _speed_btn: Button
var _meta_label: Label

var _poll_left := 0.0
var _preview_open := false
var _expanded := false
var _playing := true
var _slow_mode := false

var _skill_id := 0
var _skill_level := 1
var _skill_is_active := true
var _skill_info: Dictionary = {}

var _arena_active := false
var _demo_t := 0.0
var _prev_t := -1.0
var _cycle_dur := 5.0
var _cast_serial := 0
var _hero_trail: Array[int] = []
var _enemy_trail: Array[int] = []
var _events_fired: Dictionary = {}


func _ready() -> void:
	name = "SkillPreviewHud"
	mouse_filter = Control.MOUSE_FILTER_IGNORE
	set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	z_index = 2600

	_backdrop = ColorRect.new()
	_backdrop.name = "SkillPreviewBackdrop"
	_backdrop.color = Color(0.02, 0.06, 0.12, 0.72)
	_backdrop.size = Vector2(1280, 720)
	_backdrop.mouse_filter = Control.MOUSE_FILTER_STOP
	_backdrop.visible = false
	_backdrop.gui_input.connect(func(ev: InputEvent):
		if ev is InputEventMouseButton and ev.button_index == MOUSE_BUTTON_LEFT and ev.pressed:
			_set_expanded(false))
	add_child(_backdrop)

	_card = Panel.new()
	_card.name = "SkillPreviewCard"
	_card.mouse_filter = Control.MOUSE_FILTER_STOP
	_card.add_theme_stylebox_override("panel", _make_box(Color(0.065, 0.155, 0.255, 0.96), Color(0.32, 0.78, 0.96, 0.95), 3, 14))
	_card.visible = false
	add_child(_card)

	_title_label = _make_label(_card, "技能演示", 21, Color(1.0, 0.97, 0.88))
	_tag_badge = _make_label(_card, "主动 · Lv.1", 14, Color(0.45, 0.92, 1.0))

	_expand_btn = _make_button(_card, "⛶ 放大", 14, Color(0.14, 0.30, 0.46), Color(0.45, 0.84, 1.0))
	_expand_btn.name = "PreviewExpandButton"
	_expand_btn.pressed.connect(func(): _set_expanded(not _expanded))

	_vp_frame = Panel.new()
	_vp_frame.name = "PreviewViewportFrame"
	_vp_frame.clip_contents = true
	_vp_frame.add_theme_stylebox_override("panel", _make_box(Color(0.03, 0.08, 0.14, 1.0), Color(0.24, 0.62, 0.84, 0.9), 2, 10))
	_card.add_child(_vp_frame)

	_vp_container = SubViewportContainer.new()
	_vp_container.name = "PreviewViewportContainer"
	_vp_container.stretch = true
	_vp_container.mouse_filter = Control.MOUSE_FILTER_STOP
	_vp_container.gui_input.connect(func(ev: InputEvent):
		if ev is InputEventMouseButton and ev.button_index == MOUSE_BUTTON_LEFT and ev.pressed:
			_toggle_play())
	_vp_frame.add_child(_vp_container)

	_viewport = SubViewport.new()
	_viewport.name = "PreviewSubViewport"
	_viewport.own_world_3d = true
	_viewport.disable_3d = false
	_viewport.handle_input_locally = false
	_viewport.msaa_3d = Viewport.MSAA_2X
	_viewport.render_target_update_mode = SubViewport.UPDATE_DISABLED
	_vp_container.add_child(_viewport)

	_view = SCENE_VIEW_3D_SCRIPT.new()
	_view.name = "PreviewSceneView3D"
	_view.set_meta("ignore_audio_host", true)
	_viewport.add_child(_view)
	_view.set_process_input(false)
	_view.set_process_unhandled_key_input(false)

	_live_badge = PanelContainer.new()
	_live_badge.mouse_filter = Control.MOUSE_FILTER_IGNORE
	_live_badge.add_theme_stylebox_override("panel", _make_box(Color(0.04, 0.10, 0.18, 0.78), Color(0.32, 0.78, 0.96, 0.55), 1, 8))
	_vp_frame.add_child(_live_badge)
	_live_label = _make_label(_live_badge, " ● 实机演示 ", 12, Color(0.55, 0.96, 1.0))

	_state_pill = _make_label(_vp_frame, "", 13, Color(1.0, 0.88, 0.35))
	_state_pill.horizontal_alignment = HORIZONTAL_ALIGNMENT_RIGHT

	_caption_bg = ColorRect.new()
	_caption_bg.color = Color(0.025, 0.065, 0.125, 0.78)
	_caption_bg.mouse_filter = Control.MOUSE_FILTER_IGNORE
	_vp_frame.add_child(_caption_bg)
	_caption_label = _make_label(_caption_bg, "", 14, Color(0.95, 0.98, 1.0))
	_caption_label.clip_text = true

	_progress_bg = ColorRect.new()
	_progress_bg.color = Color(0.14, 0.25, 0.37, 1.0)
	_progress_bg.mouse_filter = Control.MOUSE_FILTER_IGNORE
	_card.add_child(_progress_bg)

	_active_bar = ColorRect.new()
	_active_bar.color = Color(0.96, 0.74, 0.22, 0.52)
	_active_bar.mouse_filter = Control.MOUSE_FILTER_IGNORE
	_progress_bg.add_child(_active_bar)

	_progress_fill = ColorRect.new()
	_progress_fill.color = Color(0.28, 0.88, 1.0, 0.95)
	_progress_fill.mouse_filter = Control.MOUSE_FILTER_IGNORE
	_progress_bg.add_child(_progress_fill)

	_playhead = ColorRect.new()
	_playhead.color = Color(1.0, 0.98, 0.92, 1.0)
	_playhead.mouse_filter = Control.MOUSE_FILTER_IGNORE
	_progress_bg.add_child(_playhead)

	_time_label = _make_label(_card, "00.0s / 05.0s", 13, Color(0.78, 0.90, 0.98))
	_time_label.horizontal_alignment = HORIZONTAL_ALIGNMENT_RIGHT

	_play_btn = _make_button(_card, "❚❚ 暂停", 14, Color(0.16, 0.36, 0.52), Color(0.45, 0.86, 1.0))
	_play_btn.name = "PreviewPlayButton"
	_play_btn.pressed.connect(_toggle_play)

	_replay_btn = _make_button(_card, "↻ 重播", 14, Color(0.15, 0.31, 0.45), Color(0.38, 0.74, 0.94))
	_replay_btn.name = "PreviewReplayButton"
	_replay_btn.pressed.connect(_replay_demo)

	_speed_btn = _make_button(_card, "1.0x", 14, Color(0.18, 0.29, 0.42), Color(0.42, 0.72, 0.90))
	_speed_btn.name = "PreviewSpeedButton"
	_speed_btn.pressed.connect(_toggle_speed)

	_meta_label = _make_label(_card, "", 13, Color(0.98, 0.86, 0.45))
	_meta_label.horizontal_alignment = HORIZONTAL_ALIGNMENT_RIGHT
	_meta_label.clip_text = true

	_layout_card()


func _unhandled_key_input(event: InputEvent) -> void:
	if _preview_open and _expanded and event is InputEventKey and event.pressed and event.keycode == KEY_ESCAPE:
		_set_expanded(false)
		get_viewport().set_input_as_handled()


func _make_box(fill: Color, border: Color, border_w: int, radius: int) -> StyleBoxFlat:
	var s := StyleBoxFlat.new()
	s.bg_color = fill
	s.border_color = border
	s.set_border_width_all(border_w)
	s.set_corner_radius_all(radius)
	return s


func _make_label(parent: Node, txt: String, font_sz: int, col: Color) -> Label:
	var lbl := Label.new()
	lbl.text = txt
	lbl.vertical_alignment = VERTICAL_ALIGNMENT_CENTER
	lbl.mouse_filter = Control.MOUSE_FILTER_IGNORE
	lbl.add_theme_font_override("font", FONT_RES)
	lbl.add_theme_font_size_override("font_size", font_sz)
	lbl.add_theme_color_override("font_color", col)
	parent.add_child(lbl)
	return lbl


func _make_button(parent: Node, caption: String, font_sz: int, bg: Color, border: Color) -> Button:
	var btn := Button.new()
	btn.text = caption
	btn.focus_mode = Control.FOCUS_NONE
	btn.add_theme_font_override("font", FONT_RES)
	btn.add_theme_font_size_override("font_size", font_sz)
	btn.add_theme_color_override("font_color", Color(0.96, 0.98, 1.0))
	btn.add_theme_color_override("font_hover_color", Color(1.0, 0.95, 0.70))
	btn.add_theme_color_override("font_pressed_color", Color(1.0, 0.90, 0.45))
	btn.add_theme_stylebox_override("normal", _make_box(bg, border, 2, 8))
	btn.add_theme_stylebox_override("hover", _make_box(bg.lightened(0.14), border.lightened(0.18), 2, 8))
	btn.add_theme_stylebox_override("pressed", _make_box(bg.darkened(0.12), border, 2, 8))
	parent.add_child(btn)
	return btn


func _layout_card() -> void:
	var pos := EXPAND_POS if _expanded else EMBED_POS
	var sz := EXPAND_SIZE if _expanded else EMBED_SIZE
	_card.position = pos
	_card.size = sz
	_backdrop.visible = _preview_open and _expanded

	var pad := 14.0 if _expanded else 10.0
	var header_h := 38.0 if _expanded else 34.0
	var footer_h := 66.0 if _expanded else 62.0
	var vp_w := sz.x - pad * 2.0
	var vp_h := sz.y - header_h - footer_h - 14.0

	_title_label.position = Vector2(pad + 2.0, 6.0)
	_title_label.size = Vector2(180.0, header_h)
	_tag_badge.position = Vector2(pad + 148.0, 7.0)
	_tag_badge.size = Vector2(170.0, header_h - 2.0)

	_expand_btn.position = Vector2(sz.x - pad - 92.0, 8.0)
	_expand_btn.size = Vector2(92.0, 28.0)
	_expand_btn.text = "✕ 还原" if _expanded else "⛶ 放大"

	_vp_frame.position = Vector2(pad, header_h + 6.0)
	_vp_frame.size = Vector2(vp_w, vp_h)
	_vp_container.position = Vector2(2, 2)
	_vp_container.size = Vector2(vp_w - 4.0, vp_h - 4.0)

	_live_badge.position = Vector2(8, 8)
	_state_pill.position = Vector2(vp_w - 138.0, 8.0)
	_state_pill.size = Vector2(128.0, 24.0)

	var cap_h := 30.0 if _expanded else 26.0
	_caption_bg.position = Vector2(2.0, vp_h - cap_h - 2.0)
	_caption_bg.size = Vector2(vp_w - 4.0, cap_h)
	_caption_label.position = Vector2(8.0, 0.0)
	_caption_label.size = Vector2(vp_w - 20.0, cap_h)

	var ctrl_y := header_h + vp_h + 12.0
	var time_w := 102.0
	_progress_bg.position = Vector2(pad, ctrl_y + 4.0)
	_progress_bg.size = Vector2(vp_w - time_w - 8.0, 8.0)
	_time_label.position = Vector2(sz.x - pad - time_w, ctrl_y - 2.0)
	_time_label.size = Vector2(time_w, 20.0)

	var btn_y := ctrl_y + 22.0
	_play_btn.position = Vector2(pad, btn_y)
	_play_btn.size = Vector2(78.0, 28.0)
	_replay_btn.position = Vector2(pad + 84.0, btn_y)
	_replay_btn.size = Vector2(74.0, 28.0)
	_speed_btn.position = Vector2(pad + 164.0, btn_y)
	_speed_btn.size = Vector2(78.0, 28.0)

	var meta_x := pad + 250.0
	_meta_label.position = Vector2(meta_x, btn_y)
	_meta_label.size = Vector2(maxf(60.0, sz.x - pad - meta_x), 28.0)
	_update_progress_ui()


func _set_expanded(flag: bool) -> void:
	_expanded = flag
	_layout_card()


func _toggle_play() -> void:
	_playing = not _playing
	_update_controls_ui()


func _toggle_speed() -> void:
	_slow_mode = not _slow_mode
	_update_controls_ui()


func _replay_demo() -> void:
	_playing = true
	_reset_demo()
	_update_controls_ui()


func _update_controls_ui() -> void:
	_play_btn.text = "❚❚ 暂停" if _playing else "▶ 播放"
	_speed_btn.text = "0.5x 慢放" if _slow_mode else "1.0x"
	if not _playing:
		_state_pill.text = "❚❚ 已暂停"
	elif _slow_mode:
		_state_pill.text = "0.5x 慢放"
	else:
		_state_pill.text = ""
	if is_instance_valid(_view):
		_view.preview_time_scale = 0.0 if not _playing else (0.5 if _slow_mode else 1.0)


func set_preview_state(info: Dictionary) -> void:
	var open := bool(info.get("open", false))
	if not open:
		_close_preview()
		return

	var sid := int(info.get("skill_id", 3))
	var lv := clampi(int(info.get("level", 1)), 1, 6)
	var is_act := bool(info.get("is_active", sid < 100))
	_skill_info = info

	if not _preview_open:
		_preview_open = true
		_card.visible = true
		_viewport.render_target_update_mode = SubViewport.UPDATE_ALWAYS
		_layout_card()

	var changed := (sid != _skill_id or lv != _skill_level or not _arena_active)
	_skill_id = sid
	_skill_level = lv
	_skill_is_active = is_act
	_title_label.text = str(info.get("name", "技能演示"))
	var lv_txt := "满级" if lv >= 6 else ("Lv.%d" % lv)
	_tag_badge.text = ("%s · %s" % ["主动技能" if is_act else "被动技能", lv_txt])
	_tag_badge.add_theme_color_override("font_color", Color(0.45, 0.92, 1.0) if is_act else Color(1.0, 0.85, 0.35))

	var cd_s := float(info.get("cooldown_ms", 0)) / 1000.0
	var dur_s := float(info.get("duration_ms", 0)) / 1000.0
	if is_act:
		if dur_s >= 1.5:
			_meta_label.text = "持续 %.1fs · 冷却 %ds" % [dur_s, int(round(cd_s))]
		elif sid == 2:
			_meta_label.text = "拖尾直变领地 · 冷却 %ds" % int(round(cd_s))
		else:
			_meta_label.text = "瞬时爆发 · 冷却 %ds" % int(round(cd_s))
	else:
		_meta_label.text = str(info.get("effect", "常驻被动强化"))

	if changed:
		_reset_demo()
		_update_controls_ui()


func _close_preview() -> void:
	if _preview_open:
		_preview_open = false
		_card.visible = false
		_backdrop.visible = false
		_expanded = false
	_skill_id = 0
	if _viewport != null:
		_viewport.render_target_update_mode = SubViewport.UPDATE_DISABLED
	if _arena_active and is_instance_valid(_view):
		_view.end_scene()
		_arena_active = false


func _process(delta: float) -> void:
	_poll_left -= delta
	if _poll_left <= 0.0 and host != null and host.lua != null:
		_poll_left = 0.12 if _preview_open else 0.25
		var open_flag = host.lua.do_string("return SceneSkills and SceneSkills.IsDevelopOpen and SceneSkills.IsDevelopOpen() or false")
		if open_flag == true:
			var raw = host.lua.do_string("return SceneSkills and SceneSkills.GetDevelopPreviewJSON and SceneSkills.GetDevelopPreviewJSON() or '{}'")
			if raw is String:
				var parsed = JSON.parse_string(raw)
				if parsed is Dictionary:
					set_preview_state(parsed)
		elif _preview_open:
			_close_preview()

	if _preview_open and _playing and _arena_active:
		var scaled := delta * (0.5 if _slow_mode else 1.0)
		advance_demo(scaled)


func _reset_demo() -> void:
	_demo_t = 0.0
	_prev_t = -0.001
	_events_fired.clear()
	_hero_trail.clear()
	_enemy_trail.clear()
	_cycle_dur = float(DEMO_DURATIONS.get(_skill_id, 4.4))
	_setup_arena()
	_step_demo_to(0.0)
	_update_progress_ui()


func _setup_arena() -> void:
	if _view == null:
		return
	if _arena_active:
		_view.end_scene()
	_view.begin_scene(GRID_W, GRID_H)
	_view.set_process_input(false)
	_view.set_process_unhandled_key_input(false)
	_arena_active = true
	_view.set_manor_colour(1, 0)
	_view.set_manor_colour(2, 3)

	for gy in range(6, 10):
		for gx in range(3, 7):
			_view.set_cell(gy * GRID_W + gx, 1, 0)
	for gy in range(6, 9):
		for gx in range(10, 13):
			_view.set_cell(gy * GRID_W + gx, 2, 0)

	_view.set_player(1, 5.5 * NODE_PX, 7.5 * NODE_PX, 0, "", true, true)
	_view.set_player_dir(1, 2)
	_view.set_player_skill_state(1, false, 0, 0.0)
	_view.set_follow(1)
	_view.set_area_ratio(0.14)
	_view.set_camera_scale(2.4)
	if is_instance_valid(_view.camera):
		_view.camera.fov = 22.0

	_view.set_player(2, 11.5 * NODE_PX, 7.5 * NODE_PX, 3, "", true, false)
	_view.set_player_dir(2, 1)


func advance_demo(dt: float) -> void:
	if not _arena_active:
		return
	var next_t := _demo_t + maxf(dt, 0.0)
	if next_t >= _cycle_dur:
		_reset_demo()
		next_t = fmod(next_t, _cycle_dur)
	_step_demo_to(next_t)
	_demo_t = next_t
	_update_progress_ui()


func _cell_idx(gx: int, gy: int) -> int:
	return clampi(gy, 0, GRID_H - 1) * GRID_W + clampi(gx, 0, GRID_W - 1)


func _move_actor_along(id: int, waypoints: Array, t0: float, t1: float, t: float, leave_trail: bool) -> void:
	if waypoints.size() < 2:
		return
	var u := clampf((t - t0) / maxf(0.001, t1 - t0), 0.0, 1.0)
	var total_len := 0.0
	var seg_lens: Array[float] = []
	for i in range(waypoints.size() - 1):
		var d: float = (waypoints[i + 1] as Vector2).distance_to(waypoints[i] as Vector2)
		seg_lens.append(d)
		total_len += d
	var target_d := total_len * u
	var pos: Vector2 = waypoints[0]
	var dir_vec := Vector2(1, 0)
	var acc := 0.0
	for i in range(seg_lens.size()):
		var sl := seg_lens[i]
		if target_d <= acc + sl or i == seg_lens.size() - 1:
			var local_u := clampf((target_d - acc) / maxf(0.001, sl), 0.0, 1.0)
			var a: Vector2 = waypoints[i]
			var b: Vector2 = waypoints[i + 1]
			pos = a.lerp(b, local_u)
			dir_vec = b - a
			break
		acc += sl

	var dir_code := 2
	if absf(dir_vec.x) >= absf(dir_vec.y):
		dir_code = 2 if dir_vec.x >= 0.0 else 1
	else:
		dir_code = 4 if dir_vec.y >= 0.0 else 8
	_view.set_player(id, pos.x * NODE_PX, pos.y * NODE_PX, 0 if id == 1 else 3, "", true, id == 1)
	_view.set_player_dir(id, dir_code)

	if leave_trail:
		var gx := clampi(int(floor(pos.x)), 0, GRID_W - 1)
		var gy := clampi(int(floor(pos.y)), 0, GRID_H - 1)
		var idx := gy * GRID_W + gx
		if idx < _view.owner_cells.size() and _view.owner_cells[idx] != id:
			_view.set_cell(idx, _view.owner_cells[idx], id)
			var bag := _hero_trail if id == 1 else _enemy_trail
			if not (idx in bag):
				bag.append(idx)


func _capture_rect(id: int, x0: int, y0: int, x1: int, y1: int) -> void:
	for gy in range(y0, y1 + 1):
		for gx in range(x0, x1 + 1):
			_view.set_cell(_cell_idx(gx, gy), id, 0)
	var bag := _hero_trail if id == 1 else _enemy_trail
	for idx in bag:
		_view.set_cell(idx, id, 0)
	bag.clear()


func _once(key: String, t: float, threshold: float) -> bool:
	if _events_fired.has(key) or t < threshold:
		return false
	_events_fired[key] = true
	return true


func _cast_effect(stem: String, life_ms: int) -> void:
	_cast_serial += 1
	var path := "" if stem == "" else ("fx/cfg/%s.eft" % stem)
	if path != "":
		_view.set_skill_cast(1, _cast_serial, path, 0, life_ms)


func _step_demo_to(t: float) -> void:
	if not _skill_is_active:
		_step_passive_demo(t)
		return
	match _skill_id:
		1:
			_step_skill_1(t)
		2:
			_step_skill_2(t)
		3:
			_step_skill_3(t)
		4:
			_step_skill_4(t)
		5:
			_step_skill_5(t)
		6:
			_step_skill_6(t)
		7:
			_step_skill_7(t)
		_:
			_step_skill_3(t)


func _step_skill_1(t: float) -> void:
	if t < 0.65:
		_caption_label.text = "走出领地准备前冲..."
		_move_actor_along(1, [Vector2(5.5, 7.5), Vector2(7.5, 7.5)], 0.0, 0.65, t, true)
	elif t < 1.45:
		if _once("cast", t, 0.65):
			_view.trigger_skill_vfx(1, 1, 100, "")
		_caption_label.text = "释放【冲刺】· 风压三环 + 极速突进拉尾！"
		_move_actor_along(1, [Vector2(7.5, 7.5), Vector2(11.5, 7.5), Vector2(11.5, 9.5)], 0.65, 1.45, t, true)
	elif t < 2.60:
		_caption_label.text = "快速切回领地完成闭合扩张"
		_move_actor_along(1, [Vector2(11.5, 9.5), Vector2(6.5, 9.5)], 1.45, 2.60, t, true)
	else:
		if _once("cap", t, 2.60):
			_capture_rect(1, 7, 7, 11, 9)
		_caption_label.text = "领地闭合成功 · 冲刺位移安全高效"
		_move_actor_along(1, [Vector2(6.5, 9.5), Vector2(5.5, 7.5)], 2.60, 4.00, t, false)


func _step_skill_2(t: float) -> void:
	if t < 1.15:
		_caption_label.text = "外出铺设长拖尾（险境中可直接固化）"
		_move_actor_along(1, [Vector2(5.5, 7.5), Vector2(9.5, 7.5), Vector2(9.5, 9.5)], 0.0, 1.15, t, true)
	else:
		if _once("cast", t, 1.15):
			var parts: Array[String] = []
			for idx in _hero_trail:
				parts.append(str(idx))
			_cast_effect("jineng_guhua", 1000)
			_view.trigger_skill_vfx(1, 2, 1000, ",".join(parts))
			for idx in _hero_trail:
				_view.set_cell(idx, 1, 0)
			_hero_trail.clear()
		_caption_label.text = "释放【固化】· 金色光柱 + 整条拖尾原地转正为领地！"
		_move_actor_along(1, [Vector2(9.5, 9.5), Vector2(5.5, 9.5), Vector2(5.5, 7.5)], 1.15, 4.40, t, false)


func _step_skill_3(t: float) -> void:
	if t < 0.65:
		_caption_label.text = "离开领地准备加速扩图..."
		_move_actor_along(1, [Vector2(5.5, 7.5), Vector2(6.5, 7.5)], 0.0, 0.65, t, true)
	elif t < 4.65:
		if _once("cast", t, 0.65):
			_cast_effect("jineng_jiasu", 4000)
			_view.trigger_skill_vfx(1, 3, 4000, "")
			_view.set_player_skill_state(1, false, 0, 75.0)
		_view.sync_skill_vfx_duration(1, int((4.65 - t) * 1000.0))
		if t < 3.15:
			_caption_label.text = "释放【加速】· 移速飙升 + 视野扩大 + 头顶图标与光环持续"
			_move_actor_along(1, [Vector2(6.5, 7.5), Vector2(10.5, 7.5), Vector2(10.5, 10.5), Vector2(6.5, 10.5), Vector2(6.5, 9.5)], 0.65, 3.15, t, true)
		else:
			if _once("cap", t, 3.15):
				_capture_rect(1, 7, 7, 10, 10)
			_caption_label.text = "高速完成大片圈地 · 特效在技能期间全程持续"
			_move_actor_along(1, [Vector2(6.5, 9.5), Vector2(8.5, 7.5), Vector2(5.5, 7.5)], 3.15, 4.65, t, false)
	else:
		if _once("end", t, 4.65):
			_view.clear_skill_vfx(1)
			_view.set_player_skill_state(1, false, 0, 0.0)
		_caption_label.text = "技能结束 · 状态与持续特效同步收起"
		_move_actor_along(1, [Vector2(5.5, 7.5), Vector2(5.5, 7.5)], 4.65, 5.50, t, false)


func _step_skill_4(t: float) -> void:
	if t < 0.65:
		_caption_label.text = "准备开启大丰收冲刺圈地..."
		_move_actor_along(1, [Vector2(5.5, 7.5), Vector2(6.5, 7.5)], 0.0, 0.65, t, true)
	elif t < 5.15:
		if _once("cast", t, 0.65):
			_cast_effect("jineng_fengshou", 4500)
			_view.trigger_skill_vfx(1, 4, 4500, "")
			_view.set_player_skill_state(1, false, 0, 70.0)
		_view.sync_skill_vfx_duration(1, int((5.15 - t) * 1000.0))
		if t < 3.20:
			_caption_label.text = "释放【大丰收】· 头顶丰收标记 + 暖金光环 + 高额圈地分"
			_move_actor_along(1, [Vector2(6.5, 7.5), Vector2(10.5, 7.5), Vector2(10.5, 10.5), Vector2(5.5, 10.5), Vector2(5.5, 9.5)], 0.65, 3.20, t, true)
		else:
			if _once("cap", t, 3.20):
				_capture_rect(1, 7, 7, 10, 10)
			_caption_label.text = "大丰收圈地完成 · 期间额外移速与视野加成持续"
			_move_actor_along(1, [Vector2(5.5, 9.5), Vector2(7.5, 8.5), Vector2(5.5, 7.5)], 3.20, 5.15, t, false)
	else:
		if _once("end", t, 5.15):
			_view.clear_skill_vfx(1)
			_view.set_player_skill_state(1, false, 0, 0.0)
		_caption_label.text = "大丰收结束 · 准备下一轮演示"


func _step_skill_5(t: float) -> void:
	if t < 0.65:
		_caption_label.text = "对手迎面袭来 · 准备开启护盾！"
		_move_actor_along(1, [Vector2(5.5, 7.5), Vector2(7.5, 7.5)], 0.0, 0.65, t, true)
		_move_actor_along(2, [Vector2(11.5, 7.5), Vector2(10.0, 7.5)], 0.0, 0.65, t, true)
	elif t < 4.35:
		if _once("cast", t, 0.65):
			_cast_effect("jineng_datou", 3700)
			_view.trigger_skill_vfx(1, 5, 3700, "")
			_view.set_player_skill_state(1, false, 1, 0.0)
		_view.sync_skill_vfx_duration(1, int((4.35 - t) * 1000.0))
		if t < 2.15:
			_caption_label.text = "开启【护盾】· 晶蓝护盾罩 + 旋转护盾环全程护体"
			_move_actor_along(1, [Vector2(7.5, 7.5), Vector2(8.5, 7.5)], 0.65, 2.15, t, true)
			_move_actor_along(2, [Vector2(10.0, 7.5), Vector2(8.7, 7.5)], 0.65, 2.15, t, true)
		else:
			if _once("bash", t, 2.15):
				_view.set_player(2, 8.7 * NODE_PX, 7.5 * NODE_PX, 3, "", false, false)
				for idx in _enemy_trail:
					_view.set_cell(idx, 0, 0)
				_enemy_trail.clear()
			_caption_label.text = "正面对撞免疫伤害并击退对手 · 安全撤回"
			_move_actor_along(1, [Vector2(8.5, 7.5), Vector2(8.5, 9.5), Vector2(5.5, 9.5)], 2.15, 3.60, t, true)
			if _once("cap", t, 3.60):
				_capture_rect(1, 7, 7, 8, 9)
	else:
		if _once("end", t, 4.35):
			_view.clear_skill_vfx(1)
			_view.set_player_skill_state(1, false, 0, 0.0)
		_caption_label.text = "护盾时间结束 · 护盾光环收起"


func _step_skill_6(t: float) -> void:
	if t < 0.65:
		_caption_label.text = "发现对手拉出蓝色拖尾 · 准备开启战意！"
		_move_actor_along(1, [Vector2(5.5, 7.5), Vector2(6.5, 7.5)], 0.0, 0.65, t, true)
		_move_actor_along(2, [Vector2(11.5, 7.5), Vector2(9.5, 7.5), Vector2(9.5, 9.5)], 0.0, 1.80, t, true)
	elif t < 5.15:
		if _once("cast", t, 0.65):
			_cast_effect("jineng_kuangbao", 4500)
			_view.trigger_skill_vfx(1, 6, 4500, "")
			_view.set_player_skill_state(1, false, 0, 90.0)
		_view.sync_skill_vfx_duration(1, int((5.15 - t) * 1000.0))
		if t < 2.30:
			_caption_label.text = "释放【战意】· 头顶狂暴图标 + 烈焰光环全程追击"
			_move_actor_along(2, [Vector2(9.5, 7.5), Vector2(9.5, 9.5), Vector2(10.5, 9.5)], 0.65, 2.20, t, true)
			_move_actor_along(1, [Vector2(6.5, 7.5), Vector2(9.5, 7.5), Vector2(9.5, 8.5)], 0.65, 2.30, t, true)
		else:
			if _once("kill", t, 2.30):
				_view.set_player(2, 10.5 * NODE_PX, 9.5 * NODE_PX, 3, "", false, false)
				for idx in _enemy_trail:
					_view.set_cell(idx, 0, 0)
				_enemy_trail.clear()
			_caption_label.text = "成功截断对手拖尾完成击杀 · 战意持续提速"
			_move_actor_along(1, [Vector2(9.5, 8.5), Vector2(9.5, 10.5), Vector2(5.5, 10.5), Vector2(5.5, 8.5)], 2.30, 4.30, t, true)
			if _once("cap", t, 4.30):
				_capture_rect(1, 7, 7, 9, 10)
	else:
		if _once("end", t, 5.15):
			_view.clear_skill_vfx(1)
			_view.set_player_skill_state(1, false, 0, 0.0)
		_caption_label.text = "战意结束 · 特效自动清除"


func _step_skill_7(t: float) -> void:
	if t < 0.65:
		_caption_label.text = "准备施放隐身潜行渗透..."
		_move_actor_along(1, [Vector2(5.5, 7.5), Vector2(6.5, 7.5)], 0.0, 0.65, t, true)
		_move_actor_along(2, [Vector2(11.5, 7.5), Vector2(9.5, 8.5)], 0.0, 1.50, t, false)
	elif t < 4.95:
		if _once("cast", t, 0.65):
			_cast_effect("jineng_yinshen", 4300)
			_view.trigger_skill_vfx(1, 7, 4300, "")
			_view.set_player_skill_state(1, true, 0, 0.0)
		_view.sync_skill_vfx_duration(1, int((4.95 - t) * 1000.0))
		_caption_label.text = "释放【隐身】· 本方半透明轮廓 + 魅影紫环（对敌完全隐形）"
		_move_actor_along(2, [Vector2(9.5, 8.5), Vector2(10.5, 6.5), Vector2(11.5, 7.5)], 1.50, 4.95, t, false)
		_move_actor_along(1, [Vector2(6.5, 7.5), Vector2(8.5, 6.5), Vector2(8.5, 9.5), Vector2(5.5, 9.5)], 0.65, 3.80, t, true)
		if _once("cap", t, 3.80):
			_capture_rect(1, 7, 6, 8, 9)
	else:
		if _once("end", t, 4.95):
			_view.set_player_skill_state(1, false, 0, 0.0)
			_view.clear_skill_vfx(1)
		_caption_label.text = "隐身解除显形 · 顺利安全扩地"


func _step_passive_demo(t: float) -> void:
	var eff := str(_skill_info.get("effect", "常驻被动强化"))
	if _once("spawn_gems", t, 0.20):
		var hint := {"model": "jingyanhezi.glb", "effect": "fx/cfg/zuanshixifu.eft", "scale_raw": 10000}
		_view.add_item(100, "exp", 8.5 * NODE_PX, 7.5 * NODE_PX, hint)
		_view.add_item(101, "exp", 8.5 * NODE_PX, 9.5 * NODE_PX, hint)
	if t < 1.60:
		_caption_label.text = "【被动效果】%s · 对局中自动触发" % eff
		_move_actor_along(1, [Vector2(5.5, 7.5), Vector2(8.5, 7.5)], 0.0, 1.60, t, true)
	elif t < 3.40:
		if _once("gem1", t, 1.60):
			_view.remove_item(100, 1)
		_caption_label.text = "拾取经验宝石 / 连续圈地均可稳定触发该被动加成"
		_move_actor_along(1, [Vector2(8.5, 7.5), Vector2(8.5, 9.5), Vector2(5.5, 9.5)], 1.60, 3.40, t, true)
		if _once("gem2", t, 2.35):
			_view.remove_item(101, 1)
	else:
		if _once("cap", t, 3.40):
			_capture_rect(1, 7, 7, 8, 9)
		_caption_label.text = "被动属性常驻生效 · 无需主动按键释放"
		_move_actor_along(1, [Vector2(5.5, 9.5), Vector2(5.5, 7.5)], 3.40, _cycle_dur, t, false)


func _update_progress_ui() -> void:
	var frac := clampf(_demo_t / maxf(0.1, _cycle_dur), 0.0, 1.0)
	var track_w := _progress_bg.size.x
	_progress_fill.position = Vector2.ZERO
	_progress_fill.size = Vector2(track_w * frac, _progress_bg.size.y)
	_playhead.position = Vector2(clampf(track_w * frac - 2.0, 0.0, maxf(0.0, track_w - 4.0)), -2.0)
	_playhead.size = Vector2(4.0, _progress_bg.size.y + 4.0)

	if _skill_is_active and DEMO_ACTIVE_WINDOWS.has(_skill_id):
		var win: Vector2 = DEMO_ACTIVE_WINDOWS[_skill_id]
		var a0 := clampf(win.x / _cycle_dur, 0.0, 1.0)
		var a1 := clampf(win.y / _cycle_dur, a0, 1.0)
		_active_bar.visible = true
		_active_bar.position = Vector2(track_w * a0, 0.0)
		_active_bar.size = Vector2(maxf(4.0, track_w * (a1 - a0)), _progress_bg.size.y)
	else:
		_active_bar.visible = false

	_time_label.text = "%04.1fs / %04.1fs" % [_demo_t, _cycle_dur]
