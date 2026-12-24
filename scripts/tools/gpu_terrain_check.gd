extends SceneTree
## Сверка формулы мира процессор ↔ видеокарта (этап 6.2, шаг 3). Нужно ОКНО (видеокарта без окна недоступна),
## поэтому не через раннер тестов:
##   godot --path . -s res://scripts/tools/gpu_terrain_check.gd [-- --out ПАПКА]
## Точки: сетка карты по всему миру + случайные + трудные места (вершины, хребты, берег, стыки биомов,
## стыки с голыми биомами — скала/снег, 5 мест замера, даль за краем мира). Сравнение по ступеням:
## суша → материк → горы → холмы → высота → крутизна → климат → веса → цвет (и без снега и скал — граница
## в пикселе) → полог; для каждой точки,
## вышедшей за допуск, — первая ступень, где разошлось.
## Два прохода:
##   А — видеокарта считает всё сама. Веса/цвет/полог, вышедшие за допуск, проверяются ещё раз: процессор
##       считает их от высоты и крутизны видеокарты. Если тогда совпало — точка «на пороге» (резкий переход
##       по крутизне/высоте усилил разницу в сантиметры), это не провал.
##   Б — видеокарте даны высота и крутизна процессора: веса, цвет и полог должны совпасть строго.
##   В — прорез русел (этап 7.2): вода мира считается здесь же, точки — поперёк русел; прорезанная высота,
##       «внутри русла» и крутизна прорезанной земли видеокарты ↔ river_carve.gd cut_at.
##   Г — вода рек и озёр (этап 7.3 В): точки у рек и озёр; уровень глади, «в воде», течение, вид видеокарты ↔
##       fresh_water_mesh.gd point_level; полог убран, где вода по правилу объектов (object_scatter.gd).
## Карта (ПАПКА/gpu_terrain_map.png): процессор | видеокарта | разница
## (чёрное — совпало, синее→зелёное — доля допуска, жёлтое — порог, красное — провал).
## Сторож текста: отпечатки файлов логики (GpuTerrain.LOGIC_SOURCES) — здесь только
## предупреждение; провал по нему даёт быстрый тест test_gpu_terrain_sources (раннер).

const GpuTerrain := preload("res://scripts/world/gpu_terrain.gd")
const WorldWaterScript := preload("res://scripts/world/world_water.gd")
const RiverCarveScript := preload("res://scripts/world/river_carve.gd")
const CARVE_N := 6000       # точек поперёк русел
const CASCADE_N := 6000
const WATER_N := 6000       # точек у воды рек
const FUNNEL_N := 3000      # точек вокруг истоков из озёр
const BAY_N := 4000
const LAKE_N := 3000        # точек у озёр
const FOAM_N := 2000        # точек у кусков рек с пеной (шаг Г1)
const FreshWaterMeshScript := preload("res://scripts/world/fresh_water_mesh.gd")
const WaterNearScript := preload("res://scripts/world/water_near.gd")
const ObjectScatterScript := preload("res://scripts/world/object_scatter.gd")
const SCENE_PATH := "res://scenes/generated_world.tscn"
const MAP_N := 200          # сетка карты MAP_N × MAP_N по миру
const RANDOM_N := 20000
const SEED := 20261217

## Ступени по порядку формулы: [имя, поля Out (несколько — наибольшая разница), допуск].
## Веса биомов — отдельная ступень с номером поля -1.
const STAGES : Array = [
	["суша", [GpuTerrain.Out.LAND], 1e-4],
	["материк", [GpuTerrain.Out.CONTINENT_M], 0.05],
	["горы", [GpuTerrain.Out.MOUNTAINS_M], 0.05],
	["холмы", [GpuTerrain.Out.HILLS_M], 0.05],
	["высота", [GpuTerrain.Out.HEIGHT], 0.05],
	["мелкий рельеф", [GpuTerrain.Out.MICRO], 0.005],
	["крутизна", [GpuTerrain.Out.SLOPE], 1.0],
	["температура", [GpuTerrain.Out.TEMPERATURE], 1e-4],
	["влажность", [GpuTerrain.Out.HUMIDITY], 1e-4],
	["холмистость", [GpuTerrain.Out.HILL_AREA], 1e-4],
	["веса биомов", [-1], 0.001],
	["голость", [GpuTerrain.Out.BARE], 0.001],
	["цвет земли", [GpuTerrain.Out.GROUND_R, GpuTerrain.Out.GROUND_G, GpuTerrain.Out.GROUND_B], 1.0 / 255.0],
	["цвет издали", [GpuTerrain.Out.FAR_R, GpuTerrain.Out.FAR_G, GpuTerrain.Out.FAR_B], 1.0 / 255.0],
	["цвет издали без снега и скал", [GpuTerrain.Out.UNDER_R, GpuTerrain.Out.UNDER_G, GpuTerrain.Out.UNDER_B], 1.0 / 255.0],
	["доля полога", [GpuTerrain.Out.CANOPY_COVER], 0.001],
	["высота полога", [GpuTerrain.Out.CANOPY_HEIGHT], 0.02],
	["цвет полога", [GpuTerrain.Out.CANOPY_R, GpuTerrain.Out.CANOPY_G, GpuTerrain.Out.CANOPY_B], 1.0 / 255.0],
]
## С этой ступени начинаются «биомные» (зависят от высоты и крутизны через пороги).
const FIRST_BIOME_STAGE := 10
const GROUPS : PackedStringArray = ["карта", "мир", "старт", "лес", "тайга", "луг", "высокогорье",
	"вершины", "хребты", "берег", "стыки", "скала/снег", "даль"]

