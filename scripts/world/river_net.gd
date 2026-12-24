extends RefCounted
## Реки мира (этап 7.0.12, перенос проб 7.0.5–7.0.7 в игру). Считается по готовому проходу воды
## (HydroMap или HydroMapNative) один раз по сиду, только в памяти; вида пока нет.
## Шаг А: сеть рек (клетки с водосбором от MIN_AREA_KM2, кроме моря и озёр), ширина по водосбору,
## поперечные разрезы рельефа через каждую клетку реки, подтяжка к дну долины, сглаживание,
## плавная кривая (Катмулла — Рома) на каждом участке.
## Шаг Б: разрезы в узлах и серединах участков по плавной линии, уровень воды (оба берега выше на FREE_M,
## вниз не растёт, не ниже озера или моря устья), глубина русла, врез под руслом, цепочки, водопады и пороги.
## Узел — клетка сетки воды (река или озеро/море, куда она впадает); участок — от клетки реки к приёмнику.

## Порог водосбора реки, км² (решение владельца 7.0.5: 0,5).
const MIN_AREA_KM2 := 0.5
## Ручей до стольких участков, в который сверху не впадает озеро, — не река (решение владельца 2026-12-24).
const SHORT_EDGES := 5
## Протока озеро — озеро до стольких участков, чьи озёра отличаются по уровню не больше чем на LINK_DROP_M, м, — не река:
## озёра рядом живут отдельно (решение владельца 2026-12-24). Уровни — прохода воды, до опускания озёр (LakeMap.extend).
const LINK_EDGES := 6
const LINK_DROP_M := 2.0
## Ширина: от MIN_WIDTH_M до MAX_WIDTH_M у реки с наибольшим водосбором (по √водосбора).
const MIN_WIDTH_M := 2.0
const MAX_WIDTH_M := 50.0
## Разрез: XS_K точек с шагом XS_STEP м, от −XS_HALF до +XS_HALF.
const XS_HALF := 200.0
const XS_STEP := 2.0
const XS_K := 201
## Дно долины ищется в ±BOTTOM_WIN м; подтягивать, если оно не дальше PULL_MAX м и ниже центра на PULL_MIN_DROP м.
const BOTTOM_WIN := 150.0
const PULL_MAX := 100.0
const PULL_MIN_DROP := 0.5
## Сглаживание: шагов, доля цели (остальное — середина соседей), не дальше SMOOTH_MAX м от центра клетки.
const SMOOTH_ITERS := 16
const SMOOTH_TARGET := 0.35
const SMOOTH_MAX := 110.0
## Кусков кривой на участок (чётное: средняя точка — CURVE_MID). 7.3Е: было 4 — врез знали в 3 точках участка,
## и бугры между ними закрывали воду; теперь врез считается в каждой точке кривой.
const CURVE_PARTS := 8
@warning_ignore("integer_division")
const CURVE_MID := CURVE_PARTS / 2
## Уровень воды: берег (полоса BANK_STRIP м за краем воды) выше воды хотя бы на FREE_M; шагов подбора по
## серединам участков FIT_ITERS (полоса 10 м — решение владельца 2026-12-23; было 60: на склонах река уходила в яму), середина считается плохой, если берег ниже нужного больше чем на FIT_TOL м.
const FREE_M := 1.0
const BANK_STRIP := 10.0
const FIT_ITERS := 6
const FIT_TOL := 0.05
## Глубина русла: BED_DEPTH_M + ширина · BED_DEPTH_K, м.
const BED_DEPTH_M := 1.0
const BED_DEPTH_K := 1.0 / 50.0
## Водопад: подряд не больше FALL_RUN участков с перепадом ≥ FALL_DROP м, всего ≥ FALL_TOTAL м; длиннее — пороги.
const FALL_DROP := 15.0
const FALL_RUN := 3
const FALL_TOTAL := 25.0

