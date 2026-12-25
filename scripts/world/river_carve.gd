extends RefCounted
## Прорез русел в рельефе (этап 7.2, шаг А): по готовым рекам (river_net.gd) — куски плавной линии
## и сетка поиска; cut_grid / cut_at говорят, на сколько опустить землю в точке. Только в памяти.
## Правило 7.0.7: дно = уровень воды − (1 + W/50), борта 1:2; врез не глубже нужного в центре и сходит
## бортом (иначе на склонах круче 1:2 срезается гора); врез точки — от ближайшего места каждой цепочки
## (главный приток продолжает цепочку), по цепочкам — наибольший.
## Кусок — часть кривой участка между соседними точками (RiverNet.CURVE_PARTS на участок); на его концах:
## дно, полуширина, врез в центре (RiverNet.carve_pt, у водопадов + _missing). Читается из нескольких потоков сразу (только чтение).

const RiverNet := preload("res://scripts/world/river_net.gd")
const RiverCascade := preload("res://scripts/world/river_cascade.gd")
## Сторона клетки сетки поиска, м.
const CELL_M := 128.0
## Борт 1:2 — на 1 м вверх 2 м вбок.
const BANK_K := 0.5
## Полей на кусок: x0, y0, x1, y1, дно0, дно1, полуширина0, полуширина1, врез0, врез1.
const F := 10
## Чисел на цепочку в смеси (_blend).
const A := 5
## Дно русла — серая галька (шаг Г): цвет (sRGB) и ширина перехода от края дна внутрь, м
## (по «внутри русла»: 0 у края — цвет биома, BED_BLEND_M и дальше — только галька).
const BED_COLOR := Color(0.52, 0.51, 0.49)
const BED_BLEND_M := 0.5
## Дно под водой рек и озёр (В14, wet_mix): галька у берега, темнее с глубиной. От BED_WET_FROM_M глубины галька
## проступает (чуть выше кромки воды), за BED_WET_BLEND_M закрывает цвет биома; темнеет от BED_DARK_FROM_M до
## BED_DARK_TO_M, там цвет · BED_DARK_K. Юбка глади (−SKIRT_M, fresh_water_mesh.gd) гальки не получает.
## Галька по глубине — только в озере (доля озера): у реки она уже есть по «внутри русла» (bed_mix), а по глубине
## на крутом берегу край шёл бы зубцами по клеткам.
const BED_WET_FROM_M := -0.04
const BED_WET_BLEND_M := 0.1
const BED_DARK_FROM_M := 0.3
const BED_DARK_TO_M := 2.5
const BED_DARK_K := 0.45
## Смесь кусков цепочки у изгибов и слияний (этап 7.3 А, см. _blend), м.
const BLEND_M := 6.0

## Кусков (с врезом > 0 хотя бы на одном конце; куски без вреза ничего не режут и не хранятся).
var count : int = 0
var piece := PackedFloat32Array()
## Цепочка куска (номер её верхнего участка в RiverNet).
var chain := PackedInt32Array()
## Ступени водопадов (этап 7.3Е, шаг 6) и каскад куска (0 — нет).
var cascade : RiverCascade = null
var casc := PackedInt32Array()
## Сетка поиска: grid_n × grid_n клеток по CELL_M; в клетке — куски, чья цепочка может резать в ней.
## Кусок ставится в клетки своего прямоугольника, расширенного на досягаемость цепочки (наибольшая
## по её кускам: полуширина + врез / BANK_K) — так ближайший кусок цепочки всегда среди найденных.
var grid_n : int = 0
var cell_start := PackedInt32Array()
var cell_items := PackedInt32Array()
## Устья, не дошедшие до воды озера или моря (берега озёр — по клеткам 64 м): русло продлено прямым
## куском до ближайшей воды в веере ±TAIL_FAN_DEG от течения (шаг 1 м, до TAIL_MAX_M), с заходом в воду
## на TAIL_INTO_M; дно — уровень устья − глубина (у опущенного озера сходит к его уровню − глубина), полуширина — как в устье, врез — до дна по всему куску.
const TAIL_MAX_M := 300
const TAIL_FAN_DEG := 60
const TAIL_FAN_STEP_DEG := 10
const TAIL_INTO_M := 2.0
## Сколько устьев продлено; по каждому (для воды рек, этап 7.3 А) — TAIL_F чисел: участок, x1, y1, x2, y2
## (начало — устье, конец — в воде).
var tails : int = 0
const TAIL_F := 5
const MISS_SIDE := 3
var tail_data := PackedFloat64Array()
## Истоки из озёр, начавшиеся на суше (исток — по клеткам 64 м, берег — по земле): русло продлено вверх прямой до ближайшей воды
## своего озера в веере ±HEAD_FAN_DEG от «против течения», не дальше HEAD_MAX_M и не глубже HEAD_CUT_M (иначе — ущелье),
## кусками по ~HEAD_STEP_M. Вода сходит от уровня озера к уровню истока ровно, но не выше берегов; дно под ней — на FILL глубины.
## Круче HEAD_SLOPE (озеро совсем рядом) вода до истока стоит на уровне озера, а спускается быстриной уже в реке (RiverWater._outlets).
## Озеро ниже истока больше чем на HEAD_UP_M — не тянется: вода текла бы вверх.
const HEAD_MAX_M := 160
const HEAD_FAN_DEG := 90
const HEAD_STEP_M := 8.0
const HEAD_CUT_M := 16.0
const HEAD_UP_M := 0.1
const HEAD_SLOPE := 0.3
## Русло доводится до такой глубины озера, м: на мели у берега воды не видно, и река начиналась бы тупиком (нет такой рядом — до любой воды).
const HEAD_WET_M := 0.3
## Берег выше воды продления хотя бы на столько, м.
const HEAD_FREE_M := 0.1
## Сколько истоков продлено; по кускам, вниз по течению, — HEAD_F чисел: участок, x0, y0, x1, y1, уровень воды 0, 1,
## путь от берега озера до начала куска, м (−1 — кусок в самом озере), падение всего продления, м.
var heads : int = 0
const HEAD_F := 9
var head_data := PackedFloat64Array()
## Наибольший врез в центре, м; время сборки, с.
var max_cut : float = 0.0
var build_time : float = 0.0
## Заготовка повторной сборки (build, finish): номер объекта рек, их куски без устьев и истоков, досягаемости цепочек;
## по участку — высоты у истока.
var _base_net : int = 0
var _base_piece := PackedFloat32Array()
var _base_chain := PackedInt32Array()
var _base_casc := PackedInt32Array()
var _base_reach := {}
var _heights : Array = []
## Потоков на высоты рельефа: они идут через общий замок движка, и двенадцать считают медленнее одного.
const HEIGHT_THREADS := 3
const HEAD_ROW := F + HEAD_F + 1