var out_dir := "user://gpu_terrain_check"
var _done := false
var sm: TerrainSampler
var nb := 0
var st := 0
var pts := PackedVector2Array()
var _ww : RefCounted = null
var groups := PackedStringArray()


func _initialize() -> void:
	var args := OS.get_cmdline_user_args()
	var i := args.find("--out")
	if i >= 0 and i + 1 < args.size():
		out_dir = args[i + 1]


func _process(_dt: float) -> bool:
	if not _done:
		_done = true
		quit(_run())
	return true


func _run() -> int:
	if DisplayServer.get_name() == "headless":
		print("НУЖНО ОКНО: запускать без --headless (видеокарта без окна недоступна)")
		return 2
	var t0 := Time.get_ticks_msec()
	var scene := (load(SCENE_PATH) as PackedScene).instantiate()
	var gen: Node = scene.get_node("ChunkContainer")
	gen.prepare_generation()
	sm = gen._sampler
	nb = sm.biomes.size()
	var rd := RenderingServer.create_local_rendering_device()
	var gt := GpuTerrain.new()
	var err := gt.setup(sm, rd)
	if err != "":
		print("ПРОВАЛ: ", err)
		scene.free()
		return 1
	st = gt.stride()

	var src_warn := GpuTerrain.check_sources()
	if src_warn != "":
		print("ВНИМАНИЕ (сторож текста):\n", src_warn)

	_collect_points(gen.start_point())
	var n := pts.size()
	var line := "Точек %d:" % n
	for g in GROUPS:
		line += " %s %d" % [g, groups.count(g)]
	print(line)

	var a := Time.get_ticks_usec()
	var given := PackedFloat32Array()
	var cpu := _cpu_rows(given)
	var cpu_ms := (Time.get_ticks_usec() - a) / 1000.0
	a = Time.get_ticks_usec()
	var gpu := gt.sample_points(pts)
	var gpu_ms := (Time.get_ticks_usec() - a) / 1000.0
	var gpu_b := gt.sample_points(pts, 1.0, given)
	print("Время: процессор %.0f мс (1 поток), видеокарта %.1f мс (с передачей)" % [cpu_ms, gpu_ms])

	# --- проход А ---
	print("\n===== А: видеокарта считает всё сама =====")
	var ratio := PackedFloat32Array()   # наибольшая доля допуска по точке (для карты)
	ratio.resize(n)
	var status := PackedByteArray()     # 0 — совпало, 1 — порог, 2 — провал
	status.resize(n)
	var first_fail := {}                # ступень → {группа → число}
	var thresholds := {}                # группа → число
	var stage_max := []
	var stage_worst := []
	var stage_over := []
	for s in STAGES.size():
		stage_max.append(0.0)
		stage_worst.append(-1)
		stage_over.append(0)
	for i in n:
		var fail_stage := -1
		var biome_over := false
		for s in STAGES.size():
			var d := _diff(cpu, gpu, i, s)
			var tol: float = STAGES[s][2]
			ratio[i] = maxf(ratio[i], d / tol)
			if d > stage_max[s]:
				stage_max[s] = d
				stage_worst[s] = i
			if d > tol:
				stage_over[s] += 1
				if s >= FIRST_BIOME_STAGE:
					biome_over = true
				elif fail_stage < 0:
					fail_stage = s
		if fail_stage < 0 and biome_over:
			# порог? — процессор от высоты и крутизны видеокарты должен дать то же, что видеокарта
			var row := _cpu_biome_row(pts[i], gpu[i * st + GpuTerrain.Out.HEIGHT], gpu[i * st + GpuTerrain.Out.SLOPE])
			for s in range(FIRST_BIOME_STAGE, STAGES.size()):
				if _diff_row(row, gpu, i, s) > STAGES[s][2]:
					fail_stage = s
					break
			if fail_stage < 0:
				status[i] = 1
				thresholds[groups[i]] = thresholds.get(groups[i], 0) + 1
		if fail_stage >= 0:
			status[i] = 2
			var by_group: Dictionary = first_fail.get(fail_stage, {})
			by_group[groups[i]] = by_group.get(groups[i], 0) + 1
			first_fail[fail_stage] = by_group
	for s in STAGES.size():
		var l := "%-14s наиб %-9s допуск %-9s" % [STAGES[s][0], _e(stage_max[s]), _e(STAGES[s][2])]
		if stage_over[s] > 0:
			l += " сверх допуска %d" % stage_over[s]
		print(l)
		if stage_over[s] > 0:
			_print_point("      худшая", stage_worst[s], cpu, gpu)
	var n_thr := 0
	for g: String in thresholds:
		n_thr += thresholds[g]
	print("На порогах (не провал): %d — %s" % [n_thr, thresholds])
	var failures := 0
	for s: int in first_fail:
		var by_group: Dictionary = first_fail[s]
		var cnt := 0
		for g: String in by_group:
			cnt += by_group[g]
		failures += cnt
		print("!! ПРОВАЛ: разошлось с ступени «%s» — %d точек: %s" % [STAGES[s][0], cnt, by_group])

	# --- проход Б ---
	print("\n===== Б: высота и крутизна процессора — веса, цвет, полог строго =====")
	for s in range(FIRST_BIOME_STAGE, STAGES.size()):
		var mx := 0.0
		var worst := -1
		var over := 0
		for i in n:
			var d := _diff(cpu, gpu_b, i, s)
			if d > mx:
				mx = d
				worst = i
			if d > STAGES[s][2]:
				over += 1
		var l := "%-14s наиб %-9s допуск %-9s" % [STAGES[s][0], _e(mx), _e(STAGES[s][2])]
		if over > 0:
			l += " !! ПРОВАЛ: сверх допуска %d" % over
			failures += over
		print(l)
		if over > 0:
			_print_point("      худшая", worst, cpu, gpu_b)

	failures += _carve_pass(gt)
	failures += _water_pass(gt)

	_save_map(cpu, gpu, ratio, status)
	gt.free_gpu()
	rd.free()
	scene.free()
	print("\nВремя проверки %.1f с" % ((Time.get_ticks_msec() - t0) / 1000.0))
	print("ИТОГ: %s" % ("OK" if failures == 0 else "ПРОВАЛ (%d точек)" % failures))
	return 0 if failures == 0 else 1