var n : int = 0
var step_m : float = 64.0
## Узлы: номер клетки (y · n + x), по возрастанию.
var nodes := PackedInt32Array()
## Номер узла вниз по течению (−1 — озеро, море или край) и главный приток (−1 — исток).
var down := PackedInt32Array()
var up := PackedInt32Array()
## Участки: узел-начало (клетка реки) и узел-конец; по возрастанию номера клетки начала.
var edge_src := PackedInt32Array()
var edge_dst := PackedInt32Array()
## Истоки из озёр: узел без притоков → клетка озера, которое в него вытекает (с наибольшим водосбором).
var lake_cell := {}
## Центр клетки, цель (дно долины), точка плавной линии по узлам, м.
var cx := PackedFloat64Array()
var cy := PackedFloat64Array()
var tx := PackedFloat64Array()
var ty := PackedFloat64Array()
var px := PackedFloat64Array()
var py := PackedFloat64Array()
## Водосбор, км², и ширина, м, по узлам.
var area := PackedFloat64Array()
var width := PackedFloat64Array()
## Наибольший водосбор суши, км² (у него ширина MAX_WIDTH_M).
var area_max : float = 0.0
## Кривая: на участок CURVE_PARTS + 1 точек (x, y), участок e — с (e · (CURVE_PARTS + 1)) · 2.
var curve := PackedFloat64Array()
## Сколько узлов подтянуто к дну долины.
var pulled : int = 0
## Шаг Б, по узлам: уровень воды, глубина русла, врез под руслом в центре узла (рельеф − дно, ≥ 0), м.
var level := PackedFloat64Array()
var depth := PackedFloat64Array()
var carve := PackedFloat64Array()
## Врез в точках кривой (рельеф − дно, ≥ 0), м: CURVE_PARTS + 1 на участок, как curve_frac (для прореза в рельефе, 7.2).
var carve_pt := PackedFloat64Array()
## Уровень воды озера или моря, куда впадает цепочка узла (ниже него уровень не опускается).
var floor_level := PackedFloat64Array()
## Устья в озёрах, опущенных до настоящего берега (sink_mouths): узел → уровень озера, м.
var mouth_level := {}
## Прежний уровень (поверхность стока клетки), м — для сравнения.
var surface0 := PackedFloat64Array()
## По участкам: доля длины кривой в её точках (CURVE_PARTS + 1 на участок, от 0 до 1) — уровень вдоль участка
## по настоящей длине; цепочка (участок продолжает цепочку главного притока) — номер её верхнего участка.
var curve_frac := PackedFloat64Array()
var edge_chain := PackedInt32Array()
## Водопады и пороги: участок посередине, сколько участков подряд, перепад всего, м.
var falls := PackedInt32Array()
var falls_run := PackedInt32Array()
var falls_drop := PackedFloat64Array()
var rapids := PackedInt32Array()
var rapids_run := PackedInt32Array()
var rapids_drop := PackedFloat64Array()
## Вид участка (этап 7.3 А, для воды шага Г): 0 — обычный, KIND_RAPIDS — в ряду порогов, KIND_FALLS — в водопаде.
const KIND_RAPIDS := 1
const KIND_FALLS := 2
var edge_kind := PackedByteArray()
## Сколько середин всё ещё с низким берегом после каждого шага подбора.
var fit_bad := PackedInt32Array()
## Разрезы шага Б (сначала в узлах-началах участков, затем в серединах) и их высоты (до правки водой).
var bed_sections := PackedFloat32Array()
var bed_heights := PackedFloat32Array()
## Высоты разрезов шага А (для сверки с пробой): XS_K на участок, и сами разрезы (центр, направление).
var xs_heights := PackedFloat32Array()
var xs_sections := PackedFloat32Array()
## Время частей, с.
var times : Dictionary = {}