## height(Vector2) -> float — высота рельефа без прореза (TerrainSampler.height_m), для продления устьев;
## пустая — устья не продлеваются. lakes — LakeMap после extend, для продления истоков; null — не продлеваются.
func build(rn: RiverNet, world_size: float, height: Callable = Callable(), lakes: RefCounted = null) -> void:
	var t0 := Time.get_ticks_usec()
	var ne := rn.edge_count()
	var per := RiverNet.CURVE_PARTS + 1
	cascade = RiverCascade.new()
	cascade.build(rn, height)
	# сами русла от уровня озёр не зависят: при повторной сборке по тем же рекам меняются только устья и истоки
	var again := _base_net == rn.get_instance_id()
	if not again:
		piece.clear()
		chain.clear()
		casc.clear()
		_base_reach = {}
		_heights.clear()
		_heights.resize(ne)
	var reach_of := _base_reach   # цепочка → досягаемость, м
	var add := {} if again else _missing(rn, height)
	for e in 0 if again else ne:
		var s := rn.edge_src[e]
		var d := rn.edge_dst[e]
		var ch := rn.edge_chain[e]
		for q in RiverNet.CURVE_PARTS:
			var f0 := rn.curve_frac[e * per + q]
			var f1 := rn.curve_frac[e * per + q + 1]
			var c0 := rn.carve_pt[e * per + q] + float(add.get(e * per + q, 0.0))
			var c1 := rn.carve_pt[e * per + q + 1] + float(add.get(e * per + q + 1, 0.0))
			if c0 <= 0.0 and c1 <= 0.0 and cascade.of_edge[e] == 0:
				continue
			var o := (e * per + q) * 2
			var w0 := rn.width[s] * (1.0 - f0) + rn.width[d] * f0
			var w1 := rn.width[s] * (1.0 - f1) + rn.width[d] * f1
			var z0 := rn.level[s] * (1.0 - f0) + rn.level[d] * f0
			var z1 := rn.level[s] * (1.0 - f1) + rn.level[d] * f1
			piece.append_array([rn.curve[o], rn.curve[o + 1], rn.curve[o + 2], rn.curve[o + 3],
					z0 - (RiverNet.BED_DEPTH_M + w0 * RiverNet.BED_DEPTH_K),
					z1 - (RiverNet.BED_DEPTH_M + w1 * RiverNet.BED_DEPTH_K),
					w0 * 0.5, w1 * 0.5, c0, c1])
			chain.append(ch)
			casc.append(cascade.of_edge[e])
			var r := maxf(w0, w1) * 0.5 + maxf(c0, c1) / BANK_K
			if cascade.of_edge[e] > 0:
				r += (cascade.step_max[cascade.of_edge[e] - 1] + RiverCascade.BOWL_M) / RiverCascade.WALL_K + RiverCascade.WIDEN_M
			reach_of[ch] = maxf(float(reach_of.get(ch, 0.0)), r)
			max_cut = maxf(max_cut, maxf(c0, c1))
	if again:
		piece = _base_piece.duplicate()
		chain = _base_chain.duplicate()
		casc = _base_casc.duplicate()
	else:
		_base_net = rn.get_instance_id()
		_base_piece = piece.duplicate()
		_base_chain = chain.duplicate()
		_base_casc = casc.duplicate()
	reach_of = _base_reach.duplicate()
	tails = 0
	tail_data.clear()
	if height.is_valid():
		for e in ne:
			_tail(rn, e, height, reach_of)
	heads = 0
	head_data.clear()
	if height.is_valid() and lakes != null:
		var from := PackedInt32Array()
		for e in ne:
			if rn.lake_cell.has(rn.edge_src[e]):
				from.append(e)
				if _heights[e] == null:
					_heights[e] = {}
		var got : Array[PackedFloat64Array] = []
		got.resize(from.size())
		if not from.is_empty():
			var g := WorkerThreadPool.add_group_task(func(i: int) -> void: got[i] = _head(rn, from[i], height, lakes, _heights[from[i]]),
					from.size(), HEIGHT_THREADS, true, "русла: истоки")
			WorkerThreadPool.wait_for_group_task_completion(g)
		for i in from.size():
			_put_head(rn, from[i], got[i], reach_of)
	count = chain.size()
	_group_by_chain()
	# сетка поиска: подсчёт, затем раскладка
	grid_n = ceili(world_size / CELL_M)
	cell_start.resize(grid_n * grid_n + 1)
	cell_start.fill(0)
	var boxes := PackedInt32Array()
	boxes.resize(count * 4)
	for p in count:
		var o := p * F
		var r := float(reach_of[chain[p]])
		boxes[p * 4] = clampi(floori((minf(piece[o], piece[o + 2]) - r) / CELL_M), 0, grid_n - 1)
		boxes[p * 4 + 1] = clampi(floori((minf(piece[o + 1], piece[o + 3]) - r) / CELL_M), 0, grid_n - 1)
		boxes[p * 4 + 2] = clampi(floori((maxf(piece[o], piece[o + 2]) + r) / CELL_M), 0, grid_n - 1)
		boxes[p * 4 + 3] = clampi(floori((maxf(piece[o + 1], piece[o + 3]) + r) / CELL_M), 0, grid_n - 1)
		for gy in range(boxes[p * 4 + 1], boxes[p * 4 + 3] + 1):
			for gx in range(boxes[p * 4], boxes[p * 4 + 2] + 1):
				cell_start[gy * grid_n + gx + 1] += 1
	for i in grid_n * grid_n:
		cell_start[i + 1] += cell_start[i]
	cell_items.resize(cell_start[grid_n * grid_n])
	var fill := cell_start.duplicate()
	for p in count:
		for gy in range(boxes[p * 4 + 1], boxes[p * 4 + 3] + 1):
			for gx in range(boxes[p * 4], boxes[p * 4 + 2] + 1):
				var g := gy * grid_n + gx
				cell_items[fill[g]] = p
				fill[g] += 1
	build_time = (Time.get_ticks_usec() - t0) / 1e6


