class_name ChunkStreamer
extends RefCounted

## Загрузка чанков вокруг игрока: круг radius чанков, при движении ближние запрашиваются первыми,
## дальние выгружаются. Расчёт по одному чанку в WorkerThreadPool, очередь готовых данных, добавление
## в сцену порциями (spawn_chunks_per_frame), отложенная загрузка травы (grass_uploads_per_frame).
## Узел мира создаёт загрузчик в _ready и копирует в него настройки (_configure_streamer).

## Узлы со скрытием по дальности (visibility_range): в отладке «дальность от игрока» мир скрывает их сам
## (world_generation.gd, _update_lod_ranges) — движок считает дальность только от камеры.
const LOD_RANGED_GROUP := &"lod_ranged"
const DeepWaterEdge := preload("res://scripts/world/deep_water_edge.gd")

## Узел мира: чанки добавляются его детьми.
var world : Node3D
## Сборщики и замер; задаются до start(), потоки только читают.
var chunk_builder : ChunkBuilder = null
var object_scatter : ObjectScatter = null
var grass_builder : GrassBuilder = null
var gen_stats : WorldGenStats = null
## Невидимый край у глубокой воды (шаг 7.1 Г): маску моря даёт мир, когда вода посчитана.
var deep_edge := DeepWaterEdge.new()
## Чанки у глубины, построенные до маски моря: их край достраивается в основном потоке (c → высоты).
var _edge_wait : Dictionary = {}
## Настройки из инспектора мира.
var chunk_size : int = 16
var cell_size : float = 1.0
var objects_seed : int = 1337
var enable_grass : bool = true
## false без окна (headless): MultiMesh травы не строим.
var render_enabled : bool = true
var grass_lod_distance : float = 60.0
var grass_uploads_per_frame : int = 1
var spawn_chunks_per_frame : int = 2
## Ближние копии «видных издалека» (far_visible) не рисуются дальше этого (м от камеры, по каждому
## объекту): там их сменяют копии среднего пояса (MidObjects.fade_in_start). 0 — до края чанков.
var far_swap_m : float = 0.0
## Точка старта: мир сдвинут на -start, по ней трава считает мировую позицию чанка.
var start_point : Vector2 = Vector2.ZERO

## Радиус загрузки в чанках (круг вокруг центра) и запас выгрузки: чанк уходит из сцены, только когда
## он дальше radius + unload_margin, чтобы на границе чанки не мигали туда-сюда.
var radius : int = 10
var unload_margin : int = 2
## Сколько чанков выгружать за кадр (освобождение сотен узлов стволов — заметная работа).
var unload_chunks_per_frame : int = 2
## Сколько чанков одновременно считается в потоках; остальные ждут в очереди по расстоянию,
## поэтому при движении ближние всегда идут первыми, а ненужные отменяются до запуска.
var max_tasks : int = maxi(2, OS.get_processor_count())
## Сколько из них можно запускать сейчас: при загрузке — max_tasks, на ходу меньше. Задаёт мир (_share_tasks)
## каждый кадр: когда фоновых задач больше двух, оконная система поздно отдаёт кадр — рывки (этап 12, шаг 6.2).
var task_limit : int = max_tasks

## Стартовый круг (для спавна врагов-заглушки и сводки замера).
var coords : Array[Vector2] = []

var _started : bool = false
var _cancel : bool = false
# Номер запуска: растёт при start() и stop(). Чанк, посчитанный для старого запуска, в очередь не попадает
# (иначе отложенный _enqueue_chunk старого потока, пришедший после остановки, дал бы дубль).
var _epoch : int = 0
var _center : Vector2i = Vector2i.ZERO
var _loaded : Dictionary = {}             # Vector2i -> MeshInstance3D: чанки в сцене
## Меняется при каждом появлении и уходе чанка (дальняя гладь не рисуется там, где есть ближние чанки).
var loaded_version : int = 0
## Зовётся с материалом глади, когда он создан (мир дописывает маску ближних чанков и опускание дальней земли).
var water_material_ready : Callable = Callable()
var _pending : Dictionary = {}            # Vector2i -> true: считается в потоке или ждёт в очереди спавна
var _to_request : Array[Vector2i] = []    # нужные, ещё не запрошенные; ближние в конце (pop_back)
var _tasks : Dictionary = {}              # id задачи WorkerThreadPool -> Vector2i
var _unload_queue : Array[Vector2i] = []
# Очередь отложенного добавления чанков в сцену. Заполняется из потоков через _enqueue_chunk (call_deferred).
var _chunk_spawn_queue : Array[Dictionary] = []
# Очередь отложенной загрузки травы: ImageTexture.create_from_image распределяется по кадрам.
var _grass_upload_queue : Array[Dictionary] = []
# Остановка: ждём старые задачи без блокировки, потом вызываем _after_stop.
var _stopping : bool = false
# Первый полный круг после start() ещё не собран (загрузка).
var _filling : bool = false
var _after_stop : Callable = Callable()
# Общие CylinderShape3D для стволов: ключ = Vector2i(радиус в 0.1 м, высота в 0.5 м). Только основной поток.
var _trunk_shape_cache : Dictionary = {}
var _capsule_shape_cache : Dictionary = {}
## Общий материал рельефа всех чанков (shaders/terrain_chunk.gdshader), создаётся при первом чанке.
var _terrain_mat : ShaderMaterial = null
const TERRAIN_SHADER := preload("res://shaders/terrain_chunk.gdshader")
var _water_mat : ShaderMaterial = null
const FRESH_WATER_SHADER := preload("res://shaders/fresh_water.gdshader")
## Переход земли к цвету издали: от grass_lod_distance − FAR_FADE_START_M до − FAR_FADE_END_M, м
## (совпадает с плавным исчезновением травинок у края, GRASS_EDGE_FADE).
const FAR_FADE_START_M := 12.0
const FAR_FADE_END_M := 2.0