## hm — проход воды; section_heights(sections, k, t0, step) -> PackedFloat32Array — высоты разрезов
## (видеокарта или процессор, см. GpuTerrain.height_sections).
func build(hm: RefCounted, section_heights: Callable) -> void:
	var t0 := Time.get_ticks_usec()
	n = int(hm.get("n"))
	step_m = float(hm.get("step_m"))
	_graph(hm)
	times["сеть"] = (Time.get_ticks_usec() - t0) / 1e6
	t0 = Time.get_ticks_usec()
	_make_sections()
	xs_heights = section_heights.call(xs_sections, XS_K, -XS_HALF, XS_STEP)
	times["разрезы"] = (Time.get_ticks_usec() - t0) / 1e6
	t0 = Time.get_ticks_usec()
	_pull()
	_smooth()
	_curve()
	times["линии"] = (Time.get_ticks_usec() - t0) / 1e6
	t0 = Time.get_ticks_usec()
	_make_bed_sections()
	bed_heights = section_heights.call(bed_sections, XS_K, -XS_HALF, XS_STEP)
	times["разрезы русла"] = (Time.get_ticks_usec() - t0) / 1e6
	t0 = Time.get_ticks_usec()
	_level(hm, section_heights)
	times["уровень"] = (Time.get_ticks_usec() - t0) / 1e6
	t0 = Time.get_ticks_usec()
	_chains()
	_falls()
	times["цепочки"] = (Time.get_ticks_usec() - t0) / 1e6


func edge_count() -> int:
	return edge_src.size()


## Клетки рек, узлы, участки, главный приток, ширина.
func _graph(hm: RefCounted) -> void:
	var acc : PackedFloat64Array = hm.get("accum")
	var rec : PackedInt32Array = hm.get("receiver")
	var water : PackedFloat64Array = hm.get("water")
	var sea : PackedByteArray = hm.get("seed_mask")
	var nn := n * n
	area_max = 0.0
	var riv := PackedInt32Array()
	for i in nn:
		if sea[i] == 0:
			var a := acc[i]
			if a > area_max:
				area_max = a
			if a >= MIN_AREA_KM2 and water[i] <= 0.0 and rec[i] >= 0:
				riv.append(i)
	riv = _without_short(riv, acc, rec, water, hm.get("surface"), sea)
	# узлы: клетки рек и их приёмники, по возрастанию номера клетки
	var all := riv.duplicate()
	for c in riv:
		all.append(rec[c])
	all.sort()
	var ix := PackedInt32Array()
	ix.resize(nn)
	ix.fill(-1)
	nodes.clear()
	var last := -1
	for c in all:
		if c != last:
			ix[c] = nodes.size()
			nodes.append(c)
			last = c
	var m := nodes.size()
	down.resize(m)
	down.fill(-1)
	up.resize(m)
	up.fill(-1)
	edge_src.resize(riv.size())
	edge_dst.resize(riv.size())
	# главный приток — с наибольшим водосбором; при равных — с большим номером клетки
	var best := PackedFloat64Array()
	best.resize(m)
	best.fill(-1.0)
	for e in riv.size():
		var c := riv[e]
		var s := ix[c]
		var d := ix[rec[c]]
		edge_src[e] = s
		edge_dst[e] = d
		down[s] = d
		if acc[c] >= best[d]:
			best[d] = acc[c]
			up[d] = s
	lake_cell.clear()
	for i in nn:
		if water[i] > 0.0 and acc[i] >= MIN_AREA_KM2 and rec[i] >= 0:
			var k := ix[rec[i]]
			if k >= 0 and down[k] >= 0 and up[k] < 0 and (not lake_cell.has(k) or acc[i] > acc[int(lake_cell[k])]):
				lake_cell[k] = i
	cx.resize(m)
	cy.resize(m)
	area.resize(m)
	width.resize(m)
	for k in m:
		var c := nodes[k]
		@warning_ignore("integer_division")
		var y := c / n
		cx[k] = (c - y * n + 0.5) * step_m
		cy[k] = (y + 0.5) * step_m
		area[k] = acc[c]
		width[k] = maxf(MIN_WIDTH_M, MAX_WIDTH_M * sqrt(acc[c] / area_max))


