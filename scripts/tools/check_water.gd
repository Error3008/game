extends SceneTree
## Поиск огрехов воды по всему миру (без окна, ~1 мин): строит мир как игра и печатает места с координатами, худшие сверху.
## Это отчёт, а не тест: он не проваливается, сравнивать с прошлым прогоном (числа — в docs/world_roadmap.md).
##   python3 scripts/tools/run_headless.py res://scripts/tools/check_water.gd [-- мест_на_вид [файл_со_всеми_записями]]
## Разделы:
##   1. Озёра: сколько, опущены, переливаются.
##   2. Стенки: где вода озера обрывается (сетка 1 м, как у глади чанка fresh_water_mesh.gd): у суши, у реки ниже,
##      у другого озера, в воронке у истока, «шов» (за сухой точкой снова то же озеро).
##   3. Обрезы: край маски разлива (LakeMap.extend), за которым настоящая земля ниже глади. У истоков бывают
##      ложные: там озеро рисуется воронкой, эта мерка её не знает.
##   4. Короткие протоки озеро–озеро с малым перепадом (правило RiverNet.LINK_*).
## НЕ видит: стенок у рек без озера, цвета, пены, стыка ближней и дальней воды — это только снимком в окне.

const FreshWaterMesh := preload("res://scripts/world/fresh_water_mesh.gd")
const RiverNet := preload("res://scripts/world/river_net.gd")
const LakeMap := preload("res://scripts/world/lake_map.gd")

const WAIT_MS := 100000        # сколько ждать воду мира
const PLACE_M := 64.0          # записи одного вида ближе этого — одно место
const WALL_MIN_M := 0.1        # стенка у суши — от этой высоты
const STEP_MIN_M := 0.5        # уступ воды к реке, озеру, воронке — от этой высоты
const CUT_MIN_M := 0.03        # обрез — от этой глубины
const B := 16                  # блок поиска, м
const S := B + 1

var gen : Node3D
var water : Variant            # WorldWater
var lakes : Variant            # LakeMap
var sampler : TerrainSampler
var fresh := FreshWaterMesh.new()
var top_n : int = 10
var out_path : String = ""

var _started := false
var _mutex := Mutex.new()
var _blocks : Array[Vector2i] = []
var _hits : Array[Array] = []  # [вид, высота, штук, место]


func _init() -> void:
	var args := OS.get_cmdline_user_args()
	if args.size() > 0:
		top_n = int(args[0])
	if args.size() > 1:
		out_path = args[1]
	var scene := (load("res://scenes/generated_world.tscn") as PackedScene).instantiate()
	gen = scene.get_node("ChunkContainer")
	root.add_child.call_deferred(scene)


func _process(_delta: float) -> bool:
	water = gen.get("water")
	if water == null or not water.ready or water.river_water == null:
		if Time.get_ticks_msec() > WAIT_MS:
			printerr("ПРОВАЛ: вода мира не построилась за %d с" % (WAIT_MS / 1000.0))
			quit(1)
		return false
	if _started:
		return false
	_started = true
	lakes = water.lakes
	sampler = gen.get("_sampler")
	fresh.river_water = water.river_water
	fresh.lakes = lakes
	print("\n===== 1. Озёра =====")
	print("озёр %d, опущено %d (до %.2f м), из них к рекам %d (до %.2f м), переливаются %d, убрано %d; участков рек %d" % [
			lakes.count, lakes.lowered, lakes.lower_max, lakes.sunk, lakes.sunk_max, lakes.open_left, lakes.drained,
			water.rivers.edge_src.size()])
	_find_walls()
	_find_cuts()
	_find_links()
	quit()
	return false


# Земля, как она рисуется: рельеф − врез русла + мелкий рельеф.
func _ground(p: Vector2) -> float:
	var h := sampler.height_m(p)
	return h - (water.carve.cut_at(p.x, p.y, h) as Vector2).x + sampler.micro_height(p)