# ---------------- прорез русел ----------------

## Ещё CASCADE_N точек у ступеней водопадов (river_cascade.gd): src — прорез или вода рек (у обоих поля x0, y0, x1, y1
## первыми, полуширины — 7-е и 8-е).
func _add_cascade(cp: PackedVector2Array, src: RefCounted) -> void:
	var piece : PackedFloat32Array = src.get("piece")
	var casc : PackedInt32Array = src.get("casc")
	var pf := int(src.get_script().get_script_constant_map()["F"])
	var own := PackedInt32Array()
	for k in casc.size():
		if casc[k] > 0:
			own.append(k)
	if own.is_empty():
		return
	var rng := RandomNumberGenerator.new()
	rng.seed = SEED + 13
	for i in CASCADE_N:
		var o := own[rng.randi_range(0, own.size() - 1)] * pf
		var a := Vector2(piece[o], piece[o + 1])
		var b := Vector2(piece[o + 2], piece[o + 3])
		var dir := (b - a).normalized() if a != b else Vector2.RIGHT
		var reach := piece[o + 6] + 12.0
		var q := a.lerp(b, rng.randf()) + Vector2(-dir.y, dir.x) * rng.randf_range(-reach, reach)
		cp.append((q * 256.0).round() / 256.0)


## Проход В. Ответ — число точек сверх допуска.
func _carve_pass(gt: GpuTerrain) -> int:
	print("\n===== В: прорез русел =====")
	var ww := WorldWaterScript.new()
	ww.sampler = sm
	ww.start()
	WorkerThreadPool.wait_for_task_completion(ww._task)
	ww._task = -1
	var rc : RefCounted = ww._carve_result
	_ww = ww
	if rc == null or int(rc.get("count")) == 0:
		print("!! ПРОВАЛ: прорез не построен")
		return 1
	var count := int(rc.get("count"))
	var piece : PackedFloat32Array = rc.get("piece")
	gt.set_carve(rc.call("gpu_bytes"))
	var rng := RandomNumberGenerator.new()
	rng.seed = SEED + 7
	var cp := PackedVector2Array()
	for i in CARVE_N:
		var o := rng.randi_range(0, count - 1) * 10
		var t := rng.randf()
		var a := Vector2(piece[o], piece[o + 1])
		var b := Vector2(piece[o + 2], piece[o + 3])
		var dir := (b - a).normalized() if a != b else Vector2.RIGHT
		var hw := lerpf(piece[o + 6], piece[o + 7], t)
		var reach := hw + lerpf(piece[o + 8], piece[o + 9], t) * 2.0 + 10.0
		# по сетке 1/256 м — точно в float, видеокарта и процессор считают одну и ту же точку
		var q := a.lerp(b, t) + Vector2(-dir.y, dir.x) * rng.randf_range(-reach, reach)
		cp.append((q * 256.0).round() / 256.0)
	_add_cascade(cp, rc)
	var a0 := Time.get_ticks_usec()
	var gpu := gt.sample_points(cp, 1.0, PackedFloat32Array(), true)
	var gpu_ms := (Time.get_ticks_usec() - a0) / 1000.0
	var names := ["высота с прорезом", "внутри русла", "крутизна с прорезом", "цвет дна (галька)", "скала у водопада"]
	var tols := [0.05, 0.02, 1.0, 1e-3, 0.01]
	var mx := [0.0, 0.0, 0.0, 0.0, 0.0]
	var worst := [-1, -1, -1, -1, -1]
	var over := [0, 0, 0, 0, 0]
	var cut_n := 0
	var in_n := 0
	var bed_n := 0
	var max_cut := 0.0
	for i in cp.size():
		var p := cp[i]
		var o := i * st
		var h := sm.height_m(p)
		var cv : Vector2 = rc.call("cut_at", p.x, p.y, h)
		var hs := PackedFloat64Array()
		for d: Vector2 in [Vector2(1, 0), Vector2(-1, 0), Vector2(0, 1), Vector2(0, -1)]:
			var hd := sm.height_m(p + d)
			hs.append(hd - (rc.call("cut_at", p.x + d.x, p.y + d.y, hd) as Vector2).x)
		var sdx := (hs[0] - hs[1]) * 0.5
		var sdz := (hs[2] - hs[3]) * 0.5
		var slope := rad_to_deg(atan(sqrt(sdx * sdx + sdz * sdz)))
		if cv.x > 0.0:
			cut_n += 1
			max_cut = maxf(max_cut, cv.x)
		if cv.y > 0.0:
			in_n += 1
		var g_in := gpu[o + GpuTerrain.Out.INSIDE]
		var d_in := 0.0
		if is_inf(cv.y) or g_in < -1e29:
			d_in = 0.0 if (is_inf(cv.y) and g_in < -1e29) else INF
		else:
			d_in = absf(cv.y - g_in)
		# цвет: по весам видеокарты (их сверяют проходы А/Б) и её «внутри русла» — сверка самой гальки
		var w := gpu.slice(o + GpuTerrain.Out.WEIGHTS, o + st)
		var eg := RiverCarveScript.bed_mix(sm.color_from_weights(w), g_in)
		var ef := RiverCarveScript.bed_mix(sm.far_color_from_weights(w), g_in)
		var gg := Color(gpu[o + GpuTerrain.Out.GROUND_R], gpu[o + GpuTerrain.Out.GROUND_G], gpu[o + GpuTerrain.Out.GROUND_B])
		var gf := Color(gpu[o + GpuTerrain.Out.FAR_R], gpu[o + GpuTerrain.Out.FAR_G], gpu[o + GpuTerrain.Out.FAR_B])
		var d_c := maxf(maxf(absf(eg.r - gg.r), maxf(absf(eg.g - gg.g), absf(eg.b - gg.b))),
				maxf(absf(ef.r - gf.r), maxf(absf(ef.g - gf.g), absf(ef.b - gf.b))))
		if g_in >= RiverCarveScript.BED_BLEND_M:
			bed_n += 1
		var ds := [absf(h - cv.x - gpu[o + GpuTerrain.Out.HEIGHT]), d_in, absf(slope - gpu[o + GpuTerrain.Out.SLOPE]), d_c,
				absf(float(rc.call("rock_at", p.x, p.y, h)) - gpu[o + GpuTerrain.Out.ROCK])]
		for k in 5:
			if ds[k] > mx[k]:
				mx[k] = ds[k]
				worst[k] = i
			if ds[k] > tols[k]:
				over[k] += 1
	print("Точек %d (врез > 0 — %d, в русле — %d, из них только галька — %d, наибольший врез %.1f м), видеокарта %.1f мс" % [
			cp.size(), cut_n, in_n, bed_n, max_cut, gpu_ms])
	var fails := 0
	for k in 5:
		var l := "%-20s наиб %-9s допуск %-9s" % [names[k], _e(mx[k]), _e(tols[k])]
		if over[k] > 0:
			l += " !! ПРОВАЛ: сверх допуска %d" % over[k]
			fails += over[k]
			var i : int = worst[k]
			var h := sm.height_m(cp[i])
			var cv : Vector2 = rc.call("cut_at", cp[i].x, cp[i].y, h)
			l += "\n      худшая (%.1f, %.1f): высота %.3f, врез проц %.3f / видео %.3f, внутри %.3f / %.3f, крутизна видео %.2f" % [
					cp[i].x, cp[i].y, h, cv.x, gpu[i * st + GpuTerrain.Out.CUT], cv.y,
					gpu[i * st + GpuTerrain.Out.INSIDE], gpu[i * st + GpuTerrain.Out.SLOPE]]
		print(l)
		if over[k] > 0 and k == 2:
			_carve_neighbours(gt, rc, cp[worst[k]])
	return fails


