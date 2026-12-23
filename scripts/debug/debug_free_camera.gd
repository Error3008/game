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
## P — перенести игрока под камеру (на землю в этой точке; world.teleport_to, загрузка снова у игрока).

const TOGGLE_KEY := KEY_F2
const ANCHOR_KEY := KEY_G
const PLAYER_HERE_KEY := KEY_P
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


func _ready() -> void:
	process_mode = Node.PROCESS_MODE_ALWAYS
	far = 20000.0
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


func _unhandled_input(event: InputEvent) -> void:
	var key := event as InputEventKey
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
	if not _active:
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
	_hint.text = "СВОБОДНАЯ КАМЕРА (F2 — назад)   скорость %.0f м/с (колесо, Shift ×5, Alt ×0.2)   высота %.0f м   загрузка: %s (G)   P — игрок сюда" % [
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
