extends CanvasLayer
## Карта мира на весь экран (M): земля, море, озёра, реки, игрок со стрелкой взгляда; погода — слой поверх (Tab).
## Колесо приближает к курсору, перетаскивание сдвигает, щелчок переносит игрока в точку и закрывает карту
## (при свободной камере F2 переносится камера). Мир продолжает идти; управление персонажем и камерой выключено.

const WorldMapImage := preload("res://scripts/world/world_map_image.gd")
const WeatherMapLayer := preload("res://scripts/ui/weather_map_layer.gd")
const WeatherMap := preload("res://scripts/world/weather_map.gd")
const RIVER_SHADER := preload("res://shaders/map_rivers.gdshader")
const ZOOM_MAX := 16.0
const ZOOM_STEP := 1.25
const DRAG_PX := 6.0                 # сдвиг мыши меньше этого — щелчок
const EDGE_M := 200.0                # ближе к краю мира не переносим
const DRY_DEPTH_M := 0.3             # вода не глубже — стоять можно
const DRY_STEP_M := 16.0
const DRY_FAR_M := 3000.0
const BACK := Color(0.07, 0.10, 0.14)
const PLATE := Color(0.0, 0.0, 0.0, 0.6)
const FONT_SIZE := 18

var world: Node3D = null    # world_generation.gd
var weather: Node = null    # weather.gd; может не быть

var _image: WorldMapImage = null
var _texture: ImageTexture = null
var _weather: WeatherMapLayer = null
var _weather_on := false
var _size_m: float = 64000.0
var _centre := Vector2.ZERO          # точка мира в середине экрана, м
var _zoom := 1.0                     # 1 — мир целиком по высоте экрана
var _area := Control.new()           # земля; принимает мышь
var _rivers := MeshInstance2D.new()   # сетка в метрах мира; масштаб — узлом
var _top := Control.new()            # погода, игрок, подписи
var _pressed := false
var _dragged := false
var _press_pos := Vector2.ZERO
var _note := ""
var _mouse_before := Input.MOUSE_MODE_CAPTURED
var _paused: Array[Node] = []
var _paused_modes: Array[int] = []


func _ready() -> void:
	layer = 110
	process_mode = Node.PROCESS_MODE_ALWAYS
	visible = false
	_size_m = float(world.call("world_size_m"))
	_centre = Vector2.ONE * _size_m * 0.5
	for c: Control in [_area, _top]:
		c.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
		c.mouse_filter = Control.MOUSE_FILTER_IGNORE
		c.texture_filter = CanvasItem.TEXTURE_FILTER_LINEAR
		add_child(c)
	_area.add_sibling(_rivers)
	var rivers_material := ShaderMaterial.new()
	rivers_material.shader = RIVER_SHADER
	_rivers.material = rivers_material
	_area.mouse_filter = Control.MOUSE_FILTER_STOP
	_area.clip_contents = true
	_area.gui_input.connect(_on_mouse)
	_area.draw.connect(_draw_land)
	_top.draw.connect(_draw_top)
	if weather != null:
		_weather = WeatherMapLayer.new()
		_weather.setup(weather.get("map") as WeatherMap, _size_m)


func _exit_tree() -> void:
	if _image != null:
		_image.cancel()
	if _weather != null:
		_weather.finish()


func open() -> void:
	if visible:
		return
	visible = true
	_note = ""
	_pressed = false
	_mouse_before = Input.mouse_mode
	Input.mouse_mode = Input.MOUSE_MODE_VISIBLE
	_pause_controls()


func close() -> void:
	if not visible:
		return
	visible = false
	Input.mouse_mode = _mouse_before
	for i in _paused.size():
		if is_instance_valid(_paused[i]):
			_paused[i].process_mode = _paused_modes[i] as Node.ProcessMode
	_paused.clear()
	_paused_modes.clear()


