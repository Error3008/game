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
const TREE_SHADER := preload("res://shaders/tree_card.gdshader")
const FarTrees := preload("res://scripts/world/far_trees.gd")
const TreeBaker := preload("res://scripts/world/tree_impostor_baker.gd")

var world : Node3D
var sampler : TerrainSampler
var max_tasks : int = 2
var tiles_per_frame : int = 16
## Круг вокруг игрока, где гарантированно есть ближние чанки, м.
var hole_radius : float = 136.0
var sink_m : float = 1.0
## Полог леса виден от canopy_fade_start до canopy_fade_end плавно (м от игрока); ближе — убран,
## там настоящие деревья. 0 и 0 — полог виден везде, где есть дальний рельеф.
var canopy_fade_start : float = 0.0
var canopy_fade_end : float = 0.0
## Дальние деревья-пластинки (far_trees.gd): вырастают от trees_near_m − trees_overlap_m − 30 до trees_near_m − trees_overlap_m,
## уменьшаются от trees_far_m − trees_fade_m до trees_far_m (м от камеры). Уровни 0 и 1 — всегда,
## плитки уровня 2 — только в пределах trees_far_m (ключ с уровнем LV2_TREES / LV2_TREES_ALL).
## Прореживание: дальше trees_thin_m каждое второе дерево (шахматкой) уходит за trees_thin_fade_m,
## оставшиеся раздаются (шейдер); в плитках уровня 2 дальше прореживания вторые не строятся вовсе.
var trees_enabled : bool = true
var trees_near_m : float = 500.0
## Насколько ближе trees_near_m пластинки уже видны (заходят под гаснущий средний пояс, без пустой полосы).
var trees_overlap_m : float = 150.0
var trees_far_m : float = 3000.0
var trees_fade_m : float = 300.0
var trees_thin_m : float = 2000.0
var trees_thin_fade_m : float = 200.0
## Пластинки-картинки пород (атлас снимается при запуске); false или пока атлас не готов — фигуры.
var trees_images : bool = true

## Ключ плитки уровня 2 с пластинками: x = 3 — только оставшиеся после прореживания, 4 — все.
## Смена ключа при сдвиге центра — обычная замена плитки (новая встаёт, старая убирается).
const LV2_TREES := 3
const LV2_TREES_ALL := 4
## Насколько дальше центра сетки уровня 1 может быть камера (полдиагонали шага 1024 м).
const CENTER1_SLACK := 725.0

var _materials : Array[ShaderMaterial] = []
var _tree_material : ShaderMaterial = null
var _card_mesh : Mesh = null
var _trees : FarTrees.TreeSet = null    # породы деревьев (читается в потоках, меняется без задач)
var _baker : RefCounted = null          # съёмка атласа картинок пород (tree_impostor_baker.gd)
var _atlas_set : bool = false           # атлас отдан материалу
var _card_count : int = 0
var _root : Node3D = null          # узел-контейнер плиток (не MeshInstance3D — загрузчик чанков его не трогает)
var _tiles : Dictionary = {}       # Vector3i(уровень, x, z) -> MeshInstance3D
var _target : Dictionary = {}      # нужный набор плиток: ключ -> true
var _ready_meshes : Dictionary = {}   # посчитанные, ещё не в сцене: ключ -> [ArrayMesh, MultiMesh или null]
var _queue : Array[Vector3i] = []  # ждут расчёта; ближние в конце (pop_back)
var _tasks : Dictionary = {}       # id задачи -> ключ
var _results : Array = []          # [ключ, меш, мкс, MultiMesh пластинок или null] из потоков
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
		m.set_shader_parameter("canopy_fade_start", canopy_fade_start)
		m.set_shader_parameter("canopy_fade_end", canopy_fade_end)
		_materials.append(m)
	_tree_material = ShaderMaterial.new()
	_tree_material.shader = TREE_SHADER
	_tree_material.set_shader_parameter("sink", FarTrees.SINK)
	_card_mesh = FarTrees.make_card_mesh()


## Породы деревьев и запуск съёмки их атласа. Мир зовёт это сразу при старте (этап 6.1в): съёмка
## (снимок из видеокарты и удаление скрытого окна) даёт рывок, пусть он придётся на ожидание ближнего круга,
## а не на первые секунды после посадки игрока. Повторно — из set_center (после free_tiles).
func prepare_trees() -> void:
	if _trees == null and _tasks.is_empty():
		# Читается в потоках; задаётся только когда задач нет (первый раз и после free_tiles).
		_trees = FarTrees.make_tree_set(sampler.biomes)
		_setup_tree_material()