## Повторных сборок больше не будет — освободить заготовки.
func finish() -> void:
	_base_net = 0
	_base_piece = PackedFloat32Array()
	_base_chain = PackedInt32Array()
	_base_casc = PackedInt32Array()
	_base_reach = {}
	_heights.clear()


## Водопады: врез в центре известен только в точках кривой (carve_pt), а бугор крутого склона между ними остался бы
## недорезан, и вода ступени ушла бы под землю; на косогоре так же остался бы сухим край широкой чаши. Рельеф меряется
## через метр вдоль реки и по всей ширине дна (MISS_SIDE точек в каждую сторону от оси); ответ — сколько врезу не хватает, м:
## точка кривой (участок · (CURVE_PARTS + 1) + номер) → наибольшая нехватка в кусках по обе стороны от неё.
func _missing(rn: RiverNet, height: Callable) -> Dictionary:
	var out := {}
	if not height.is_valid():
		return out
	var per := RiverNet.CURVE_PARTS + 1
	var into := {}   # (узел, каскад) → участок каскада, который в нём кончается / начинается
	var from := {}
	for e in rn.edge_count():
		if cascade.of_edge[e] > 0:
			into[Vector2i(rn.edge_dst[e], cascade.of_edge[e])] = e
			from[Vector2i(rn.edge_src[e], cascade.of_edge[e])] = e
	var falls := PackedInt32Array()
	for e in rn.edge_count():
		if cascade.of_edge[e] > 0:
			falls.append(e)
	if falls.is_empty():
		return out
	var all : Array[PackedFloat64Array] = []
	all.resize(falls.size())
	var g := WorkerThreadPool.add_group_task(func(i: int) -> void: all[i] = _miss_edge(rn, falls[i], height),
			falls.size(), HEIGHT_THREADS, true, "русла: водопады")
	WorkerThreadPool.wait_for_group_task_completion(g)
	for i in falls.size():
		var e := falls[i]
		var got := all[i]
		var s := rn.edge_src[e]
		var d := rn.edge_dst[e]
		for q in RiverNet.CURVE_PARTS:
			var j := e * per + q
			var miss := got[q]
			# конец участка — та же точка, что начало следующего участка каскада
			var ends := PackedInt32Array([j, j + 1])
			if q == 0 and into.has(Vector2i(s, cascade.of_edge[e])):
				ends.append(int(into[Vector2i(s, cascade.of_edge[e])]) * per + RiverNet.CURVE_PARTS)
			if q == RiverNet.CURVE_PARTS - 1 and from.has(Vector2i(d, cascade.of_edge[e])):
				ends.append(int(from[Vector2i(d, cascade.of_edge[e])]) * per)
			for k in ends:
				out[k] = maxf(float(out.get(k, 0.0)), miss)
	return out


