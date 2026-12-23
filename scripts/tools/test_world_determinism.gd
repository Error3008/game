extends SceneTree
## Этап 0.3 roadmap мира: детерминизм генерации, стыки чанков и «снимок мира».
##
## Берёт ChunkContainer из generated_world.tscn (без добавления в дерево — генерация не стартует)
## и считает данные двух квадратов REGION×REGION чанков напрямую: у точки старта и в ближайшем лесу
## (у старта деревьев может не быть — объекты на стыках проверяются в лесу), плюс квадрат в тайге (TAIGA_POINT,
## только проверки 1–3):
##   1. одни и те же чанки в прямом, обратном порядке и в потоках дают одинаковые высоты, цвета, объекты и траву;
##   2. на общих рёбрах соседних чанков высоты и цвета совпадают; нормали на рёбрах — только замер (этап 5);
##   3. каждое дерево принадлежит ровно одному чанку (центр внутри, без дублей), расстояния между кронами
##      соблюдены и через границу; сравнение с генерацией всего квадрата одним большим «чанком»;
##   4. контрольные суммы высот, цветов, объектов и травы (текстура, травинки) сверяются с эталоном WORLD_SNAPSHOT_PATH
##      (нет файла — создаётся). Мир изменён намеренно — перезаписать: `-- --update-snapshot`.
## Аргументы: `-- --at X,Z` — один квадрат у точки (X, Z), м, вместо старта и леса (например, в горах); снимок не сверяется.

const SCENE_PATH := "res://scenes/generated_world.tscn"
const SNAPSHOT_PATH := "res://scripts/tools/world_snapshot.json"
const REGION := 6   # квадрат REGION×REGION чанков; угол кратен REGION — для сравнения с одним большим чанком
const POS_EPS := 0.001
## Лесной квадрат: ближайшая к старту точка суши (квадратные кольца шагом FOREST_STEP_M), где вес спавна
## какого-нибудь дерева ≥ FOREST_MIN_WEIGHT и гора не голая. Ищем по всему миру (лес может быть далеко).
const FOREST_STEP_M := 256.0
const FOREST_MIN_WEIGHT := 0.5
## Тайга: густые ели разного размера, бревна, пни — здесь нашлась неточность запаса за краем чанка
## (5.3). Только проверки 1–3, в снимок не входит.
const TAIGA_POINT := Vector2(33499, 27097)

var gen: Node   # world_generation.gd (ChunkContainer)
var root_scene: Node
var failures: int = 0


func _init() -> void:
	_run()


func _fail(msg: String) -> void:
	failures += 1
	push_error(msg)
	print("   !! " + msg)


func _run() -> void:
	root_scene = (load(SCENE_PATH) as PackedScene).instantiate()
	gen = root_scene.get_node("ChunkContainer")
	var args := OS.get_cmdline_user_args()
	gen.start_on_peak = false # отладочный старт на вершине не должен сдвигать эталон
	gen.prepare_generation()
	var at: Vector2 = gen.start_point()
	var at_i := args.find("--at")
	if at_i >= 0 and at_i + 1 < args.size():
		var xz := args[at_i + 1].split(",")
		at = Vector2(float(xz[0]), float(xz[1]))

	var regions: Array[Dictionary] = []
	if at_i >= 0:
		regions.append(_check_region(at, "у точки %s" % at))
	else:
		regions.append(_check_region(at, "у старта"))
		var forest := _find_forest_point(at)
		if forest.is_finite():
			regions.append(_check_region(forest, "в лесу"))
		else:
			_fail("лес не найден во всём мире (вес спавна деревьев ≥ %.2f)" % FOREST_MIN_WEIGHT)
		if regions.size() > 1 and int(regions[1]["tree_count"]) == 0:
			_fail("в лесном квадрате нет деревьев — объекты не проверены")
		_check_region(TAIGA_POINT, "в тайге")

	# --- 4. Снимок мира ---
	if at_i >= 0:
		print(">> TEST 4 SKIPPED: снимок — только для старта и леса")
	else:
		_check_snapshot(regions)

	root_scene.free()
	if failures == 0:
		print("\nALL WORLD DETERMINISM TESTS PASSED 100%!")
	else:
		print("\nWORLD DETERMINISM: %d FAILED CHECKS" % failures)
	quit(1 if failures > 0 else 0)


