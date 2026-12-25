@tool
extends RefCounted
## Средний пояс (этап 5.5): деревья и крупные валуны «виден издалека» от ближних чанков до outer_m.
## Плитки TILE_M — фиксированная сетка мира, расстановка ObjectScatter.scatter_far (те же места, что
## у ближних объектов), на плитку и тип — один MultiMesh с моделью объекта, без теней.
## Модель — упрощённая копия `meshes/<модель>_far.res` (собирает build_world_meshes.gd), если она есть,
## иначе полная. Материал — tree_far.gdshader: ближе fade_in_start копий не видно (там ближние чанки), у outer_m
## растворяются в пологе дальнего рельефа.
## Расчёт в WorkerThreadPool (не больше max_tasks одновременно), узлы — порциями в process().
## Плитки добавляются по мере готовности (пока плитки нет — виден полог), лишние убираются
## с запасом TILE_M, чтобы на границе не мигали.

const TILE_M := 128.0
const SHADER := preload("res://shaders/tree_far.gdshader")

var world : Node3D
var scatter : ObjectScatter
var max_tasks : int = 2
## Сколько из них можно запускать сейчас (на ходу меньше): задаёт мир каждый кадр, _share_tasks.
var task_limit : int = 64
var tiles_per_frame : int = 2
## Дальние копии появляются от fade_in_start до fade_in_end (м от камеры).
var fade_in_start : float = 136.0
var fade_in_end : float = 156.0
## Дальше outer_m копий нет; от outer_m - fade_out_m растворяются.
var outer_m : float = 500.0
var fade_out_m : float = 30.0
## Породы, которые дальше рисуют пластинки (far_ring.gd), кончаются ближе — у tree_outer_m; остальные (валуны)
## — у outer_m. SpawnableItem -> true; пусто — все до outer_m.
var card_items : Dictionary = {}
var tree_outer_m : float = 500.0

var _materials : Dictionary = {}      # SpawnableItem -> ShaderMaterial
var _meshes : Dictionary = {}         # SpawnableItem -> Mesh (упрощённая копия или полная)
var _root : Node3D = null
var _tiles : Dictionary = {}          # Vector2i -> Node3D (в нём по MultiMeshInstance3D на тип)
var _keep : Dictionary = {}           # плитки, которые не убираем: ключ -> true
var _queue : Array[Vector2i] = []     # ждут расчёта; ближние в конце (pop_back)
var _tasks : Dictionary = {}          # id задачи -> ключ
var _results : Array = []             # [ключ, [[SpawnableItem, MultiMesh], ...], мкс, объектов]
var _ready : Dictionary = {}          # посчитанные, ещё не в сцене: ключ -> массив пар
var _mutex := Mutex.new()
var _has_center : bool = false
var _center := Vector2i.ZERO          # клетка 32 м, где игрок

# Замер: первый полный набор.
var _t_start : int = 0
var _first_done : bool = false
var _sum_usec : int = 0
var _max_usec : int = 0
var _count : int = 0
var _instances : int = 0


## Материалы дальних копий: текстура и цвет — из материала модели. Звать в основном потоке
## после scatter.setup().
func setup() -> void:
	_materials.clear()
	_meshes.clear()
	for it in scatter.items:
		if not it.far_visible or it.mesh == null or _materials.has(it):
			continue
		var far_path := it.mesh.resource_path.get_basename() + "_far.res"
		_meshes[it] = load(far_path) as Mesh if ResourceLoader.exists(far_path) else it.mesh
		var m := ShaderMaterial.new()
		m.shader = SHADER
		var src := it.mesh.surface_get_material(0)
		if src is ShaderMaterial:
			m.set_shader_parameter("albedo_texture", (src as ShaderMaterial).get_shader_parameter("albedo_texture"))
		elif src is StandardMaterial3D:
			var sm := src as StandardMaterial3D
			m.set_shader_parameter("albedo_texture", sm.albedo_texture)
			m.set_shader_parameter("albedo_color", sm.albedo_color)
			if sm.vertex_color_use_as_albedo:
				push_warning("MidObjects: у «%s» цвет из вершин — издали не учитывается." % it.name)
		_materials[it] = m
	_apply_fade()