## Нехватка вреза по кускам участка e (см. _missing), м.
static func _miss_edge(rn: RiverNet, e: int, height: Callable) -> PackedFloat64Array:
	var out := PackedFloat64Array()
	var per := RiverNet.CURVE_PARTS + 1
	var s := rn.edge_src[e]
	var d := rn.edge_dst[e]
	for q in RiverNet.CURVE_PARTS:
		var j := e * per + q
		var a := Vector2(rn.curve[j * 2], rn.curve[j * 2 + 1])
		var b := Vector2(rn.curve[j * 2 + 2], rn.curve[j * 2 + 3])
		var n := maxi(1, ceili(a.distance_to(b)))
		var side := (b - a).normalized().orthogonal()
		var miss := 0.0
		for k in n + 1:
			var t := float(k) / n
			var f := lerpf(rn.curve_frac[j], rn.curve_frac[j + 1], t)
			var bed := lerpf(rn.level[s], rn.level[d], f) \
					- (RiverNet.BED_DEPTH_M + lerpf(rn.width[s], rn.width[d], f) * RiverNet.BED_DEPTH_K)
			var h := -INF
			for i in range(-MISS_SIDE, MISS_SIDE + 1):
				h = maxf(h, float(height.call(a.lerp(b, t) + side * lerpf(rn.width[s], rn.width[d], f) * 0.5 * i / MISS_SIDE)))
			miss = maxf(miss, h - bed - lerpf(rn.carve_pt[j], rn.carve_pt[j + 1], t))
		out.append(miss)
	return out


## Продление устья участка e до воды (см. TAIL_MAX_M), если устье на суше.
func _tail(rn: RiverNet, e: int, height: Callable, reach_of: Dictionary) -> void:
	var d := rn.edge_dst[e]
	if rn.down[d] >= 0:
		return
	var per := RiverNet.CURVE_PARTS + 1
	var o := (e * per + RiverNet.CURVE_PARTS) * 2
	var p1 := Vector2(rn.curve[o], rn.curve[o + 1])
	var lv := rn.level[d]
	# озеро опущено — тянуть до воды при его новом уровне
	var top : float = rn.mouth_level.get(d, lv)
	if float(height.call(p1)) < top:
		return
	var p0 := Vector2(rn.curve[o - 2], rn.curve[o - 1])
	var dir := (p1 - p0).normalized() if p1 != p0 else Vector2.RIGHT
	var best := TAIL_MAX_M + 1
	var best_v := dir
	for a in range(-TAIL_FAN_DEG, TAIL_FAN_DEG + 1, TAIL_FAN_STEP_DEG):
		var v := dir.rotated(deg_to_rad(a))
		for t in range(1, mini(best, TAIL_MAX_M + 1)):
			if float(height.call(p1 + v * float(t))) < top:
				best = t
				best_v = v
				break
	if best > TAIL_MAX_M:
		return
	var w := rn.width[d]
	var bed := lv - (RiverNet.BED_DEPTH_M + w * RiverNet.BED_DEPTH_K)
	var bed2 := bed - maxf(lv - top, 0.0)
	var len_m := float(best) + TAIL_INTO_M
	var p2 := p1 + best_v * len_m
	var c := 0.0
	for t in range(0, ceili(len_m) + 1):
		var at := minf(float(t), len_m)
		c = maxf(c, float(height.call(p1 + best_v * at)) - lerpf(bed, bed2, at / len_m))
	if c <= 0.0:
		return
	piece.append_array([p1.x, p1.y, p2.x, p2.y, bed, bed2, w * 0.5, w * 0.5, c, c])
	var ch := rn.edge_chain[e]
	chain.append(ch)
	casc.append(0)
	reach_of[ch] = maxf(float(reach_of.get(ch, 0.0)), w * 0.5 + c / BANK_K)
	max_cut = maxf(max_cut, c)
	tails += 1
	tail_data.append_array([e, p1.x, p1.y, p2.x, p2.y])


