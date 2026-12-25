extends RefCounted
## Вода мира (этап 7.0.11): сетка высот всего мира с шагом STEP_M и проход воды (озёра, прорезы, сток)
## считаются одной фоновой задачей, пока игрок ждёт посадку. Главный поток не ждёт; готовность —
## poll() из _process мира. Высоты — на видеокарте (своё устройство, режим HEIGHTS), без окна —
## на процессоре; проход — HydroMapNative (C++, addons/hydro), без модуля — скрипт hydro_map.gd.
## Затем реки (river_net.gd, 7.0.12) — разрезы рельефа той же видеокартой. Пока только расчёт: результат
## лежит в hydro и rivers, рисовать — следующие шаги.

const GpuTerrain := preload("res://scripts/world/gpu_terrain.gd")
const HydroScript := preload("res://scripts/world/hydro_map.gd")
const RiverNet := preload("res://scripts/world/river_net.gd")
const RiverCarve := preload("res://scripts/world/river_carve.gd")
const RiverWater := preload("res://scripts/world/river_water.gd")
const LakeMap := preload("res://scripts/world/lake_map.gd")
const EXTENSION_PATH := "res://addons/hydro/hydro.gdextension"
const NATIVE_CLASS := "HydroMapNative"
## Шаг сетки воды, м (как в пробах 7.0.x).
const STEP_M := 64.0

var sampler : TerrainSampler = null
## Высоты на видеокарте (false — на процессоре: без окна или при ошибке видеокарты).
var use_gpu : bool = true
## Готовый проход воды (HydroMapNative или скрипт HydroMap); null, пока не готово.
var hydro : RefCounted = null
## Реки (RiverNet, 7.0.12); null, пока не готово.
var rivers : RiverNet = null
## Прорез русел в рельефе (river_carve.gd, этап 7.2); null, пока не готово или рек нет.
var carve : RiverCarve = null
## Вода рек (river_water.gd, этап 7.3) и озёра (lake_map.gd); null, пока не готово.
var river_water : RiverWater = null
var lakes : LakeMap = null
## Маска моря для глади океана (шаг 7.1 В), n×n по STEP_M: 255 — гладь рисуется, 0 — нет (низины ниже
## уровня моря, не ставшие морем, с запасом в клетку вокруг). Считается в фоне вместе с проходом.
var sea_mask : Image = null
## Где может быть гладь рек и озёр: (n + 1)² сумм «мокрых» клеток STEP_M от угла мира (far_ring.gd _is_wet). С запасом:
## клетка мокрая, если до неё достаёт озеро с кольцом или маской разлива либо край реки + RiverWater.MARGIN_M.
var fresh_sum := PackedInt32Array()
## Готово ли (выставляет poll() в основном потоке).
var ready : bool = false
## Время шагов, с: "высоты", "сборка шейдера", "проход", "реки", "всего"; и откуда высоты и проход.
var times : Dictionary = {}
var heights_source : String = ""
var pass_source : String = ""
## Текст ошибки видеокарты, если пришлось уйти на процессор.
var gpu_error : String = ""

## Сторона сетки воды, клеток.
var n : int = 0
var _task : int = -1
var _rows : Array = []
var _cancel : bool = false
var _result : RefCounted = null
var _native : bool = false
var _rivers_result : RiverNet = null
var _carve_result : RiverCarve = null
var _river_water_result : RiverWater = null
var _lakes_result : LakeMap = null
var _rd : RenderingDevice = null
var _gt : GpuTerrain = null
var _xs_in := PackedFloat32Array()
var _xs_k : int = 0
var _xs_t0 : float = 0.0
var _xs_step : float = 0.0


## Запуск из основного потока: модуль подгружается здесь (не в рабочем потоке).
func start() -> void:
	n = int(round(sampler.world_size / STEP_M))
	_native = ClassDB.class_exists(NATIVE_CLASS)
	if not _native and FileAccess.file_exists(EXTENSION_PATH):
		GDExtensionManager.load_extension(EXTENSION_PATH)
		_native = ClassDB.class_exists(NATIVE_CLASS)
	_task = WorkerThreadPool.add_task(_run, false, "вода мира")


## Из _process мира: true в тот кадр, когда расчёт закончился.
func poll() -> bool:
	if ready or _task < 0 or not WorkerThreadPool.is_task_completed(_task):
		return false
	WorkerThreadPool.wait_for_task_completion(_task)
	_task = -1
	hydro = _result
	_result = null
	rivers = _rivers_result
	_rivers_result = null
	carve = _carve_result
	_carve_result = null
	river_water = _river_water_result
	_river_water_result = null
	lakes = _lakes_result
	_lakes_result = null
	ready = hydro != null
	return ready