## Густота травы по расстоянию (этап 5.6): с какого расстояния какая доля травинок, м.
## Переход ступени — ± GRASS_STEP_BAND; у края (grass_lod_distance) доля плавно уходит в ноль
## на последних GRASS_EDGE_FADE метрах. Те же числа уходят в шейдер травы.
const GRASS_STEP1 := Vector2(25.0, 0.5)
const GRASS_STEP2 := Vector2(45.0, 0.25)
const GRASS_STEP_BAND := 3.0
const GRASS_EDGE_FADE := 10.0
## Ширина порога, на котором травинка плавно уменьшается (в долях ранга), — как shrink_band в шейдере.
const GRASS_SHRINK_BAND := 0.08
## Новый чанк травы вырастает за это время, мс.
const GRASS_GROW_MS := 500.0
## Трава в сцене: обрезка хвоста буфера по расстоянию и рост (_update_grass).
var _grass_live : Array[MultiMeshInstance3D] = []

## Начать загрузку круга вокруг чанка center (сборщики и настройки уже заданы).
func start(center: Vector2i) -> void:
	_started = true
	_filling = true
	_cancel = false
	_epoch += 1
	_center = center
	coords.clear()
	for c: Vector2i in _circle(center, radius):
		coords.append(Vector2(c))
	_prune_scatter_tiles(true)
	_refresh()

## Центр загрузки (чанк игрока). Список запросов пересобирается, только когда чанк сменился.
func set_center(center: Vector2i) -> void:
	if not _started or center == _center:
		return
	_center = center
	_prune_scatter_tiles()
	_refresh()

## Выбросить из общего запаса проверенных мест (ObjectScatter) плитки, которые не понадобятся ни одному
## чанку круга: дальше радиуса загрузки с запасом в чанк и самой большой каймы. На ходу — понемногу
## за кадр (process_queues), now — сразу всё.
func _prune_scatter_tiles(now: bool = false) -> void:
	if object_scatter == null:
		return
	var chunk_world := chunk_size * cell_size
	object_scatter.prune_tiles((Vector2(_center) + Vector2(0.5, 0.5)) * chunk_world,
			(radius + 2) * chunk_world + object_scatter._max_reach, now)

## Чанк в сцене (с коллизией).
func is_loaded(c: Vector2i) -> bool:
	return _loaded.has(c)

## Чанки в сцене (номера; только читать).
func loaded_chunks() -> Array:
	return _loaded.keys()

func loaded_count() -> int:
	return _loaded.size()

## Остановить загрузку: незапущенные запросы отменяются, очереди сбрасываются, запущенные задачи
## выходят по флагу. Если задач нет — then вызывается сразу, иначе — в poll_stop(), когда они закончат.
func stop(then: Callable) -> void:
	_started = false
	_cancel = true
	_epoch += 1
	_grass_upload_queue.clear()
	_grass_live.clear()
	_grass_growing.clear()
	_chunk_spawn_queue.clear()
	_to_request.clear()
	_pending.clear()
	_unload_queue.clear()
	_poll_tasks()
	if not _tasks.is_empty():
		_stopping = true
		_after_stop = then
		return
	then.call()

## Дождаться всех задач (уход узла мира из дерева): иначе они обратятся к удалённому узлу.
func wait_all() -> void:
	_cancel = true
	for id: int in _tasks:
		WorkerThreadPool.wait_for_task_completion(id)
	_tasks.clear()
	_stopping = false
	_after_stop = Callable()

## Удалить все чанки из сцены (вызывать, когда задачи точно закончили).
func free_chunks() -> int:
	var removed := 0
	for child: Node in world.get_children():
		if child is MeshInstance3D:
			child.free()
			removed += 1
	_loaded.clear()
	loaded_version += 1
	return removed

## Каждый кадр из _process мира, первым делом. true — идёт остановка (ждём старые задачи без фриза),
## мир в этот кадр больше ничего не делает. Когда задачи закончили — вызывается then из stop().
func poll_stop() -> bool:
	if not _stopping:
		return false
	_poll_tasks()
	if _tasks.is_empty():
		_stopping = false
		var then := _after_stop
		_after_stop = Callable()
		then.call()
	return true