## Продление истока участка e вверх до воды его озера (см. HEAD_MAX_M), если исток на суше: по HEAD_ROW чисел на кусок —
## как в piece, как в head_data, врез; пусто — не продлевается. seen — уже посчитанные высоты у этого истока. Из рабочих потоков.
func _head(rn: RiverNet, e: int, ground: Callable, lakes: RefCounted, seen: Dictionary) -> PackedFloat64Array:
	var none := PackedFloat64Array()
	var height := func(p: Vector2) -> float:
		var v : Variant = seen.get(p)
		if v == null:
			v = ground.call(p)
			seen[p] = v
		return v
	var s := rn.edge_src[e]
	var ids : PackedInt32Array = lakes.get("id")
	var li := ids[int(rn.lake_cell[s])]
	if li < 0:
		return none
	var top : float = (lakes.get("level") as PackedFloat32Array)[li]
	var per := RiverNet.CURVE_PARTS + 1
	# исток уже в воде или первый участок сам проходит через это озеро
	for q in per:
		var o := (e * per + q) * 2
		var c := Vector2(rn.curve[o], rn.curve[o + 1])
		if int(lakes.call("id_at", c)) == li and float(height.call(c)) < top - HEAD_WET_M:
			return none
	var w := rn.width[s]
	var dep := RiverNet.BED_DEPTH_M + w * RiverNet.BED_DEPTH_K
	var under := RiverCascade.FILL * dep
	var own := maxf(rn.level[s] - dep + under, rn.floor_level[s])
	if top < own - HEAD_UP_M:
		return none
	var p := Vector2(rn.curve[e * per * 2], rn.curve[e * per * 2 + 1])
	var next := Vector2(rn.curve[e * per * 2 + 2], rn.curve[e * per * 2 + 3])
	var back := (p - next).normalized() if p != next else Vector2.RIGHT
	var best := HEAD_MAX_M + 1
	var v := back
	for wet : float in [HEAD_WET_M, 0.0]:
		for a in range(-HEAD_FAN_DEG, HEAD_FAN_DEG + 1, TAIL_FAN_STEP_DEG):
			var u := back.rotated(deg_to_rad(a))
			for t in range(2, best, 2):
				var c := p + u * float(t)
				if int(lakes.call("id_at", c)) == li and float(height.call(c)) < top - wet:
					best = t
					v = u
					break
		if best <= HEAD_MAX_M:
			break
	if best > HEAD_MAX_M:
		return none
	var deep := best
	# от истока до самой воды, дальше — мель на уровне озера
	for t in best:
		var c := p + v * float(t)
		if int(lakes.call("id_at", c)) == li and float(height.call(c)) < top:
			best = t
			break
	# земля через метр от истока вверх: ось и самый низкий из берегов у края глади
	var side := v.orthogonal() * (w * 0.5 + under / BANK_K)
	var axis := PackedFloat64Array()
	var bank := PackedFloat64Array()
	for t in best + 1:
		var c := p + v * float(t)
		axis.append(float(height.call(c)))
		bank.append(minf(float(height.call(c + side)), float(height.call(c - side))) - HEAD_FREE_M)
	var parts := maxi(1, roundi(best / HEAD_STEP_M)) if best > 0 else 0
	var end := top if top - own > HEAD_SLOPE * best else own
	var at := PackedInt32Array()
	var lv := PackedFloat64Array()   # от берега (0) к истоку (parts)
	for i in parts + 1:
		var f := float(i) / maxi(parts, 1)
		var t := roundi(best * (1.0 - f))
		var z := lerpf(top, end, f)
		if i > 0 and i < parts and end == own:
			for j in range(maxi(t - int(HEAD_STEP_M * 0.5), 0), mini(t + int(HEAD_STEP_M * 0.5), best) + 1):
				z = minf(z, bank[j])
			z = maxf(minf(z, lv[i - 1]), minf(own, top))
		at.append(t)
		lv.append(z)
	var cut := PackedFloat64Array()
	for i in parts:
		var c := 0.0
		for t in range(at[i + 1], at[i] + 1):
			c = maxf(c, axis[t] - lerpf(lv[i + 1], lv[i], float(t - at[i + 1]) / maxi(at[i] - at[i + 1], 1)) + under)
		if c > HEAD_CUT_M:
			return none
		cut.append(c)
	var rows := PackedFloat64Array()
	var into := p + v * (deep + TAIL_INTO_M)
	var shoal := 0.0   # врез по мели
	for t in range(best, deep + 1):
		shoal = maxf(shoal, float(height.call(p + v * float(t))) - top + under)
	var shore := p + v * float(best)
	for i in range(-1, parts):
		var a := into if i < 0 else p + v * float(at[i])
		var b := shore if i < 0 else p + v * float(at[i + 1])
		var z0 := top if i < 0 else lv[i]
		var z1 := top if i < 0 else lv[i + 1]
		var c := shoal if i < 0 else cut[i]
		# у истока дно — как у самой реки
		var bed1 := rn.level[s] - dep if i == parts - 1 else z1 - under
		rows.append_array([a.x, a.y, b.x, b.y, z0 - under, bed1, w * 0.5, w * 0.5, c, c,
				e, a.x, a.y, b.x, b.y, z0, z1, -1.0 if i < 0 else float(best - at[i]), top - end, c])
	return rows