func _river_near(p: Vector2, reach: float) -> bool:
	return not (water.river_water.water_at(p.x, p.y, reach) as PackedFloat32Array).is_empty()


# ---------------- стенки ----------------

func _find_walls() -> void:
	print("\n===== 2. Стенки воды у озёр =====")
	var t0 := Time.get_ticks_msec()
	_collect_blocks()
	var t1 := Time.get_ticks_msec()
	var g := WorkerThreadPool.add_group_task(_scan_block, _blocks.size())
	WorkerThreadPool.wait_for_group_task_completion(g)
	print("блоков %d, отбор %.1f с, поиск %.1f с" % [_blocks.size(), (t1 - t0) / 1000.0, (Time.get_ticks_msec() - t1) / 1000.0])
	_report(_hits, [0.1, 0.25, 0.5, 1.0], "м края")


# Блоки, где стенка возможна: у озера рядом река, маска разлива или смена уровня.
func _collect_blocks() -> void:
	var n : int = lakes.n
	var step := int(lakes.step_m)
	var ids : PackedInt32Array = lakes.id
	var ext : PackedByteArray = lakes.ext_flag
	var has_lake := PackedByteArray()
	has_lake.resize(n * n)
	for y in range(1, n - 1):
		for x in range(1, n - 1):
			var i := y * n + x
			if ext[i] == 1 or ids[i] >= 0 or ids[i + 1] >= 0 or ids[i + n] >= 0 or ids[i + n + 1] >= 0:
				has_lake[i] = 1
	var found := {}
	@warning_ignore("integer_division")
	var per := step / B
	var dirs : Array[Vector2i] = [Vector2i(-1, 0), Vector2i(1, 0), Vector2i(0, -1), Vector2i(0, 1)]
	for y in range(2, n - 2):
		for x in range(2, n - 2):
			var i := y * n + x
			if has_lake[i] == 0:
				continue
			@warning_ignore("integer_division")
			var corner := Vector2i(x, y) * step + Vector2i.ONE * (step / 2)
			for by in per:
				for bx in per:
					var o := corner + Vector2i(bx, by) * B
					if ext[i] == 1 or _river_near(Vector2(o) + Vector2.ONE * B * 0.5, 12.0):
						found[o] = true
					var at_edge : Array[bool] = [bx == 0, bx == per - 1, by == 0, by == per - 1]
					for k in 4:
						var j := i + dirs[k].x + dirs[k].y * n
						if at_edge[k] and (ext[j] == 1 or has_lake[j] == 0):
							found[o] = true
							found[o + dirs[k] * B] = true
	# один уровень (или ни одного) во всех плитках и нет рек — стенки быть не может
	var keys := found.keys()
	var keep := PackedByteArray()
	keep.resize(keys.size())
	var job := func(i: int) -> void:
		var o := Vector2(keys[i] as Vector2i)
		if _river_near(o + Vector2.ONE * B * 0.5, 14.0):
			keep[i] = 1
			return
		var first : float = lakes.level_at(o - Vector2(2, 2))
		for t in 36:
			@warning_ignore("integer_division")
			var q := o + Vector2(t % 6, t / 6) * 4.0 - Vector2(2, 2)
			if float(lakes.level_at(q)) != first:
				keep[i] = 1
				return
	var g := WorkerThreadPool.add_group_task(job, keys.size())
	WorkerThreadPool.wait_for_group_task_completion(g)
	for i in keys.size():
		if keep[i] == 1:
			_blocks.append(keys[i] as Vector2i)