## Каждый кадр из _process мира: запуск задач, загрузка травы, добавление готовых чанков в сцену
## и выгрузка дальних — всё по N за кадр, чтобы не было пиков.
func process_queues() -> void:
	_poll_tasks()
	if object_scatter != null:
		object_scatter.prune_step(PRUNE_USEC)
	while _tasks.size() < mini(task_limit, max_tasks) and not _to_request.is_empty():
		var c : Vector2i = _to_request.pop_back()
		_pending[c] = true
		var id := WorkerThreadPool.add_task(_generate_chunk.bind(_epoch, c))
		_tasks[id] = c

	var uploads_done := 0
	while not _grass_upload_queue.is_empty() and uploads_done < grass_uploads_per_frame:
		var entry : Dictionary = _grass_upload_queue.pop_front()
		var t_up := Time.get_ticks_usec()
		_upload_grass_chunk(entry)
		gen_stats.add_time("загрузка травы", Time.get_ticks_usec() - t_up)
		uploads_done += 1

	var spawns_done := 0
	while not _chunk_spawn_queue.is_empty() and spawns_done < spawn_chunks_per_frame:
		var entry : Dictionary = _chunk_spawn_queue.pop_front()
		var c := Vector2i(entry["pos"] as Vector2)
		_pending.erase(c)
		if not _in_radius(c, radius + unload_margin) or _loaded.has(c):
			continue  # игрок ушёл, пока чанк считался — не нужен
		var t_sp := Time.get_ticks_usec()
		var node := _spawn_chunk(entry["pos"], entry["mesh"], entry["objects"], entry["terrain"], entry.get("col_shape", null))
		_loaded[c] = node
		loaded_version += 1
		var edge_body := DeepWaterEdge.make_body(entry.get("edge_tris", PackedVector3Array()))
		if edge_body != null:
			node.add_child(edge_body)
		var water_mesh : ArrayMesh = entry.get("water_mesh", null)
		if water_mesh != null:
			node.add_child(_water_instance(water_mesh, Vector2(node.position.x, node.position.z)))
		var edge_heights : Array[float] = entry.get("edge_heights", [] as Array[float])
		if not edge_heights.is_empty():
			_edge_wait[c] = edge_heights
		gen_stats.add_time("spawn_chunk", Time.get_ticks_usec() - t_sp)
		spawns_done += 1

	# Края чанков, построенных до маски моря, — по нескольку за кадр, когда маска появилась.
	if not _edge_wait.is_empty() and deep_edge.ready():
		for i in 4:
			if _edge_wait.is_empty():
				break
			var c : Vector2i = _edge_wait.keys()[0]
			var hts : Array[float] = _edge_wait[c]
			_edge_wait.erase(c)
			var node := _loaded.get(c) as MeshInstance3D
			if node == null:
				continue
			var t_ed := Time.get_ticks_usec()
			var body := DeepWaterEdge.make_body(deep_edge.faces(hts, chunk_size, cell_size, Vector2(c) * chunk_size * cell_size))
			if body != null:
				node.add_child(body)
			gen_stats.add_time("край глубины (дозаполнение)", Time.get_ticks_usec() - t_ed)

	_update_grass()

	var unloads_done := 0
	while not _unload_queue.is_empty() and unloads_done < unload_chunks_per_frame:
		var c : Vector2i = _unload_queue.pop_back()
		var node := _loaded.get(c) as MeshInstance3D
		if node == null or _in_radius(c, radius + unload_margin):
			continue  # уже выгружен или игрок вернулся
		var t_un := Time.get_ticks_usec()
		_loaded.erase(c)
		loaded_version += 1
		node.queue_free()
		gen_stats.add_time("выгрузка чанка", Time.get_ticks_usec() - t_un)
		unloads_done += 1

## Сколько мкс за кадр тратить на чистку запаса мест (_prune_scatter_tiles).
const PRUNE_USEC := 200
## Идёт загрузка: первый полный круг после start() ещё не собран.
func filling() -> bool:
	if _filling and chunks_in_scene():
		_filling = false
	return _filling

func tasks_running() -> int:
	return _tasks.size()

## Расстояние до ближайшего ещё не запрошенного чанка, в чанках; INF — запрашивать нечего.
func nearest_request() -> float:
	return Vector2(_to_request[-1] - _center).length() if not _to_request.is_empty() else INF

## Все задачи закончили расчёт (новых запросов нет).
func threads_done() -> bool:
	return _started and _to_request.is_empty() and _tasks.is_empty()

## Весь круг вокруг центра в сцене (трава может ещё догружаться).
func chunks_in_scene() -> bool:
	return threads_done() and _pending.is_empty() and _chunk_spawn_queue.is_empty()

## Все чанки круга радиуса r (не больше radius) вокруг центра в сцене — ближний круг для посадки игрока (этап 6.1в).
func ring_in_scene(r: int) -> bool:
	if not _started:
		return false
	var rr := mini(r, radius)
	for x in range(-rr, rr + 1):
		for y in range(-rr, rr + 1):
			if x * x + y * y <= rr * rr and not _loaded.has(_center + Vector2i(x, y)):
				return false
	return true

func spawn_queue_size() -> int:
	return _chunk_spawn_queue.size()

func grass_queue_size() -> int:
	return _grass_upload_queue.size()

## Пересобрать запросы (нужные, но не загруженные и не в работе; ближние в конце) и список выгрузки.
func _refresh() -> void:
	_to_request.clear()
	var wanted := _circle(_center, radius)
	for i in range(wanted.size() - 1, -1, -1):  # круг отсортирован от центра — кладём дальние первыми
		var c := wanted[i]
		if not _loaded.has(c) and not _pending.has(c):
			_to_request.append(c)
	_unload_queue.clear()
	for c: Vector2i in _loaded:
		if not _in_radius(c, radius + unload_margin):
			_unload_queue.append(c)

