extends RefCounted
## Озёра мира (этап 7.3, шаг А): список озёр и карта уровня по сетке прохода воды (64 м). Только в памяти.
## Озеро — связанные (8 соседей) клетки с водой (HydroMap.water > 0) одного уровня, кроме моря. Гладь — ровная плоскость на
## уровне озера, лишнее закрывает рельеф (как у моря); карта нужна, чтобы вода не появлялась в чужих ямах:
## в клетках озера и в кольце RING клеток вокруг (берег между центрами клеток) — уровень озера, иначе NO_LAKE.

const RiverCarve := preload("res://scripts/world/river_carve.gd")
const RiverNet := preload("res://scripts/world/river_net.gd")
const LakeSpread := preload("res://scripts/world/lake_spread.gd")
const LakeNear := preload("res://scripts/world/lake_near.gd")
## «Озера нет» в карте уровня, м.
const NO_LAKE := -10000.0
## Кольцо вокруг клеток озера, клеток.
const RING := 1
## Клетки одного озера — с одним уровнем (каскад озёр рядом — разные озёра), м.
const SAME_M := LakeSpread.SAME_M
## Плитка разлива, м; плиток в стороне квадрата между центрами клеток.
const TILE_M := LakeSpread.TILE_M
const TILES := LakeSpread.TILES
## На сколько пробовать опустить озеро, которое переливается через край, м.
const DROPS : Array[float] = [0.05, 0.1, 0.15, 0.2, 0.3, 0.4, 0.5, 0.6, 0.8, 1.0, 1.3, 1.6, 2.0]
## Сколько опусканий пробовать сразу; квадратов в одной задаче расстояния до воды; потоков на мелкий шум (_micro_task).
const DROPS_AT_ONCE := 5
const NEAR_PART := 256
const MICRO_THREADS := 3
## Река в озере ниже его глади больше чем на столько — она прорезала его край (sink), м; шаг проверки вдоль реки, м.
const CUT_M := 0.25
const CUT_STEP_M := 2.0
## Проверка захватывает и борта русла: озеро доходит до реки краем, м от её воды.
const CUT_BANK_M := 1.5
## Озеро не больше стольких клеток, которое река проходит насквозь ниже его глади, — лужа: река её спускает (drain).
const DRAIN_CELLS := 4
## Озеро не больше стольких клеток, через которое не идёт река, не наполняется (решение владельца 2026-12-24).
const TINY_CELLS := 4

## Разлив, расстояние до воды и мелкий шум — модулем C++ (addons/hydro, lake_native.cpp); без него — скриптами, в разы дольше.
## Ответ одинаков бит в бит: правила менять в обоих местах.
const NATIVE_CLASS := &"LakeSpreadNative"
static var use_native : bool = true

var n : int = 0
var step_m : float = 64.0
## Озёр; по озеру: уровень, м; площадь, км²; наибольшая глубина, м; клеток; разброс уровня по клеткам, м
## (поверхность стока в озере одна — проверка); прямоугольник клеток (x0, y0, x1, y1).
var count : int = 0
var level := PackedFloat32Array()
var area_km2 := PackedFloat32Array()
var max_depth := PackedFloat32Array()
var cells := PackedInt32Array()
var spread := PackedFloat32Array()
var box := PackedInt32Array()
## По клеткам: номер озера (−1 — нет) и уровень глади (с кольцом; NO_LAKE — нет).
var id := PackedInt32Array()
var map := PackedFloat32Array()
## Маски плиток (extend): номер квадрата по возрастанию (y · n + x клетки его верхнего левого центра; у двух озёр в одном
## квадрате — две записи подряд), уровень, маска TILES × TILES (по 8 чисел на запись, бит = плитка) и номер озера;
## ext_flag — по квадрату: есть ли маска.
var ext_key := PackedInt32Array()
var ext_level := PackedFloat32Array()
var ext_mask := PackedInt32Array()
var ext_lake := PackedInt32Array()
var ext_flag := PackedByteArray()
## Озёр опущено (всего; из них до реки, прорезавшей край), наибольшее опускание, м; озёр, которым порог не нашёлся.
var lowered : int = 0
var lower_max : float = 0.0
var sunk : int = 0
var sunk_max : float = 0.0
var open_left : int = 0
## Озёр убрано: лужи, спущенные реками (drain), и озёра, от которых река ничего не оставила (sink); gone — по озеру (пусто — ни одного).
var drained : int = 0
var gone := PackedByteArray()
## Крошечных озёр без реки, которые не наполнены (TINY_CELLS).
var tiny : int = 0
var ext_time : float = 0.0
## Расстояние до воды озёр (finish, LakeNear): номер квадрата по возрастанию (у двух озёр в одном квадрате — две записи
## подряд), озеро и по LakeNear.BYTES байт на запись; near_flag — по квадрату: 1 — есть записи, 2 — залит целиком.
var near_key := PackedInt32Array()
var near_lake := PackedInt32Array()
var near_dist := PackedByteArray()
var near_flag := PackedByteArray()
var near_time : float = 0.0
## Море прохода воды (HydroMap.seed_mask).
var _sea := PackedByteArray()
## Только на время extend и sink (finish): см. _prepare; _slot — где в _ground и _near лежат плитки квадрата (−1 — высот нет);
## _masks — по озеру: квадрат -> маска; _dry — у озера нет ни одной плитки воды.
var _heights := Callable()
var _carve : RiverCarve = null
var _noise : FastNoiseLite = null
var _own := PackedInt32Array()
var _full := PackedByteArray()
var _slot := PackedInt32Array()
var _ground := PackedFloat32Array()   # с мелким шумом
var _micro := PackedFloat32Array()    # сам мелкий шум: врез русла считается от высоты без него
var _near := PackedByteArray()
var _quads : Array[PackedInt32Array] = []
var _masks := []
var _wet := []   # по озеру: квадрат -> плитки воды (LakeSpread.wet_mask)
var _dry := PackedByteArray()
## Клетки озёр по возрастанию (для _fill_map).
var _cells := PackedInt32Array()
## Мелкий шум краевых квадратов, который считается заранее (prepare): квадраты, части ответа, номер группы задач.
var _field : RefCounted = null   # LakeFieldNative — общее поле модуля C++; null — считают скрипты
var _early := PackedInt32Array()
var _early_parts : Array[PackedFloat32Array] = []
var _early_task : int = -1
var build_time : float = 0.0