## Проверки 1–3 для квадрата у точки at (м). Возвращает данные для снимка.
func _check_region(at: Vector2, label: String) -> Dictionary:
	var cs: int = gen.chunk_size
	var start: Vector2i = gen.get_chunk_coords(at)
	# Угол квадрата кратен REGION, а точка внутри квадрата.
	var c0 := Vector2i(floori(float(start.x) / REGION) * REGION, floori(float(start.y) / REGION) * REGION)
	var coords: Array[Vector2] = []
	for i in range(REGION):
		for j in range(REGION):
			coords.append(Vector2(c0.x + i, c0.y + j))
	print("\nКвадрат %s: %d×%d чанков (по %d м), угол чанк %s, точка в чанке %s" % [label, REGION, REGION, cs, c0, start])

	# --- 1. Детерминизм ---
	var t0 := Time.get_ticks_msec()
	var forward := {}
	for c: Vector2 in coords:
		forward[c] = _chunk_data(c)
	print("   прямой проход: %d мс" % (Time.get_ticks_msec() - t0))
	var backward := {}
	var rev := coords.duplicate()
	rev.reverse()
	for c: Vector2 in rev:
		backward[c] = _chunk_data(c)
	var threaded := _threaded_data(coords)
	var diff_rev := 0
	var diff_thr := 0
	for c: Vector2 in coords:
		if not _same_chunk(forward[c], backward[c]):
			diff_rev += 1
		if not _same_chunk(forward[c], threaded[c]):
			diff_thr += 1
	if diff_rev > 0:
		_fail("обратный порядок: различаются %d чанков" % diff_rev)
	if diff_thr > 0:
		_fail("в потоках: различаются %d чанков" % diff_thr)
	print(">> TEST 1 %s: детерминизм (прямой / обратный / потоки), %d чанков" % [_verdict(diff_rev + diff_thr == 0), coords.size()])

	# --- 2. Стыки: высоты, цвета, нормали ---
	var gs: int = cs + 1
	var edge_points := 0
	var h_mismatch := 0
	var col_mismatch := 0
	var max_h_diff := 0.0
	var normal_angles: Array[float] = []
	for c: Vector2 in coords:
		for dir: Vector2 in [Vector2(1, 0), Vector2(0, 1)]:
			var nb: Vector2 = c + dir
			if not forward.has(nb):
				continue
			var a: Dictionary = forward[c]["grid"]
			var b: Dictionary = forward[nb]["grid"]
			for k in range(gs):
				# Ребро: у c — последняя колонка/строка, у соседа — первая.
				var ia := (cs * gs + k) if dir.x > 0 else (k * gs + cs)
				var ib := k if dir.x > 0 else k * gs
				edge_points += 1
				var ha: float = a["heights"][ia]
				var hb: float = b["heights"][ib]
				if ha != hb:
					h_mismatch += 1
					max_h_diff = maxf(max_h_diff, absf(ha - hb))
				if a["colors"][ia] != b["colors"][ib] or a["far_colors"][ia] != b["far_colors"][ib]:
					col_mismatch += 1
				var xa := cs if dir.x > 0 else k
				var za := k if dir.x > 0 else cs
				var xb := 0 if dir.x > 0 else k
				var zb := k if dir.x > 0 else 0
				var na := _chunk_vertex_normal(a["heights"], xa, za, cs)
				var nb_n := _chunk_vertex_normal(b["heights"], xb, zb, cs)
				normal_angles.append(rad_to_deg(na.angle_to(nb_n)))
	if h_mismatch > 0:
		_fail("высоты на стыках: %d из %d точек, макс. разница %.4f м" % [h_mismatch, edge_points, max_h_diff])
	if col_mismatch > 0:
		_fail("цвета на стыках: %d из %d точек" % [col_mismatch, edge_points])
	print(">> TEST 2 %s: стыки — высоты и цвета совпадают в %d точках рёбер" % [_verdict(h_mismatch + col_mismatch == 0), edge_points])
	normal_angles.sort()
	var n_sum := 0.0
	var n_over_1 := 0
	for ang in normal_angles:
		n_sum += ang
		if ang > 1.0:
			n_over_1 += 1
	print("   замер (не проверка, этап 5): нормали на рёбрах расходятся — ср %.2f°, медиана %.2f°, макс %.2f°, больше 1°: %d из %d" % [
		n_sum / normal_angles.size(), normal_angles[floori(normal_angles.size() / 2.0)], normal_angles[-1],
		n_over_1, normal_angles.size()])

	# --- 3. Объекты: владение, дубли, расстояния, сравнение с одним большим чанком ---
	var trees: Array[Dictionary] = []   # {key, item, pos (мир), scale, chunk}
	var outside := 0
	for c: Vector2 in coords:
		var min_x: float = c.x * cs * gen.cell_size
		var min_z: float = c.y * cs * gen.cell_size
		var size: float = cs * gen.cell_size
		for e: Dictionary in forward[c]["objects"]:
			for t: Transform3D in e["transforms"]:
				var p := Vector2(min_x + t.origin.x, min_z + t.origin.z)
				if t.origin.x < -POS_EPS or t.origin.x >= size + POS_EPS or t.origin.z < -POS_EPS or t.origin.z >= size + POS_EPS:
					outside += 1
				trees.append({"key": _tree_key(e["item"], p), "item": e["item"], "pos": p,
						"scale": t.basis.x.length(), "chunk": c})
	var seen := {}
	var dups := 0
	for tr in trees:
		if seen.has(tr["key"]):
			dups += 1
		seen[tr["key"]] = tr
	if outside > 0:
		_fail("%d деревьев с центром вне своего чанка" % outside)
	if dups > 0:
		_fail("%d деревьев продублированы в соседних чанках" % dups)

	var too_close_same := 0
	var too_close_cross := 0
	var worst_cross := 0.0
	for i in range(trees.size()):
		var a: Dictionary = trees[i]
		var ia: SpawnableItem = a["item"]
		for j in range(i + 1, trees.size()):
			var b: Dictionary = trees[j]
			var ib: SpawnableItem = b["item"]
			var need: float = _min_dist(ia, a["scale"], ib, b["scale"])
			if need <= 0.0:
				continue
			var d: float = (a["pos"] as Vector2).distance_to(b["pos"])
			if d < need - POS_EPS:
				if a["chunk"] == b["chunk"]:
					too_close_same += 1
				else:
					too_close_cross += 1
					worst_cross = maxf(worst_cross, need - d)
	if too_close_same > 0:
		_fail("%d пар деревьев внутри одного чанка ближе правила" % too_close_same)
	if too_close_cross > 0:
		_fail("%d пар деревьев через границу чанков ближе правила (худшее нарушение %.2f м)" % [too_close_cross, worst_cross])

	# Эталон: весь квадрат одним «чанком» REGION×chunk_size. Сравниваем только внутренние чанки
	# (без внешнего кольца), чтобы край большого окна не влиял.
	var big := _big_chunk_trees(c0)
	var inner_min: Vector2 = Vector2(c0.x + 1, c0.y + 1) * cs * gen.cell_size
	var inner_max: Vector2 = Vector2(c0.x + REGION - 1, c0.y + REGION - 1) * cs * gen.cell_size
	var missing := 0
	var extra := 0
	var inner_count := 0
	var diff_keys: Array[String] = []
	for key: String in big:
		var p: Vector2 = big[key]
		if _inside(p, inner_min, inner_max):
			inner_count += 1
			if not _has_near(seen, key):
				missing += 1
				diff_keys.append("-" + key)
	for tr in trees:
		if _inside(tr["pos"], inner_min, inner_max) and not _has_near(big, tr["key"]):
			extra += 1
			diff_keys.append("+" + str(tr["key"]))
	if missing + extra > 0:
		_fail("против одного большого чанка: пропало %d, лишних %d (из %d внутри): %s" % [missing, extra, inner_count, diff_keys])
	var counts := {}
	for tr in trees:
		var nm: String = (tr["item"] as SpawnableItem).name
		counts[nm] = int(counts.get(nm, 0)) + 1
	print(">> TEST 3 %s: объекты — %d шт. %s; вне чанка %d, дублей %d, ближе правила внутри/через границу %d/%d; против большого чанка пропало %d, лишних %d (внутри %d)" % [
		_verdict(outside + dups + too_close_same + too_close_cross + missing + extra == 0),
		trees.size(), counts, outside, dups, too_close_same, too_close_cross, missing, extra, inner_count])

	return {"coords": coords, "forward": forward, "c0": c0, "tree_count": trees.size(), "counts": counts}


