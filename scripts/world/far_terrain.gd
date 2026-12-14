@tool
extends RefCounted
## Дальний рельеф (этап 3.2 roadmap мира): плитки без коллизии, травы и деревьев до ~10 км.
## Три уровня, вложенные квадраты вокруг игрока:
##   0 — клетка 2 м, квадрат ±512 м (центр по сетке 256 м);
##   1 — клетка 8 м, ±2048 м (центр по сетке 1024 м), без квадрата уровня 0;
##   2 — клетка 32 м, ±10240 м (тот же центр), без квадрата уровня 1.
## Границы каждого квадрата совпадают с краями плиток следующего уровня, так что уровни не
## перекрываются; щели на стыках разной детализации закрывают «юбки» (полоса вниз по краю плитки).
## Ближние чанки лежат поверх уровня 0: в круге hole_radius вокруг игрока он не рисуется (шейдер),
## а в полосе перекрытия опущен на sink_m.
## Плитки — фиксированная сетка, не зависят от игрока: при сдвиге считаются только новые;
## новый набор появляется целиком (сначала все новые, потом убираются лишние), чтобы не было дыр.
## Расчёт в WorkerThreadPool (не больше max_tasks одновременно), узлы — порциями в process().

const TILE_CELLS := 32
const CELLS : Array[float] = [2.0, 8.0, 32.0]
const HALF_M : Array[float] = [512.0, 2048.0, 10240.0]
const SNAP_M : Array[float] = [256.0, 1024.0, 1024.0]
const SHADER := preload("res://shaders/far_terrain.gdshader")

var world : Node3D
var sampler : TerrainSampler
var max_tasks : int = 2
var tiles_per_frame : int = 16
## Круг вокруг игрока, где гарантированно есть ближние чанки, м.
var hole_radius : float = 136.0
var sink_m : float = 1.0

var _materials : Array[ShaderMaterial] = []
var _root : Node3D = null          # узел-контейнер плиток (не MeshInstance3D — загрузчик чанков его не трогает)
var _tiles : Dictionary = {}       # Vector3i(уровень, x, z) -> MeshInstance3D
var _target : Dictionary = {}      # нужный набор плиток: ключ -> true
var _ready_meshes : Dictionary = {}   # посчитанные, ещё не в сцене: ключ -> ArrayMesh
var _queue : Array[Vector3i] = []  # ждут расчёта; ближние в конце (pop_back)
var _tasks : Dictionary = {}       # id задачи -> ключ
var _results : Array = []          # [ключ, меш, мкс] из потоков
var _mutex := Mutex.new()
var _has_center : bool = false
var _center0 := Vector2.ZERO
var _center1 := Vector2.ZERO
var _dirty : bool = false         # набор изменился — применить, когда всё посчитано

# Замер: первый полный набор.
var _t_start : int = 0
var _first_done : bool = false
var _sum_usec : int = 0
var _max_usec : int = 0
var _count : int = 0


func _init() -> void:
	for level in range(CELLS.size()):
		var m := ShaderMaterial.new()
		m.shader = SHADER
		m.set_shader_parameter("sink_m", sink_m if level == 0 else 0.0)
		m.set_shader_parameter("hole_radius", hole_radius if level == 0 else 0.0)
		_materials.append(m)


## Позиция игрока: в локальных координатах мира (для плиток) и в мировых (для дырки в шейдере).
func set_center(local_xz: Vector2, player_global: Vector3) -> void:
	_materials[0].set_shader_parameter("hole_center", player_global)
	_materials[0].set_shader_parameter("hole_radius", hole_radius)
	_materials[0].set_shader_parameter("sink_m", sink_m)
	var c0 := (local_xz / SNAP_M[0]).round() * SNAP_M[0]
	var c1 := (local_xz / SNAP_M[1]).round() * SNAP_M[1]
	if _has_center and c0 == _center0 and c1 == _center1:
		return
	_has_center = true
	_center0 = c0
	_center1 = c1
	if _t_start == 0:
		_t_start = Time.get_ticks_usec()
	_rebuild_target()