func build(hm: RefCounted) -> void:
	var t0 := Time.get_ticks_usec()
	n = int(hm.get("n"))
	step_m = float(hm.get("step_m"))
	var water : PackedFloat64Array = hm.get("water")
	var surf : PackedFloat64Array = hm.get("surface")
	var seeds : PackedByteArray = hm.get("seed_mask")
	var acc : PackedFloat64Array = hm.get("accum")
	var nn := n * n
	id.resize(nn)
	id.fill(-1)
	level.clear()
	tiny = 0
	area_km2.clear()
	max_depth.clear()
	cells.clear()
	spread.clear()
	box.clear()
	_cells.clear()
	var stack := PackedInt32Array()
	var cell_km2 := step_m * step_m / 1e6
	for i0 in nn:
		if id[i0] != -1 or water[i0] <= 0.0 or seeds[i0] == 1:
			continue
		var li := level.size()
		var lo := INF
		var hi := -INF
		var dep := 0.0
		var flow := 0.0
		var c := 0
		var own := PackedInt32Array()   # первые клетки озера
		@warning_ignore("integer_division")
		var y0 := i0 / n
		var bx := PackedInt32Array([i0 - y0 * n, y0, i0 - y0 * n, y0])
		id[i0] = li
		stack.clear()
		stack.append(i0)
		while not stack.is_empty():
			var i := stack[stack.size() - 1]
			stack.resize(stack.size() - 1)
			c += 1
			if c <= TINY_CELLS:
				own.append(i)
			flow = maxf(flow, acc[i])
			lo = minf(lo, surf[i])
			hi = maxf(hi, surf[i])
			dep = maxf(dep, water[i])
			@warning_ignore("integer_division")
			var y := i / n
			var x := i - y * n
			bx[0] = mini(bx[0], x)
			bx[1] = mini(bx[1], y)
			bx[2] = maxi(bx[2], x)
			bx[3] = maxi(bx[3], y)
			for yy in range(maxi(y - 1, 0), mini(y + 2, n)):
				for xx in range(maxi(x - 1, 0), mini(x + 2, n)):
					var j := yy * n + xx
					if id[j] == -1 and water[j] > 0.0 and seeds[j] == 0 and absf(surf[j] - surf[i]) < SAME_M:
						id[j] = li
						stack.append(j)
		if c <= TINY_CELLS and flow < RiverNet.MIN_AREA_KM2:
			for i in own:
				id[i] = -2
			tiny += 1
			continue
		level.append(hi)
		spread.append(hi - lo)
		area_km2.append(c * cell_km2)
		max_depth.append(dep)
		cells.append(c)
		box.append_array(bx)
	for i in nn:
		if id[i] == -2:
			id[i] = -1
		elif id[i] >= 0:
			_cells.append(i)
	count = level.size()
	drained = 0
	ext_key.clear()
	ext_level.clear()
	ext_mask.clear()
	ext_lake.clear()
	gone.clear()
	ext_flag.resize(nn)
	ext_flag.fill(0)
	_sea = seeds
	map.resize(nn)
	_fill_map()
	build_time = (Time.get_ticks_usec() - t0) / 1e6


## Гладь по земле. Клетка озера — 64 м, а берег и порог, через который озеро переливается, — в мелком рельефе между
## центрами клеток. Поэтому вода разливается от самого озера плитками TILE_M по 4 соседям:
## в квадратах озера — где земля (с прорезом русел) ниже его уровня; за ними — только в заливы, замкнутые берегом (русло там —
## преграда: в нём вода реки). Если за край вода ушла бы без конца, в море или в озеро ниже, уровень выше настоящего
## порога — озеро опускается целиком и ровно, пока не перестанет (DROPS). Маска плиток — вода и плитка берега вокруг неё.
## heights(sections, k, t0, step) — высоты рельефа по отрезкам (WorldWater._section_heights); carve — RiverCarve или null;
## micro — мелкий шум земли (TerrainSampler.micro_noise): чанк и даль прибавляют его к высоте, без него берег был бы не там.
func extend(heights: Callable, carve: RiverCarve, micro: FastNoiseLite = null) -> void:
	if _own.is_empty():
		prepare(micro)
	var t0 := Time.get_ticks_usec()
	_heights = heights
	_carve = carve
	if _field != null:
		_field.call("setup", n, _own, _full, _cut_at if carve != null else Callable())
	lowered = 0
	lower_max = 0.0
	open_left = 0
	var need := {}
	for q in _early:
		need[q] = true
	_fetch(need)
	var all := PackedInt32Array()
	for li in count:
		if _quads[li].size() > 0:
			all.append(li)
	var leaking := _spread_all(all, level)
	var lv := level.duplicate()
	# опускания пробуются пачками сразу: перелив большого озера считает один поток, а уровней несколько
	for from in range(0, DROPS.size(), DROPS_AT_ONCE):
		var tries : Array[Array] = []
		var runs : Array[RefCounted] = []
		_field_lakes()
		for d : float in DROPS.slice(from, from + DROPS_AT_ONCE):
			var row := {}
			for li in leaking:
				lv[li] = level[li] - d
				var s := _job(li, lv[li])
				s.set("mask_later", true)
				row[li] = s
				runs.append(s)
			tries.append([d, row])
		_run_all(runs)
		for t in tries:
			if leaking.is_empty():
				break
			var jobs : Array[RefCounted] = []
			for li in leaking:
				lv[li] = level[li] - float(t[0])
				jobs.append(t[1][li])
			leaking = _settle(jobs)
	# ни одно опускание не помогло — уровень прежний
	open_left = leaking.size()
	for li in leaking:
		lv[li] = level[li]
	if not leaking.is_empty():
		_spread_all(leaking, lv)
	_set_levels(lv)
	_pack()
	ext_time = (Time.get_ticks_usec() - t0) / 1e6