# ---------------- вода рек и озёр ----------------

## Проход Г (этап 7.3 В): гладь видеокарты ↔ fresh_water_mesh.gd point_level, правило «полога нет в воде» ↔
## object_scatter.gd _fresh_level. Ответ — число точек сверх допуска.
func _water_pass(gt: GpuTerrain) -> int:
	print("\n===== Г: вода рек и озёр =====")
	var rc : RefCounted = _ww.get("_carve_result")
	var rw : RefCounted = _ww.get("_river_water_result")
	var lm : RefCounted = _ww.get("_lakes_result")
	if rw == null or lm == null:
		print("!! ПРОВАЛ: вода не построена")
		return 1
	gt.set_carve(rc.call("gpu_bytes"))
	gt.set_water(rw.call("gpu_bytes"), lm.call("gpu_bytes"))
	var fw := FreshWaterMeshScript.new()
	fw.river_water = rw
	fw.lakes = lm
	var rng := RandomNumberGenerator.new()
	rng.seed = SEED + 11
	var cp := PackedVector2Array()
	var piece : PackedFloat32Array = rw.get("piece")
	var rcount := int(rw.get("count"))
	var pf := int(rw.get_script().get_script_constant_map()["F"])
	# куски с пеной (водопады, пороги, пятно под ними) — ещё FOAM_N точек у них
	var foamy := PackedInt32Array()
	for k in rcount:
		if piece[k * pf + 8] > 0.0 or piece[k * pf + 9] > 0.0:
			foamy.append(k)
	for i in WATER_N + FOAM_N:
		var o := rng.randi_range(0, rcount - 1) * pf
		if i >= WATER_N and not foamy.is_empty():
			o = foamy[rng.randi_range(0, foamy.size() - 1)] * pf
		var t := rng.randf()
		var a := Vector2(piece[o], piece[o + 1])
		var b := Vector2(piece[o + 2], piece[o + 3])
		var dir := (b - a).normalized() if a != b else Vector2.RIGHT
		var reach := lerpf(piece[o + 6], piece[o + 7], t) + 12.0
		var q := a.lerp(b, t) + Vector2(-dir.y, dir.x) * rng.randf_range(-reach, reach)
		cp.append((q * 256.0).round() / 256.0)
	var box : PackedInt32Array = lm.get("box")
	var lcount := int(lm.get("count"))
	var step := float(lm.get("step_m"))
	for i in LAKE_N:
		var k := rng.randi_range(0, lcount - 1)
		var lo := Vector2(box[k * 4] - 2, box[k * 4 + 1] - 2) * step
		var hi := Vector2(box[k * 4 + 2] + 3, box[k * 4 + 3] + 3) * step
		var q := Vector2(rng.randf_range(lo.x, hi.x), rng.randf_range(lo.y, hi.y))
		cp.append((q * 256.0).round() / 256.0)
	# воронка у истоков из озёр: вокруг быстрин
	var outs := PackedInt32Array()
	var okind := int(rw.get_script().get_script_constant_map()["KIND_OUTLET"])
	for k in rcount:
		if (rw.get("kind") as PackedByteArray)[k] == okind:
			outs.append(k)
	for i in FUNNEL_N:
		var o := outs[rng.randi_range(0, outs.size() - 1)] * pf
		var q := Vector2(piece[o], piece[o + 1]) + Vector2(rng.randf_range(-45.0, 45.0), rng.randf_range(-45.0, 45.0))
		cp.append((q * 256.0).round() / 256.0)
	# заливы озёр (LakeMap.extend): точки в их квадратах
	var ext : PackedInt32Array = lm.get("ext_key")
	for i in (0 if ext.is_empty() else BAY_N):
		var k := ext[rng.randi_range(0, ext.size() - 1)]
		var nl := int(lm.get("n"))
		@warning_ignore("integer_division")
		var c := Vector2(k % nl + 0.5, k / nl + 0.5) * step
		cp.append(((c + Vector2(rng.randf(), rng.randf()) * step) * 256.0).round() / 256.0)
	_add_cascade(cp, rw)
	var a0 := Time.get_ticks_usec()
	var gpu := gt.sample_points(cp, 1.0, PackedFloat32Array(), true)
	var gpu_ms := (Time.get_ticks_usec() - a0) / 1000.0
	var names := ["есть уровень", "в воде", "уровень", "течение", "вид", "полог в воде", "пена", "доля озера", "цвет дна", "сырость", "веса у воды"]
	var tols := [0.0, 0.0, 0.01, 0.01, 0.0, 0.0, 0.01, 0.01, 1e-3, 0.02, 0.01]
	var mx := [0.0, 0.0, 0.0, 0.0, 0.0, 0.0, 0.0, 0.0, 0.0, 0.0, 0.0]
	var over := [0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0]
	var worst := [-1, -1, -1, -1, -1, -1, -1, -1, -1, -1, -1]
	var foam_n := 0
	var wet_n := 0
	var lake_n := 0
	var blocked_n := 0
	var edge_n := 0
	var near := WaterNearScript.new()
	near.river_water = rw
	near.lakes = lm
	near.sea_level = sm.water_level
	var damp_n := 0
	for i in cp.size():
		var p := cp[i]
		var o := i * st
		var h := sm.height_m(p)
		var g := h - (rc.call("cut_at", p.x, p.y, h) as Vector2).x
		var pl : PackedFloat32Array = fw.point_level(p, g)
		var lc := pl[0]
		var lg := gpu[o + GpuTerrain.Out.WATER_LEVEL]
		var gg := gpu[o + GpuTerrain.Out.HEIGHT]
		var c_has := not is_nan(lc)
		var g_has := lg > GpuTerrain.NO_WATER + 1.0
		var ds := [0.0, 0.0, 0.0, 0.0, 0.0, 0.0, 0.0, 0.0, 0.0, 0.0, 0.0]
		# есть ли уровень — важно только там, где вода видна (у той стороны, где уровень есть, он выше земли)
		if c_has != g_has and ((c_has and lc > g + 0.01) or (g_has and lg > gg + 0.01)):
			ds[0] = 1.0
		var c_wet := c_has and lc > g
		var g_wet := g_has and lg > gg
		if c_wet != g_wet:
			# берег ±2 см: по уровню процессора или, если в воде только видеокарта, по её уровню — у берега озера
			# рядом с рекой ниже сухая сторона берёт уровень реки, и по нему берег не узнать
			if c_has and (absf(lc - g) <= 0.02 or (g_wet and lg - gg <= 0.02)):
				edge_n += 1
			else:
				ds[1] = 1.0
		if c_wet and g_wet:
			wet_n += 1
			if int(pl[4]) == FreshWaterMeshScript.KIND_LAKE:
				lake_n += 1
			ds[2] = absf(lc - lg)
			ds[3] = maxf(absf(pl[1] - gpu[o + GpuTerrain.Out.WATER_FX]), absf(pl[2] - gpu[o + GpuTerrain.Out.WATER_FZ]))
			ds[4] = 0.0 if int(pl[4]) == int(gpu[o + GpuTerrain.Out.WATER_KIND]) else 1.0
			ds[6] = absf(pl[5] - gpu[o + GpuTerrain.Out.WATER_FOAM])
			ds[7] = absf(pl[6] - gpu[o + GpuTerrain.Out.WATER_SHARE])
			if pl[5] > 0.0:
				foam_n += 1
		# дно под водой: по весам, высоте и уровню видеокарты (их сверяют выше) — сверка самой краски
		if g_has:
			var w := gpu.slice(o + GpuTerrain.Out.WEIGHTS, o + st)
			var g_in := gpu[o + GpuTerrain.Out.INSIDE]
			for v: Array in [[sm.color_from_weights(w), GpuTerrain.Out.GROUND_R], [sm.far_color_from_weights(w), GpuTerrain.Out.FAR_R]]:
				var e := RiverCarveScript.wet_mix(RiverCarveScript.bed_mix(v[0] as Color, g_in), lg - gg,
						gpu[o + GpuTerrain.Out.WATER_SHARE])
				for q in 3:
					ds[8] = maxf(ds[8], absf(e[q] - gpu[o + int(v[1]) + q]))
		# сырость — при земле видеокарты (высоту сверяют выше); веса — при её же крутизне и сырости
		var wet := near.wetness(p.x, p.y, gg)
		if wet > 0.0 and wet < 1.0:
			damp_n += 1
		ds[9] = absf(wet - gpu[o + GpuTerrain.Out.WET])
		var bw := sm.biome_weights(p, gg, gpu[o + GpuTerrain.Out.SLOPE], gpu[o + GpuTerrain.Out.WET])
		for bi in nb:
			ds[10] = maxf(ds[10], absf(bw[bi] - gpu[o + GpuTerrain.Out.WEIGHTS + bi]))
		# правило объектов: уровень реки (внутри глади) и озера (доля > 0), выше — полога нет
		var obj := -INF
		var r : PackedFloat32Array = rw.call("water_at", p.x, p.y)
		if not r.is_empty() and r[1] > 0.0:
			obj = r[0]
		var ll := float(lm.call("level_at", p))
		if ll > -10000.0:
			obj = maxf(obj, ll)
		if obj > g - ObjectScatterScript.SHORE_M + 0.02:
			blocked_n += 1
			if gpu[o + GpuTerrain.Out.CANOPY_COVER] > 0.0:
				ds[5] = 1.0
		for k in 11:
			if ds[k] > mx[k]:
				mx[k] = ds[k]
				worst[k] = i
			if ds[k] > tols[k]:
				over[k] += 1
	print("Точек %d (в воде — %d, из них озеро — %d, с пеной — %d; на линии берега ±2 см — %d; полог убран по правилу — %d), видеокарта %.1f мс" % [
			cp.size(), wet_n, lake_n, foam_n, edge_n, blocked_n, gpu_ms])
	print("Точек с сыростью между 0 и 1: %d" % damp_n)
	var fails := 0
	for k in 11:
		var l := "%-14s наиб %-9s допуск %-9s" % [names[k], _e(mx[k]), _e(tols[k])]
		if over[k] > 0:
			l += " !! ПРОВАЛ: сверх допуска %d" % over[k]
			fails += over[k]
			var i : int = worst[k]
			var p := cp[i]
			var h := sm.height_m(p)
			var g := h - (rc.call("cut_at", p.x, p.y, h) as Vector2).x
			var pl : PackedFloat32Array = fw.point_level(p, g)
			var o := i * st
			l += "\n      худшая (%.2f, %.2f): земля проц %.3f / видео %.3f, уровень %.3f / %.3f, вид %d / %d, полог видео %.3f" % [
					p.x, p.y, g, gpu[o + GpuTerrain.Out.HEIGHT], pl[0], gpu[o + GpuTerrain.Out.WATER_LEVEL], int(pl[4]),
					int(gpu[o + GpuTerrain.Out.WATER_KIND]), gpu[o + GpuTerrain.Out.CANOPY_COVER]]
		print(l)
	return fails


