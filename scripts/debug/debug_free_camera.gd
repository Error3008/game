class_name DebugFreeCamera
extends Camera3D
## Свободная камера для отладки (F2): летает отдельно, игрок стоит на месте.
## По умолчанию мир грузится вокруг игрока, а не камеры (центр загрузки — `_follow_player` в world_generation.gd),
## так что улетев далеко, видно край загруженного мира и дальний рельеф. G — привязать загрузку к камере
## и обратно (world.stream_anchor); игрок на это время заморожен, оживает, когда его чанк снова загружен.
## Дальность (трава, пластинки, средние деревья, цвет рельефа, скрытие объектов) считается от центра загрузки:
## пока загрузка у игрока — мир выглядит так, как его видит игрок, и к дальним деревьям можно подлететь.
## Создаётся миром в _ready рядом с панелью F3. Камеру игрока не меняет: на время полёта
## выключаются узлы SpringArmPivot (вращение мышью) и PlayerController (ввод), при выходе — включаются.
##
## Управление: мышь — обзор, WASD — полёт, E/Space — вверх, Q/C — вниз,
## Shift — быстрее ×5, Alt — медленнее ×0.2, колесо — базовая скорость, G — загрузка за камерой,
## P — перенести игрока под камеру (на землю в этой точке; world.teleport_to, загрузка снова у игрока),
## J — перенести камеру к координатам мира (м): строка ввода «x z» или «x z высота»; загрузка — за камерой.

const TOGGLE_KEY := KEY_F2
const ANCHOR_KEY := KEY_G
const PLAYER_HERE_KEY := KEY_P
const GOTO_KEY := KEY_J
## Перенос к координатам без высоты: камера встаёт на столько назад и выше точки и смотрит на неё, м.
const GOTO_BACK_M := 45.0
const GOTO_UP_M := 25.0
const MOUSE_SENS := 0.003
const SPEED_MIN := 2.0
const SPEED_MAX := 2000.0
const SPEED_STEP := 1.25

var speed : float = 20.0   # м/с
var world : Node = null   # world_generation.gd (поле stream_anchor); задаёт мир при создании

var _active := false
var _yaw := 0.0
var _pitch := 0.0
var _prev_camera : Camera3D = null
var _disabled_nodes : Array[Node] = []
var _hint := Label.new()
var _hint_layer := CanvasLayer.new()
var _goto_layer := CanvasLayer.new()   # строка ввода координат (J)
var _goto_edit := LineEdit.new()
var _goto_note := Label.new()
var _goto_mouse := Input.MOUSE_MODE_CAPTURED   # режим мыши до открытия строки


func _ready() -> void:
	process_mode = Node.PROCESS_MODE_ALWAYS
	far = 60000.0
	add_to_group(&"origin_shift")   # перенос начала координат двигает и камеру
	_hint_layer.layer = 100
	_hint_layer.visible = false
	_hint.add_theme_font_size_override("font_size", 16)
	_hint.add_theme_color_override("font_outline_color", Color.BLACK)
	_hint.add_theme_constant_override("outline_size", 4)
	_hint.anchor_top = 1.0
	_hint.anchor_bottom = 1.0
	_hint.position = Vector2(12, -40)
	_hint_layer.add_child(_hint)
	add_child(_hint_layer)
	_build_goto()


func _build_goto() -> void:
	_goto_layer.layer = 101
	_goto_layer.visible = false
	var box := VBoxContainer.new()
	box.set_anchors_preset(Control.PRESET_CENTER_TOP)
	box.position = Vector2(-260, 220)   # ниже панели F3
	box.custom_minimum_size = Vector2(520, 0)
	_goto_note.add_theme_font_size_override("font_size", 16)
	_goto_note.add_theme_color_override("font_outline_color", Color.BLACK)
	_goto_note.add_theme_constant_override("outline_size", 4)
	_goto_edit.add_theme_font_size_override("font_size", 22)
	_goto_edit.placeholder_text = "41121 27694"
	_goto_edit.keep_editing_on_text_submit = true   # после неверного ввода можно сразу исправить
	_goto_edit.text_submitted.connect(_on_goto_submitted)
	_goto_edit.gui_input.connect(_on_goto_input)
	box.add_child(_goto_note)
	box.add_child(_goto_edit)
	_goto_layer.add_child(box)
	add_child(_goto_layer)