## Опустить озёра, чей край прорезала река (она идёт сквозь гладь ниже неё больше чем на CUT_M, и это не исток), до уровня
## реки там; озеро, от которого ничего не осталось, убирается. rw — вода рек при нынешних уровнях. true — уровни изменились,
## воду рек надо строить заново.
func sink(rw: RefCounted) -> bool:
	var t0 := Time.get_ticks_usec()
	if _field != null:
		_field.call("forget_cuts")   # русла с прошлого раза перестроены
	var rivers := _rivers_in(rw)   # озеро -> [x, y, уровень реки, …]
	var act := PackedInt32Array(rivers.keys())
	act.sort()
	var lv := level.duplicate()
	var changed := {}
	var tried := {}   # озеро -> сколько раз опущено
	while not act.is_empty():
		var again := PackedInt32Array()
		for li in act:
			var s : PackedFloat32Array = rivers[li]
			var top := NO_LAKE
			for i in range(0, s.size(), 3):
				if s[i + 2] < lv[li] - CUT_M and _covers(li, Vector2(s[i], s[i + 1]), lv[li]):
					top = maxf(top, s[i + 2])
			if top > NO_LAKE:
				# сперва понемногу: вода может остаться за гребнем и до реки не дойти
				var k : int = tried.get(li, 0)
				tried[li] = k + 1
				lv[li] = maxf(level[li] - DROPS[k], top) if k < DROPS.size() else top
				again.append(li)
				changed[li] = true
		act = again
		_spread_all(act, lv)
	for li : int in changed:
		sunk += 1
		sunk_max = maxf(sunk_max, level[li] - lv[li])
	var before := lower_max
	_set_levels(lv)
	lower_max = before
	for li : int in changed:
		if _dry[li] == 1:
			_remove(li)
	if not changed.is_empty():
		_pack()
	ext_time += (Time.get_ticks_usec() - t0) / 1e6
	return not changed.is_empty()


## Конец расчёта: расстояние до воды по готовым озёрам, затем освободить то, что нужно только на время extend и sink.
func finish() -> void:
	_build_near()
	_heights = Callable()
	_carve = null
	_noise = null
	_own.clear()
	_full.clear()
	_slot.clear()
	_ground.clear()
	_micro.clear()
	_near.clear()
	_quads.clear()
	_masks.clear()
	_wet.clear()
	_dry.clear()
	_early.clear()
	_field = null


## До extend, сразу после build: краевые квадраты и мелкий шум в них — фоном, пока строятся реки. После неё — обязательно
## extend (он дождётся).
func prepare(micro: FastNoiseLite) -> void:
	_noise = micro
	_field = ClassDB.instantiate(&"LakeFieldNative") if use_native and ClassDB.class_exists(NATIVE_CLASS) else null
	_prepare()
	_early_start()


## Квадраты между центрами клеток: чьи они (номер озера; −1 — озёр нет; −2 — два озера) и залиты ли целиком; по озеру — его
## краевые квадраты; высоты в них.
func _prepare() -> void:
	var nn := n * n
	_own.resize(nn)
	_own.fill(-1)
	_full.resize(nn)
	_full.fill(0)
	_slot.resize(nn)
	_slot.fill(-1)
	_ground.clear()
	_micro.clear()
	_near.clear()
	_quads.clear()
	_masks.clear()
	_masks.resize(count)
	_wet.clear()
	_wet.resize(count)
	_dry.resize(count)
	_dry.fill(0)
	for li in count:
		_quads.append(PackedInt32Array())
	# квадраты, у которых есть клетка озера: сама клетка — любой из четырёх углов
	var near := PackedByteArray()
	near.resize(nn)
	for i in _cells:
		near[i] = 1
		near[i - 1] = 1
		near[i - n] = 1
		near[i - n - 1] = 1
	_early.clear()
	var q := near.find(1)
	while q >= 0:
		@warning_ignore("integer_division")
		var y := q / n
		var x := q - y * n
		if x >= 1 and y >= 1 and x < n - 2 and y < n - 2:
			var a := id[q]
			var b := id[q + 1]
			var c := id[q + n]
			var d := id[q + n + 1]
			var li := maxi(maxi(a, b), maxi(c, d))
			if a == li and b == li and c == li and d == li:
				_own[q] = li
				_full[q] = 1
				q = near.find(1, q + 1)
				continue
			_early.append(q)
			_own[q] = li
			for o : int in [a, b, c, d]:
				if o >= 0 and o != li:
					_own[q] = -2
			_quads[li].append(q)
			if _own[q] == -2:
				for o : int in {a: 0, b: 0, c: 0, d: 0}:
					if o >= 0 and o != li:
						_quads[o].append(q)
		q = near.find(1, q + 1)