## Клетки рек без коротких ручьёв (SHORT_EDGES) и без проток между озёрами почти одного уровня (LINK_EDGES, LINK_DROP_M):
## река — всё дерево клеток до общего устья. Остальные протоки из озёр остаются.
func _without_short(riv: PackedInt32Array, acc: PackedFloat64Array, rec: PackedInt32Array, water: PackedFloat64Array,
		surf: PackedFloat64Array, sea: PackedByteArray) -> PackedInt32Array:
	var is_riv := PackedByteArray()
	is_riv.resize(n * n)
	for c in riv:
		is_riv[c] = 1
	var root := PackedInt32Array()
	root.resize(riv.size())
	var size := {}   # клетка у устья → участков в реке
	for i in riv.size():
		var c := riv[i]
		while is_riv[rec[c]] == 1:
			c = rec[c]
		root[i] = c
		size[c] = int(size.get(c, 0)) + 1
	var from_lake := {}   # клетка у устья → уровень самого высокого озера, вытекающего в реку, м
	for i in n * n:
		if water[i] > 0.0 and acc[i] >= MIN_AREA_KM2 and rec[i] >= 0 and is_riv[rec[i]] == 1:
			var c := rec[i]
			while is_riv[rec[c]] == 1:
				c = rec[c]
			from_lake[c] = maxf(float(from_lake.get(c, -INF)), surf[i])
	var out := PackedInt32Array()
	for i in riv.size():
		var c := root[i]
		var edges := int(size[c])
		if not from_lake.has(c):
			if edges > SHORT_EDGES:
				out.append(riv[i])
			continue
		var mouth := rec[c]
		var link := edges <= LINK_EDGES and water[mouth] > 0.0 and sea[mouth] == 0 \
				and float(from_lake[c]) - surf[mouth] <= LINK_DROP_M
		if not link:
			out.append(riv[i])
	return out


## Разрез через каждую клетку реки поперёк направления «главный приток → приёмник» (как 7.0.6).
func _make_sections() -> void:
	var ne := edge_src.size()
	xs_sections.resize(ne * 4)
	for e in ne:
		var s := edge_src[e]
		var d := edge_dst[e]
		var u := up[s] if up[s] >= 0 else s
		var vx := cx[d] - cx[u]
		var vy := cy[d] - cy[u]
		var l := sqrt(vx * vx + vy * vy) + 1e-9
		vx /= l
		vy /= l
		xs_sections[e * 4] = cx[s]
		xs_sections[e * 4 + 1] = cy[s]
		xs_sections[e * 4 + 2] = -vy
		xs_sections[e * 4 + 3] = vx


## Цель узла — дно разреза, если оно близко и заметно ниже центра; иначе центр клетки.
func _pull() -> void:
	tx = cx.duplicate()
	ty = cy.duplicate()
	pulled = 0
	@warning_ignore("integer_division")
	var mid := XS_K / 2
	var j0 := mid - int(BOTTOM_WIN / XS_STEP)
	var j1 := mid + int(BOTTOM_WIN / XS_STEP)
	for e in edge_src.size():
		var b := e * XS_K
		var jm := j0
		var hm := xs_heights[b + j0]
		for j in range(j0 + 1, j1 + 1):
			if xs_heights[b + j] < hm:
				hm = xs_heights[b + j]
				jm = j
		var off := -XS_HALF + jm * XS_STEP
		if absf(off) <= PULL_MAX and float(xs_heights[b + mid]) - float(hm) >= PULL_MIN_DROP:
			var s := edge_src[e]
			tx[s] = cx[s] + off * xs_sections[e * 4 + 2]
			ty[s] = cy[s] + off * xs_sections[e * 4 + 3]
			pulled += 1


## Узел тянется к цели и к середине соседей (главный приток и приёмник); исток — на цели; устье на месте.
func _smooth() -> void:
	var m := nodes.size()
	px = tx.duplicate()
	py = ty.duplicate()
	var nx := PackedFloat64Array()
	var ny := PackedFloat64Array()
	nx.resize(m)
	ny.resize(m)
	for _it in SMOOTH_ITERS:
		for k in m:
			var x := px[k]
			var y := py[k]
			if down[k] >= 0:
				if up[k] >= 0:
					var a := 1.0 - SMOOTH_TARGET
					x = SMOOTH_TARGET * tx[k] + a * (0.5 * (px[up[k]] + px[down[k]]))
					y = SMOOTH_TARGET * ty[k] + a * (0.5 * (py[up[k]] + py[down[k]]))
				else:
					x = tx[k]
					y = ty[k]
			var dx := x - cx[k]
			var dy := y - cy[k]
			var l := sqrt(dx * dx + dy * dy)
			if l > SMOOTH_MAX:
				x = cx[k] + dx * (SMOOTH_MAX / l)
				y = cy[k] + dy * (SMOOTH_MAX / l)
			nx[k] = x
			ny[k] = y
		var tmp := px
		px = nx
		nx = tmp
		tmp = py
		py = ny
		ny = tmp