## Ввод игрока, вращение камеры мышью и свободная камера — выключены, пока открыта карта.
func _pause_controls() -> void:
	var player := _player()
	if player != null:
		var actor := player as CombatCharacter3D
		if actor != null:   # снять последнюю команду бега и блок
			actor.cmd_block_release()
			actor.cmd_move(Vector3.ZERO, false)
		for c: Node in player.get_children():
			if c is PlayerController or c.name == &"SpringArmPivot":
				_pause(c)
	var cam := _free_camera()
	if cam != null:
		_pause(cam)


func _pause(node: Node) -> void:
	_paused.append(node)
	_paused_modes.append(node.process_mode)
	node.process_mode = Node.PROCESS_MODE_DISABLED


func _player() -> Node3D:
	return get_tree().get_first_node_in_group("player") as Node3D


## Свободная камера, даже если она сейчас выключена (иначе F2 сработает под картой).
func _free_camera() -> DebugFreeCamera:
	for c: Node in get_tree().get_nodes_in_group(&"origin_shift"):
		if c is DebugFreeCamera:
			return c as DebugFreeCamera
	return null


func _input(event: InputEvent) -> void:
	if not visible:
		return
	var key := event as InputEventKey
	if key == null or not key.pressed or key.echo:
		return
	if key.keycode == KEY_ESCAPE:
		close()
	elif key.keycode == KEY_TAB:
		_weather_on = not _weather_on and _weather != null
	else:
		return
	get_viewport().set_input_as_handled()


func _process(_delta: float) -> void:
	if _image != null and _image.poll():
		_texture = ImageTexture.create_from_image(_image.image)
		_rivers.mesh = _image.rivers
		print("Карта мира: посчитана за %.2f с" % _image.seconds)
	if not visible:
		return
	if _image == null:
		_start_image()
	if _weather_on:
		_weather.update()
	_rivers.position = to_screen(Vector2.ZERO)
	_rivers.scale = Vector2.ONE / _metres_per_px()
	(_rivers.material as ShaderMaterial).set_shader_parameter("px_per_m", _rivers.scale.x)
	_area.queue_redraw()
	_top.queue_redraw()


func _start_image() -> void:
	var water := world.get("water") as WorldMapImage.WorldWater
	if water == null or not water.ready or water.lakes == null:
		return
	_image = WorldMapImage.new()
	_image.start(water, world.call("terrain_sampler") as TerrainSampler)


# --- Масштаб и мышь ---

func _metres_per_px() -> float:
	return _size_m / maxf(_area.size.y, 1.0) / _zoom


func to_screen(p: Vector2) -> Vector2:
	return (p - _centre) / _metres_per_px() + _area.size * 0.5


func to_world(screen: Vector2) -> Vector2:
	return (screen - _area.size * 0.5) * _metres_per_px() + _centre


func zoom_at(screen: Vector2, factor: float) -> void:
	var p := to_world(screen)
	_zoom = clampf(_zoom * factor, 1.0, ZOOM_MAX)
	_centre += p - to_world(screen)
	_clamp_centre()


## Мир не уезжает с экрана: за край видно не больше, чем при показе целиком.
func _clamp_centre() -> void:
	var half := _area.size * 0.5 * _metres_per_px()
	for a in 2:
		var h := minf(half[a], _size_m * 0.5)
		_centre[a] = clampf(_centre[a], h, _size_m - h)


func _on_mouse(event: InputEvent) -> void:
	var motion := event as InputEventMouseMotion
	if motion != null and _pressed:
		if not _dragged and motion.position.distance_to(_press_pos) > DRAG_PX:
			_dragged = true
		if _dragged:
			_centre -= motion.relative * _metres_per_px()
			_clamp_centre()
	var button := event as InputEventMouseButton
	if button == null:
		return
	if button.button_index == MOUSE_BUTTON_LEFT:
		if button.pressed:
			_pressed = true
			_dragged = false
			_press_pos = button.position
		elif _pressed:
			_pressed = false
			if not _dragged:
				go_to(to_world(button.position))
	elif button.pressed and button.button_index == MOUSE_BUTTON_WHEEL_UP:
		zoom_at(button.position, ZOOM_STEP)
	elif button.pressed and button.button_index == MOUSE_BUTTON_WHEEL_DOWN:
		zoom_at(button.position, 1.0 / ZOOM_STEP)