## Крутизна с прорезом: соседи ±1 м худшей точки — высота, врез процессора и видеокарты.
func _carve_neighbours(gt: GpuTerrain, rc: RefCounted, p: Vector2) -> void:
	var ds : Array[Vector2] = [Vector2(1, 0), Vector2(-1, 0), Vector2(0, 1), Vector2(0, -1)]
	var nps := PackedVector2Array()
	for d in ds:
		nps.append(p + d)
	var g := gt.sample_points(nps, 1.0, PackedFloat32Array(), true)
	for j in 4:
		var h := sm.height_m(nps[j])
		var cv : Vector2 = rc.call("cut_at", nps[j].x, nps[j].y, h)
		print("      сосед %s: высота проц %.4f, врез проц %.4f / видео %.4f, итог проц %.4f / видео %.4f" % [
				ds[j], h, cv.x, g[j * st + GpuTerrain.Out.CUT], h - cv.x, g[j * st + GpuTerrain.Out.HEIGHT]])
		var lo := INF
		var hi := -INF
		for e: Vector2 in [Vector2(0.02, 0), Vector2(-0.02, 0), Vector2(0, 0.02), Vector2(0, -0.02)]:
			var q := nps[j] + e
			var c := (rc.call("cut_at", q.x, q.y, sm.height_m(q)) as Vector2).x
			lo = minf(lo, c)
			hi = maxf(hi, c)
		print("        процессор в ±2 см: врез %.4f … %.4f" % [lo, hi])