func _unhandled_input(event: InputEvent) -> void:
	if _goto_layer.visible:
		return
	var key := event as InputEventKey
	# по месту клавиши: работает и в русской раскладке
	if key != null and key.pressed and not key.echo and key.physical_keycode == GOTO_KEY and is_instance_valid(world):
		_open_goto()
		get_viewport().set_input_as_handled()
		return
	if key != null and key.pressed and not key.echo and key.keycode == TOGGLE_KEY:
		_set_active(not _active)
		get_viewport().set_input_as_handled()
		return
	if not _active:
		return
	if key != null and key.pressed and not key.echo and key.keycode == ANCHOR_KEY and is_instance_valid(world):
		_set_anchor(not _anchored())
		get_viewport().set_input_as_handled()
		return
	if key != null and key.pressed and not key.echo and key.keycode == PLAYER_HERE_KEY and is_instance_valid(world):
		_player_here()
		get_viewport().set_input_as_handled()
		return
	var motion := event as InputEventMouseMotion
	if motion != null and Input.mouse_mode == Input.MOUSE_MODE_CAPTURED:
		_yaw -= motion.relative.x * MOUSE_SENS
		_pitch = clampf(_pitch - motion.relative.y * MOUSE_SENS, -PI * 0.49, PI * 0.49)
		rotation = Vector3(_pitch, _yaw, 0.0)
	var button := event as InputEventMouseButton
	if button != null and button.pressed:
		if button.button_index == MOUSE_BUTTON_WHEEL_UP:
			speed = minf(speed * SPEED_STEP, SPEED_MAX)
		elif button.button_index == MOUSE_BUTTON_WHEEL_DOWN:
			speed = maxf(speed / SPEED_STEP, SPEED_MIN)
		elif button.button_index == MOUSE_BUTTON_LEFT and Input.mouse_mode != Input.MOUSE_MODE_CAPTURED:
			Input.mouse_mode = Input.MOUSE_MODE_CAPTURED
	if key != null and key.pressed and not key.echo and key.keycode == KEY_ESCAPE:
		Input.mouse_mode = Input.MOUSE_MODE_VISIBLE


func _process(delta: float) -> void:
	if not _active or _goto_layer.visible:
		return
	var dir := Vector3.ZERO
	if Input.is_physical_key_pressed(KEY_W): dir.z -= 1.0
	if Input.is_physical_key_pressed(KEY_S): dir.z += 1.0
	if Input.is_physical_key_pressed(KEY_A): dir.x -= 1.0
	if Input.is_physical_key_pressed(KEY_D): dir.x += 1.0
	var up := 0.0
	if Input.is_physical_key_pressed(KEY_E) or Input.is_physical_key_pressed(KEY_SPACE): up += 1.0
	if Input.is_physical_key_pressed(KEY_Q) or Input.is_physical_key_pressed(KEY_C): up -= 1.0
	var mult := 1.0
	if Input.is_physical_key_pressed(KEY_SHIFT): mult = 5.0
	elif Input.is_physical_key_pressed(KEY_ALT): mult = 0.2
	var move := global_basis * dir + Vector3.UP * up
	if move != Vector3.ZERO:
		global_position += move.normalized() * speed * mult * delta
	_hint.text = "СВОБОДНАЯ КАМЕРА (F2 — назад)   скорость %.0f м/с (колесо, Shift ×5, Alt ×0.2)   высота %.0f м   загрузка: %s (G)   P — игрок сюда   J — к координатам" % [
			speed * mult, global_position.y, "за камерой" if _anchored() else "у игрока (дальность от игрока)"]


func _anchored() -> bool:
	return is_instance_valid(world) and world.get("stream_anchor") == self


func _set_anchor(on: bool) -> void:
	if not is_instance_valid(world):
		return
	world.set("stream_anchor", self if on else null)
	print("[свободная камера] загрузка мира %s" % ("за камерой" if on else "у игрока"))


## Игрок — на землю под камерой. Загрузка отвязывается от камеры: телепорт строит круг вокруг игрока.
func _player_here() -> void:
	if _anchored():
		_set_anchor(false)
	var local := (world as Node3D).to_local(global_position)
	world.call("teleport_to", Vector2(local.x, local.z))


## Строка ввода координат. Если в буфере обмена уже лежат координаты — они подставлены.
func _open_goto() -> void:
	_goto_mouse = Input.mouse_mode
	Input.mouse_mode = Input.MOUSE_MODE_VISIBLE
	_goto_note.text = "Координаты: x z, м (третье число — высота). Enter — перенести, Esc — отмена"
	var clip := DisplayServer.clipboard_get()
	if clip.length() < 60 and not parse_point(clip).is_empty():
		_goto_edit.text = clip.strip_edges()
	_goto_layer.visible = true
	_goto_edit.grab_focus()
	_goto_edit.select_all()