## Новые уровни озёр — в список и карту (с кольцом).
func _set_levels(lv: PackedFloat32Array) -> void:
	var any := false
	for li in count:
		if lv[li] != level[li]:
			any = true
			lowered += 1
			lower_max = maxf(lower_max, level[li] - lv[li])
	level = lv
	if any:
		_fill_map()


## Разлив озёр lakes при уровнях lv — каждое своей задачей; маски — в _masks. Высоты заливов за краем досчитываются пачками,
## пока каждому хватит. Возвращает озёра, чья вода уходит за край.
func _spread_all(lakes: PackedInt32Array, lv: PackedFloat32Array) -> PackedInt32Array:
	var jobs : Array[RefCounted] = []
	_field_lakes()
	for li in lakes:
		var s := _job(li, lv[li])
		jobs.append(s)
	_run_all(jobs)
	return _settle(jobs)


static func _run_all(jobs: Array[RefCounted]) -> void:
	if jobs.is_empty():
		return
	var g := WorkerThreadPool.add_group_task(func(k: int) -> void: jobs[k].call("run"), jobs.size(), -1, true, "озёра: разлив")
	WorkerThreadPool.wait_for_group_task_completion(g)


## Довести разливы, прошедшие первый круг: досчитать высоты, которых не хватило, и записать маски.
func _settle(jobs: Array[RefCounted]) -> PackedInt32Array:
	var act := jobs
	while not act.is_empty():
		var now := act
		var need := {}
		var later : Array[RefCounted] = []
		for s : Variant in now:
			if not s.wait.is_empty() and not s.leak:
				need.merge(s.wait)
				s.wait = {}
				later.append(s)
		if not need.is_empty() and not _fetch(need):
			break
		_run_all(later)
		act = later
	var out := PackedInt32Array()
	var left : Array[RefCounted] = []
	for s : Variant in jobs:
		if s.mask_later and not s.leak and s.wait.is_empty():
			left.append(s)
	if not left.is_empty():
		var g := WorkerThreadPool.add_group_task(func(k: int) -> void: left[k].call("make_mask"), left.size(), -1, true, "озёра: маски")
		WorkerThreadPool.wait_for_group_task_completion(g)
	for s : Variant in jobs:
		if s.leak:
			out.append(s.li)
		_masks[s.li] = s.mask
		_wet[s.li] = s.wet_mask
		_dry[s.li] = 1 if s.is_dry() else 0
	return out


## Врез русла в точке для модуля C++ (LakeFieldNative.cut_at).
func _cut_at(x: float, y: float, h: float) -> Vector2:
	return _carve.cut_at(x, y, h)


## Модулю C++ — нынешние номера и уровни озёр.
func _field_lakes() -> void:
	if _field != null:
		_field.call("set_lakes", id, level)


## Задача разлива озера li при уровне lv: LakeSpreadNative или скрипт LakeSpread.
func _job(li: int, lv: float) -> RefCounted:
	if _field == null:
		return _script_job(li, lv)
	var s : RefCounted = ClassDB.instantiate(NATIVE_CLASS)
	s.call("setup", _field, li, lv, box.slice(li * 4, li * 4 + 4), _quads[li])
	return s


func _script_job(li: int, lv: float) -> LakeSpread:
	var s := LakeSpread.new()
	s.n = n
	s.li = li
	s.lv = lv
	s.id = id
	s.level = level
	s.box = box
	s.own_of = _own
	s.full = _full
	s.quads = _quads[li]
	s.slot = _slot
	s.ground = _ground
	s.micro = _micro
	s.near = _near
	s.carve = _carve
	return s


## Высоты рельефа (с мелким шумом, без прореза русел) и «достают ли русла» по плиткам квадратов need.
func _fetch(need: Dictionary) -> bool:
	var qs := PackedInt32Array()
	for q : int in need:
		if _slot[q] < 0:
			qs.append(q)
	if qs.is_empty():
		return true
	var sec := PackedFloat32Array()
	sec.resize(qs.size() * TILES * 4)
	var o := 0
	for q in qs:
		@warning_ignore("integer_division")
		var y := q / n
		var x := (q % n * TILES + 8.5) * TILE_M
		for r in TILES:
			sec[o] = x
			sec[o + 1] = (y * TILES + 8.5 + r) * TILE_M
			sec[o + 2] = 1.0
			o += 4
	var h : PackedFloat32Array = _heights.call(sec, TILES, 0.0, TILE_M)
	if h.size() < qs.size() * 256:
		return false
	@warning_ignore("integer_division")
	var at := _ground.size() / 256
	var mc := _micro_at(qs)
	if _field != null:
		h = _field.call("sum", h, mc)
	else:
		for i in mc.size():
			h[i] += mc[i]
	_ground.append_array(h)
	_micro.append_array(mc)
	for k in qs.size():
		_slot[qs[k]] = at + k
	var part : Array[PackedByteArray] = []
	part.resize(qs.size())
	if _carve != null:
		var g := WorkerThreadPool.add_group_task(func(k: int) -> void:
			@warning_ignore("integer_division")
			var y := qs[k] / n
			part[k] = _carve.near_grid((qs[k] % n * TILES + 8.5) * TILE_M, (y * TILES + 8.5) * TILE_M, TILES, TILE_M),
				qs.size(), -1, true, "озёра: русла")
		WorkerThreadPool.wait_for_group_task_completion(g)
	for p in part:
		if p.is_empty():
			p = PackedByteArray()
			p.resize(256)
		_near.append_array(p)
	if _field != null:
		_field.call("add", qs, h, mc, _near.slice(at * 256))
	return true