# ---------------- точки ----------------

func _add(p: Vector2, g: String) -> void:
	pts.append(p)
	groups.append(g)


func _collect_points(start: Vector2) -> void:
	var rng := RandomNumberGenerator.new()
	rng.seed = SEED
	var W := sm.world_size
	for iy in MAP_N:
		for ix in MAP_N:
			_add(Vector2((ix + 0.5) / MAP_N, (iy + 0.5) / MAP_N) * W, "карта")
	for i in RANDOM_N:
		_add(Vector2(rng.randf_range(0, W), rng.randf_range(0, W)), "мир")
	var places := {"старт": start, "лес": Vector2(31950, 47184), "тайга": Vector2(33499, 27097),
			"луг": Vector2(17893, 14203), "высокогорье": Vector2(33863, 36058)}
	for pname: String in places:
		var c: Vector2 = places[pname]
		_add(c, pname)
		for i in 600:
			_add(c + Vector2(rng.randf_range(-1500, 1500), rng.randf_range(-1500, 1500)), pname)
	# горы: вершины (подъём по склону) и хребты (подъём только поперёк — по x)
	var peaks := 0
	var ridges := 0
	var tries := 0
	while (peaks < 150 or ridges < 600) and tries < 200000:
		tries += 1
		var p := Vector2(rng.randf_range(0, W), rng.randf_range(0, W))
		if sm.mountain_mask(p) <= 0.2:
			continue
		if peaks < 150:
			var top := _climb(p, true)
			_add(top, "вершины")
			for k in 4:   # и вокруг вершины
				_add(top + Vector2(rng.randf_range(-6, 6), rng.randf_range(-6, 6)), "вершины")
			peaks += 1
		else:
			_add(_climb(p, false), "хребты")
			ridges += 1
	var got := 0
	while got < 1500 and tries < 600000:
		tries += 1
		var p := Vector2(rng.randf_range(0, W), rng.randf_range(0, W))
		if absf(sm.continent_land(p)) < 0.01:
			_add(p, "берег")
			got += 1
	# стыки биомов (смесь) и отдельно — стыки с голыми биомами (скала, снег: пороги по крутизне)
	var mixed := 0
	var bare_mixed := 0
	tries = 0
	while (mixed < 2000 or bare_mixed < 2000) and tries < 400000:
		tries += 1
		var p := Vector2(rng.randf_range(0, W), rng.randf_range(0, W))
		if tries % 2 == 0:   # половину ищем в горах — там голые биомы
			p = Vector2(rng.randf_range(28000, 46000), rng.randf_range(28000, 40000))
		var h := sm.height_m(p)
		var w := sm.biome_weights(p, h, sm.slope_deg(p))
		var top := 0.0
		var has_bare := false
		for bi in nb:
			top = maxf(top, w[bi])
			if sm.biomes[bi].bare and w[bi] > 0.02 and w[bi] < 0.98:
				has_bare = true
		if top > 0.95:
			continue
		if has_bare and bare_mixed < 2000:
			_add(p, "скала/снег")
			bare_mixed += 1
		elif not has_bare and mixed < 2000:
			_add(p, "стыки")
			mixed += 1
	# даль: за краем мира и далеко от нуля
	for i in 1500:
		var p := Vector2(rng.randf_range(-1.5 * W, 2.5 * W), rng.randf_range(-1.5 * W, 2.5 * W))
		if p.x >= 0 and p.x <= W and p.y >= 0 and p.y <= W:
			p.x += 2.0 * W
		_add(p, "даль")