## Позиция игрока: в локальных координатах мира (для плиток) и в мировых (для дырки в шейдере).
func set_center(local_xz: Vector2, player_global: Vector3) -> void:
	for m in _materials:
		m.set_shader_parameter("hole_center", player_global)
		m.set_shader_parameter("world_offset", world.global_position)  # рисунок крон — по координатам генерации
		m.set_shader_parameter("canopy_fade_start", canopy_fade_start)
		m.set_shader_parameter("canopy_fade_end", canopy_fade_end)
	_materials[0].set_shader_parameter("hole_radius", hole_radius)
	_tree_material.set_shader_parameter("near_start", trees_near_m - trees_overlap_m - 30.0)
	_tree_material.set_shader_parameter("near_end", trees_near_m - trees_overlap_m)
	_tree_material.set_shader_parameter("canopy_fade_start", canopy_fade_start)
	_tree_material.set_shader_parameter("canopy_fade_end", canopy_fade_end)
	_tree_material.set_shader_parameter("hole_center", player_global)
	_tree_material.set_shader_parameter("far_start", trees_far_m - trees_fade_m)
	_tree_material.set_shader_parameter("far_end", trees_far_m)
	_tree_material.set_shader_parameter("thin_start", trees_thin_m)
	_tree_material.set_shader_parameter("thin_end", trees_thin_m + trees_thin_fade_m)
	prepare_trees()
	var images := trees_images and _atlas_set
	_tree_material.set_shader_parameter("use_images", images)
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
				if level == 2 and trees_enabled:
					var tile_rect := Rect2(Vector2(x, z) * tile_m, Vector2.ONE * tile_m)
					var dist := _rect_distance(tile_rect, _center1) - CENTER1_SLACK
					if dist < trees_far_m:
						key.x = LV2_TREES_ALL if dist < trees_thin_m + trees_thin_fade_m else LV2_TREES
				_target[key] = true
				if not _tiles.has(key) and not _ready_meshes.has(key) and not in_flight.has(key):
					want.append(key)
	# Ближние и мелкие — первыми (в конце массива).
	var p := _center0
	want.sort_custom(func(a: Vector3i, b: Vector3i) -> bool:
		if _lv(a) != _lv(b):
			return _lv(a) > _lv(b)
		return _tile_mid(a).distance_squared_to(p) > _tile_mid(b).distance_squared_to(p))
	_queue = want
	for key: Vector3i in _ready_meshes.keys():
		if not _target.has(key):
			_ready_meshes.erase(key)
	_dirty = true


## Уровень детализации ключа (ключи уровня 2 с пластинками — 3 и 4).
static func _lv(key: Vector3i) -> int:
	return mini(key.x, 2)


static func _rect_distance(r: Rect2, p: Vector2) -> float:
	var q := p.clamp(r.position, r.end)
	return q.distance_to(p)


## Параметры пород в материал пластинок и запуск съёмки атласа (один раз; без окна не снимаем).
func _setup_tree_material() -> void:
	var sc := _trees.count()
	var frames := PackedVector3Array()
	frames.resize(FarTrees.MAX_SPECIES)
	for i in range(sc):
		frames[i] = _trees.frame[i]
	_tree_material.set_shader_parameter("species_count", maxi(sc, 1))
	_tree_material.set_shader_parameter("conifer_mask", _trees.conifer_mask())
	_tree_material.set_shader_parameter("sp_frame", frames)
	if _baker == null and sc > 0 and DisplayServer.get_name() != "headless" and world != null:
		_baker = TreeBaker.new()
		_baker.call("start", world, _trees.items, _trees.scale)


static func _tile_mid(key: Vector3i) -> Vector2:
	var tile_m := CELLS[_lv(key)] * TILE_CELLS
	return (Vector2(key.y, key.z) + Vector2(0.5, 0.5)) * tile_m