## Куски продлённого истока (_head) — в общий список.
func _put_head(rn: RiverNet, e: int, rows: PackedFloat64Array, reach_of: Dictionary) -> void:
	if rows.is_empty():
		return
	var ch := rn.edge_chain[e]
	for o in range(0, rows.size(), HEAD_ROW):
		piece.append_array(PackedFloat32Array(Array(rows.slice(o, o + F))))
		chain.append(ch)
		casc.append(0)
		var c := rows[o + F + HEAD_F]
		reach_of[ch] = maxf(float(reach_of.get(ch, 0.0)), rows[o + 6] + c / BANK_K)
		max_cut = maxf(max_cut, c)
		head_data.append_array(rows.slice(o + F, o + F + HEAD_F))
	heads += 1


## Куски одной цепочки — подряд (порядок цепочек — по первому появлению): тогда в каждой клетке сетки
## поиска куски тоже идут группами по цепочкам — видеокарта ищет ближайший кусок цепочки за один проход.
func _group_by_chain() -> void:
	var order := {}   # цепочка → номера кусков
	for p in count:
		var ch := chain[p]
		if not order.has(ch):
			order[ch] = []
		(order[ch] as Array).append(p)
	var np := PackedFloat32Array()
	np.resize(piece.size())
	var nc := PackedInt32Array()
	nc.resize(count)
	var ns := PackedInt32Array()
	ns.resize(count)
	var k := 0
	for ch: int in order:
		for p: int in order[ch]:
			for f in F:
				np[k * F + f] = piece[p * F + f]
			nc[k] = ch
			ns[k] = casc[p]
			k += 1
	piece = np
	chain = nc
	casc = ns


## Всё для видеокарты одним буфером (uint): [0] кусков, [1] grid_n, [2..5] — где начинаются cell_start,
## cell_items, piece (биты float), цепочка | каскад << 16; [6] — таблица ступеней; затем сами массивы. Пусто (count 0) — 8 нулей.
func gpu_bytes() -> PackedByteArray:
	const HEAD := 8
	var head := PackedInt32Array()
	head.resize(HEAD)
	if count == 0:
		return head.to_byte_array()
	head[0] = count
	head[1] = grid_n
	head[2] = HEAD
	head[3] = head[2] + cell_start.size()
	head[4] = head[3] + cell_items.size()
	head[5] = head[4] + piece.size()
	head[6] = head[5] + count
	var cc := PackedInt32Array()
	cc.resize(count)
	for p in count:
		cc[p] = chain[p] | (casc[p] << 16)
	var out := head.to_byte_array()
	out.append_array(cell_start.to_byte_array())
	out.append_array(cell_items.to_byte_array())
	out.append_array(piece.to_byte_array())
	out.append_array(cc.to_byte_array())
	out.append_array(cascade.table.to_byte_array())
	return out


## Цвет земли с галькой дна: inside — «внутри русла», м (cut_at().y, cut_grid).
static func bed_mix(c: Color, inside: float) -> Color:
	if inside <= 0.0:
		return c
	return c.lerp(BED_COLOR, minf(inside / BED_BLEND_M, 1.0))


## Цвет дна под водой: depth — глубина в точке, м (меньше BED_WET_FROM_M — суша, цвет прежний), lake — доля
## озера 0…1. После bed_mix.
static func wet_mix(c: Color, depth: float, lake: float) -> Color:
	if depth <= BED_WET_FROM_M:
		return c
	var dark := lerpf(1.0, BED_DARK_K, smoothstep(BED_DARK_FROM_M, BED_DARK_TO_M, depth))
	var b := c.lerp(BED_COLOR, minf((depth - BED_WET_FROM_M) / BED_WET_BLEND_M, 1.0) * lake)
	return Color(b.r * dark, b.g * dark, b.b * dark)


## Байт в памяти (массивы данных).
func memory_bytes() -> int:
	return piece.size() * 4 + chain.size() * 8 + cell_start.size() * 4 + cell_items.size() * 4