func _rebuild_target() -> void:
	_target.clear()
	var in_flight := {}
	for key: Vector3i in _tasks.values():
		in_flight[key] = true
	var want : Array[Vector3i] = []
	var rects : Array[Rect2] = [
		Rect2(_center0 - Vector2.ONE * HALF_M[0], Vector2.ONE * HALF_M[0] * 2.0),
		Rect2(_center1 - Vector2.ONE * HALF_M[1], Vector2.ONE * HALF_M[1] * 2.0),
		Rect2(_center1 - Vector2.ONE * HALF_M[2], Vector2.ONE * HALF_M[2] * 2.0)]
	for level in range(CELLS.size()):
		var tile_m := CELLS[level] * TILE_CELLS
		var r := rects[level]
		var from := Vector2i((r.position / tile_m).round())
		var to := Vector2i((r.end / tile_m).round())
		for x in range(from.x, to.x):
			for z in range(from.y, to.y):
				if level > 0:
					var mid := (Vector2(x, z) + Vector2(0.5, 0.5)) * tile_m
					if rects[level - 1].has_point(mid):
						continue  # тут лежит уровень помельче
				var key := Vector3i(level, x, z)
				_target[key] = true
				if not _tiles.has(key) and not _ready_meshes.has(key) and not in_flight.has(key):
					want.append(key)
	# Ближние и мелкие — первыми (в конце массива).
	var p := _center0
	want.sort_custom(func(a: Vector3i, b: Vector3i) -> bool:
		if a.x != b.x:
			return a.x > b.x
		return _tile_mid(a).distance_squared_to(p) > _tile_mid(b).distance_squared_to(p))
	_queue = want
	for key: Vector3i in _ready_meshes.keys():
		if not _target.has(key):
			_ready_meshes.erase(key)
	_dirty = true


static func _tile_mid(key: Vector3i) -> Vector2:
	var tile_m := CELLS[key.x] * TILE_CELLS
	return (Vector2(key.y, key.z) + Vector2(0.5, 0.5)) * tile_m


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
		var key : Vector3i = r[0]
		_sum_usec += int(r[2])
		_max_usec = maxi(_max_usec, int(r[2]))
		_count += 1
		if _target.has(key) and not _tiles.has(key):
			_ready_meshes[key] = r[1]
	while _tasks.size() < max_tasks and not _queue.is_empty():
		var key : Vector3i = _queue.pop_back()
		if not _target.has(key) or _tiles.has(key) or _ready_meshes.has(key):
			continue
		var id := WorkerThreadPool.add_task(_build_tile.bind(key), false, "far tile")
		_tasks[id] = key
	if _dirty and _queue.is_empty() and _tasks.is_empty():
		_apply_step()


## Порция «применения» нового набора: добавить готовые плитки, когда все добавлены — убрать лишние.
func _apply_step() -> void:
	if _root == null or not is_instance_valid(_root):
		_root = Node3D.new()
		_root.name = "FarTerrain"
		world.add_child(_root)
	var added := 0
	for key: Vector3i in _ready_meshes.keys():
		if added >= tiles_per_frame:
			return
		var node := MeshInstance3D.new()
		node.mesh = _ready_meshes[key]
		node.material_override = _materials[key.x]
		node.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
		var tile_m := CELLS[key.x] * TILE_CELLS
		node.position = Vector3(key.y * tile_m, 0.0, key.z * tile_m)
		_root.add_child(node)
		_tiles[key] = node
		_ready_meshes.erase(key)
		added += 1
	for key: Vector3i in _tiles.keys():
		if not _target.has(key):
			(_tiles[key] as Node).queue_free()
			_tiles.erase(key)
	_dirty = false
	if not _first_done:
		_first_done = true
		print("Дальний рельеф: %d плиток за %.2f с, плитка в потоке ср %.1f / худшая %.1f мс" % [
			_tiles.size(), (Time.get_ticks_usec() - _t_start) / 1e6,
			_sum_usec / 1000.0 / maxi(1, _count), _max_usec / 1000.0])