## Мелкий шум земли в плитках квадратов qs, м (у каждой задачи — своя копия шума: общий объект потоки ждали бы).
func _micro_at(qs: PackedInt32Array) -> PackedFloat32Array:
	var out := PackedFloat32Array()
	if _noise == null:
		out.resize(qs.size() * 256)
		return out
	var parts := _early_parts
	if _early_task >= 0 and qs == _early:
		WorkerThreadPool.wait_for_group_task_completion(_early_task)
		_early_task = -1
	else:
		parts = []
		WorkerThreadPool.wait_for_group_task_completion(_micro_task(qs, parts))
	for a in parts:
		out.append_array(a)
	_early_parts = []
	return out


func _early_start() -> void:
	if _noise != null and not _early.is_empty():
		_early_task = _micro_task(_early, _early_parts)


## Группа задач мелкого шума. Не больше MICRO_THREADS сразу: обращение к объекту шума проходит через общий замок движка,
## и двенадцать потоков считают медленнее одного.
func _micro_task(qs: PackedInt32Array, parts: Array[PackedFloat32Array]) -> int:
	var c := ceili(qs.size() / 64.0)
	parts.resize(c)
	if _field != null:   # модуль зовёт шум напрямую, без замка
		return WorkerThreadPool.add_group_task(func(p: int) -> void:
			parts[p] = _field.call("noise_grid", _noise, qs.slice(p * 64, p * 64 + 64), n), c, -1, true, "озёра: мелкий шум")
	return WorkerThreadPool.add_group_task(func(p: int) -> void:
		var noise := _noise.duplicate() as FastNoiseLite
		var a := PackedFloat32Array()
		for k in range(p * 64, mini(p * 64 + 64, qs.size())):
			@warning_ignore("integer_division")
			var y := (qs[k] / n * TILES + 8.5) * TILE_M
			var x := (qs[k] % n * TILES + 8.5) * TILE_M
			for r in TILES:
				for i in TILES:
					a.append(noise.get_noise_2d(x + i * TILE_M, y + r * TILE_M))
		parts[p] = a, c, MICRO_THREADS, true, "озёра: мелкий шум")


## Реки в озёрах ниже их глади: озеро -> точки поперёк русла через CUT_STEP_M [x, y, уровень реки, …]. Истоки (река там на уровне
## озера или спускается от него быстриной) и воронки у них не в счёт.
func _rivers_in(rw: RefCounted) -> Dictionary:
	var pc : PackedFloat32Array = rw.get("piece")
	var kinds : PackedByteArray = rw.get("kind")
	var consts : Dictionary = (rw.get_script() as Script).get_script_constant_map()
	var f : int = consts["F"]
	var slope : float = consts["FUNNEL_SLOPE"]
	var skip : Array[int] = [consts["KIND_OUTLET"], consts["KIND_LAKE_LEVEL"]]
	var m : int = rw.get("count")
	var parts : Array[Dictionary] = []
	parts.resize(m)
	var g := WorkerThreadPool.add_group_task(func(p: int) -> void:
		if kinds[p] in skip:
			return
		var o := p * f
		if not _lake_near(pc, o):
			return
		var a := Vector2(pc[o], pc[o + 1])
		var b := Vector2(pc[o + 2], pc[o + 3])
		var side := (b - a).normalized().orthogonal()
		var c := maxi(1, ceili(a.distance_to(b) / CUT_STEP_M))
		var out := {}
		for i in c + 1:
			var t := float(i) / c
			var hw := lerpf(pc[o + 6], pc[o + 7], t)
			for e : float in [0.0, -0.8 * hw, 0.8 * hw, -hw - CUT_BANK_M, hw + CUT_BANK_M]:
				var q := a.lerp(b, t) + side * e
				var ll := level_at(q)
				if ll <= NO_LAKE or ll < lerpf(pc[o + 4], pc[o + 5], t) + CUT_M:
					continue
				# вода здесь — сама река (смесь кусков), и озеро не сходит к ней воронкой
				var r : PackedFloat32Array = rw.call("water_at", q.x, q.y, 40.0)
				if r.is_empty() or r[1] < -CUT_BANK_M - 0.1 or int(r[5]) in skip or float(rw.call("funnel", r, ll)) < r[0] + CUT_M + slope * maxf(-r[1], 0.0):
					continue
				var li := id_at(q)
				if li >= 0:
					var s : PackedFloat32Array = out.get(li, PackedFloat32Array())
					s.append_array([q.x, q.y, r[0]])
					out[li] = s
		parts[p] = out, m, -1, true, "озёра: реки в них")
	WorkerThreadPool.wait_for_group_task_completion(g)
	var all := {}
	for d in parts:
		for li : int in d:
			var s : PackedFloat32Array = all.get(li, PackedFloat32Array())
			s.append_array(d[li])
			all[li] = s
	return all


