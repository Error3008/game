extends Node3D
## Объёмные облака (этап 11): гранёные формы `meshes/cloud_*.res` над игроком, расставлены по карте погоды.
## Мир поделён на клетки, которые плывут вместе с рисунком погоды; в клетке одно облако со своими формой, поворотом,
## размером и порогом: пока туч здесь меньше порога, облака нет, больше — оно вырастает из точки. Туча — соседние
## клетки, выросшие внахлёст. Ничего не хранится: облако зависит от клетки, сида и времени погоды.
## Расчёт — в рабочем потоке раз в STEP_S, между расчётами шейдер плавно ведёт облака от прошлого к новому.

const Weather := preload("res://scripts/weather.gd")
const WeatherMap := preload("res://scripts/world/weather_map.gd")
const SkyVeil := preload("res://scripts/world/sky_veil.gd")
const GROUP := &"clouds"
const LAYER := 1 << 1       ## слой отрисовки: свет вспышки молнии (lightning.gd) тучи не трогает
const MESH_PATHS: PackedStringArray = ["res://meshes/cloud_1.res", "res://meshes/cloud_2.res", "res://meshes/cloud_3.res",
		"res://meshes/cloud_4.res", "res://meshes/cloud_5.res", "res://meshes/cloud_6.res"]
const FAR_M := 4000.0  ## дальше — упрощённая форма (`_far`): граней вчетверо меньше
const STEP_S := 1.0
const CELL_M := 600.0
const RADIUS_CELLS := 16      ## 9,6 км: за fade_to шейдера, края не видно
const STATE := 4              ## чисел на клетку: рост, высота, темнота, вытянутость
const STRIDE := 20            ## чисел на облако в MultiMesh: 12 положение, 4 цвет, 4 своих
const LOW_BASE_M := 800.0     ## низ облаков над равниной, м над морем
const CLEARANCE_M := 380.0    ## над горами: настолько выше самой высокой земли вокруг
const MAP_CELL_M := 500.0     ## клетка карты высоты облаков
const MAP_PROBES := 2         ## замеров рельефа на сторону клетки
const MAP_REACH := 4          ## клеток вокруг, где ищется самая высокая земля
const MAP_BLUR := 3           ## сглаживание, клеток: меньше MAP_REACH, иначе облако заденет вершину
const RAIN_DROP_M := 120.0    ## насколько дождевые тучи ниже

signal sky_changed  ## показан новый расчёт: пелену неба пора обновить тем же кадром

@export var weather: Weather
@export var material: ShaderMaterial

## Готовый расчёт: буферы по формам (сначала ближние, потом дальние) и клетка, от которой отсчитаны места.
class Batch extends RefCounted:
	var anchor: Vector2i
	var buffers: Array[PackedFloat32Array] = []
	var state: PackedFloat32Array = []
	var eye: Vector3            ## камера в координатах мира
	var sky: PackedFloat32Array = []    ## пелена по направлениям (sky_veil.gd)
	var shade: PackedFloat32Array = []  ## доля открытого неба над землёй: было и стало
	var shade_was: PackedFloat32Array = []
	var sky_image: Image
	var shade_image: Image
	var base_y: float           ## высота туч у игрока, м над морем

var veil_texture: ImageTexture = null
var shade_texture: ImageTexture = null

var _nodes: Array[MultiMeshInstance3D] = []
var _offsets: Array[Vector2i] = []  ## клетки круга, ближние первыми: дальние закрыты ближними и почти не рисуются
var _shown: Batch = null
var _next: Batch = null
var _task: int = -1
var _blend: float = 1.0
var _base_map: PackedFloat32Array = []  ## высота низа облаков по миру: плавно поднимается к горам
var _base_side: int = 0
var _world_m: float = 0.0
var _clusters := FastNoiseLite.new()


func _ready() -> void:
	add_to_group(GROUP)
	_clusters.noise_type = FastNoiseLite.TYPE_SIMPLEX_SMOOTH
	_clusters.fractal_type = FastNoiseLite.FRACTAL_NONE
	_clusters.frequency = 0.21  # на клетку: соседние облака собираются в группы по 2–3 клетки
	_clusters.seed = weather.map_seed() + 1
	for x in range(-RADIUS_CELLS, RADIUS_CELLS + 1):
		for y in range(-RADIUS_CELLS, RADIUS_CELLS + 1):
			if x * x + y * y <= RADIUS_CELLS * RADIUS_CELLS:
				_offsets.append(Vector2i(x, y))
	_offsets.sort_custom(func(a: Vector2i, b: Vector2i) -> bool: return a.length_squared() < b.length_squared())
	var far := AABB(Vector3.ONE * -2.0e4, Vector3.ONE * 4.0e4)
	var paths: Array[String] = []
	for path: String in MESH_PATHS:
		paths.append(path)
	for path: String in MESH_PATHS:
		paths.append(path.replace(".res", "_far.res"))
	for path: String in paths:
		var mm := MultiMesh.new()
		mm.transform_format = MultiMesh.TRANSFORM_3D
		mm.use_colors = true
		mm.use_custom_data = true
		mm.mesh = load(path) as Mesh
		mm.custom_aabb = far
		var node := MultiMeshInstance3D.new()
		node.multimesh = mm
		node.material_override = material
		node.layers = LAYER
		node.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
		node.gi_mode = GeometryInstance3D.GI_MODE_DISABLED
		add_child(node)
		_nodes.append(node)