## Ближайшая к from лесная точка, м (см. FOREST_STEP_M). Не нашли — INF.
func _find_forest_point(from: Vector2) -> Vector2:
	var sampler: TerrainSampler = gen._sampler
	var scatter: ObjectScatter = gen.object_scatter
	var rings := ceili(sampler.world_size / FOREST_STEP_M)
	for r in range(1, rings + 1):
		var best := Vector2.INF
		for dx in range(-r, r + 1):
			for dz in range(-r, r + 1):
				if maxi(absi(dx), absi(dz)) != r:
					continue
				var p := from + Vector2(dx, dz) * FOREST_STEP_M
				var w := 0.0
				for ti in range(scatter.items.size()):
					w = maxf(w, scatter.spawn_weight_at(ti, p))
				if w < FOREST_MIN_WEIGHT:
					continue
				var h := sampler.height_m(p)
				if h <= sampler.water_level or sampler.bare_at(p, h) > sampler.bare_cover_limit:
					continue
				# На кольце — ближайшая к from (кольцо квадратное, порядок обхода не важен).
				if not best.is_finite() or p.distance_squared_to(from) < best.distance_squared_to(from):
					best = p
		if best.is_finite():
			print("\nЛес: точка (%.0f, %.0f), %.0f м от старта" % [best.x, best.y, best.distance_to(from)])
			return best
	return Vector2.INF


