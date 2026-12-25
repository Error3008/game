extends RefCounted
## Слой погоды на карте мира (world_map_view.gd): прозрачная картинка туч и осадков на весь мир.
## Считается в рабочем потоке, пока слой показан.

const WeatherMap := preload("res://scripts/world/weather_map.gd")
const CELLS := 160
## Цвет и плотность по погодам; между соседними — плавно.
const COLORS: Array[Color] = [Color(1, 1, 1, 0.0), Color(0.95, 0.96, 1.0, 0.40), Color(0.66, 0.69, 0.75, 0.70),
		Color(0.27, 0.47, 0.86, 0.70), Color(0.13, 0.22, 0.62, 0.75), Color(0.58, 0.16, 0.66, 0.75)]
const SNOW_COLOR := Color(0.70, 0.95, 1.0)

var map: WeatherMap = null
var texture: ImageTexture = null   ## null, пока не посчитана первая картинка

var _size_m: float = 64000.0
var _mountain := PackedFloat32Array()   # заполняет поток при первом расчёте
var _snow := PackedFloat32Array()
var _task: int = -1
var _image: Image = null


func setup(weather_map: WeatherMap, size_m: float) -> void:
	map = weather_map
	_size_m = size_m


## Каждый кадр, пока слой виден: забирает готовую картинку и заказывает следующую.
func update() -> void:
	if _task != -1:
		if not WorkerThreadPool.is_task_completed(_task):
			return
		finish()
		if texture == null:
			texture = ImageTexture.create_from_image(_image)
		else:
			texture.update(_image)
	if map.sampler != null:
		_task = WorkerThreadPool.add_task(_paint.bind(map.time_s), false, "карта погоды")


## Дождаться рабочего потока (перед выходом — обязательно).
func finish() -> void:
	if _task != -1:
		WorkerThreadPool.wait_for_task_completion(_task)
		_task = -1


## Рабочий поток: картинка на момент t.
func _paint(t: float) -> void:
	if _mountain.is_empty():
		_read_ground()
	var shift: Vector2 = map.drift(t)
	var img := Image.create_empty(CELLS, CELLS, false, Image.FORMAT_RGBA8)
	for y in CELLS:
		for x in CELLS:
			var i: int = y * CELLS + x
			img.set_pixel(x, y, _color(map.value(_cell_pos(x, y), t, shift, _mountain[i]), _snow[i]))
	_image = img


func _read_ground() -> void:
	var s: TerrainSampler = map.sampler
	for y in CELLS:
		for x in CELLS:
			var p: Vector2 = _cell_pos(x, y)
			_mountain.append(s.mountain_mask(p))
			_snow.append(WeatherMap.snow_of(s.temperature(p, s.height_m(p))))


func _cell_pos(x: int, y: int) -> Vector2:
	return Vector2(x + 0.5, y + 0.5) * _size_m / CELLS


func _color(v: float, snow: float) -> Color:
	var stage: int = map.stage_of(v)
	var c: Color = COLORS[stage]
	# Плавно к соседней погоде у границы полосы
	var low: float = map.limits[stage - 1] if stage > 0 else 0.0
	var k: float = (v - low) / (map.limits[stage] - low)
	if stage > 0 and k < 0.5:
		c = COLORS[stage - 1].lerp(c, 0.5 + k)
	elif stage < COLORS.size() - 1 and k > 0.5:
		c = c.lerp(COLORS[stage + 1], k - 0.5)
	return Color(c.lerp(SNOW_COLOR, snow * 0.7 * map.fall_of(v)), c.a)