## Выход или новая генерация: недосчитанные строки высот бросаются, проход (C++ ~0,3 с) дожидается.
func wait() -> void:
	_cancel = true
	if _task >= 0:
		WorkerThreadPool.wait_for_task_completion(_task)
		_task = -1


func _run() -> void:
	var t_all := Time.get_ticks_usec()
	var h := PackedFloat32Array()
	if use_gpu:
		h = _heights_gpu()
	if h.is_empty():
		_free_gpu()
		h = _heights_cpu()
	if _cancel or h.is_empty():
		_free_gpu()
		return
	var hh := PackedFloat64Array()
	hh.resize(h.size())
	for i in h.size():
		hh[i] = h[i]
	var t0 := Time.get_ticks_usec()
	var hm : RefCounted = ClassDB.instantiate(NATIVE_CLASS) if _native else HydroScript.new()
	hm.set("sea_level", sampler.water_level)
	hm.call("build", hh, n, STEP_M)
	pass_source = "C++" if _native else "скрипт"
	times["проход"] = (Time.get_ticks_usec() - t0) / 1e6
	var seeds : PackedByteArray = hm.get("seed_mask")
	var sea := WorkerThreadPool.add_task(func() -> void: sea_mask = _sea_mask(hh, seeds, sampler.water_level), true, "вода мира: море")
	var lm := LakeMap.new()
	lm.build(hm)
	WorkerThreadPool.wait_for_task_completion(sea)
	times["озёра"] = lm.build_time
	_lakes_result = lm
	if not _cancel:
		t0 = Time.get_ticks_usec()
		lm.prepare(sampler.micro_noise)
		times["озёра"] += (Time.get_ticks_usec() - t0) / 1e6
		t0 = Time.get_ticks_usec()
		var rn := RiverNet.new()
		rn.build(hm, _section_heights)
		times["реки"] = (Time.get_ticks_usec() - t0) / 1e6
		_rivers_result = rn
		var rc := RiverCarve.new()
		rc.build(rn, sampler.world_size, sampler.height_m)
		times["прорез"] = rc.build_time
		_carve_result = rc
		lm.extend(_section_heights, rc, sampler.micro_noise)
		# опущенные озёра: устья тянутся до их воды, реки у них — на новом уровне; река, прорезавшая край, опускает озеро до себя
		# истоки — тоже, поэтому прорез строится заново всегда
		rn.sink_mouths(lm.id, lm.level)
		rc.build(rn, sampler.world_size, sampler.height_m, lm)
		times["прорез"] += rc.build_time
		var rw := RiverWater.new()
		rw.build(rn, rc, sampler.world_size, sampler.water_level, hm.get("seed_mask"), lm)
		times["вода рек"] = rw.build_time
		if lm.sink(rw):
			rn.sink_mouths(lm.id, lm.level)
			rc.build(rn, sampler.world_size, sampler.height_m, lm)
			times["прорез"] += rc.build_time
			rw = RiverWater.new()
			rw.build(rn, rc, sampler.world_size, sampler.water_level, hm.get("seed_mask"), lm)
			times["вода рек"] += rw.build_time
		rc.finish()
		# «где вода» — рядом с расстоянием до воды озёр: друг другу не нужны
		var fresh := WorkerThreadPool.add_task(func() -> void: fresh_sum = _fresh_sum(lm, rw), true, "вода мира: где вода")
		lm.finish()
		times["озёра"] += lm.ext_time
		_river_water_result = rw
		WorkerThreadPool.wait_for_task_completion(fresh)
	_free_gpu()
	times["всего"] = (Time.get_ticks_usec() - t_all) / 1e6
	_result = hm


## Видеокарта остаётся до конца задачи: после сетки высот ей же считаются разрезы рек.
func _heights_gpu() -> PackedFloat32Array:
	var t0 := Time.get_ticks_usec()
	_rd = RenderingServer.create_local_rendering_device()
	if _rd == null:
		gpu_error = "нет своего устройства видеокарты"
		return PackedFloat32Array()
	_gt = GpuTerrain.new()
	var err := _gt.setup(sampler, _rd, GpuTerrain.Mode.HEIGHTS)
	if err != "":
		gpu_error = err
		return PackedFloat32Array()
	times["сборка шейдера"] = (Time.get_ticks_usec() - t0) / 1e6
	t0 = Time.get_ticks_usec()
	var h := _gt.height_grid(n, STEP_M)
	times["высоты"] = (Time.get_ticks_usec() - t0) / 1e6
	heights_source = "видеокарта"
	return h


func _free_gpu() -> void:
	if _gt != null:
		_gt.free_gpu()
		_gt = null
	if _rd != null:
		_rd.free()
		_rd = null