func _verdict(ok: bool) -> String:
	return "PASSED" if ok else "FAILED"


func _chunk_data(c: Vector2) -> Dictionary:
	var grid: Dictionary = gen.chunk_builder.grid(c)
	var objs: Dictionary = gen.object_scatter.scatter(c)
	# Трава — как в чанке игры: текстура (высота, маска; под водой рек и озёр — без травы) и травинки.
	var water: Dictionary = gen.chunk_builder.build_water(c, grid)
	var terrain: Dictionary = gen.grass_builder.terrain_image(c, objs["grass_obstacles"],
			grid["heights"], grid["raw_h"], grid["grass_top"], grid["grass_root"], gen.chunk_size + 1,
			water["depth"])
	var blades: PackedFloat32Array = gen.grass_builder.blade_buffer(
			WorldHash.cell_hash(int(c.x), int(c.y), gen.objects_seed), grid["grass_density"], gen.chunk_size + 1)
	return {"grid": grid, "objects": objs["objects"], "grass_obstacles": objs["grass_obstacles"],
			"grass_img": [(terrain["image"] as Image).get_data(), (terrain["top_image"] as Image).get_data(),
					(terrain["root_image"] as Image).get_data()],
			"grass_h": [terrain["min_height"], terrain["max_height"]], "grass_blades": blades}


## Те же чанки в WorkerThreadPool (как в игре) — ловит гонки потоков.
var _thr_coords: Array[Vector2] = []
var _thr_results: Array = []

func _threaded_data(coords: Array[Vector2]) -> Dictionary:
	_thr_coords = coords
	_thr_results.resize(coords.size())
	var tid := WorkerThreadPool.add_group_task(_thr_job, coords.size())
	WorkerThreadPool.wait_for_group_task_completion(tid)
	var out := {}
	for i in range(coords.size()):
		out[coords[i]] = _thr_results[i]
	return out


func _thr_job(i: int) -> void:
	_thr_results[i] = _chunk_data(_thr_coords[i])


func _same_chunk(a: Dictionary, b: Dictionary) -> bool:
	for k: String in ["heights", "raw_h", "colors", "far_colors"]:
		if a["grid"][k] != b["grid"][k]:
			return false
	for k: String in ["grass_obstacles", "grass_img", "grass_h", "grass_blades"]:
		if a[k] != b[k]:
			return false
	var oa: Array = a["objects"]
	var ob: Array = b["objects"]
	if oa.size() != ob.size():
		return false
	for i in range(oa.size()):
		for k: String in ["item", "transforms", "trunks", "trunk_heights"]:
			if oa[i][k] != ob[i][k]:
				return false
	return true