## Катмулл — Ром на участке: p0 — главный приток начала (нет — отражение), p3 — приёмник конца (нет — отражение).
func _curve() -> void:
	var ne := edge_src.size()
	var per := CURVE_PARTS + 1
	curve.resize(ne * per * 2)
	for e in ne:
		var s := edge_src[e]
		var d := edge_dst[e]
		var x1 := px[s]
		var y1 := py[s]
		var x2 := px[d]
		var y2 := py[d]
		var x0 := px[up[s]] if up[s] >= 0 else 2.0 * x1 - x2
		var y0 := py[up[s]] if up[s] >= 0 else 2.0 * y1 - y2
		var x3 := px[down[d]] if down[d] >= 0 else 2.0 * x2 - x1
		var y3 := py[down[d]] if down[d] >= 0 else 2.0 * y2 - y1
		for q in per:
			var u := float(q) / CURVE_PARTS
			var o := (e * per + q) * 2
			curve[o] = _cr(x0, x1, x2, x3, u)
			curve[o + 1] = _cr(y0, y1, y2, y3, u)


static func _cr(p0: float, p1: float, p2: float, p3: float, u: float) -> float:
	return 0.5 * ((2.0 * p1) + (-p0 + p2) * u + (2.0 * p0 - 5.0 * p1 + 4.0 * p2 - p3) * u * u
			+ (-p0 + 3.0 * p1 - 3.0 * p2 + p3) * u * u * u)


## Контрольные точки кривой участка: x0, y0, x1, y1, x2, y2, x3, y3.
func _ctrl(e: int) -> PackedFloat64Array:
	var s := edge_src[e]
	var d := edge_dst[e]
	var x1 := px[s]
	var y1 := py[s]
	var x2 := px[d]
	var y2 := py[d]
	return PackedFloat64Array([
		px[up[s]] if up[s] >= 0 else 2.0 * x1 - x2, py[up[s]] if up[s] >= 0 else 2.0 * y1 - y2,
		x1, y1, x2, y2,
		px[down[d]] if down[d] >= 0 else 2.0 * x2 - x1, py[down[d]] if down[d] >= 0 else 2.0 * y2 - y1])


static func _crd(p0: float, p1: float, p2: float, p3: float, u: float) -> float:
	return 0.5 * ((-p0 + p2) + 2.0 * (2.0 * p0 - 5.0 * p1 + 4.0 * p2 - p3) * u
			+ 3.0 * (-p0 + 3.0 * p1 - 3.0 * p2 + p3) * u * u)


## Разрезы по плавной линии: в узле-начале каждого участка (поперёк «главный приток → приёмник»)
## и в середине кривой участка (поперёк кривой). Доли длины кривой — заодно.
func _make_bed_sections() -> void:
	var ne := edge_src.size()
	var per := CURVE_PARTS + 1
	bed_sections.resize(ne * 8)
	curve_frac.resize(ne * per)
	for e in ne:
		var s := edge_src[e]
		var a := down[s] if down[s] >= 0 else s
		var b := up[s] if up[s] >= 0 else s
		_put_section(e, px[s], py[s], px[a] - px[b], py[a] - py[b])
		var c := _ctrl(e)
		_put_section(ne + e, _cr(c[0], c[2], c[4], c[6], 0.5), _cr(c[1], c[3], c[5], c[7], 0.5),
				_crd(c[0], c[2], c[4], c[6], 0.5), _crd(c[1], c[3], c[5], c[7], 0.5))
		var total := 0.0
		var lens := PackedFloat64Array([0.0])
		for q in CURVE_PARTS:
			var o := (e * per + q) * 2
			var dx := curve[o + 2] - curve[o]
			var dy := curve[o + 3] - curve[o + 1]
			total += sqrt(dx * dx + dy * dy) + 1e-6
			lens.append(total)
		for q in per:
			curve_frac[e * per + q] = lens[q] / total