func _exit_tree() -> void:
	if _task >= 0:
		WorkerThreadPool.wait_for_task_completion(_task)
		_task = -1


func _process(delta: float) -> void:
	if weather.map.sampler == null:
		return
	_blend = minf(_blend + delta / STEP_S, 1.0)
	if _task >= 0 and WorkerThreadPool.is_task_completed(_task):
		WorkerThreadPool.wait_for_task_completion(_task)
		_task = -1
	if _task < 0:
		if _next != null and _blend >= 1.0:
			_show_next()
		if _next == null:
			_start_task()
	_place()
	material.set_shader_parameter(&"blend", _blend)


## Облака плывут каждый кадр: сдвигается весь узел.
func _place() -> void:
	if _shown == null:
		return
	var at: Vector2 = weather.map.drift(weather.map.time_s) + Vector2(_shown.anchor) * CELL_M
	global_position = weather.world.to_global(Vector3(at.x, 0.0, at.y))


func _show_next() -> void:
	_shown = _next
	_next = null
	_blend = 0.0
	for i in _nodes.size():
		var mm: MultiMesh = _nodes[i].multimesh
		var count: int = _shown.buffers[i].size() / STRIDE
		_nodes[i].visible = count > 0
		if count > 0:
			if mm.instance_count != count:
				mm.instance_count = count
			mm.buffer = _shown.buffers[i]
	if veil_texture == null:
		veil_texture = ImageTexture.create_from_image(_shown.sky_image)
		shade_texture = ImageTexture.create_from_image(_shown.shade_image)
	else:
		veil_texture.update(_shown.sky_image)
		shade_texture.update(_shown.shade_image)
	_place()
	sky_changed.emit()


## Есть ли готовый расчёт: до него небо ясное.
func is_shown() -> bool:
	return _shown != null


## Переход от прошлого расчёта к новому, 0…1.
func blend() -> float:
	return _blend


## Высота туч в сцене.
func base_height() -> float:
	return weather.world.to_global(Vector3(0.0, _shown.base_y, 0.0)).y


## Низ тучи над точкой мира (x, z), м над морем. Только после is_shown().
func belly(pos: Vector2, fall: float) -> float:
	return _base_at(pos) - RAIN_DROP_M * fall


## Угол карты света в сцене (x, z).
func shade_corner() -> Vector2:
	return Vector2(global_position.x, global_position.z) - Vector2.ONE * (SkyVeil.SHADE * SkyVeil.SHADE_M * 0.5)


## Какая доля солнца доходит до точки сцены. ray — сдвиг тени на метр высоты (то же, что в cloud_shade.gdshaderinc).
func sun_share(pos: Vector3, ray: Vector2) -> float:
	var at: Vector2 = Vector2(pos.x, pos.z) + ray * maxf(base_height() - pos.y, 0.0)
	var g: Vector2 = ((at - shade_corner()) / SkyVeil.SHADE_M - Vector2(0.5, 0.5)).clampf(0.0, SkyVeil.SHADE - 1.001)
	var x: int = int(g.x)
	var y: int = int(g.y)
	var i: int = x * SkyVeil.SHADE + y
	var open: Array[float] = []
	for k: int in [i, i + 1, i + SkyVeil.SHADE, i + SkyVeil.SHADE + 1]:
		open.append(lerpf(_shown.shade_was[k], _shown.shade[k], _blend))
	return SkyVeil.sun_share(lerpf(lerpf(open[0], open[1], g.y - y), lerpf(open[2], open[3], g.y - y), g.x - x))


func _start_task() -> void:
	var cam: Camera3D = get_viewport().get_camera_3d()
	if cam == null:
		return
	var eye: Vector3 = weather.world.to_local(cam.global_position)
	var t: float = weather.map.time_s
	var shift: Vector2 = weather.map.drift(t)
	var batch := Batch.new()
	batch.anchor = Vector2i(((Vector2(eye.x, eye.z) - shift) / CELL_M).floor())
	batch.eye = eye
	_next = batch
	_world_m = weather.world.call("world_size_m") as float
	_task = WorkerThreadPool.add_task(_compute.bind(batch, _shown, t, shift), false, "облака")