## Нормаль вершины (xi, zi) так, как её считает generate_single_chunk: только по треугольникам своего чанка.
func _chunk_vertex_normal(h: Array[float], xi: int, zi: int, cs: int) -> Vector3:
	var gs := cs + 1
	var cell: float = gen.cell_size
	var n := Vector3.ZERO
	for x in range(xi - 1, xi + 1):
		for z in range(zi - 1, zi + 1):
			if x < 0 or z < 0 or x >= cs or z >= cs:
				continue
			var p00 := Vector3(x * cell, h[x * gs + z], z * cell)
			var p01 := Vector3(x * cell, h[x * gs + z + 1], (z + 1) * cell)
			var p10 := Vector3((x + 1) * cell, h[(x + 1) * gs + z], z * cell)
			var p11 := Vector3((x + 1) * cell, h[(x + 1) * gs + z + 1], (z + 1) * cell)
			var n1 := (p01 - p00).cross(p10 - p00)
			var n2 := (p01 - p10).cross(p11 - p10)
			# Треугольник 1 — вершины 00, 10, 01; треугольник 2 — 10, 11, 01.
			var v00 := x == xi and z == zi
			var v10 := x + 1 == xi and z == zi
			var v01 := x == xi and z + 1 == zi
			var v11 := x + 1 == xi and z + 1 == zi
			if v00 or v10 or v01:
				n += n1
			if v10 or v11 or v01:
				n += n2
	return n.normalized()


## Минимальное расстояние по правилам ObjectScatter.scatter (0 — правило не действует).
func _min_dist(a: SpawnableItem, sa: float, b: SpawnableItem, sb: float) -> float:
	if not (a.check_collisions or b.check_collisions):
		return 0.0
	if a.is_obstacle and b.is_obstacle and not a.collide_only_with_trunks and not b.collide_only_with_trunks:
		return a.spacing_radius * sa + b.spacing_radius * sb
	return 0.0   # мелочь под деревьями — сейчас таких предметов нет, правило не проверяем


func _tree_key(item: SpawnableItem, p: Vector2) -> String:
	return "%s@%d,%d" % [item.name, roundi(p.x * 100.0), roundi(p.y * 100.0)]


## Есть ли дерево с тем же ключом или соседним на ±1 см: позиции восстанавливаются из локальных (float32)
## от разных углов (чанк и большой квадрат), и округление до сантиметра может разойтись на единицу.
func _has_near(dict: Dictionary, key: String) -> bool:
	if dict.has(key):
		return true
	var at := key.rfind("@")
	var xz := key.substr(at + 1).split(",")
	var x := int(xz[0])
	var z := int(xz[1])
	for dx in [-1, 0, 1]:
		for dz in [-1, 0, 1]:
			if dict.has("%s@%d,%d" % [key.substr(0, at), x + dx, z + dz]):
				return true
	return false


func _inside(p: Vector2, mn: Vector2, mx: Vector2) -> bool:
	return p.x >= mn.x and p.x < mx.x and p.y >= mn.y and p.y < mx.y


## Деревья всего квадрата, посчитанные одним большим чанком (chunk_size × REGION). Ключ → мировая позиция.
func _big_chunk_trees(c0: Vector2i) -> Dictionary:
	var cs: int = gen.chunk_size
	var scatter: ObjectScatter = gen.object_scatter
	scatter.chunk_size = cs * REGION
	var res: Dictionary = scatter.scatter(Vector2(c0.x / REGION, c0.y / REGION))
	scatter.chunk_size = cs
	var min_x: float = float(c0.x * cs) * gen.cell_size
	var min_z: float = float(c0.y * cs) * gen.cell_size
	var out := {}
	for e: Dictionary in res["objects"]:
		for t: Transform3D in e["transforms"]:
			var p := Vector2(min_x + t.origin.x, min_z + t.origin.z)
			out[_tree_key(e["item"], p)] = p
	return out