# --- Перенос ---

## Перенос в точку мира (м). В глубокой воде стоять нельзя — берётся ближайший берег.
func go_to(point: Vector2) -> void:
	if _image == null or _image.image == null:
		return
	if point.x < 0.0 or point.y < 0.0 or point.x > _size_m or point.y > _size_m:
		_note = "Это за краем мира"
		return
	point = point.clamp(Vector2.ONE * EDGE_M, Vector2.ONE * (_size_m - EDGE_M))
	var free_cam := get_viewport().get_camera_3d() as DebugFreeCamera
	if free_cam != null:
		close()
		free_cam.go_to(point)
		return
	var dry := dry_point(point)
	if dry == Vector2.INF:
		_note = "Здесь вода, до берега дальше %.0f км" % (DRY_FAR_M / 1000.0)
		return
	close()
	world.call("teleport_to", dry)


## Ближайшая точка, где можно стоять; Vector2.INF — рядом нет.
func dry_point(point: Vector2) -> Vector2:
	if _depth(point) <= DRY_DEPTH_M:
		return point
	var r := DRY_STEP_M
	while r <= DRY_FAR_M:
		for k in 24:
			var p := (point + Vector2.from_angle(k * TAU / 24.0) * r).clamp(
					Vector2.ONE * EDGE_M, Vector2.ONE * (_size_m - EDGE_M))
			if _depth(p) <= DRY_DEPTH_M:
				return p
		r += maxf(DRY_STEP_M, r * 0.05)
	return Vector2.INF


## Глубина воды над дном, м; 0 — сухо.
func _depth(p: Vector2) -> float:
	var bed := float(world.call("bed_m", p))
	var level := float(world.call("water_level_at", world.to_global(Vector3(p.x, bed, p.y))))
	return 0.0 if is_nan(level) else level - world.to_global(Vector3(p.x, bed, p.y)).y


# --- Рисование ---

func _draw_land() -> void:
	_area.draw_rect(Rect2(Vector2.ZERO, _area.size), BACK)
	if _texture != null:
		_area.draw_texture_rect(_texture, _world_rect(), false)


func _world_rect() -> Rect2:
	return Rect2(to_screen(Vector2.ZERO), Vector2.ONE * _size_m / _metres_per_px())


func _draw_top() -> void:
	if _weather_on and _weather.texture != null:
		_top.draw_texture_rect(_weather.texture, _world_rect(), false)
	if _texture == null:
		_text(_area.size * 0.5 - Vector2(130, 0), "Карта мира считается…")
	else:
		_draw_player()
		_draw_cursor_info()
	_draw_scale()
	_text(Vector2(16, _area.size.y - 16), "Щелчок — перенестись    Колесо — приблизить    Тянуть — сдвинуть    Tab — погода    M, Esc — закрыть")
	if _weather_on:
		_draw_weather_legend()


func _draw_player() -> void:
	var player := _player()
	if player == null:
		return
	var local := world.to_local(player.global_position)
	var p := to_screen(Vector2(local.x, local.z))
	var cam := get_viewport().get_camera_3d()
	if cam is DebugFreeCamera:   # игрок — точкой, стрелка — у камеры
		_top.draw_circle(p, 7.0, Color.BLACK)
		_top.draw_circle(p, 5.0, Color(1.0, 0.25, 0.2))
		var cl := world.to_local(cam.global_position)
		p = to_screen(Vector2(cl.x, cl.z))
	var look := Vector2.UP
	if cam != null:
		var f := world.global_basis.inverse() * -cam.global_basis.z
		if Vector2(f.x, f.z).length() > 0.001:
			look = Vector2(f.x, f.z).normalized()
	for pass_i in 2:   # чёрная обводка, потом сама стрелка
		var s := 17.0 if pass_i == 0 else 12.0
		var arrow := PackedVector2Array([p + look * s * 1.4, p + look.rotated(2.5) * s, p - look * s * 0.35, p + look.rotated(-2.5) * s])
		_top.draw_colored_polygon(arrow, Color.BLACK if pass_i == 0 else Color(1.0, 0.25, 0.2))