## Рабочий поток: какие облака есть сейчас в круге вокруг batch.anchor. old — что показано (от него идёт переход).
func _compute(batch: Batch, old: Batch, t: float, shift: Vector2) -> void:
	var map: WeatherMap = weather.map
	if _base_map.is_empty():
		_build_base_map(map.sampler)
	var side: int = RADIUS_CELLS * 2 + 1
	batch.state.resize(side * side * STATE)
	for i in MESH_PATHS.size() * 2:
		batch.buffers.append(PackedFloat32Array())
	var eye := Vector2(batch.eye.x, batch.eye.z)
	var corner: Vector2 = Vector2(batch.anchor) * CELL_M + shift  # середина круга облаков и карты света
	var grid: PackedFloat32Array = _weather_grid(map, eye, t, shift)
	batch.shade = SkyVeil.shade_start(grid, eye - corner)
	var rng := RandomNumberGenerator.new()
	for off: Vector2i in _offsets:
		var cell: Vector2i = batch.anchor + off
		rng.seed = hash(Vector3i(cell.x, cell.y, _clusters.seed))
		var place: Vector2 = Vector2(rng.randf_range(0.1, 0.9), rng.randf_range(0.1, 0.9))
		var limit: float = threshold(cell, rng.randf())
		var shape: int = rng.randi() % MESH_PATHS.size()
		var size: float = rng.randf_range(230.0, 420.0)
		var turn: float = rng.randf() * TAU
		var wide := Vector3(rng.randf_range(0.9, 1.25), rng.randf_range(0.8, 1.15), rng.randf_range(0.9, 1.3))
		var lift: float = rng.randf_range(-70.0, 70.0)

		var pos: Vector2 = (Vector2(cell) + place) * CELL_M + shift
		var mountain: float = map.sampler.mountain_mask(pos)
		var v: float = map.value(pos, t, shift, mountain)
		var cover: float = map.clouds_of(v)
		var grow: float = growth(cover, limit) * lerpf(0.8, 1.45, cover)
		var base: float = belly(pos, map.fall_of(v)) + lift
		var dark: float = darkness(map, v)
		var tall: float = 0.5 * map.storm_of(v)

		var i: int = ((off.x + RADIUS_CELLS) * side + off.y + RADIUS_CELLS) * STATE
		batch.state[i] = grow
		batch.state[i + 1] = base
		batch.state[i + 2] = dark
		batch.state[i + 3] = tall
		var was_grow: float = grow
		var was_base: float = base
		var was_dark: float = dark
		var was_tall: float = tall
		if old != null:
			var o: Vector2i = cell - old.anchor + Vector2i(RADIUS_CELLS, RADIUS_CELLS)
			var p: Vector2i = o - Vector2i(RADIUS_CELLS, RADIUS_CELLS)
			if p.length_squared() <= RADIUS_CELLS * RADIUS_CELLS:
				var j: int = (o.x * side + o.y) * STATE
				was_grow = old.state[j]
				was_base = old.state[j + 1]
				was_dark = old.state[j + 2]
				was_tall = old.state[j + 3]
		if grow > 0.0:
			SkyVeil.shade_spot(batch.shade, (Vector2(off) + place) * CELL_M, size * grow * (wide.x + wide.z) * 0.5)
		if grow <= 0.0 and was_grow <= 0.0:
			continue
		var b := Basis(Vector3.UP, turn).scaled_local(wide * size)
		var at: Vector2 = (Vector2(off) + place) * CELL_M
		if off.length() * CELL_M > FAR_M:
			shape += MESH_PATHS.size()
		batch.buffers[shape].append_array(PackedFloat32Array([
				b.x.x, b.y.x, b.z.x, at.x, b.x.y, b.y.y, b.z.y, 0.0, b.x.z, b.y.z, b.z.z, at.y,
				was_dark, dark, was_tall, tall, was_grow, grow, was_base, base]))
	batch.base_y = _base_at(eye)
	batch.sky = SkyVeil.panorama(grid, maxf(batch.base_y - batch.eye.y, 250.0))
	batch.shade_was = _shade_before(batch, old)
	batch.sky_image = SkyVeil.image(old.sky if old != null else batch.sky, batch.sky, SkyVeil.AZ, SkyVeil.EL)
	batch.shade_image = SkyVeil.image(batch.shade_was, batch.shade, SkyVeil.SHADE, SkyVeil.SHADE)