func _close_goto() -> void:
	_goto_edit.release_focus()
	_goto_layer.visible = false
	Input.mouse_mode = _goto_mouse


func _on_goto_input(event: InputEvent) -> void:
	var key := event as InputEventKey
	if key != null and key.pressed and key.keycode == KEY_ESCAPE:
		_goto_edit.accept_event()
		_close_goto()


func _on_goto_submitted(text: String) -> void:
	var v := parse_point(text)
	var size : float = world.call("world_size_m")
	if v.is_empty():
		_goto_note.text = "Не понял. Нужно два числа через пробел или запятую, например: 41121 27694"
		return
	if v[0] < 0.0 or v[1] < 0.0 or v[0] > size or v[1] > size:
		_goto_note.text = "Это за краем мира: числа от 0 до %.0f" % size
		return
	_close_goto()
	go_to(Vector2(v[0], v[1]), v[2] if v.size() > 2 else NAN)


## Координаты из текста: «41121 27694», «(41121, 27694)», «x, z, высота». Пусто — не нашлось.
static func parse_point(text: String) -> PackedFloat64Array:
	var re := RegEx.create_from_string("(-?\\d+(?:\\.\\d+)?)[\\s,;]+(-?\\d+(?:\\.\\d+)?)(?:[\\s,;]+(-?\\d+(?:\\.\\d+)?))?")
	var m := re.search(text)
	var out := PackedFloat64Array()
	if m == null:
		return out
	for i in range(1, 4):
		if m.get_string(i) != "":
			out.append(m.get_string(i).to_float())
	return out


## Камера — к точке мира (м), загрузка — за ней; игрок остаётся на месте. Высота не задана — встаёт поодаль
## и смотрит на точку, задана — прямо в точку на этой высоте, взгляд прежний.
func go_to(point: Vector2, height: float = NAN) -> void:
	_set_active(true)
	var w := world as Node3D
	if is_nan(height):
		var target : float = world.call("surface_m", point)
		var back := Vector2(sin(_yaw), cos(_yaw)) * GOTO_BACK_M
		var top := target
		for k in 4:   # не оказаться внутри склона между камерой и точкой
			top = maxf(top, world.call("surface_m", point + back * (k + 1) / 4.0))
		var y := top + GOTO_UP_M
		global_position = w.to_global(Vector3(point.x + back.x, y, point.y + back.y))
		_pitch = -atan2(y - target, GOTO_BACK_M)
	else:
		global_position = w.to_global(Vector3(point.x, height, point.y))
	rotation = Vector3(_pitch, _yaw, 0.0)
	_set_anchor(true)
	print("[свободная камера] к точке (%.0f, %.0f)" % [point.x, point.y])


## Вызывается переносом начала координат (world_generation.gd, группа origin_shift).
func shift_origin(offset: Vector3) -> void:
	global_position += offset


func _set_active(on: bool) -> void:
	if on == _active:
		return
	var player := get_tree().get_first_node_in_group("player") as Node3D
	if on:
		_prev_camera = get_viewport().get_camera_3d()
		if _prev_camera != null:
			global_transform = _prev_camera.global_transform
		var e := global_rotation
		_pitch = e.x
		_yaw = e.y
		rotation = Vector3(_pitch, _yaw, 0.0)
		_disabled_nodes.clear()
		if player != null:
			var actor := player as CombatCharacter3D
			if actor != null:
				actor.cmd_move(Vector3.ZERO, false)   # снять последнюю команду бега
			for n: Node in player.get_children():
				if n is PlayerController or n.name == &"SpringArmPivot":
					if n.process_mode != Node.PROCESS_MODE_DISABLED:
						n.process_mode = Node.PROCESS_MODE_DISABLED
						_disabled_nodes.append(n)
		make_current()
		if is_instance_valid(world):
			world.set("lod_from_center", true)   # дальность — от игрока, пока загрузка у него
	else:
		if _anchored():
			_set_anchor(false)
		if is_instance_valid(world):
			world.set("lod_from_center", false)
		for n: Node in _disabled_nodes:
			if is_instance_valid(n):
				n.process_mode = Node.PROCESS_MODE_INHERIT
		_disabled_nodes.clear()
		if is_instance_valid(_prev_camera):
			_prev_camera.make_current()
		else:
			clear_current()
	_active = on
	_hint_layer.visible = on
	print("[свободная камера] %s" % ("включена" if on else "выключена"))