## Подъём по склону от p: both — по обеим осям (вершина), иначе только по x (поперёк хребта).
func _climb(p: Vector2, both: bool) -> Vector2:
	var best := p
	var best_h := sm.height_m(p)
	var step := 64.0
	while step >= 1.0:
		var moved := true
		var guard := 0
		while moved and guard < 200:
			moved = false
			guard += 1
			for d: Vector2 in [Vector2(step, 0), Vector2(-step, 0), Vector2(0, step), Vector2(0, -step)]:
				if not both and d.y != 0.0:
					continue
				var h := sm.height_m(best + d)
				if h > best_h:
					best_h = h
					best += d
					moved = true
		step *= 0.5
	return best


# ---------------- процессор ----------------

## Строки процессора по всем точкам (как sample_points); given — высота и крутизна по точкам (для прохода Б).
func _cpu_rows(given: PackedFloat32Array) -> PackedFloat32Array:
	var n := pts.size()
	var cpu := PackedFloat32Array()
	cpu.resize(n * st)
	given.resize(n * 2)
	for i in n:
		var p := pts[i]
		var o := i * st
		var h := sm.height_m(p)
		var slope := sm.slope_deg(p)
		given[i * 2] = h
		given[i * 2 + 1] = slope
		var vals := [sm.continent_m(p), sm.mountains_m(p), sm.hills_m(p), h, sm.temperature(p, h), sm.humidity(p),
				sm.hill_area(p), slope, sm.micro_height(p)]
		for q in vals.size():
			cpu[o + q] = vals[q]
		cpu[o + GpuTerrain.Out.LAND] = sm.continent_land(p)
		_fill_biome(cpu, o, p, h, slope)
	return cpu


## Строка (только биомная часть заполнена) от заданной высоты и крутизны.
func _cpu_biome_row(p: Vector2, h: float, slope: float) -> PackedFloat32Array:
	var row := PackedFloat32Array()
	row.resize(st)
	_fill_biome(row, 0, p, h, slope)
	return row