## Куски, которые могут резать в прямоугольнике [x0, x1] × [y0, y1], м (без повторов).
func pieces_in_rect(x0: float, y0: float, x1: float, y1: float) -> PackedInt32Array:
	var out := PackedInt32Array()
	if count == 0:
		return out
	var ga := clampi(floori(x0 / CELL_M), 0, grid_n - 1)
	var gb := clampi(floori(x1 / CELL_M), 0, grid_n - 1)
	var ha := clampi(floori(y0 / CELL_M), 0, grid_n - 1)
	var hb := clampi(floori(y1 / CELL_M), 0, grid_n - 1)
	if ga == gb and ha == hb:
		var g := ha * grid_n + ga
		return cell_items.slice(cell_start[g], cell_start[g + 1])
	var seen := {}
	for gy in range(ha, hb + 1):
		for gx in range(ga, gb + 1):
			var g := gy * grid_n + gx
			for i in range(cell_start[g], cell_start[g + 1]):
				var p := cell_items[i]
				if not seen.has(p):
					seen[p] = true
					out.append(p)
	return out


## Врез для сетки side × side точек с шагом step от (ox, oy), м; heights — высоты рельефа там же
## (номер точки iy · side + ix). Ответ — 3 · side² чисел: врезы, затем «внутри русла» (как у cut_at), затем скала у водопада (rock_at).
## Пустой массив — в этом квадрате ничего не режется.
func cut_grid(ox: float, oy: float, side: int, step: float, heights: PackedFloat32Array) -> PackedFloat32Array:
	var span := (side - 1) * step
	var cand := pieces_in_rect(ox, oy, ox + span, oy + span)
	var out := PackedFloat32Array()
	if cand.is_empty():
		return out
	var cand_chain := PackedInt32Array()
	var k := _local_chains(cand, cand_chain)
	var dc := PackedFloat64Array()
	var tc := PackedFloat64Array()
	dc.resize(cand.size())
	tc.resize(cand.size())
	var dmin := PackedFloat64Array()
	dmin.resize(k)
	var acc := PackedFloat64Array()
	acc.resize(k * A)
	var nn := side * side
	out.resize(nn * 3)
	var any := false
	for iy in side:
		var y := oy + iy * step
		for ix in side:
			var x := ox + ix * step
			_blend(x, y, cand, cand_chain, dc, tc, dmin, acc)
			var c := _cut_from(heights[iy * side + ix], dmin, acc)
			out[iy * side + ix] = c.x
			out[nn + iy * side + ix] = c.y
			out[nn * 2 + iy * side + ix] = c.z
			if c.x > 0.0:
				any = true
	if not any:
		out.clear()
	return out


## Где на сетке side × side точек с шагом step от (ox, oy), м, врез вообще возможен: 1 — прямоугольник куска, расширенный
## на досягаемость его цепочки (как в сетке поиска). Пусто — нигде. Дешёвый отсев перед cut_at.
func near_grid(ox: float, oy: float, side: int, step: float) -> PackedByteArray:
	var out := PackedByteArray()
	var span := (side - 1) * step
	var cand := pieces_in_rect(ox, oy, ox + span, oy + span)
	if cand.is_empty():
		return out
	var reach := {}
	for p in cand:
		var o := p * F
		var r := maxf(piece[o + 6], piece[o + 7]) + maxf(piece[o + 8], piece[o + 9]) / BANK_K
		if casc[p] > 0:
			r += (cascade.step_max[casc[p] - 1] + RiverCascade.BOWL_M) / RiverCascade.WALL_K + RiverCascade.WIDEN_M
		reach[chain[p]] = maxf(float(reach.get(chain[p], 0.0)), r)
	out.resize(side * side)
	for p in cand:
		var o := p * F
		var r : float = reach[chain[p]] + 0.01
		var x0 := maxi(ceili((minf(piece[o], piece[o + 2]) - r - ox) / step), 0)
		var x1 := mini(floori((maxf(piece[o], piece[o + 2]) + r - ox) / step), side - 1)
		var y0 := maxi(ceili((minf(piece[o + 1], piece[o + 3]) - r - oy) / step), 0)
		var y1 := mini(floori((maxf(piece[o + 1], piece[o + 3]) + r - oy) / step), side - 1)
		for y in range(y0, y1 + 1):
			for x in range(x0, x1 + 1):
				out[y * side + x] = 1
	return out


## Врез и русло в одной точке (x, y) при высоте рельефа h: Vector2(врез, м; насколько точка внутри
## русла, м — полуширина − расстояние до линии, > 0 — в русле; -INF — рек рядом нет).
func cut_at(x: float, y: float, h: float) -> Vector2:
	var c := _cut_point(x, y, h)
	return Vector2(c.x, c.y)


## Скала у водопада-каскада в точке, 0…1 (RiverCascade.rock).
func rock_at(x: float, y: float, h: float) -> float:
	return _cut_point(x, y, h).z


func _cut_point(x: float, y: float, h: float) -> Vector3:
	var cand := pieces_in_rect(x, y, x, y)
	if cand.is_empty():
		return Vector3(0.0, -INF, 0.0)
	var cand_chain := PackedInt32Array()
	var k := _local_chains(cand, cand_chain)
	var dc := PackedFloat64Array()
	var tc := PackedFloat64Array()
	dc.resize(cand.size())
	tc.resize(cand.size())
	var dmin := PackedFloat64Array()
	dmin.resize(k)
	var acc := PackedFloat64Array()
	acc.resize(k * A)
	_blend(x, y, cand, cand_chain, dc, tc, dmin, acc)
	return _cut_from(h, dmin, acc)