func _put_section(i: int, x: float, y: float, tx_: float, ty_: float) -> void:
	var l := sqrt(tx_ * tx_ + ty_ * ty_) + 1e-9
	bed_sections[i * 4] = x
	bed_sections[i * 4 + 1] = y
	bed_sections[i * 4 + 2] = -ty_ / l
	bed_sections[i * 4 + 3] = tx_ / l


## Высота точки j разреза i с водой: в озере — не ниже уровня озера, в море — не ниже моря.
func _wet(i: int, j: int, surf: PackedFloat64Array, water: PackedFloat64Array, h: PackedFloat64Array,
		sea: float) -> float:
	var t := -XS_HALF + j * XS_STEP
	var cxi := clampi(int(floor((float(bed_sections[i * 4]) + t * float(bed_sections[i * 4 + 2])) / step_m)), 0, n - 1)
	var cyi := clampi(int(floor((float(bed_sections[i * 4 + 1]) + t * float(bed_sections[i * 4 + 3])) / step_m)), 0, n - 1)
	var ci := cyi * n + cxi
	var v := float(bed_heights[i * XS_K + j])
	if water[ci] > 0.0:
		v = maxf(v, surf[ci])
	if h[ci] <= sea:
		v = maxf(v, sea)
	return v


## Самый низкий берег разреза i (с водой): полосы [w/2, w/2 + BANK_STRIP] м по обе стороны от середины.
## Считаются только точки полос.
func _bank(i: int, w: float, surf: PackedFloat64Array, water: PackedFloat64Array, h: PackedFloat64Array,
		sea: float) -> float:
	var half := w * 0.5
	@warning_ignore("integer_division")
	var mid := XS_K / 2
	var ja := ceili(half / XS_STEP)
	var jb := floori((half + BANK_STRIP) / XS_STEP)
	var x0 := float(bed_sections[i * 4])
	var y0 := float(bed_sections[i * 4 + 1])
	var dx := float(bed_sections[i * 4 + 2])
	var dy := float(bed_sections[i * 4 + 3])
	var base := i * XS_K
	var lo := INF
	for side: int in [-1, 1]:
		for q in range(ja, mini(jb, mid) + 1):
			var j := mid + side * q
			var t := -XS_HALF + j * XS_STEP
			var ci := clampi(int(floor((y0 + t * dy) / step_m)), 0, n - 1) * n \
					+ clampi(int(floor((x0 + t * dx) / step_m)), 0, n - 1)
			var v := float(bed_heights[base + j])
			if water[ci] > 0.0 and surf[ci] > v:
				v = surf[ci]
			if h[ci] <= sea and sea > v:
				v = sea
			if v < lo:
				lo = v
	return lo


## Узлы сверху вниз: каждый узел раньше своего приёмника.
func _topo() -> PackedInt32Array:
	var m := nodes.size()
	var indeg := PackedInt32Array()
	indeg.resize(m)
	for k in m:
		if down[k] >= 0:
			indeg[down[k]] += 1
	var order := PackedInt32Array()
	for k in m:
		if indeg[k] == 0:
			order.append(k)
	var i := 0
	while i < order.size():
		var d := down[order[i]]
		i += 1
		if d >= 0:
			indeg[d] -= 1
			if indeg[d] == 0:
				order.append(d)
	return order


## Уровень вниз не растёт (минимум по всем выше), не ниже уровня устья.
func _settle(z: PackedFloat64Array, order: PackedInt32Array) -> void:
	for k in order:
		var d := down[k]
		if d >= 0 and z[k] < z[d]:
			z[d] = z[k]
	for k in nodes.size():
		z[k] = maxf(z[k], floor_level[k])