## Погода крупной сеткой вокруг глаза: для пелены и сплошной тени.
func _weather_grid(map: WeatherMap, eye: Vector2, t: float, shift: Vector2) -> PackedFloat32Array:
	var n: int = SkyVeil.GRID
	var grid := PackedFloat32Array()
	grid.resize(n * n * SkyVeil.GRID_STATE)
	var i: int = 0
	for x in n:
		for y in n:
			var pos: Vector2 = eye + (Vector2(x, y) - Vector2.ONE * ((n - 1) * 0.5)) * SkyVeil.GRID_M
			var v: float = map.value(pos, t, shift, map.sampler.mountain_mask(pos))
			grid[i] = SkyVeil.veil_of(map.clouds_of(v))
			grid[i + 1] = darkness(map, v)
			grid[i + 2] = map.fall_of(v)
			grid[i + 3] = map.storm_of(v)
			i += SkyVeil.GRID_STATE
	return grid


## Прошлая карта света, переложенная на новый круг клеток: точки совпадают, круг сдвинут на целое число клеток.
func _shade_before(batch: Batch, old: Batch) -> PackedFloat32Array:
	if old == null:
		return batch.shade
	var step: Vector2i = (batch.anchor - old.anchor) * int(CELL_M / SkyVeil.SHADE_M)
	if step == Vector2i.ZERO:
		return old.shade
	var n: int = SkyVeil.SHADE
	var out: PackedFloat32Array = batch.shade.duplicate()
	for x in range(maxi(0, -step.x), mini(n, n - step.x)):
		for y in range(maxi(0, -step.y), mini(n, n - step.y)):
			out[x * n + y] = old.shade[(x + step.x) * n + y + step.y]
	return out


## Рабочий поток, один раз: самая высокая земля вокруг каждой клетки плюс запас, сглажено.
func _build_base_map(sampler: TerrainSampler) -> void:
	var n: int = ceili(_world_m / MAP_CELL_M)
	var h := PackedFloat32Array()
	h.resize(n * n)
	var step: float = MAP_CELL_M / MAP_PROBES
	for x in n:
		for y in n:
			var top: float = LOW_BASE_M - CLEARANCE_M
			for i in MAP_PROBES * MAP_PROBES:
				top = maxf(top, sampler.height_m(Vector2(x, y) * MAP_CELL_M + Vector2(i % MAP_PROBES + 0.5, i / MAP_PROBES + 0.5) * step))
			h[x * n + y] = top + CLEARANCE_M
	for along: int in [1, n]:
		h = _sweep(h, n, along, MAP_REACH, true)
	for along: int in [1, n]:
		h = _sweep(h, n, along, MAP_BLUR, false)
	_base_side = n
	_base_map = h


## Проход вдоль строк (along = 1) или столбцов (along = n): наибольшее или среднее по окну ±reach.
func _sweep(h: PackedFloat32Array, n: int, along: int, reach: int, biggest: bool) -> PackedFloat32Array:
	var across: int = n if along == 1 else 1
	var out := PackedFloat32Array()
	out.resize(n * n)
	for line in n:
		for i in n:
			var top: float = -INF
			var sum: float = 0.0
			for k in range(i - reach, i + reach + 1):
				var v: float = h[line * across + clampi(k, 0, n - 1) * along]
				top = maxf(top, v)
				sum += v
			out[line * across + i * along] = top if biggest else sum / (reach * 2 + 1)
	return out


func _base_at(pos: Vector2) -> float:
	var g: Vector2 = (pos / MAP_CELL_M - Vector2(0.5, 0.5)).clampf(0.0, _base_side - 1.001)
	var x: int = int(g.x)
	var y: int = int(g.y)
	var i: int = x * _base_side + y
	var left: float = lerpf(_base_map[i], _base_map[i + 1], g.y - y)
	var right: float = lerpf(_base_map[i + _base_side], _base_map[i + _base_side + 1], g.y - y)
	return lerpf(left, right, g.x - x)


## Порог клетки 0…1: при какой доле закрытого неба в ней появляется облако. Соседи похожи — облака держатся группами.
func threshold(cell: Vector2i, own: float) -> float:
	var n: float = clampf(_clusters.get_noise_2d(cell.x, cell.y) * 0.6 + 0.5, 0.0, 1.0)
	return lerpf(own, n, 0.5)


## Насколько выросло облако: 0 — нет, 1 — в полную силу.
static func growth(cover: float, limit: float) -> float:
	return smoothstep(limit, limit + 0.2, cover * 1.1 + 0.1)


## Темнота тучи: облачно — белые, пасмурно — сероватые, дождь — серые, гроза — самые тёмные.
static func darkness(map: WeatherMap, v: float) -> float:
	var over: float = map.limits[WeatherMap.Stage.CLOUDY]
	var rain: float = map.limits[WeatherMap.Stage.OVERCAST]
	var storm: float = lerpf(map.limits[WeatherMap.Stage.DOWNPOUR], 1.0, 0.5)
	return 0.35 * smoothstep(over - 0.1, rain, v) + 0.65 * smoothstep(rain - 0.02, storm, v)