## Снять закончившиеся задачи (wait_for_task_completion для законченной — мгновенно, освобождает её).
func _poll_tasks() -> void:
	for id: int in _tasks.keys():
		if WorkerThreadPool.is_task_completed(id):
			WorkerThreadPool.wait_for_task_completion(id)
			_tasks.erase(id)

func _in_radius(c: Vector2i, r: int) -> bool:
	var d := c - _center
	return d.x * d.x + d.y * d.y <= r * r

# Круг вокруг нуля для _circle_r — порядок не зависит от центра, сортировать каждый раз незачем.
var _circle_offsets : Array[Vector2i] = []
var _circle_r : int = -1

## Чанки круга радиуса r вокруг center, от ближних к дальним.
func _circle(center: Vector2i, r: int) -> Array[Vector2i]:
	if _circle_r != r:
		_circle_r = r
		_circle_offsets.clear()
		for x in range(-r, r + 1):
			for y in range(-r, r + 1):
				if x * x + y * y <= r * r:
					_circle_offsets.append(Vector2i(x, y))
		_circle_offsets.sort_custom(func(a: Vector2i, b: Vector2i) -> bool:
			return a.length_squared() < b.length_squared())
	var out : Array[Vector2i] = []
	out.resize(_circle_offsets.size())
	for i in _circle_offsets.size():
		out[i] = center + _circle_offsets[i]
	return out

## Расчёт одного чанка в рабочем потоке: высоты, сетка и коллизия, объекты, трава.
func _generate_chunk(epoch: int, ci: Vector2i) -> void:
	if _cancel or epoch != _epoch:
		return

	var c := Vector2(ci)
	var t_chunk := Time.get_ticks_usec()
	var t_phase := t_chunk

	# --- Кэш высот и цветов (grid_size × grid_size = (chunk_size+1)²) ---
	var grid_size := chunk_size + 1
	var grid := chunk_builder.grid(c)
	var heights : Array[float] = grid["heights"]
	var raw_h   : Array[float] = grid["raw_h"]
	t_phase = _stat_phase("высоты", t_phase)

	var water := chunk_builder.build_water(c, grid)
	var water_mesh : ArrayMesh = water["mesh"]
	var fresh_edge : PackedVector3Array = water["edge"]
	if chunk_builder.fresh_water.enabled():
		t_phase = _stat_phase("гладь рек и озёр", t_phase)
		if water_mesh != null:
			gen_stats.add_count("чанков с водой рек и озёр", 1)
	# после воды: она красит дно в цветах сетки
	var built := chunk_builder.build_mesh(grid)
	var chunk_mesh : ArrayMesh = built["mesh"]
	var chunk_col_shape : ConcavePolygonShape3D = built["collision"]
	t_phase = _stat_phase("сетка+коллизия", t_phase)
	var edge_tris := PackedVector3Array()
	var edge_heights : Array[float] = []
	if deep_edge.may_need(heights):
		if deep_edge.ready():
			edge_tris = deep_edge.faces(heights, chunk_size, cell_size, c * chunk_size * cell_size)
		else:
			edge_heights = heights
		t_phase = _stat_phase("край глубины", t_phase)
	if not fresh_edge.is_empty():
		edge_tris.append_array(fresh_edge)   # край рек и озёр — в то же тело, что и край моря
		gen_stats.add_count("чанков с краем рек и озёр", 1)

	var grid_data := object_scatter.scatter(c)
	var chunk_objects : Array = grid_data["objects"]
	var grass_obstacles : Array = grid_data["grass_obstacles"]
	t_phase = _stat_phase("объекты", t_phase)
	for entry: Dictionary in chunk_objects:
		gen_stats.add_count("объектов (деревья и пр.)", (entry["transforms"] as Array).size())
		gen_stats.add_count("стволов с коллизией", (entry.get("trunks", []) as Array).size())

	var terrain_data : Dictionary = {}
	if enable_grass and render_enabled:
		# Передаём уже построенные кэши — grass_builder.terrain_image
		# больше не вызывает шумы повторно для тех же точек.
		terrain_data = grass_builder.terrain_image(c, grass_obstacles, heights, raw_h,
				grid["grass_top"], grid["grass_root"], grid_size, water["depth"])
		t_phase = _stat_phase("текстура травы", t_phase)
		var chunk_seed := WorldHash.cell_hash(int(c.x), int(c.y), objects_seed)
		terrain_data["multimesh"] = grass_builder.build_multimesh(chunk_seed, grid["grass_density"], grid_size)
		t_phase = _stat_phase("травинки", t_phase)
		gen_stats.add_count("травинок", (terrain_data["multimesh"] as MultiMesh).instance_count)
	gen_stats.add_time("чанк в потоке всего", Time.get_ticks_usec() - t_chunk)
	gen_stats.add_count("чанков", 1)

	# Передаём данные в главный поток через очередь — process() контролирует темп.
	_enqueue_chunk.call_deferred(epoch, c, chunk_mesh, chunk_objects, terrain_data, chunk_col_shape,
			edge_tris, edge_heights, water_mesh)

## Записать время фазы с момента since и вернуть «сейчас» (начало следующей фазы).
func _stat_phase(phase: String, since: int) -> int:
	var now := Time.get_ticks_usec()
	gen_stats.add_time(phase, now - since)
	return now