func _draw_cursor_info() -> void:
	var p := to_world(_area.get_local_mouse_position())
	var text := _note
	if p.x >= 0.0 and p.y >= 0.0 and p.x < _size_m and p.y < _size_m:
		var i := _image.cell_at(p)
		var what := "высота %.0f м" % _image.height(i)
		if _image.is_sea(i):
			what = "море, глубина %.0f м" % -_image.height(i)
		elif _image.is_lake(i):
			what = "озеро"
		text = "%.0f  %.0f    %s%s" % [p.x, p.y, what, "" if _note.is_empty() else "    " + _note]
	if not text.is_empty():
		_text(Vector2(16, 32), text)


## Линейка: круглое число километров или метров, не длиннее 220 точек.
func _draw_scale() -> void:
	var step := 100.0
	for s: float in [200.0, 500.0, 1000.0, 2000.0, 5000.0, 10000.0]:
		if s / _metres_per_px() <= 220.0:
			step = s
	var w := step / _metres_per_px()
	var at := Vector2(_area.size.x - w - 24.0, _area.size.y - 22.0)
	_text(at - Vector2(0, 12), "%.0f км" % (step / 1000.0) if step >= 1000.0 else "%.0f м" % step)
	_top.draw_rect(Rect2(at - Vector2(2, 2), Vector2(w + 4, 9)), Color.BLACK)
	_top.draw_rect(Rect2(at, Vector2(w, 5)), Color.WHITE)


func _draw_weather_legend() -> void:
	var at := Vector2(_area.size.x - 170.0, 32.0)
	_top.draw_rect(Rect2(at - Vector2(10, 22), Vector2(170, WeatherMapLayer.COLORS.size() * 26.0 + 44.0)), PLATE)
	var font := _top.get_theme_default_font()
	for i in WeatherMapLayer.COLORS.size():
		var c := WeatherMapLayer.COLORS[i]
		_top.draw_rect(Rect2(at + Vector2(0, -13), Vector2(16, 16)), Color(0.36, 0.48, 0.27).lerp(Color(c, 1.0), c.a))
		_top.draw_string(font, at + Vector2(26, 1), WeatherMap.NAMES[i], HORIZONTAL_ALIGNMENT_LEFT, -1, FONT_SIZE)
		at.y += 26.0
	var wind := _weather.map.wind(_weather.map.time_s)
	_top.draw_string(font, at + Vector2(26, 6), "ветер", HORIZONTAL_ALIGNMENT_LEFT, -1, FONT_SIZE)
	var mid := at + Vector2(8, 0)
	var dir := wind.normalized() * 10.0
	_top.draw_line(mid - dir, mid + dir, Color.WHITE, 2.0, true)
	_top.draw_line(mid + dir, mid + dir - dir.rotated(0.6) * 0.8, Color.WHITE, 2.0, true)
	_top.draw_line(mid + dir, mid + dir - dir.rotated(-0.6) * 0.8, Color.WHITE, 2.0, true)


func _text(at: Vector2, text: String) -> void:
	var font := _top.get_theme_default_font()
	var size := font.get_string_size(text, HORIZONTAL_ALIGNMENT_LEFT, -1, FONT_SIZE)
	_top.draw_rect(Rect2(at + Vector2(-8, -size.y + 2), size + Vector2(16, 6)), PLATE)
	_top.draw_string(font, at, text, HORIZONTAL_ALIGNMENT_LEFT, -1, FONT_SIZE)