## Веса, голость, цвета, полог — как было в старой дали (полог: доля Σ вес×cover, высота Σ вес×cover×height,
## цвет — средний по вес×cover).
func _fill_biome(dst: PackedFloat32Array, o: int, p: Vector2, h: float, slope: float) -> void:
	var w := sm.biome_weights(p, h, slope)
	var g := sm.color_from_weights(w)
	var f := sm.far_color_from_weights(w)
	var c_sum := 0.0
	var h_sum := 0.0
	var col := Color(0, 0, 0, 0)
	for bi in nb:
		var bd: BiomeData = sm.biomes[bi]
		dst[o + GpuTerrain.Out.WEIGHTS + bi] = w[bi]
		var wc := w[bi] * bd.canopy_cover
		if wc <= 0.0:
			continue
		c_sum += wc
		h_sum += w[bi] * (bd.canopy_cover * bd.canopy_height)
		col += bd.canopy_color * wc
	if c_sum > 0.0:
		col = Color(col.r / c_sum, col.g / c_sum, col.b / c_sum)
	dst[o + GpuTerrain.Out.BARE] = sm.bare_from_weights(w)
	var rgb := [g.r, g.g, g.b, f.r, f.g, f.b]
	for c in 6:
		dst[o + GpuTerrain.Out.GROUND_R + c] = rgb[c]
	dst[o + GpuTerrain.Out.CANOPY_COVER] = minf(c_sum, 1.0)
	var uf := sm.far_color_from_weights(sm.under_weights(w, p, h, slope))
	dst[o + GpuTerrain.Out.UNDER_R] = uf.r
	dst[o + GpuTerrain.Out.UNDER_G] = uf.g
	dst[o + GpuTerrain.Out.UNDER_B] = uf.b
	dst[o + GpuTerrain.Out.CANOPY_HEIGHT] = h_sum
	dst[o + GpuTerrain.Out.CANOPY_R] = col.r
	dst[o + GpuTerrain.Out.CANOPY_G] = col.g
	dst[o + GpuTerrain.Out.CANOPY_B] = col.b


# ---------------- сравнение ----------------

func _diff(a: PackedFloat32Array, b: PackedFloat32Array, i: int, s: int) -> float:
	return _diff_at(a, i * st, b, i * st, s)


func _diff_row(row: PackedFloat32Array, b: PackedFloat32Array, i: int, s: int) -> float:
	return _diff_at(row, 0, b, i * st, s)


func _diff_at(a: PackedFloat32Array, oa: int, b: PackedFloat32Array, ob: int, s: int) -> float:
	var d := 0.0
	for q: int in STAGES[s][1]:
		if q < 0:
			for bi in nb:
				d = maxf(d, absf(a[oa + GpuTerrain.Out.WEIGHTS + bi] - b[ob + GpuTerrain.Out.WEIGHTS + bi]))
		else:
			d = maxf(d, absf(a[oa + q] - b[ob + q]))
	return d


func _print_point(title: String, i: int, cpu: PackedFloat32Array, gpu: PackedFloat32Array) -> void:
	var o := i * st
	print("%s: (%.1f, %.1f) [%s] высота %.3f/%.3f крутизна %.2f/%.2f темп %.5f/%.5f влаж %.5f/%.5f" % [
			title, pts[i].x, pts[i].y, groups[i], cpu[o + GpuTerrain.Out.HEIGHT], gpu[o + GpuTerrain.Out.HEIGHT],
			cpu[o + GpuTerrain.Out.SLOPE], gpu[o + GpuTerrain.Out.SLOPE], cpu[o + GpuTerrain.Out.TEMPERATURE],
			gpu[o + GpuTerrain.Out.TEMPERATURE], cpu[o + GpuTerrain.Out.HUMIDITY], gpu[o + GpuTerrain.Out.HUMIDITY]])
	var ws := "        веса проц/видео:"
	for bi in nb:
		var c := cpu[o + GpuTerrain.Out.WEIGHTS + bi]
		var g := gpu[o + GpuTerrain.Out.WEIGHTS + bi]
		if c > 0.0 or g > 0.0:
			ws += " %s %.4f/%.4f" % [sm.biomes[bi].name, c, g]
	print(ws)


static func _e(x: float) -> String:
	if x == 0.0:
		return "0"
	var ex := floori(log(x) / log(10.0))
	return "%.2fe%d" % [x / pow(10.0, ex), ex]


# ---------------- карта ----------------

func _save_map(cpu: PackedFloat32Array, gpu: PackedFloat32Array, ratio: PackedFloat32Array,
		status: PackedByteArray) -> void:
	var img := Image.create_empty(MAP_N * 3, MAP_N, false, Image.FORMAT_RGB8)
	for iy in MAP_N:
		for ix in MAP_N:
			var i := iy * MAP_N + ix   # карта — первые MAP_N² точек
			img.set_pixel(ix, iy, _far(cpu, i))
			img.set_pixel(MAP_N + ix, iy, _far(gpu, i))
			var c := Color.BLACK
			if status[i] == 2:
				c = Color.RED
			elif status[i] == 1:
				c = Color.YELLOW
			elif ratio[i] > 0.01:
				var t := clampf(ratio[i], 0.0, 1.0)
				c = Color(0.0, t, 1.0 - t * 0.6) * (0.35 + 0.65 * t)
			img.set_pixel(2 * MAP_N + ix, iy, c)
	DirAccess.make_dir_recursive_absolute(out_dir)
	var path := out_dir.path_join("gpu_terrain_map.png")
	img.save_png(path)
	print("Карта: %s (процессор | видеокарта | разница)" % ProjectSettings.globalize_path(path))


func _far(rows: PackedFloat32Array, i: int) -> Color:
	var o := i * st
	var shade := clampf(0.55 + rows[o + GpuTerrain.Out.HEIGHT] / 2500.0, 0.4, 1.0)
	return Color(rows[o + GpuTerrain.Out.FAR_R], rows[o + GpuTerrain.Out.FAR_G], rows[o + GpuTerrain.Out.FAR_B]) * shade