func _apply_fade() -> void:
	for it: SpawnableItem in _materials:
		var m : ShaderMaterial = _materials[it]
		var end_m := _end_m(it)
		m.set_shader_parameter("fade_in_start", fade_in_start)
		m.set_shader_parameter("fade_in_end", fade_in_end)
		m.set_shader_parameter("fade_out_start", end_m - fade_out_m)
		m.set_shader_parameter("fade_out_end", end_m)


func _end_m(it: SpawnableItem) -> float:
	return minf(tree_outer_m, outer_m) if card_items.has(it) else outer_m


## Плитки дальше tree_outer_m: деревья в них свёрнуты шейдером — не рисовать их совсем.
func _update_tile_trees(key: Vector2i, tile: Node3D) -> void:
	var near := _tile_dist(key, (Vector2(_center) + Vector2(0.5, 0.5)) * 32.0) < tree_outer_m + 23.0
	for c: Node in tile.get_children():
		if c.has_meta("cards"):
			(c as MultiMeshInstance3D).visible = near


## Позиция игрока в локальных координатах мира, м. Набор плиток пересобирается при переходе
## в другую клетку 32 м.
func set_center(local_xz: Vector2) -> void:
	var c := Vector2i((local_xz / 32.0).floor())
	if _has_center and c == _center:
		return
	_has_center = true
	_center = c
	if _t_start == 0:
		_t_start = Time.get_ticks_usec()
	_rebuild_target()


## Ближайшая к p точка плитки — расстояние, м.
static func _tile_dist(key: Vector2i, p: Vector2) -> float:
	var lo := Vector2(key) * TILE_M
	var q := p.clamp(lo, lo + Vector2.ONE * TILE_M)
	return q.distance_to(p)


func _rebuild_target() -> void:
	var p := (Vector2(_center) + Vector2(0.5, 0.5)) * 32.0
	var want_r := outer_m + 23.0          # + половина диагонали клетки 32 м
	var keep_r := want_r + TILE_M
	var in_flight := {}
	for key: Vector2i in _tasks.values():
		in_flight[key] = true
	var n := ceili(keep_r / TILE_M) + 1
	var base := Vector2i((p / TILE_M).floor())
	var want : Array[Vector2i] = []
	_keep.clear()
	for x in range(base.x - n, base.x + n + 1):
		for z in range(base.y - n, base.y + n + 1):
			var key := Vector2i(x, z)
			var d := _tile_dist(key, p)
			if d < keep_r:
				_keep[key] = true
			if d < want_r and not _tiles.has(key) and not _ready.has(key) and not in_flight.has(key):
				want.append(key)
	want.sort_custom(func(a: Vector2i, b: Vector2i) -> bool:
		return _tile_dist(a, p) > _tile_dist(b, p))
	_queue = want
	for key: Vector2i in _ready.keys():
		if not _keep.has(key):
			_ready.erase(key)
	for key: Vector2i in _tiles.keys():
		if not _keep.has(key):
			_instances -= int((_tiles[key] as Node).get_meta("instances", 0))
			(_tiles[key] as Node).queue_free()
			_tiles.erase(key)
		else:
			_update_tile_trees(key, _tiles[key])


## Идёт первая загрузка: полный набор плиток ещё ни разу не собран.
func filling() -> bool:
	return _has_center and not _first_done


## Есть что считать или уже считается.
func busy() -> bool:
	return not _queue.is_empty() or not _tasks.is_empty()


func tasks_running() -> int:
	return _tasks.size()