func _sha(data: Variant) -> String:
	var ctx := HashingContext.new()
	ctx.start(HashingContext.HASH_SHA256)
	ctx.update(var_to_bytes(data))
	return ctx.finish().hex_encode()


## Контрольные суммы одного квадрата.
func _region_snap(reg: Dictionary) -> Dictionary:
	var coords: Array[Vector2] = reg["coords"]
	var data: Dictionary = reg["forward"]
	var c0: Vector2i = reg["c0"]
	var heights: Array = []
	var colors: Array = []
	var objects: Array = []
	var grass_tex: Array = []
	var grass_blades: Array = []
	for c: Vector2 in coords:
		grass_tex.append([data[c]["grass_img"], data[c]["grass_h"]])
		grass_blades.append(data[c]["grass_blades"])
		heights.append(PackedFloat64Array(data[c]["grid"]["heights"]))
		colors.append(PackedColorArray(data[c]["grid"]["colors"]))
		for e: Dictionary in data[c]["objects"]:
			objects.append([c, (e["item"] as SpawnableItem).name, e["transforms"], e["trunks"]])
	return {
		"region_corner_chunk": [c0.x, c0.y],
		"heights_sha256": _sha(heights),
		"colors_sha256": _sha(colors),
		"objects_sha256": _sha(objects),
		"grass_texture_sha256": _sha(grass_tex),
		"grass_blades_sha256": _sha(grass_blades),
		"tree_count": reg["tree_count"],
		"trees_by_item": reg["counts"],
	}


## Отличия квадрата от эталона: имена ключей (с префиксом).
func _region_diff(ref: Variant, snap: Dictionary, prefix: String) -> Array[String]:
	var changed: Array[String] = []
	if typeof(ref) != TYPE_DICTIONARY:
		changed.append(prefix + "(нет в эталоне)")
		return changed
	for k: String in ["heights_sha256", "colors_sha256", "objects_sha256", "grass_texture_sha256", "grass_blades_sha256"]:
		if str(ref.get(k)) != str(snap[k]):
			changed.append(prefix + k)
	# JSON читает числа как float — сравниваем числами.
	if float(ref.get("tree_count", -1)) != float(snap["tree_count"]):
		changed.append(prefix + "tree_count")
	var corner: Array = snap["region_corner_chunk"]
	if (ref.get("region_corner_chunk") as Array) != [float(corner[0]), float(corner[1])]:
		changed.append(prefix + "region_corner_chunk")
	return changed


## Снимок: квадрат у старта — в корне (как раньше), лесной — в ключе "forest".
func _check_snapshot(regions: Array[Dictionary]) -> void:
	var snap := _region_snap(regions[0])
	snap["region_size"] = REGION
	snap["chunk_size"] = gen.chunk_size
	snap["spawn_seed"] = gen.objects_seed
	if regions.size() > 1:
		snap["forest"] = _region_snap(regions[1])
	var update := "--update-snapshot" in OS.get_cmdline_user_args()
	if update or not FileAccess.file_exists(SNAPSHOT_PATH):
		var f := FileAccess.open(SNAPSHOT_PATH, FileAccess.WRITE)
		f.store_string(JSON.stringify(snap, "\t", false) + "\n")
		f.close()
		print(">> TEST 4 PASSED: снимок мира %s в %s" % ["перезаписан" if update else "создан", SNAPSHOT_PATH])
		return
	var ref: Variant = JSON.parse_string(FileAccess.get_file_as_string(SNAPSHOT_PATH))
	var changed := _region_diff(ref, snap, "")
	for k: String in ["chunk_size", "spawn_seed", "region_size"]:
		if float(ref.get(k, -1)) != float(snap[k]):
			changed.append(k)
	if snap.has("forest"):
		changed.append_array(_region_diff(ref.get("forest"), snap["forest"], "forest."))
	if not changed.is_empty():
		_fail("мир отличается от снимка: %s (если изменение намеренное — запустить с -- --update-snapshot)" % [changed])
	print(">> TEST 4 %s: снимок мира совпадает с %s" % [_verdict(changed.is_empty()), SNAPSHOT_PATH])
