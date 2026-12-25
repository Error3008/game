extends RefCounted
## Картинка карты мира (клавиша M): цвет земли по биомам с тенью склонов, море и озёра по глубине, реки — отрезками.
## Один пиксель — клетка сетки воды (64 м). Строки считаются в рабочих потоках; только в памяти.

const WorldWater := preload("res://scripts/world/world_water.gd")
const SEA_SHALLOW := Color(0.30, 0.55, 0.70)
const SEA_DEEP := Color(0.10, 0.24, 0.42)
const SEA_DEEP_M := 80.0
const LAKE := Color(0.27, 0.53, 0.72)
## Склоны на карте круче настоящих, иначе мир выглядит плоским.
const SHADE_K := 5.0
const LIGHT := Vector3(-1.0, 1.4, -1.0)
## Толщина рек на экране не меньше: у ручья и у самой широкой, точек.
const RIVER_MIN_PX := 1.0
const RIVER_BIG_PX := 3.0

var n: int = 0
var step_m: float = 64.0
var image: Image = null   ## null, пока не готова
## Реки: полоски по отрезкам кривой, м (shaders/map_rivers.gdshader); null — рек нет.
var rivers: ArrayMesh = null
var river_count: int = 0   ## отрезков
var seconds: float = 0.0

var _sampler: TerrainSampler = null
var _h := PackedFloat64Array()
var _sea := PackedByteArray()
var _lake := PackedInt32Array()
var _rows: Array[PackedByteArray] = []
var _group: int = -1
var _cancel: bool = false
var _t0: int = 0


func start(water: WorldWater, sampler: TerrainSampler) -> void:
	_t0 = Time.get_ticks_msec()
	_sampler = sampler
	n = water.n
	step_m = WorldWater.STEP_M
	_h = water.hydro.get("h")
	_sea = water.hydro.get("seed_mask")
	_lake = water.lakes.id
	_read_rivers(water)
	_rows.resize(n)
	_group = WorkerThreadPool.add_group_task(_row, n, -1, false, "карта мира")


## Из главного потока; true в тот кадр, когда картинка готова.
func poll() -> bool:
	if _group == -1 or not WorkerThreadPool.is_group_task_completed(_group):
		return false
	finish()
	var data := PackedByteArray()
	for r: PackedByteArray in _rows:
		data.append_array(r)
	_rows.clear()
	image = Image.create_from_data(n, n, false, Image.FORMAT_RGB8, data)
	seconds = (Time.get_ticks_msec() - _t0) / 1000.0
	return true


func finish() -> void:
	if _group != -1:
		WorkerThreadPool.wait_for_group_task_completion(_group)
		_group = -1


## Выход: недосчитанные строки бросаются.
func cancel() -> void:
	_cancel = true
	finish()


func is_sea(cell: int) -> bool:
	return _sea[cell] != 0 and _h[cell] < _sampler.water_level


func is_lake(cell: int) -> bool:
	return _lake[cell] >= 0


func height(cell: int) -> float:
	return _h[cell]


## Номер клетки под точкой мира (м); за краем — ближайшая.
func cell_at(p: Vector2) -> int:
	return clampi(int(p.y / step_m), 0, n - 1) * n + clampi(int(p.x / step_m), 0, n - 1)


func _row(y: int) -> void:
	if _cancel:
		return
	var row := PackedByteArray()
	row.resize(n * 3)
	for x in n:
		var c := _color(x, y)
		row[x * 3] = clampi(int(c.r * 255.0), 0, 255)
		row[x * 3 + 1] = clampi(int(c.g * 255.0), 0, 255)
		row[x * 3 + 2] = clampi(int(c.b * 255.0), 0, 255)
	_rows[y] = row


func _color(x: int, y: int) -> Color:
	var i := y * n + x
	if is_sea(i):
		return SEA_SHALLOW.lerp(SEA_DEEP, sqrt(clampf((_sampler.water_level - _h[i]) / SEA_DEEP_M, 0.0, 1.0)))
	if is_lake(i):
		return LAKE
	var p := Vector2(x + 0.5, y + 0.5) * step_m
	var dx := (_land(x + 1, y) - _land(x - 1, y)) / (2.0 * step_m)
	var dz := (_land(x, y + 1) - _land(x, y - 1)) / (2.0 * step_m)
	var c := _sampler.color_from_weights(_sampler.biome_weights(p, _h[i], rad_to_deg(atan(sqrt(dx * dx + dz * dz)))))
	var normal := Vector3(-dx * SHADE_K, 1.0, -dz * SHADE_K).normalized()
	var shade := clampf(0.35 + 0.85 * normal.dot(LIGHT.normalized()), 0.45, 1.25)
	return Color(c.r * shade, c.g * shade, c.b * shade)


func _land(x: int, y: int) -> float:
	return maxf(_h[clampi(y, 0, n - 1) * n + clampi(x, 0, n - 1)], _sampler.water_level)


func _read_rivers(water: WorldWater) -> void:
	var rn := water.rivers
	if rn == null or rn.edge_src.is_empty():
		return
	var points := PackedVector2Array()
	var uvs := PackedVector2Array()
	var colors := PackedColorArray()
	var indices := PackedInt32Array()
	var per := rn.CURVE_PARTS + 1
	for e in rn.edge_src.size():
		var w := rn.width[rn.edge_src[e]]
		var min_px := lerpf(RIVER_MIN_PX, RIVER_BIG_PX, clampf(w / rn.MAX_WIDTH_M, 0.0, 1.0)) / 8.0
		for q in range(0, rn.CURVE_PARTS, 2):   # через точку: на карте глаз не отличит
			var o := (e * per + q) * 2
			var a := Vector2(rn.curve[o], rn.curve[o + 1])
			var b := Vector2(rn.curve[o + 4], rn.curve[o + 5])
			var uv := Vector2((b - a).angle(), w)
			var first := points.size()
			for v in 4:
				points.append(a if v < 2 else b)
				uvs.append(uv)
				colors.append(Color(v % 2, 0.0 if v < 2 else 1.0, min_px))
			indices.append_array([first, first + 1, first + 2, first + 1, first + 3, first + 2])
			river_count += 1
	var arrays := []
	arrays.resize(Mesh.ARRAY_MAX)
	arrays[Mesh.ARRAY_VERTEX] = points
	arrays[Mesh.ARRAY_TEX_UV] = uvs
	arrays[Mesh.ARRAY_COLOR] = colors
	arrays[Mesh.ARRAY_INDEX] = indices
	rivers = ArrayMesh.new()
	rivers.add_surface_from_arrays(Mesh.PRIMITIVE_TRIANGLES, arrays)