## Вызывается через call_deferred из потока: кладёт готовые данные чанка в очередь.
func _enqueue_chunk(epoch: int, pos_of_chunk: Vector2, mesh_data: ArrayMesh, chunk_objects: Array, terrain_data: Dictionary, col_shape: Shape3D = null,
		edge_tris := PackedVector3Array(), edge_heights: Array[float] = [], water_mesh: ArrayMesh = null) -> void:
	if epoch != _epoch:
		return
	_chunk_spawn_queue.push_back({
		"pos":       pos_of_chunk,
		"mesh":      mesh_data,
		"objects":   chunk_objects,
		"terrain":   terrain_data,
		"col_shape": col_shape,
		"edge_tris": edge_tris,
		"edge_heights": edge_heights,
		"water_mesh": water_mesh,
	})

## Общий цилиндр для ствола: размеры округляются (радиус до 0.1 м, высота до 0.5 м), чтобы вместо
## сотен одинаковых ресурсов было несколько штук. Вызывать только из основного потока.
func _get_trunk_shape(trunk_radius: float, height: float) -> CylinderShape3D:
	var key := Vector2i(maxi(1, roundi(trunk_radius * 10.0)), maxi(1, roundi(height * 2.0)))
	var shape := _trunk_shape_cache.get(key) as CylinderShape3D
	if shape == null:
		shape = CylinderShape3D.new()
		shape.radius = key.x * 0.1
		shape.height = key.y * 0.5
		_trunk_shape_cache[key] = shape
	return shape

## Общая капсула для лежачего объекта (бревна): радиус до 0.05 м, длина до 0.25 м. Только основной поток.
func _get_lying_shape(cap_radius: float, length: float) -> CapsuleShape3D:
	var key := Vector2i(maxi(1, roundi(cap_radius * 20.0)), maxi(1, roundi(length * 4.0)))
	var shape := _capsule_shape_cache.get(key) as CapsuleShape3D
	if shape == null:
		shape = CapsuleShape3D.new()
		shape.radius = key.x * 0.05
		shape.height = maxf(key.y * 0.25, shape.radius * 2.0)
		_capsule_shape_cache[key] = shape
	return shape

## Гладь рек и озёр чанка (этап 7.3 Б1): общий материал shaders/fresh_water.gdshader, без теней.
## Материал глади (создан или уже есть) — без него null. Мир дописывает в него маску ближних чанков (дальнее кольцо).
func water_material() -> ShaderMaterial:
	return _water_mat

## Создать материал глади заранее: мир зовёт, когда вода посчитана, — иначе рывок у первой воды на ходу.
func prepare_water_material() -> void:
	if _water_mat == null:
		_water_mat = ShaderMaterial.new()
		_water_mat.shader = FRESH_WATER_SHADER
		_water_mat.set_shader_parameter("sea_level", chunk_builder.fresh_water.sea_level)
		var fw := chunk_builder.fresh_water
		if fw.sea_mask != null:
			_water_mat.set_shader_parameter("sea_mask", ImageTexture.create_from_image(fw.sea_mask))
			_water_mat.set_shader_parameter("sea_mask_span_m", fw.sea_step * fw.sea_mask.get_width())
		if water_material_ready.is_valid():
			water_material_ready.call(_water_mat)

func _water_instance(mesh: ArrayMesh, origin: Vector2) -> MeshInstance3D:
	prepare_water_material()
	var mi := MeshInstance3D.new()
	mi.name = "FreshWater"
	mi.mesh = mesh
	mi.material_override = _water_mat
	mi.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	mi.set_instance_shader_parameter("chunk_origin", origin)
	return mi

## Общий материал рельефа: цвет земли, а где трава не рисуется — цвет издали.
func _terrain_material() -> ShaderMaterial:
	if _terrain_mat == null:
		_terrain_mat = ShaderMaterial.new()
		_terrain_mat.shader = TERRAIN_SHADER
		var fade_end := grass_lod_distance - FAR_FADE_END_M if grass_lod_distance > 0.0 else 1.0e9
		var fade_start := grass_lod_distance - FAR_FADE_START_M if grass_lod_distance > 0.0 else 1.0e9 - 1.0
		_terrain_mat.set_shader_parameter("fade_start", fade_start)
		_terrain_mat.set_shader_parameter("fade_end", fade_end)
		# Граница в пикселе (снег, скалы): условия и цвета слоёв — из ресурсов биомов.
		var px := chunk_builder.sampler.pixel_edge_params()
		for key: String in px:
			_terrain_mat.set_shader_parameter(key, px[key])
	return _terrain_mat