func _scan_block(bi: int) -> void:
	var o := Vector2(_blocks[bi])
	var lake_lv := PackedFloat32Array()   # уровень озера
	lake_lv.resize(S * S)
	var top := -INF
	var low := INF
	for i in S * S:
		@warning_ignore("integer_division")
		var v : float = lakes.level_at(o + Vector2(i / S, i % S))
		lake_lv[i] = v
		top = maxf(top, v)
		low = minf(low, v)
	var river := _river_near(o + Vector2.ONE * B * 0.5, 12.0)
	if top <= LakeMap.NO_LAKE or (not river and low == top):
		return
	var ground := PackedFloat32Array()
	ground.resize(S * S)
	var level := PackedFloat32Array()
	level.resize(S * S)
	var kind := PackedInt32Array()        # −1 — не важно, 0 — суша, 1 — озеро, 2 — река
	kind.resize(S * S)
	var any_lake := false
	for x in S:
		for z in S:
			var i := x * S + z
			if not river:   # гладь меняется только там, где меняется уровень озера
				var v := lake_lv[i]
				if (x == 0 or lake_lv[i - S] == v) and (x == B or lake_lv[i + S] == v) \
						and (z == 0 or lake_lv[i - 1] == v) and (z == B or lake_lv[i + 1] == v):
					kind[i] = -1
					continue
			var p := o + Vector2(x, z)
			if river:   # высоко над водой и вне русла — точно суша, дальше не считать
				var h := sampler.height_m(p)
				if h > top + 3.0 and (water.carve.near_grid(p.x, p.y, 1, 1.0) as PackedByteArray).is_empty():
					ground[i] = h
					continue
			ground[i] = _ground(p)
			var pl := fresh.point_level(p, ground[i])
			if pl[0] > ground[i]:
				level[i] = pl[0]
				kind[i] = 1 if int(pl[4]) == FreshWaterMesh.KIND_LAKE else 2
				any_lake = any_lake or kind[i] == 1
	if not any_lake:
		return
	var worst := {}   # вид → запись
	for i in S * S:
		for d: int in [S, 1]:
			@warning_ignore("integer_division")
			if (i / S if d == S else i % S) == B:
				continue
			for pair: Vector2i in [Vector2i(i, i + d), Vector2i(i + d, i)]:
				var a := pair.x
				var b := pair.y
				if kind[a] != 1 or kind[b] < 0:
					continue
				@warning_ignore("integer_division")
				var pa := o + Vector2(a / S, a % S)
				@warning_ignore("integer_division")
				var pb := o + Vector2(b / S, b % S)
				var type := "озеро–озеро" if kind[b] == 1 else "озеро–река"
				var high := level[a] - level[b]
				var least := STEP_MIN_M
				if kind[b] == 0:
					high = level[a] - ground[b]
					if high < WALL_MIN_M:
						continue
					type = "суша"
					least = WALL_MIN_M
					var pc := pb * 2.0 - pa
					var gc := _ground(pc)
					var lc := fresh.point_level(pc, gc)[0]
					if lc > gc and absf(lc - level[a]) < 0.05:
						type = "шов"
					elif absf(level[a] - float(lakes.level_at(pa))) > 0.02:
						type = "воронка"
						least = STEP_MIN_M
				if high < least:
					continue
				if not worst.has(type):
					worst[type] = [type, high, 1, pa]
				else:
					var w : Array = worst[type]
					w[2] += 1
					if high > float(w[1]):
						w[1] = high
						w[3] = pa
	if worst.is_empty():
		return
	_mutex.lock()
	for w: Array in worst.values():
		_hits.append(w)
	_mutex.unlock()


# ---------------- обрезы ----------------