## Рабочий поток: высоты (с каймой для нормалей), цвета, меш с юбками.
func _build_tile(key: Vector3i) -> void:
	var t0 := Time.get_ticks_usec()
	var level := key.x
	var cell := CELLS[level]
	var origin := Vector2(key.y, key.z) * cell * TILE_CELLS
	var n := TILE_CELLS + 1           # вершин по стороне
	var ext := n + 2                  # с каймой
	var hx := PackedFloat32Array()
	hx.resize(ext * ext)
	for xi in range(-1, n + 1):
		for zi in range(-1, n + 1):
			hx[(xi + 1) * ext + zi + 1] = sampler.height_m(origin + Vector2(xi, zi) * cell)

	var vert_count := n * n
	var skirt := maxf(4.0, cell * 3.0)
	var verts := PackedVector3Array()
	var normals := PackedVector3Array()
	var colors := PackedColorArray()
	verts.resize(vert_count)
	normals.resize(vert_count)
	colors.resize(vert_count)
	for xi in range(n):
		for zi in range(n):
			var k := (xi + 1) * ext + zi + 1
			var h := hx[k]
			var pos := origin + Vector2(xi, zi) * cell
			var dx := (hx[k + ext] - hx[k - ext]) / (2.0 * cell)
			var dz := (hx[k + 1] - hx[k - 1]) / (2.0 * cell)
			var cover := sampler.mountain_cover_by_slope(h, rad_to_deg(atan(sqrt(dx * dx + dz * dz))))
			var y := h + (sampler.micro_height(pos) if level == 0 else 0.0)
			var i := xi * n + zi
			verts[i] = Vector3(xi * cell, y, zi * cell)
			normals[i] = Vector3(-dx, 1.0, -dz).normalized()
			colors[i] = sampler.color_with_cover(pos, h, cover)

	var ind := PackedInt32Array()
	ind.resize(TILE_CELLS * TILE_CELLS * 6)
	var p := 0
	for x in range(TILE_CELLS):
		for z in range(TILE_CELLS):
			var i00 := x * n + z
			var i01 := i00 + 1
			var i10 := i00 + n
			var i11 := i10 + 1
			ind[p] = i00; ind[p + 1] = i10; ind[p + 2] = i01
			ind[p + 3] = i10; ind[p + 4] = i11; ind[p + 5] = i01
			p += 6

	# Юбки: по периметру копия вершины ниже на skirt, полоса в обе стороны (без отсечения граней).
	var ring : Array[int] = []
	for z in range(n): ring.append(z)                          # x = 0
	for x in range(1, n): ring.append(x * n + n - 1)           # z = n-1
	for z in range(n - 2, -1, -1): ring.append((n - 1) * n + z)  # x = n-1
	for x in range(n - 2, 0, -1): ring.append(x * n)           # z = 0
	var base := verts.size()
	for i: int in ring:
		verts.append(verts[i] - Vector3(0.0, skirt, 0.0))
		normals.append(normals[i])
		colors.append(colors[i])
	var m := ring.size()
	for j in range(m):
		var a := ring[j]
		var b := ring[(j + 1) % m]
		var sa := base + j
		var sb := base + (j + 1) % m
		ind.append_array(PackedInt32Array([a, b, sa, b, sb, sa, a, sa, b, b, sa, sb]))

	var arrays := []
	arrays.resize(Mesh.ARRAY_MAX)
	arrays[Mesh.ARRAY_VERTEX] = verts
	arrays[Mesh.ARRAY_NORMAL] = normals
	arrays[Mesh.ARRAY_COLOR] = colors
	arrays[Mesh.ARRAY_INDEX] = ind
	var mesh := ArrayMesh.new()
	mesh.add_surface_from_arrays(Mesh.PRIMITIVE_TRIANGLES, arrays)
	_mutex.lock()
	_results.append([key, mesh, Time.get_ticks_usec() - t0])
	_mutex.unlock()


## Дождаться всех задач (перед очисткой мира и при выходе).
func wait_all() -> void:
	for id: int in _tasks.keys():
		WorkerThreadPool.wait_for_task_completion(id)
	_tasks.clear()
	_mutex.lock()
	_results.clear()
	_mutex.unlock()


## Убрать все плитки и забыть набор (после wait_all).
func free_tiles() -> int:
	var n := _tiles.size()
	for node: Node in _tiles.values():
		node.queue_free()
	_tiles.clear()
	_target.clear()
	_ready_meshes.clear()
	_queue.clear()
	_has_center = false
	_dirty = false
	_first_done = false
	_t_start = 0
	_sum_usec = 0
	_max_usec = 0
	_count = 0
	return n


func tile_count() -> int:
	return _tiles.size()


func busy() -> bool:
	return _dirty or not _tasks.is_empty()