## Каждый кадр из _process мира: снять готовые задачи, запустить новые, добавить плитки в сцену.
func process() -> void:
	for id: int in _tasks.keys():
		if WorkerThreadPool.is_task_completed(id):
			WorkerThreadPool.wait_for_task_completion(id)
			_tasks.erase(id)
	_mutex.lock()
	var results := _results
	_results = []
	_mutex.unlock()
	for r: Array in results:
		var key : Vector2i = r[0]
		_sum_usec += int(r[2])
		_max_usec = maxi(_max_usec, int(r[2]))
		_count += 1
		if _keep.has(key) and not _tiles.has(key):
			_ready[key] = r
	while _tasks.size() < mini(task_limit, max_tasks) and not _queue.is_empty():
		var key : Vector2i = _queue.pop_back()
		if not _keep.has(key) or _tiles.has(key) or _ready.has(key):
			continue
		var id := WorkerThreadPool.add_task(_build_tile.bind(key), false, "mid tile")
		_tasks[id] = key
	var added := 0
	for key: Vector2i in _ready.keys():
		if added >= tiles_per_frame:
			break
		_add_tile(key, _ready[key])
		_ready.erase(key)
		added += 1
	if not _first_done and _has_center and _queue.is_empty() and _tasks.is_empty() and _ready.is_empty():
		_first_done = true
		print("Средний пояс: %d плиток, %d объектов за %.2f с, плитка в потоке ср %.1f / худшая %.1f мс" % [
			_tiles.size(), _instances, (Time.get_ticks_usec() - _t_start) / 1e6,
			_sum_usec / 1000.0 / maxi(1, _count), _max_usec / 1000.0])


func _add_tile(key: Vector2i, r: Array) -> void:
	if _root == null or not is_instance_valid(_root):
		_root = Node3D.new()
		_root.name = "MidObjects"
		world.add_child(_root)
	var tile := Node3D.new()
	tile.position = Vector3(key.x * TILE_M, 0.0, key.y * TILE_M)
	for pair: Array in r[1]:
		var mmi := MultiMeshInstance3D.new()
		mmi.multimesh = pair[1]
		mmi.material_override = _materials.get(pair[0])
		mmi.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
		if card_items.has(pair[0]):
			mmi.set_meta("cards", true)
		tile.add_child(mmi)
	tile.set_meta("instances", int(r[3]))
	_instances += int(r[3])
	_update_tile_trees(key, tile)
	_root.add_child(tile)
	_tiles[key] = tile


## Рабочий поток: расстановка плитки и MultiMesh на каждый тип.
func _build_tile(key: Vector2i) -> void:
	var t0 := Time.get_ticks_usec()
	var pairs : Array = []
	var total := 0
	for e: Dictionary in scatter.scatter_far(key, TILE_M):
		var item : SpawnableItem = e["item"]
		var mesh : Mesh = _meshes.get(item)
		if mesh == null:
			continue
		var pts : PackedFloat32Array = e["points"]
		@warning_ignore("integer_division")
		var count := pts.size() / 5
		var buf := PackedFloat32Array()
		buf.resize(count * 12)
		for i in range(count):
			var b := Basis(Vector3.UP, pts[i * 5 + 3]).scaled(Vector3.ONE * pts[i * 5 + 4])
			var o := i * 12
			buf[o + 0] = b.x.x
			buf[o + 1] = b.y.x
			buf[o + 2] = b.z.x
			buf[o + 3] = pts[i * 5]
			buf[o + 4] = b.x.y
			buf[o + 5] = b.y.y
			buf[o + 6] = b.z.y
			buf[o + 7] = pts[i * 5 + 1]
			buf[o + 8] = b.x.z
			buf[o + 9] = b.y.z
			buf[o + 10] = b.z.z
			buf[o + 11] = pts[i * 5 + 2]
		var mm := MultiMesh.new()
		mm.transform_format = MultiMesh.TRANSFORM_3D
		mm.instance_count = count
		mm.mesh = mesh
		mm.buffer = buf
		pairs.append([item, mm])
		total += count
	_mutex.lock()
	_results.append([key, pairs, Time.get_ticks_usec() - t0, total])
	_mutex.unlock()


## Дождаться всех задач (выход, очистка).
func wait_all() -> void:
	for id: int in _tasks.keys():
		WorkerThreadPool.wait_for_task_completion(id)
	_tasks.clear()
	_queue.clear()


## Убрать все плитки; сколько было.
func free_tiles() -> int:
	var n := _tiles.size()
	for t: Node in _tiles.values():
		t.queue_free()
	_tiles.clear()
	_ready.clear()
	_keep.clear()
	_instances = 0
	_has_center = false
	_first_done = false
	_t_start = 0
	return n


func tile_count() -> int:
	return _tiles.size()


func instance_count() -> int:
	return _instances