func _level(hm: RefCounted, section_heights: Callable) -> void:
	var surf : PackedFloat64Array = hm.get("surface")
	var water : PackedFloat64Array = hm.get("water")
	var h : PackedFloat64Array = hm.get("h")
	var sea := float(hm.get("sea_level"))
	var m := nodes.size()
	var ne := edge_src.size()
	var per := CURVE_PARTS + 1
	var order := _topo()
	surface0.resize(m)
	depth.resize(m)
	for k in m:
		surface0[k] = surf[nodes[k]]
		depth[k] = BED_DEPTH_M + width[k] * BED_DEPTH_K
	floor_level.resize(m)
	for i in range(m - 1, -1, -1):
		var k := order[i]
		floor_level[k] = surface0[k] if down[k] < 0 else floor_level[down[k]]
	# берега: в узлах-началах участков и в серединах; центр узла — для вреза
	var bank_node := PackedFloat64Array()
	var bank_mid := PackedFloat64Array()
	var center := PackedFloat64Array()
	bank_node.resize(ne)
	bank_mid.resize(ne)
	center.resize(ne)
	@warning_ignore("integer_division")
	var mid_j := XS_K / 2
	for e in ne:
		bank_node[e] = _bank(e, width[edge_src[e]], surf, water, h, sea)
		center[e] = _wet(e, mid_j, surf, water, h, sea)
		var fm := curve_frac[e * per + CURVE_MID]
		var wm := width[edge_src[e]] * (1.0 - fm) + width[edge_dst[e]] * fm
		bank_mid[e] = _bank(ne + e, wm, surf, water, h, sea)
	var cap := PackedFloat64Array()
	cap.resize(m)
	cap.fill(INF)
	for e in ne:
		cap[edge_src[e]] = bank_node[e] - FREE_M
	level = surface0.duplicate()
	for k in m:
		level[k] = minf(level[k], cap[k])
	_settle(level, order)
	fit_bad.clear()
	for _it in FIT_ITERS:
		var bad := 0
		var cap2 := cap.duplicate()
		for e in ne:
			var s := edge_src[e]
			var d := edge_dst[e]
			var fm := curve_frac[e * per + CURVE_MID]
			var lk := level[s] * (1.0 - fm) + level[d] * fm - bank_mid[e] + FREE_M
			if lk > FIT_TOL:
				bad += 1
				cap2[s] = minf(cap2[s], level[s] - lk)
				if down[d] >= 0:
					cap2[d] = minf(cap2[d], level[d] - lk)
		fit_bad.append(bad)
		if bad == 0:
			break
		cap = cap2
		for k in m:
			level[k] = minf(level[k], cap[k])
		_settle(level, order)
	# врез под руслом в центре узла; у озера/моря — наибольший из впадающих
	carve.resize(m)
	carve.fill(0.0)
	for e in ne:
		var s := edge_src[e]
		carve[s] = maxf(0.0, center[e] - (level[s] - depth[s]))
	for e in ne:
		var d := edge_dst[e]
		if down[d] < 0:
			carve[d] = maxf(carve[d], carve[edge_src[e]])
	_carve_points(surf, water, h, sea, section_heights)