func _find_cuts() -> void:
	print("\n===== 3. Обрезанные края озёр =====")
	var parts : Array[Array] = []
	var keys : PackedInt32Array = lakes.ext_key
	parts.resize(keys.size())
	var n : int = lakes.n
	var job := func(e: int) -> void:
		var res : Array = []
		var lv : float = lakes.ext_level[e]
		if lv > LakeMap.NO_LAKE:
			@warning_ignore("integer_division")
			var base := Vector2i(keys[e] % n, keys[e] / n) * 16 + Vector2i(8, 8)
			for b in 256:
				if (int(lakes.ext_mask[e * 8 + (b >> 5)]) >> (b & 31)) & 1 == 0:
					continue
				var tile := Vector2(base + Vector2i(b & 15, b >> 4)) + Vector2(0.5, 0.5)
				for d: Vector2 in [Vector2.LEFT, Vector2.RIGHT, Vector2.UP, Vector2.DOWN]:
					if float(lakes.level_at((tile + d) * 4.0)) > LakeMap.NO_LAKE:
						continue
					var mid := (tile + d * 0.5) * 4.0
					var deep := lv - _ground(mid)
					if deep <= CUT_MIN_M:
						continue
					var r : PackedFloat32Array = water.river_water.water_at(mid.x, mid.y, 8.0)
					if r.is_empty() or r[1] < -1.0:
						res.append(["обрез", deep, 4, mid])
		parts[e] = res
	var g := WorkerThreadPool.add_group_task(job, keys.size())
	WorkerThreadPool.wait_for_group_task_completion(g)
	var cuts : Array[Array] = []
	for part in parts:
		cuts.append_array(part)
	_report(cuts, [0.03, 0.1, 0.3, 0.6], "м края")


# ---------------- протоки ----------------

func _find_links() -> void:
	print("\n===== 4. Короткие протоки озеро–озеро с перепадом до %.1f м =====" % RiverNet.LINK_DROP_M)
	var rn : Variant = water.rivers
	var edge_of := {}
	for e in (rn.edge_src as PackedInt32Array).size():
		edge_of[rn.edge_src[e]] = e
	var links : Array[Array] = []
	for s: int in rn.lake_cell:
		var k := s
		var edges := 0
		while edge_of.has(k) and edges <= RiverNet.LINK_EDGES:
			k = rn.edge_dst[edge_of[k]]
			edges += 1
		if edges > RiverNet.LINK_EDGES:
			continue
		var a : int = lakes.id[rn.lake_cell[s]]
		var b : int = lakes.id[rn.nodes[k]]
		if a < 0 or b < 0:
			continue
		var drop := float(lakes.level[a]) - float(lakes.level[b])
		if drop <= RiverNet.LINK_DROP_M:
			links.append(["протока", drop, edges, Vector2(rn.px[s], rn.py[s])])
	_report(links, [], "участков")


# ---------------- отчёт ----------------

# По видам: сколько мест выше порогов marks, метры края и top_n худших.
func _report(rows: Array[Array], marks: Array, unit: String) -> void:
	# при равной высоте — по месту: порядок потоков не должен менять отчёт
	rows.sort_custom(func(a: Array, b: Array) -> bool:
		return a[1] > b[1] if a[1] != b[1] else (a[3] as Vector2) < (b[3] as Vector2))
	if rows.is_empty():
		print("нет")
	var types := {}
	for r in rows:
		if not types.has(r[0]):
			types[r[0]] = []
		(types[r[0]] as Array).append(r)
	for type: String in types:
		var total := 0
		var places : Array[Array] = []
		for r: Array in types[type]:
			total += int(r[2])
			var p : Vector2 = r[3]
			var known := false
			for q in places:
				var d := (p - (q[3] as Vector2)).abs()
				if d.x < PLACE_M and d.y < PLACE_M:
					known = true
					break
			if not known:
				places.append(r)
		var line := "%s: мест %d, %s %d" % [type, places.size(), unit, total]
		for m: float in marks:
			line += "; выше %d см — %d" % [roundi(m * 100.0), places.filter(func(r: Array) -> bool: return r[1] > m).size()]
		print(line)
		for r: Array in places.slice(0, top_n):
			print("    %.2f м  (%d, %d)" % [r[1], roundi((r[3] as Vector2).x), roundi((r[3] as Vector2).y)])
	if out_path != "" and not rows.is_empty():
		var f := FileAccess.open(out_path, FileAccess.READ_WRITE if FileAccess.file_exists(out_path) else FileAccess.WRITE)
		if f == null:
			printerr("не открылся файл ", out_path)
			return
		f.seek_end()
		for r in rows:
			var p : Vector2 = r[3]
			f.store_line("%s\t%.3f\t%d\t%.1f\t%.1f" % [r[0], r[1], r[2], p.x, p.y])