func _spawn_chunk(pos_of_chunk : Vector2, mesh_data: ArrayMesh, chunk_objects : Array = [], terrain_data : Dictionary = {}, col_shape: Shape3D = null) -> MeshInstance3D:
	var chunk_node := MeshInstance3D.new()
	chunk_node.mesh = mesh_data

	chunk_node.material_override = _terrain_material()

	# Статическая физическая коллизия рельефа чанка (создана в фоне)
	if col_shape:
		var static_body := StaticBody3D.new()
		static_body.collision_layer = 1
		static_body.collision_mask = 0
		var collision_shape := CollisionShape3D.new()
		collision_shape.shape = col_shape
		static_body.add_child(collision_shape)
		chunk_node.add_child(static_body)

	# Коллизия стволов деревьев и брёвен: одно StaticBody3D на чанк (слой 1, метка TRUNK_BODY_META),
	# формы — прямо в физический сервер, без узлов CollisionShape3D (в лесу это тысячи узлов).
	# Тело — узел: удаляется вместе с чанком (сервер убирает и его формы), луч/пинок получают узел
	# с меткой как раньше. Сами формы живут в кэшах _trunk_shape_cache / _capsule_shape_cache.
	# Высота цилиндра — по AABB меша * масштаб (считается в потоке), над кроной стены нет.
	# Минус: «Видимые формы столкновений» стволов не рисуют (рисуются только узлы-формы).
	# Отложено до этапа 8: коллизия только рядом с игроком и врагами (2–3 чанка), создание порциями.
	var trunk_body: StaticBody3D = null
	var trunk_rid := RID()
	var t_trunks := Time.get_ticks_usec()
	for entry: Dictionary in chunk_objects:
		var trunk_list: Array = entry.get("trunks", [])
		var trunk_heights: PackedFloat32Array = entry.get("trunk_heights", PackedFloat32Array())
		var lying: Array = entry.get("lying", [])
		var lying_sizes: PackedVector2Array = entry.get("lying_sizes", PackedVector2Array())
		if trunk_body == null and (not trunk_list.is_empty() or not lying.is_empty()):
			trunk_body = StaticBody3D.new()
			trunk_body.collision_layer = 1
			trunk_body.collision_mask = 0
			trunk_body.set_meta(WorldSpawner.TRUNK_BODY_META, true)
			chunk_node.add_child(trunk_body)
			trunk_rid = trunk_body.get_rid()
		for ti in trunk_list.size():
			var trunk: Vector4 = trunk_list[ti]
			var cyl := _get_trunk_shape(trunk.w, trunk_heights[ti])
			PhysicsServer3D.body_add_shape(trunk_rid, cyl.get_rid(),
					Transform3D(Basis.IDENTITY, Vector3(trunk.x, trunk.y, trunk.z)))
		# Лежачие капсулы (брёвна) — в то же тело.
		for li in lying.size():
			var cap := _get_lying_shape(lying_sizes[li].x, lying_sizes[li].y)
			PhysicsServer3D.body_add_shape(trunk_rid, cap.get_rid(), lying[li] as Transform3D)
	gen_stats.add_time("стволы (коллизия)", Time.get_ticks_usec() - t_trunks)

	# Объекты: MultiMesh полностью собран в потоке, здесь только связываем с MultiMeshInstance3D.
	for entry: Dictionary in chunk_objects:
		var mm : MultiMesh = entry.get("multimesh", null)
		if mm == null:
			continue
		var mm_inst := MultiMeshInstance3D.new()
		mm_inst.multimesh = mm
		var item : SpawnableItem = entry["item"]
		var static_mat := _static_material(item)
		if static_mat != null:
			mm_inst.material_override = static_mat
		# Дальность — по каждому объекту в шейдере (tree.gdshader / object_static.gdshader); сам узел
		# движок прячет с запасом в полдиагонали чанка, чтобы не срезать объекты раньше шейдера.
		var fade := Vector2.ZERO
		if item.visibility_range > 0.0:
			fade = Vector2(item.visibility_range - minf(10.0, item.visibility_range * 0.2), item.visibility_range)
		elif item.far_visible and far_swap_m > 0.0:
			fade = Vector2(far_swap_m, far_swap_m)
		if fade.y > 0.0:
			mm_inst.set_instance_shader_parameter(NEAR_FADE, fade)
			mm_inst.visibility_range_end = fade.y + chunk_size * cell_size * 0.75
			mm_inst.add_to_group(LOD_RANGED_GROUP)
		if not item.cast_shadows:
			mm_inst.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
		# Для ветра деревьев (tree.gdshader): волна считается от старта, не от нуля сцены.
		mm_inst.set_instance_shader_parameter(SCENE_TO_START, scene_to_start())
		chunk_node.add_child(mm_inst)

	# Трава: MultiMesh уже собран в потоке; очередь нужна, чтобы ImageTexture.create_from_image()
	# распределялся по кадрам без единовременного лока GPU.
	if enable_grass and not terrain_data.is_empty():
		var chunk_world_size := chunk_size * cell_size

		_grass_upload_queue.push_back({
			"chunk_node":       chunk_node,
			"terrain_img":      terrain_data["image"],
			"top_img":          terrain_data["top_image"],
			"root_img":         terrain_data["root_image"],
			"min_h":            terrain_data["min_height"],
			"max_h":            terrain_data["max_height"],
			"chunk_world_size": chunk_world_size,
			"grass_multimesh":  terrain_data["multimesh"],
			"base_mat":         grass_builder.material,
			"chunk_world_pos":  _chunk_origin(pos_of_chunk),
		})

	world.add_child(chunk_node)

	chunk_node.position = Vector3(
		pos_of_chunk.x * chunk_size * cell_size,
		0,
		pos_of_chunk.y * chunk_size * cell_size
	)
	# Угол чанка в координатах генерации — для шума края в шейдере (не зависит от переноса нуля сцены).
	chunk_node.set_instance_shader_parameter("chunk_origin",
			Vector2(chunk_node.position.x, chunk_node.position.z))
	return chunk_node

## Угол чанка относительно точки старта (для маски высот травы в шейдере; от переноса не зависит).
func _chunk_origin(pos_of_chunk: Vector2) -> Vector2:
	return pos_of_chunk * float(chunk_size) * cell_size - start_point