## Высоты поперечных разрезов рек (RiverNet): видеокарта или процессор (группа задач).
func _section_heights(sections: PackedFloat32Array, k: int, t0: float, step: float) -> PackedFloat32Array:
	if _gt != null:
		return _gt.height_sections(sections, k, t0, step)
	_xs_in = sections
	_xs_k = k
	_xs_t0 = t0
	_xs_step = step
	@warning_ignore("integer_division")
	var count := sections.size() / 4
	_rows.resize(count)
	var group := WorkerThreadPool.add_group_task(_xs_row, count, -1, false, "вода мира: разрезы")
	WorkerThreadPool.wait_for_group_task_completion(group)
	var out := PackedFloat32Array()
	for r: PackedFloat32Array in _rows:
		out.append_array(r)
	_rows.clear()
	return out


func _xs_row(s: int) -> void:
	var row := PackedFloat32Array()
	row.resize(_xs_k)
	var c := Vector2(_xs_in[s * 4], _xs_in[s * 4 + 1])
	var d := Vector2(_xs_in[s * 4 + 2], _xs_in[s * 4 + 3])
	if not _cancel:
		for j in _xs_k:
			row[j] = sampler.height_m(c + (_xs_t0 + j * _xs_step) * d)
	_rows[s] = row


## Без окна: строки высот группой задач (sampler только читается).
func _heights_cpu() -> PackedFloat32Array:
	var t0 := Time.get_ticks_usec()
	_rows.resize(n)
	var group := WorkerThreadPool.add_group_task(_row, n, -1, false, "вода мира: высоты")
	WorkerThreadPool.wait_for_group_task_completion(group)
	if _cancel:
		return PackedFloat32Array()
	var h := PackedFloat32Array()
	for r: PackedFloat32Array in _rows:
		h.append_array(r)
	_rows.clear()
	times["высоты"] = (Time.get_ticks_usec() - t0) / 1e6
	heights_source = "процессор"
	return h


func _row(y: int) -> void:
	if _cancel:
		return
	var row := PackedFloat32Array()
	row.resize(n)
	for x in n:
		row[x] = sampler.height_m(Vector2((x + 0.5) * STEP_M, (y + 0.5) * STEP_M))
	_rows[y] = row


func _fresh_sum(lm: LakeMap, rw: RiverWater) -> PackedInt32Array:
	var wet := PackedByteArray()
	wet.resize(n * n)
	for i in n * n:
		if lm.map[i] > LakeMap.NO_LAKE:
			wet[i] = 1
	for q in lm.ext_key:   # квадрат между центрами четырёх клеток
		@warning_ignore("integer_division")
		var qy := q / n
		var qx := q - qy * n
		for y in range(qy, mini(qy + 2, n)):
			for x in range(qx, mini(qx + 2, n)):
				wet[y * n + x] = 1
	for p in rw.count:
		var o := p * RiverWater.F
		var r := maxf(rw.piece[o + 6], rw.piece[o + 7]) + RiverWater.MARGIN_M
		var x0 := clampi(floori((minf(rw.piece[o], rw.piece[o + 2]) - r) / STEP_M), 0, n - 1)
		var x1 := clampi(floori((maxf(rw.piece[o], rw.piece[o + 2]) + r) / STEP_M), 0, n - 1)
		var y0 := clampi(floori((minf(rw.piece[o + 1], rw.piece[o + 3]) - r) / STEP_M), 0, n - 1)
		var y1 := clampi(floori((maxf(rw.piece[o + 1], rw.piece[o + 3]) + r) / STEP_M), 0, n - 1)
		for y in range(y0, y1 + 1):
			for x in range(x0, x1 + 1):
				wet[y * n + x] = 1
	var w := n + 1
	var out := PackedInt32Array()
	out.resize(w * w)
	for y in n:
		var row := 0
		for x in n:
			row += wet[y * n + x]
			out[(y + 1) * w + x + 1] = out[y * w + x + 1] + row
	return out


func _sea_mask(hh: PackedFloat64Array, seeds: PackedByteArray, sea: float) -> Image:
	var bytes := PackedByteArray()
	bytes.resize(n * n)
	bytes.fill(255)
	for i in n * n:
		if seeds[i] == 1 or hh[i] > sea:
			continue
		@warning_ignore("integer_division")
		var y := i / n
		var x := i - y * n
		for yy in range(maxi(y - 1, 0), mini(y + 2, n)):
			for xx in range(maxi(x - 1, 0), mini(x + 2, n)):
				bytes[yy * n + xx] = 0
	return Image.create_from_data(n, n, false, Image.FORMAT_L8, bytes)