## Цепочки кандидатов — местные номера 0..k-1 (в cand_chain); ответ — k.
func _local_chains(cand: PackedInt32Array, cand_chain: PackedInt32Array) -> int:
	var local := {}
	cand_chain.resize(cand.size())
	for j in cand.size():
		var ch := chain[cand[j]]
		if not local.has(ch):
			local[ch] = local.size()
		cand_chain[j] = int(local[ch])
	return local.size()


## Смесь кусков каждой цепочки (этап 7.3 А): расстояние — до ближайшего куска цепочки (dmin), а дно,
## полуширина и врез — смесь кусков не дальше dmin + BLEND_M с весом (1 − (d − dmin) / BLEND_M)²
## (acc: по цепочке сумма весов, полуширина, врез, дно — уже делённые на сумму, и каскад). Без смеси на изгибе
## и слиянии ближайший кусок меняется скачком, и дно — ступенькой. dc, tc — рабочие, по кандидатам.
func _blend(x: float, y: float, cand: PackedInt32Array, cand_chain: PackedInt32Array,
		dc: PackedFloat64Array, tc: PackedFloat64Array, dmin: PackedFloat64Array, acc: PackedFloat64Array) -> void:
	dmin.fill(INF)
	for j in cand.size():
		var o := cand[j] * F
		var ax := piece[o]
		var ay := piece[o + 1]
		var dx := piece[o + 2] - ax
		var dy := piece[o + 3] - ay
		var ll := dx * dx + dy * dy
		var t := 0.0
		if ll > 0.0:
			t = clampf(((x - ax) * dx + (y - ay) * dy) / ll, 0.0, 1.0)
		var ex := ax + dx * t - x
		var ey := ay + dy * t - y
		var d := sqrt(ex * ex + ey * ey)
		dc[j] = d
		tc[j] = t
		var kk := cand_chain[j]
		if d < dmin[kk]:
			dmin[kk] = d
	acc.fill(0.0)
	for j in cand.size():
		var kk := cand_chain[j]
		var g := dc[j] - dmin[kk]
		if g >= BLEND_M:
			continue
		var w := 1.0 - g / BLEND_M
		w *= w
		var o := cand[j] * F
		var t := tc[j]
		acc[kk * A] += w
		acc[kk * A + 1] += w * lerpf(piece[o + 6], piece[o + 7], t)
		acc[kk * A + 2] += w * lerpf(piece[o + 8], piece[o + 9], t)
		acc[kk * A + 3] += w * lerpf(piece[o + 4], piece[o + 5], t)
		acc[kk * A + 4] = maxf(acc[kk * A + 4], casc[cand[j]])
	for kk in dmin.size():
		var ws := acc[kk * A]
		if ws > 0.0:
			acc[kk * A + 1] /= ws
			acc[kk * A + 2] /= ws
			acc[kk * A + 3] /= ws


## Врез по цепочкам (после _blend): Vector3(наибольший по цепочкам врез; наибольшее «внутри русла»,
## м — полуширина − расстояние, по всем цепочкам; скала у водопада 0…1).
func _cut_from(h: float, dmin: PackedFloat64Array, acc: PackedFloat64Array) -> Vector3:
	var cut := 0.0
	var rock := 0.0
	var inside := -INF
	for kk in dmin.size():
		if dmin[kk] == INF:
			continue
		var hw := acc[kk * A + 1]
		var dist := dmin[kk]
		# ступени водопада: дно ниже прежнего наклона, со своими крутыми стенками; чаша шире русла
		var extra := 0.0
		var wide := hw
		if acc[kk * A + 4] > 0.0:
			var bed := acc[kk * A + 3]
			var dep := RiverNet.BED_DEPTH_M + 2.0 * hw * RiverNet.BED_DEPTH_K
			var id := int(acc[kk * A + 4])
			var st := cascade.at(id, bed + dep, 0.0)
			var bowl := cascade.bowl(id, bed + dep - st.x, dep)
			wide += RiverCascade.WIDEN_M * st.y
			rock = maxf(rock, RiverCascade.rock(st, bowl, wide, dist))
			extra = maxf(0.0, st.x + bowl * st.y - maxf(0.0, dist - wide) * RiverCascade.WALL_K)
		inside = maxf(inside, wide - dist)
		var side := maxf(0.0, dist - hw) * BANK_K
		var c := acc[kk * A + 2] - side + extra
		if c <= cut:
			continue
		c = minf(c, h - (acc[kk * A + 3] + side) + extra)
		if c > cut:
			cut = c
	return Vector3(cut, inside, rock)