## Каждый кадр из _process мира: снять готовые задачи, запустить новые, добавить плитки в сцену.
func process() -> void:
	if _baker != null and not _atlas_set:
		_baker.call("process")
		if bool(_baker.call("is_done")):
			_tree_material.set_shader_parameter("atlas_albedo", _baker.get("albedo"))
			_tree_material.set_shader_parameter("atlas_normal", _baker.get("normal"))
			_atlas_set = true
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
			_ready_meshes[key] = [r[1], r[3]]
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
		var pair : Array = _ready_meshes[key]
		var node := MeshInstance3D.new()
		node.mesh = pair[0]
		node.material_override = _materials[_lv(key)]
		node.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
		var tile_m := CELLS[_lv(key)] * TILE_CELLS
		node.position = Vector3(key.y * tile_m, 0.0, key.z * tile_m)
		if pair[1] != null:
			# Пластинки: вызов отрисовки отсекается по расстоянию до плитки (запас — полдиагонали).
			var mm : MultiMesh = pair[1]
			var mmi := MultiMeshInstance3D.new()
			mmi.multimesh = mm
			mmi.material_override = _tree_material
			mmi.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
			var half_diag := tile_m * 0.7072
			mmi.visibility_range_begin = maxf(0.0, trees_near_m - trees_overlap_m - 30.0 - half_diag)
			mmi.visibility_range_end = trees_far_m + half_diag
			mmi.add_to_group(ChunkStreamer.LOD_RANGED_GROUP)
			node.add_child(mmi)
			node.set_meta("cards", mm.instance_count)
			_card_count += mm.instance_count
		_root.add_child(node)
		_tiles[key] = node
		_ready_meshes.erase(key)
		added += 1
	for key: Vector3i in _tiles.keys():
		if not _target.has(key):
			_card_count -= int((_tiles[key] as Node).get_meta("cards", 0))
			(_tiles[key] as Node).queue_free()
			_tiles.erase(key)
	_dirty = false
	if not _first_done:
		_first_done = true
		print("Дальний рельеф: %d плиток за %.2f с, плитка в потоке ср %.1f / худшая %.1f мс, пластинок %d" % [
			_tiles.size(), (Time.get_ticks_usec() - _t_start) / 1e6,
			_sum_usec / 1000.0 / maxi(1, _count), _max_usec / 1000.0, _card_count])