## Параметр шейдеров травы и деревьев: позиция в сцене + он = позиция от точки старта.
const SCENE_TO_START := &"scene_to_start"
const NEAR_FADE := &"near_fade"
const STATIC_SHADER := preload("res://shaders/object_static.gdshader")
var _static_mats : Dictionary = {}    # SpawnableItem -> ShaderMaterial (или null: свой шейдер у модели)

## Замена StandardMaterial3D модели на object_static.gdshader с той же текстурой и цветом — чтобы
## дальность считалась по каждому объекту. У моделей со своим шейдером (tree.gdshader) — null.
func _static_material(item: SpawnableItem) -> ShaderMaterial:
	if _static_mats.has(item):
		return _static_mats[item]
	var m : ShaderMaterial = null
	var src : Material = item.mesh.surface_get_material(0) if item.mesh != null and item.mesh.get_surface_count() > 0 else null
	if src is StandardMaterial3D:
		var sm := src as StandardMaterial3D
		m = ShaderMaterial.new()
		m.shader = STATIC_SHADER
		m.set_shader_parameter("albedo_texture", sm.albedo_texture)
		m.set_shader_parameter("albedo_color", sm.albedo_color)
	_static_mats[item] = m
	return m

## Сдвиг сцены к координатам от старта: локальная точка мира p стоит в сцене в p + world.global_position,
## а от старта она p - start_point. До переносов начала координат — ноль.
func scene_to_start() -> Vector2:
	return -Vector2(world.global_position.x, world.global_position.z) - start_point

## После переноса начала координат: новый сдвиг всем загруженным чанкам — траве (материал свой у каждого
## чанка) и объектам (параметр узла). Переносы редки, обход всех чанков дёшев.
func update_scene_to_start() -> void:
	var v := scene_to_start()
	for ch: Node in world.get_children():
		if not ch is MeshInstance3D:
			continue
		for sub: Node in ch.get_children():
			var mm := sub as MultiMeshInstance3D
			if mm == null:
				continue
			var sm := mm.material_override as ShaderMaterial
			if sm != null:
				sm.set_shader_parameter(SCENE_TO_START, v)
			else:
				mm.set_instance_shader_parameter(SCENE_TO_START, v)

## Доля травинок на расстоянии d, м (как keep в шейдере травы).
func grass_keep(d: float) -> float:
	if grass_lod_distance <= 0.0:
		return 1.0
	var k := lerpf(1.0, GRASS_STEP1.y, smoothstep(GRASS_STEP1.x - GRASS_STEP_BAND, GRASS_STEP1.x + GRASS_STEP_BAND, d))
	k = lerpf(k, GRASS_STEP2.y, smoothstep(GRASS_STEP2.x - GRASS_STEP_BAND, GRASS_STEP2.x + GRASS_STEP_BAND, d))
	return k * (1.0 - smoothstep(grass_lod_distance - GRASS_EDGE_FADE, grass_lod_distance, d))

## За сколько кадров обходятся все чанки травы (_update_grass).
const GRASS_TURNS := 4
## Камера сдвинулась за кадр дальше этого, м (телепорт, смена камеры), — обойти все сразу.
const GRASS_JUMP_M := 4.0
## Наименьший запас по расстоянию между обходами, м.
const GRASS_MARGIN_M := 1.0
var _grass_cursor : int = 0
var _grass_growing : Array[MultiMeshInstance3D] = []
var _grass_eye := Vector3.INF         # точка дальности в прошлом кадре
var _grass_margin : float = GRASS_MARGIN_M

## Чанк травы ещё в сцене (мог быть выгружен): проверять до присваивания в типизированную переменную.
static func _grass_alive(raw: Variant) -> bool:
	return is_instance_valid(raw) and not (raw as Node).is_queued_for_deletion()

## У каждого чанка травы рисуем только начало буфера — столько травинок, сколько шейдер покажет в ближайшей
## к камере точке чанка (дальше доля только меньше, так что картинка та же). Обход — по очереди, весь круг за
## GRASS_TURNS кадров; расстояние берётся с запасом на путь камеры за это время. Новые чанки растут каждый кадр.
func _update_grass() -> void:
	if _grass_live.is_empty():
		return
	var now := Time.get_ticks_msec()
	var g_i := 0
	while g_i < _grass_growing.size():
		var raw : Variant = _grass_growing[g_i]
		if not _grass_alive(raw):
			_grass_growing.remove_at(g_i)
			continue
		var inst : MultiMeshInstance3D = raw
		var g := clampf((now - int(inst.get_meta("grass_born"))) / GRASS_GROW_MS, 0.0, 1.0)
		var mat := inst.material_override as ShaderMaterial
		if mat != null:
			mat.set_shader_parameter("grow", g)
		if g >= 1.0:
			inst.remove_meta("grass_born")
			_grass_growing.remove_at(g_i)
		else:
			g_i += 1
	var cam := world.get_viewport().get_camera_3d()
	if cam == null:
		return
	var eye : Vector3 = world.call("lod_point", cam.global_position)
	var step := eye.distance_to(_grass_eye)
	_grass_eye = eye
	@warning_ignore("integer_division")
	var left := (_grass_live.size() + GRASS_TURNS - 1) / GRASS_TURNS
	if not step < GRASS_JUMP_M:
		left = _grass_live.size()
		step = 0.0
	# Запас растёт сразу, спадает плавно: кадры бывают разной длины.
	_grass_margin = maxf(maxf(GRASS_MARGIN_M, step * GRASS_TURNS * 2.0), _grass_margin * 0.9)
	while left > 0 and not _grass_live.is_empty():
		left -= 1
		if _grass_cursor >= _grass_live.size():
			_grass_cursor = 0
		var raw : Variant = _grass_live[_grass_cursor]
		if not _grass_alive(raw):
			_grass_live.remove_at(_grass_cursor)
			continue
		_grass_cursor += 1
		_show_grass(raw as MultiMeshInstance3D, eye)