## Может ли level_at найти озеро у куска реки с места o (быстрый отбор).
func _lake_near(pc: PackedFloat32Array, o: int) -> bool:
	var r := maxf(pc[o + 6], pc[o + 7]) + CUT_BANK_M
	for y in range(clampi(floori((minf(pc[o + 1], pc[o + 3]) - r) / step_m - 0.5), 0, n - 1),
			clampi(floori((maxf(pc[o + 1], pc[o + 3]) + r) / step_m), 0, n - 1) + 1):
		for x in range(clampi(floori((minf(pc[o], pc[o + 2]) - r) / step_m - 0.5), 0, n - 1),
				clampi(floori((maxf(pc[o], pc[o + 2]) + r) / step_m), 0, n - 1) + 1):
			if ext_flag[y * n + x] == 1 or map[y * n + x] > NO_LAKE:
				return true
	return false


## Есть ли в точке вода озера li при уровне lv: по его нынешней маске (до _pack) и земле с прорезом русла.
func _covers(li: int, p: Vector2, lv: float) -> bool:
	var t := Vector2i(floori(p.x / TILE_M), floori(p.y / TILE_M))
	var q := LakeSpread.tile_quad(t, n)
	if _full[q] == 1:
		return _own[q] == li
	var m : PackedInt32Array = (_masks[li] as Dictionary).get(q, PackedInt32Array())
	var b := ((t.y - 8) & 15) * TILES + ((t.x - 8) & 15)
	return not m.is_empty() and (m[b >> 5] >> (b & 31)) & 1 == 1 and _slot[q] >= 0 and _script_job(li, lv).wet(q, t.x, t.y, true)


## Расстояние до воды: каждое озеро своей задачей, записи — по возрастанию квадрата.
func _build_near() -> void:
	var t0 := Time.get_ticks_usec()
	near_key.clear()
	near_lake.clear()
	near_dist.clear()
	near_flag.resize(n * n)
	near_flag.fill(0)
	var jobs : Array[LakeNear] = []
	var of := PackedInt32Array()
	for li in count:
		if _wet.size() <= li or _wet[li] == null or not id_alive(li):
			continue
		var s := LakeNear.new()
		s.n = n
		s.wet = _wet[li]
		jobs.append(s)
		of.append(li)
	var job_of := {}
	for k in of.size():
		job_of[of[k]] = jobs[k]
	for q in range(n + 1, n * n - n - 1):
		if _full[q] == 0 or not id_alive(_own[q]):
			continue
		near_flag[q] = 2
		# внутри озера квадраты далеко от берега не нужны
		if _full[q - 1] + _full[q + 1] + _full[q - n] + _full[q + n] \
				+ _full[q - n - 1] + _full[q - n + 1] + _full[q + n - 1] + _full[q + n + 1] < 8 and job_of.has(_own[q]):
			(job_of[_own[q]] as LakeNear).full[q] = true
	if not jobs.is_empty():
		# большое озеро — по частям: записи одного озера встанут по возрастанию квадрата всё равно
		var quads : Array[PackedInt32Array] = []
		quads.resize(jobs.size())
		var ga := WorkerThreadPool.add_group_task(func(k: int) -> void: quads[k] = jobs[k].around(), jobs.size(), -1, true, "озёра: берега")
		WorkerThreadPool.wait_for_group_task_completion(ga)
		var whole := jobs
		var of_whole := of
		jobs = []
		of = PackedInt32Array()
		for k in whole.size():
			for at in range(0, quads[k].size(), NEAR_PART):
				var s := LakeNear.new()
				s.n = n
				s.wet = whole[k].wet
				s.full = whole[k].full
				s.flag = near_flag
				s.todo = quads[k].slice(at, at + NEAR_PART)
				jobs.append(s)
				of.append(of_whole[k])
		var g := WorkerThreadPool.add_group_task(func(k: int) -> void:
			var s := jobs[k]
			if _field != null:
				var a : Array = _field.call("near_quads", n, s.wet, s.full, near_flag, s.todo)
				s.key = a[0]
				s.dist = a[1]
			else:
				s.run(), jobs.size(), -1, true, "озёра: расстояние")
		WorkerThreadPool.wait_for_group_task_completion(g)
	var order := PackedInt64Array()   # квадрат, задача, запись задачи
	for k in jobs.size():
		for e in jobs[k].key.size():
			order.append((jobs[k].key[e] << 40) | (k << 20) | e)
	order.sort()
	for o in order:
		var k := (o >> 20) & 0xfffff
		var e := o & 0xfffff
		var q := o >> 40
		near_key.append(q)
		near_lake.append(of[k])
		near_dist.append_array(jobs[k].dist.slice(e * LakeNear.BYTES, (e + 1) * LakeNear.BYTES))
		near_flag[q] |= 1
	near_time = (Time.get_ticks_usec() - t0) / 1e6
	ext_time += near_time


## Озёра рядом с точкой: [уровень, м; расстояние до воды, м (0 — в ней), …] — по паре на озеро; пусто — ближе ~30 м их нет.
func shore_at(p: Vector2) -> PackedFloat32Array:
	var out := PackedFloat32Array()
	var fx := p.x / step_m - 0.5
	var fy := p.y / step_m - 0.5
	var x0 := clampi(floori(fx), 0, n - 1)
	var y0 := clampi(floori(fy), 0, n - 1)
	var q := y0 * n + x0
	if near_flag.is_empty() or near_flag[q] == 0:
		return out
	if near_flag[q] & 2:
		out.append_array([level[id[q]], 0.0])
	if near_flag[q] & 1:
		var tx := clampf((fx - x0) * TILES, 0.0, TILES)
		var ty := clampf((fy - y0) * TILES, 0.0, TILES)
		var ix := mini(int(tx), TILES - 1)
		var iy := mini(int(ty), TILES - 1)
		tx -= ix
		ty -= iy
		var e := near_key.bsearch(q)
		while e < near_key.size() and near_key[e] == q:
			var b := e * LakeNear.BYTES + iy * LakeNear.SIDE + ix
			var d := lerpf(lerpf(near_dist[b], near_dist[b + 1], tx),
					lerpf(near_dist[b + LakeNear.SIDE], near_dist[b + LakeNear.SIDE + 1], tx), ty)
			out.append_array([level[near_lake[e]], d / LakeNear.SCALE])
			e += 1
	return out