## Врез в точках кривой участка: на концах — врез узлов, внутри — по высоте земли в самой точке (с водой).
func _carve_points(surf: PackedFloat64Array, water: PackedFloat64Array, h: PackedFloat64Array, sea: float,
		section_heights: Callable) -> void:
	var ne := edge_src.size()
	var per := CURVE_PARTS + 1
	var inner := CURVE_PARTS - 1
	var at := PackedFloat32Array()   # «разрезы» из одной точки
	at.resize(ne * inner * 4)
	for e in ne:
		for q in range(1, CURVE_PARTS):
			var o := (e * per + q) * 2
			var i := (e * inner + q - 1) * 4
			at[i] = curve[o]
			at[i + 1] = curve[o + 1]
	var land : PackedFloat32Array = section_heights.call(at, 1, 0.0, 0.0)
	carve_pt.resize(ne * per)
	for e in ne:
		var s := edge_src[e]
		var d := edge_dst[e]
		carve_pt[e * per] = carve[s]
		carve_pt[e * per + CURVE_PARTS] = carve[d]
		for q in range(1, CURVE_PARTS):
			var o := (e * per + q) * 2
			var ci := clampi(floori(curve[o + 1] / step_m), 0, n - 1) * n + clampi(floori(curve[o] / step_m), 0, n - 1)
			var v := float(land[e * inner + q - 1])
			if water[ci] > 0.0:
				v = maxf(v, surf[ci])
			if h[ci] <= sea:
				v = maxf(v, sea)
			var f := curve_frac[e * per + q]
			var w := width[s] * (1.0 - f) + width[d] * f
			var z := level[s] * (1.0 - f) + level[d] * f
			carve_pt[e * per + q] = maxf(0.0, v - (z - (BED_DEPTH_M + w * BED_DEPTH_K)))


## Цепочки: участок продолжает цепочку участка главного притока; номер цепочки — её верхний участок.
func _chains() -> void:
	var ne := edge_src.size()
	var edge_of := PackedInt32Array()
	edge_of.resize(nodes.size())
	edge_of.fill(-1)
	for e in ne:
		edge_of[edge_src[e]] = e
	edge_chain.resize(ne)
	for e in ne:
		var c := e
		while up[edge_src[c]] >= 0 and edge_of[up[edge_src[c]]] >= 0:
			c = edge_of[up[edge_src[c]]]
		edge_chain[e] = c


## Водопады и пороги по новому уровню (правило 7.0.5): крутой участок — перепад уровня ≥ FALL_DROP;
## ряд крутых подряд вниз по течению начинается там, где главный приток не крутой.
func _falls() -> void:
	var ne := edge_src.size()
	var edge_of := PackedInt32Array()
	edge_of.resize(nodes.size())
	edge_of.fill(-1)
	for e in ne:
		edge_of[edge_src[e]] = e
	var steep := PackedByteArray()
	steep.resize(ne)
	for e in ne:
		if level[edge_src[e]] - level[edge_dst[e]] >= FALL_DROP:
			steep[e] = 1
	falls.clear()
	falls_run.clear()
	falls_drop.clear()
	rapids.clear()
	rapids_run.clear()
	rapids_drop.clear()
	edge_kind.resize(ne)
	edge_kind.fill(0)
	for e in ne:
		if steep[e] == 0:
			continue
		var u := up[edge_src[e]]
		if u >= 0 and edge_of[u] >= 0 and steep[edge_of[u]] == 1:
			continue
		var run := PackedInt32Array()
		var j := e
		while j >= 0 and steep[j] == 1:
			run.append(j)
			j = edge_of[edge_dst[j]]
		var tot := 0.0
		for r in run:
			tot += level[edge_src[r]] - level[edge_dst[r]]
		@warning_ignore("integer_division")
		var mid := run[run.size() / 2]
		if run.size() <= FALL_RUN and tot >= FALL_TOTAL:
			falls.append(mid)
			falls_run.append(run.size())
			falls_drop.append(tot)
			for r in run:
				edge_kind[r] = KIND_FALLS
		elif run.size() > FALL_RUN:
			rapids.append(mid)
			rapids_run.append(run.size())
			rapids_drop.append(tot)
			for r in run:
				edge_kind[r] = KIND_RAPIDS


## Озёра опущены (LakeMap.extend, sink): нижний уровень цепочек, впадающих в них, — новый уровень озера. false — ничего не изменилось.
func sink_mouths(lake_id: PackedInt32Array, lake_level: PackedFloat32Array) -> bool:
	var any := false
	var order := _topo()
	for i in range(order.size() - 1, -1, -1):
		var k := order[i]
		if down[k] >= 0:
			floor_level[k] = floor_level[down[k]]
			continue
		var li := lake_id[nodes[k]]
		if li >= 0 and lake_level[li] < floor_level[k] - 0.001:
			floor_level[k] = lake_level[li]
			mouth_level[k] = floor_level[k]
			any = true
	return any