## Сколько травинок рисовать чанку, если смотреть из eye (с запасом _grass_margin).
func _show_grass(inst: MultiMeshInstance3D, eye: Vector3) -> void:
	var mm := inst.multimesh
	var box := inst.global_transform * inst.custom_aabb
	var keep := grass_keep(maxf(0.0, eye.distance_to(eye.clamp(box.position, box.end)) - _grass_margin))
	var n := mm.instance_count
	var shown := mini(n, ceili(clampf(keep / (1.0 - GRASS_SHRINK_BAND), 0.0, 1.0) * n))
	if mm.visible_instance_count != shown:
		mm.visible_instance_count = shown
	# Пустой чанк скрываем совсем: MultiMesh с нулём видимых травинок всё равно даёт вызов отрисовки.
	inst.visible = shown > 0

func _upload_grass_chunk(entry: Dictionary) -> void:
	# Нода могла быть удалена (очистка, телепорт, выгрузка при быстром движении), пока трава ждала
	# в очереди. Проверяем до присваивания в типизированную переменную: присвоение удалённого
	# объекта — ошибка скрипта (в игре из редактора отладчик останавливает игру).
	var raw : Variant = entry["chunk_node"]
	if not is_instance_valid(raw) or (raw as Node).is_queued_for_deletion():
		return
	var chunk_node : MeshInstance3D = raw

	var terrain_img      : Image          = entry["terrain_img"]
	var min_h            : float          = entry["min_h"]
	var max_h            : float          = entry["max_h"]
	var chunk_world_size : float          = entry["chunk_world_size"]
	var grass_mm         : MultiMesh      = entry["grass_multimesh"]
	var base_mat         : ShaderMaterial = entry["base_mat"]
	var chunk_world_pos  : Vector2        = entry["chunk_world_pos"]

	var grass_mm_inst := MultiMeshInstance3D.new()
	# MultiMesh уже полностью собран в фоновом потоке — присваиваем мгновенно.
	grass_mm_inst.multimesh = grass_mm
	# Трава тень не отбрасывает: на глаз почти незаметно, экономит 0,35–0,8 мс (замер 5.6).
	grass_mm_inst.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF

	# AABB: Y по фактическим высотам, X/Z с запасом на jitter и scale_rnd
	var margin_below := 1.0
	var margin_above := 2.0
	var margin_xz    := 2.0
	grass_mm_inst.custom_aabb = AABB(
		Vector3(-margin_xz, min_h - margin_below, -margin_xz),
		Vector3(
			chunk_world_size + margin_xz * 2.0,
			(max_h + margin_above) - (min_h - margin_below),
			chunk_world_size + margin_xz * 2.0
		)
	)

	# Отсечение по расстоянию — не целым чанком, а по травинкам: шейдер + _update_grass.
	grass_mm_inst.set_meta("grass_born", Time.get_ticks_msec())
	_grass_live.append(grass_mm_inst)
	_grass_growing.append(grass_mm_inst)

	if base_mat != null:
		var mat_inst := base_mat.duplicate() as ShaderMaterial
		var tex := ImageTexture.create_from_image(terrain_img)
		mat_inst.set_shader_parameter("terrain_data", tex)
		mat_inst.set_shader_parameter("grass_top", ImageTexture.create_from_image(entry["top_img"]))
		mat_inst.set_shader_parameter("grass_root", ImageTexture.create_from_image(entry["root_img"]))
		mat_inst.set_shader_parameter("chunk_size_world", chunk_world_size)
		mat_inst.set_shader_parameter("chunk_world_pos", chunk_world_pos)
		mat_inst.set_shader_parameter(SCENE_TO_START, scene_to_start())
		mat_inst.set_shader_parameter("step1_dist", GRASS_STEP1.x)
		mat_inst.set_shader_parameter("step1_keep", GRASS_STEP1.y)
		mat_inst.set_shader_parameter("step2_dist", GRASS_STEP2.x)
		mat_inst.set_shader_parameter("step2_keep", GRASS_STEP2.y)
		mat_inst.set_shader_parameter("step_band", GRASS_STEP_BAND)
		mat_inst.set_shader_parameter("edge_fade", GRASS_EDGE_FADE)
		mat_inst.set_shader_parameter("lod_end", grass_lod_distance if grass_lod_distance > 0.0 else 1.0e9)
		mat_inst.set_shader_parameter("shrink_band", GRASS_SHRINK_BAND)
		mat_inst.set_shader_parameter("blade_count", grass_mm.instance_count)
		mat_inst.set_shader_parameter("grow", 0.0)
		grass_mm_inst.material_override = mat_inst

	chunk_node.add_child(grass_mm_inst)
	if _grass_eye.is_finite():
		_show_grass(grass_mm_inst, _grass_eye)