## Маски озёр — в списки ext_* по возрастанию номера квадрата.
func _pack() -> void:
	var keys := PackedInt64Array()
	for li in count:
		if _masks[li] != null and id_alive(li):
			for q : int in _masks[li]:
				keys.append(q * count + li)
	keys.sort()
	ext_key.clear()
	ext_level.clear()
	ext_mask.clear()
	ext_lake.clear()
	ext_flag.fill(0)
	for k in keys:
		@warning_ignore("integer_division")
		var q := k / count
		var li := k % count
		ext_key.append(q)
		ext_level.append(level[li])
		ext_lake.append(li)
		ext_mask.append_array(_masks[li][q])
		ext_flag[q] = 1


## Озеро не убрано (drain, sink).
func id_alive(li: int) -> bool:
	return gone.is_empty() or gone[li] == 0


## Номер озера, чью гладь отдаёт level_at в точке; −1 — нет.
func id_at(p: Vector2) -> int:
	var x0 := floori(p.x / step_m - 0.5)
	var y0 := floori(p.y / step_m - 0.5)
	var q := clampi(y0, 0, n - 1) * n + clampi(x0, 0, n - 1)
	if ext_flag[q] == 1:
		var e := _entry(q, p)
		return ext_lake[e] if e >= 0 else -1
	var lv := level_at(p)
	if lv <= NO_LAKE:
		return -1
	for k in 4:
		var c := clampi(y0 + (k >> 1), 0, n - 1) * n + clampi(x0 + (k & 1), 0, n - 1)
		if id[c] >= 0 and map[c] == lv:
			return id[c]
	return -1


## Спустить лужу li (не больше DRAIN_CELLS клеток): убрать её клетки, кольцо и заливы. false — озеро больше, не тронуто.
func drain(li: int) -> bool:
	if li < 0 or cells[li] > DRAIN_CELLS or not id_alive(li):
		return false
	_remove(li)
	for e in ext_key.size():
		if ext_lake[e] == li:
			ext_level[e] = NO_LAKE
	return true


## Убрать озеро li: его номер и уровень остаются в списке, но клеток у него нет.
func _remove(li: int) -> void:
	if gone.is_empty():
		gone.resize(count)
	gone[li] = 1
	drained += 1
	for y in range(box[li * 4 + 1], box[li * 4 + 3] + 1):
		for x in range(box[li * 4], box[li * 4 + 2] + 1):
			if id[y * n + x] == li:
				id[y * n + x] = -1
	_fill_map()


## Карта уровня: клетки озера и кольцо вокруг (не море); у двух озёр рядом — выше.
func _fill_map() -> void:
	map.fill(NO_LAKE)
	for i in _cells:
		var li := id[i]
		if li < 0:
			continue
		var lv := level[li]
		@warning_ignore("integer_division")
		var y := i / n
		var x := i - y * n
		for yy in range(maxi(y - RING, 0), mini(y + RING + 1, n)):
			for xx in range(maxi(x - RING, 0), mini(x + RING + 1, n)):
				var j := yy * n + xx
				if _sea[j] == 1:
					continue
				if (id[j] < 0 or j == i) and lv > map[j]:
					map[j] = lv


## Запись квадрата q (в нём есть маски), чья гладь действует в точке p, — самая высокая; −1 — нет.
func _entry(q: int, p: Vector2) -> int:
	var b := (floori(p.y / TILE_M - 8.0) & 15) * TILES + (floori(p.x / TILE_M - 8.0) & 15)
	var best := -1
	var e := ext_key.bsearch(q)
	while e < ext_key.size() and ext_key[e] == q:
		if (ext_mask[e * 8 + (b >> 5)] >> (b & 31)) & 1 == 1 and (best < 0 or ext_level[e] > ext_level[best]):
			best = e
		e += 1
	return best


## Уровень глади озера в точке (м мира), NO_LAKE — озера нет. В краевых квадратах — по маскам плиток (extend), в залитых
## целиком — уровень озера; два озера — выше. До extend — по центрам клеток: озеро достаёт до центров, соседних с его
## собственными. В клетке моря озера нет.
func level_at(p: Vector2) -> float:
	var fx := p.x / step_m - 0.5
	var fy := p.y / step_m - 0.5
	var x0 := floori(fx)
	var y0 := floori(fy)
	var q := clampi(y0, 0, n - 1) * n + clampi(x0, 0, n - 1)
	if ext_flag[q] == 1:
		var e := _entry(q, p)
		return ext_level[e] if e >= 0 else NO_LAKE
	var x := clampi(floori(p.x / step_m), 0, n - 1)
	var y := clampi(floori(p.y / step_m), 0, n - 1)
	if map[y * n + x] <= NO_LAKE:
		return NO_LAKE
	var tx := fx - x0
	var ty := fy - y0
	var lv := NO_LAKE
	for k in 4:
		var c := clampi(y0 + (k >> 1), 0, n - 1) * n + clampi(x0 + (k & 1), 0, n - 1)
		if id[c] >= 0 and (tx if (k & 1) == 1 else 1.0 - tx) * (ty if (k >> 1) == 1 else 1.0 - ty) > 0.0:
			lv = maxf(lv, map[c])
	return lv


