extends Control
## Отладочная карта погоды (M): весь мир, тучи поверх суши и моря, игрок, ветер. Считается в рабочем потоке.

const WeatherMap := preload("res://scripts/world/weather_map.gd")
const CELLS := 160
const SIDE_PX := 560.0
const SEA := Color(0.16, 0.30, 0.46)
const LAND := Color(0.36, 0.48, 0.27)
const ROCK := Color(0.50, 0.46, 0.42)
## Цвет и плотность по погодам; между соседними — плавно.
const COLORS: Array[Color] = [Color(1, 1, 1, 0.0), Color(0.95, 0.96, 1.0, 0.45), Color(0.66, 0.69, 0.75, 0.85),
		Color(0.27, 0.47, 0.86, 0.95), Color(0.13, 0.22, 0.62, 1.0), Color(0.58, 0.16, 0.66, 1.0)]
const SNOW_COLOR := Color(0.70, 0.95, 1.0)

var weather: Node = null   # weather.gd
var world: Node3D = null   # world_generation.gd

var _map: WeatherMap = null
var _size_m: float = 64000.0
var _ground := PackedColorArray()     # суша и море; заполняет поток при первом расчёте
var _mountain := PackedFloat32Array()
var _snow := PackedFloat32Array()
var _task: int = -1
var _image: Image = null
var _texture: ImageTexture = null


func _ready() -> void:
	mouse_filter = Control.MOUSE_FILTER_IGNORE
	set_anchors_and_offsets_preset(Control.PRESET_TOP_RIGHT)
	offset_left = -SIDE_PX - 16.0
	offset_right = -16.0
	offset_top = 16.0
	offset_bottom = 16.0 + SIDE_PX
	_map = weather.get("map") as WeatherMap
	_size_m = float(world.call("world_size_m"))


func _exit_tree() -> void:
	_finish_task()


func _process(_delta: float) -> void:
	queue_redraw()   # игрок и стрелка ветра
	if _task != -1:
		if not WorkerThreadPool.is_task_completed(_task):
			return
		_finish_task()
		if _texture == null:
			_texture = ImageTexture.create_from_image(_image)
		else:
			_texture.update(_image)
	if visible and _map.sampler != null:
		_task = WorkerThreadPool.add_task(_paint.bind(_map.time_s), false, "карта погоды")


func _finish_task() -> void:
	if _task != -1:
		WorkerThreadPool.wait_for_task_completion(_task)
		_task = -1


## Рабочий поток: картинка на момент t.
func _paint(t: float) -> void:
	if _ground.is_empty():
		_read_ground()
	var shift: Vector2 = _map.drift(t)
	var img := Image.create_empty(CELLS, CELLS, false, Image.FORMAT_RGB8)
	for y in CELLS:
		for x in CELLS:
			var i: int = y * CELLS + x
			img.set_pixel(x, y, _color(_map.value(_cell_pos(x, y), t, shift, _mountain[i]), _ground[i], _snow[i]))
	_image = img


func _read_ground() -> void:
	var s: TerrainSampler = _map.sampler
	for y in CELLS:
		for x in CELLS:
			var p: Vector2 = _cell_pos(x, y)
			var mountain: float = s.mountain_mask(p)
			_mountain.append(mountain)
			_snow.append(WeatherMap.snow_of(s.temperature(p, s.height_m(p))))
			_ground.append(SEA if s.continent_land(p) < 0.0 else LAND.lerp(ROCK, mountain))


func _cell_pos(x: int, y: int) -> Vector2:
	return Vector2(x + 0.5, y + 0.5) * _size_m / CELLS


func _color(v: float, ground: Color, snow: float) -> Color:
	var stage: int = _map.stage_of(v)
	var c: Color = COLORS[stage]
	# Плавно к соседней погоде у границы полосы
	var low: float = _map.limits[stage - 1] if stage > 0 else 0.0
	var k: float = (v - low) / (_map.limits[stage] - low)
	if stage > 0 and k < 0.5:
		c = COLORS[stage - 1].lerp(c, 0.5 + k)
	elif stage < COLORS.size() - 1 and k > 0.5:
		c = c.lerp(COLORS[stage + 1], k - 0.5)
	c = Color(c.lerp(SNOW_COLOR, snow * 0.7 * _map.fall_of(v)), c.a)
	return ground.lerp(Color(c, 1.0), c.a)


func _draw() -> void:
	var font: Font = get_theme_default_font()
	draw_rect(Rect2(-4, -4, SIDE_PX + 8, SIDE_PX + 34), Color(0, 0, 0, 0.6))
	if _texture == null:
		draw_string(font, Vector2(16, 32), "карта погоды считается…")
		return
	draw_texture_rect(_texture, Rect2(0, 0, SIDE_PX, SIDE_PX), false)
	var x: float = 4.0
	for i in COLORS.size():
		draw_rect(Rect2(x, SIDE_PX + 8, 14, 14), LAND.lerp(Color(COLORS[i], 1.0), COLORS[i].a))
		draw_string(font, Vector2(x + 18, SIDE_PX + 20), WeatherMap.NAMES[i], HORIZONTAL_ALIGNMENT_LEFT, -1, 14)
		x += 92.0
	var player := get_tree().get_first_node_in_group("player") as Node3D
	if player == null:
		return
	var local: Vector3 = world.to_local(player.global_position)
	var p: Vector2 = Vector2(local.x, local.z) / _size_m * SIDE_PX
	var tip: Vector2 = p + _map.wind(_map.time_s).normalized() * 40.0
	var back: Vector2 = (p - tip).normalized() * 10.0
	for pass_i in 2:   # чёрная обводка, потом белый рисунок
		var c: Color = Color.BLACK if pass_i == 0 else Color.WHITE
		var w: float = 5.0 if pass_i == 0 else 2.0
		draw_line(p, tip, c, w)
		draw_line(tip, tip + back.rotated(0.5), c, w)
		draw_line(tip, tip + back.rotated(-0.5), c, w)
		draw_circle(p, 6.0 if pass_i == 0 else 4.0, c if pass_i == 0 else Color(1.0, 0.25, 0.2))