## Рабочий поток: высоты (с каймой для нормалей), цвета издали (без травинок), полог леса, меш с юбками.
## Полог: вершина поднята на высоту крон, нормали — по земле вместе с пологом. Цвет крон и доля
## покрытия — в COLOR, цвет земли — в UV2 (r, g) и UV.y (b), высота полога — в UV.x: шейдер плавно
## убирает полог вблизи (canopy_fade_*), где стоят настоящие деревья.
func _build_tile(key: Vector3i) -> void:
	var t0 := Time.get_ticks_usec()
	var level := _lv(key)
	var cell := CELLS[level]
	var origin := Vector2(key.y, key.z) * cell * TILE_CELLS
	var n := TILE_CELLS + 1           # вершин по стороне
	var ext := n + 2                  # с каймой
	var hx := PackedFloat32Array()
	hx.resize(ext * ext)
	for xi in range(-1, n + 1):
		for zi in range(-1, n + 1):
			hx[(xi + 1) * ext + zi + 1] = sampler.height_m(origin + Vector2(xi, zi) * cell)

	# Биомы по всей сетке с каймой: полог нужен и на кайме (нормали), цвет — только внутри.
	# Полог биомов читаем один раз на плитку (доступ к свойствам ресурса в цикле дорог);
	# если полога нет ни у одного биома — кайму не считаем, полог 0.
	var nb := sampler.biomes.size()
	var cov := PackedFloat32Array()
	var cov_h := PackedFloat32Array()
	var cov_col := PackedColorArray()
	var canopy := false
	for b_data: BiomeData in sampler.biomes:
		cov.append(b_data.canopy_cover)
		cov_h.append(b_data.canopy_cover * b_data.canopy_height)
		cov_col.append(b_data.canopy_color)
		canopy = canopy or b_data.canopy_cover > 0.0
	var canopy_h := PackedFloat32Array()
	canopy_h.resize(ext * ext)
	var ground_col := PackedColorArray()
	ground_col.resize(ext * ext)
	var canopy_col := PackedColorArray()
	canopy_col.resize(ext * ext)
	canopy_col.fill(Color(0.0, 0.0, 0.0, 0.0))   # resize заполняет непрозрачным чёрным
	# Пластинки деревьев — на уровнях 0, 1 и у ближних плиток уровня 2: веса пород в точках сетки.
	var ts := _trees
	var trees := trees_enabled and canopy and (level <= 1 or key.x >= LV2_TREES) and ts != null \
			and ts.count() > 0 and ts.biome_count == nb
	var sc := ts.count() if trees else 0
	var sp_w := PackedFloat32Array()
	if trees:
		sp_w.resize(ext * ext * sc)
		sp_w.fill(0.0)
	for ex in range(ext):
		for ez in range(ext):
			var inner := ex >= 1 and ex <= n and ez >= 1 and ez <= n
			if not inner and not canopy:
				continue
			var k := ex * ext + ez
			var dx : float
			var dz : float
			if inner:
				dx = (hx[k + ext] - hx[k - ext]) / (2.0 * cell)
				dz = (hx[k + 1] - hx[k - 1]) / (2.0 * cell)
			else:  # кайма: разность в одну сторону там, где соседа нет
				var x0 := maxi(ex - 1, 0)
				var x1 := mini(ex + 1, ext - 1)
				var z0 := maxi(ez - 1, 0)
				var z1 := mini(ez + 1, ext - 1)
				dx = (hx[x1 * ext + ez] - hx[x0 * ext + ez]) / (float(x1 - x0) * cell)
				dz = (hx[ex * ext + z1] - hx[ex * ext + z0]) / (float(z1 - z0) * cell)
			var pos := origin + Vector2(ex - 1, ez - 1) * cell
			var w := sampler.biome_weights(pos, hx[k], rad_to_deg(atan(sqrt(dx * dx + dz * dz))))
			if inner:
				ground_col[k] = sampler.far_color_from_weights(w)
			if not canopy:
				continue
			var c_sum := 0.0
			var h_sum := 0.0
			var col := Color(0.0, 0.0, 0.0, 0.0)
			for bi in range(nb):
				var wc := w[bi] * cov[bi]
				if wc <= 0.0:
					continue
				c_sum += wc
				h_sum += w[bi] * cov_h[bi]
				col += cov_col[bi] * wc
			canopy_h[k] = h_sum
			if c_sum > 0.0:
				canopy_col[k] = Color(col.r / c_sum, col.g / c_sum, col.b / c_sum, minf(c_sum, 1.0))
				if trees and inner:
					for bi in range(nb):
						if w[bi] <= 0.0:
							continue
						for si in range(sc):
							sp_w[k * sc + si] += w[bi] * ts.biome_w[bi * sc + si]

	var vert_count := n * n
	var skirt := maxf(4.0, cell * 3.0)
	var verts := PackedVector3Array()
	var normals := PackedVector3Array()
	var colors := PackedColorArray()
	var uvs := PackedVector2Array()
	var uvs2 := PackedVector2Array()
	verts.resize(vert_count)
	normals.resize(vert_count)
	colors.resize(vert_count)
	uvs.resize(vert_count)
	uvs2.resize(vert_count)
	for xi in range(n):
		for zi in range(n):
			var k := (xi + 1) * ext + zi + 1
			var h := hx[k]
			var pos := origin + Vector2(xi, zi) * cell
			var dx := (hx[k + ext] + canopy_h[k + ext] - hx[k - ext] - canopy_h[k - ext]) / (2.0 * cell)
			var dz := (hx[k + 1] + canopy_h[k + 1] - hx[k - 1] - canopy_h[k - 1]) / (2.0 * cell)
			var y := h + canopy_h[k] + (sampler.micro_height(pos) if level == 0 else 0.0)
			var i := xi * n + zi
			verts[i] = Vector3(xi * cell, y, zi * cell)
			normals[i] = Vector3(-dx, 1.0, -dz).normalized()
			var gc := ground_col[k]
			colors[i] = canopy_col[k]
			uvs[i] = Vector2(canopy_h[k], gc.b)
			uvs2[i] = Vector2(gc.r, gc.g)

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
		uvs.append(uvs[i])
		uvs2.append(uvs2[i])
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
	arrays[Mesh.ARRAY_TEX_UV] = uvs
	arrays[Mesh.ARRAY_TEX_UV2] = uvs2
	arrays[Mesh.ARRAY_INDEX] = ind
	var mesh := ArrayMesh.new()
	mesh.add_surface_from_arrays(Mesh.PRIMITIVE_TRIANGLES, arrays)
	var cards : MultiMesh = null
	if trees:
		cards = FarTrees.build(origin, cell, n, hx, canopy_h, canopy_col, sp_w, ts, _card_mesh,
				key.x != LV2_TREES)
	_mutex.lock()
	_results.append([key, mesh, Time.get_ticks_usec() - t0, cards])
	_mutex.unlock()


## Дождаться всех задач (перед очисткой мира и при выходе).
func wait_all() -> void:
	if _baker != null:
		_baker.call("wait")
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
	_trees = null
	_card_count = 0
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


func card_count() -> int:
	return _card_count


func busy() -> bool:
	return _dirty or not _tasks.is_empty()