## level_at сразу для многих точек — для рабочих потоков: массивы берутся один раз. Правила те же, менять вместе.
func levels_at(pts: PackedVector2Array) -> PackedFloat32Array:
	var out := PackedFloat32Array()
	out.resize(pts.size())
	for i in pts.size():
		var p := pts[i]
		var fx := p.x / step_m - 0.5
		var fy := p.y / step_m - 0.5
		var x0 := floori(fx)
		var y0 := floori(fy)
		var q := clampi(y0, 0, n - 1) * n + clampi(x0, 0, n - 1)
		var lv := NO_LAKE
		if ext_flag[q] == 1:
			var b := (floori(p.y / TILE_M - 8.0) & 15) * TILES + (floori(p.x / TILE_M - 8.0) & 15)
			var e := ext_key.bsearch(q)
			var best := -1
			while e < ext_key.size() and ext_key[e] == q:
				if (ext_mask[e * 8 + (b >> 5)] >> (b & 31)) & 1 == 1 and (best < 0 or ext_level[e] > ext_level[best]):
					best = e
				e += 1
			if best >= 0:
				lv = ext_level[best]
		elif map[clampi(floori(p.y / step_m), 0, n - 1) * n + clampi(floori(p.x / step_m), 0, n - 1)] > NO_LAKE:
			var tx := fx - x0
			var ty := fy - y0
			for k in 4:
				var c := clampi(y0 + (k >> 1), 0, n - 1) * n + clampi(x0 + (k & 1), 0, n - 1)
				if id[c] >= 0 and (tx if (k & 1) == 1 else 1.0 - tx) * (ty if (k >> 1) == 1 else 1.0 - ty) > 0.0:
					lv = maxf(lv, map[c])
		out[i] = lv
	return out


## Карта для шейдеров (n × n по клеткам step_m, FORMAT_RGF): R — уровень (с кольцом, чтобы при плавной выборке
## не смешивался с NO_LAKE), G — 1 в клетках озера. Гладь рисуется, где плавная G > 0: ближе клетки к центрам
## клеток озера — берег между центрами покрыт, а за центром сухой соседней клетки (там рельеф выше уровня,
## иначе она была бы озером) воды нет, даже если дальше земля снова ниже уровня (обрыв за перевалом).
func image() -> Image:
	var rg := PackedFloat32Array()
	rg.resize(n * n * 2)
	for i in n * n:
		rg[i * 2] = map[i]
		rg[i * 2 + 1] = 1.0 if id[i] >= 0 else 0.0
	return Image.create_from_data(n, n, false, Image.FORMAT_RGF, rg.to_byte_array())


## Доля озера в точке — плавная по центрам клеток (как G карты image() при линейной выборке); > 0 — гладь рисуется.
func share_at(p: Vector2) -> float:
	var fx := p.x / step_m - 0.5
	var fy := p.y / step_m - 0.5
	var x0 := floori(fx)
	var y0 := floori(fy)
	var tx := fx - x0
	var ty := fy - y0
	var s := 0.0
	for k in 4:
		var xx := clampi(x0 + (k & 1), 0, n - 1)
		var yy := clampi(y0 + (k >> 1), 0, n - 1)
		if id[yy * n + xx] >= 0:
			s += (tx if (k & 1) == 1 else 1.0 - tx) * (ty if (k >> 1) == 1 else 1.0 - ty)
	return s


## Для видеокарты одним буфером (uint): [0] n, [1] шаг (биты float), [2] где начинается карта уровня (биты float),
## [3] где начинаются признаки (по байту на клетку, 4 в uint: 1 — клетка озера, 2 — в квадрате есть маски),
## [4] записей масок, [5] где начинаются их квадраты, следом уровни (биты float) и маски по 8; n = 0 — озёр нет.
func gpu_bytes() -> PackedByteArray:
	var head := PackedInt32Array([n if count > 0 else 0, 0, 8, 8 + n * n, ext_key.size(), 8 + n * n + ceili(n * n / 4.0), near_key.size(), 0])
	head[7] = head[5] + ext_key.size() * 2 + ext_mask.size()
	var hb := head.to_byte_array()
	hb.encode_float(4, step_m)
	if count == 0:
		return hb
	var flags := PackedByteArray()
	flags.resize(ceili(n * n / 4.0) * 4)
	for i in n * n:
		flags[i] = (1 if id[i] >= 0 else 0) + ext_flag[i] * 2 + (near_flag[i] * 4 if not near_flag.is_empty() else 0)
	hb.append_array(map.to_byte_array())
	hb.append_array(flags)
	hb.append_array(ext_key.to_byte_array())
	hb.append_array(ext_level.to_byte_array())
	hb.append_array(ext_mask.to_byte_array())
	# расстояние до воды (shore_at): квадраты, уровни их озёр, записи по LakeNear.BYTES
	var near_level := PackedFloat32Array()
	near_level.resize(near_key.size())
	for e in near_key.size():
		near_level[e] = level[near_lake[e]]
	hb.append_array(near_key.to_byte_array())
	hb.append_array(near_level.to_byte_array())
	hb.append_array(near_dist)
	return hb


func memory_bytes() -> int:
	return id.size() * 4 + map.size() * 4 + ext_flag.size() + _sea.size() + ext_key.size() * 44 + count * 4 * 10 \
			+ near_key.size() * 8 + near_dist.size() + near_flag.size()
