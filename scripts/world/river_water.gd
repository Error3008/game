extends RefCounted
## Вода рек (этап 7.3, шаг А): уровень воды, ширина глади, течение по готовым рекам (river_net.gd) и
## продлённым устьям (river_carve.gd). Только в памяти; рисует шаг Б. Читается из нескольких потоков (только чтение).
## Уровень — дно + FILL · глубина русла (решение владельца: 70 %), но не ниже озера или моря, куда впадает
## цепочка (у устья — без ступеньки). Гладь шире дна: вода поднимается по бортам 1:2.
## Исток из озера (этап 7.3Е, шаг 3): где гладь озера выше реки, река идёт на уровне озера, а за местом, где озеро
## кончается, спускается к своему уровню быстриной (круче реки на OUTLET_SLOPE) (вид KIND_OUTLET, с пеной) — без стены воды.
## Куски — как у прореза (RiverNet.CURVE_PARTS на участок), но все, и без вреза: вода есть и там, где рельеф ниже дна.
## Значения в точке — как у прореза: по цепочке смесь кусков не дальше ближайшего + BLEND_M, по цепочкам —
## смесь с весом «насколько внутри воды».

const RiverNet := preload("res://scripts/world/river_net.gd")
const RiverCarve := preload("res://scripts/world/river_carve.gd")
const RiverCascade := preload("res://scripts/world/river_cascade.gd")
const LakeMap := preload("res://scripts/world/lake_map.gd")
## Доля глубины русла под водой (решение владельца 7.3).
const FILL := RiverCascade.FILL
const CELL_M := 128.0
const BLEND_M := RiverCarve.BLEND_M
## Запас поиска за краем глади, м (water_at отдаёт «внутри» до −MARGIN_M; дальше — «рек рядом нет»).
const MARGIN_M := 8.0
## Кусок ищется не ближе чем за столько метров: линии рек в дальней сетке (gpu_terrain.gd river_line) нужны узлы
## клетки 32 м за краем самой широкой реки (полуширина 25 м + диагональ клетки 45 м).
const FAR_REACH_M := 72.0
## Полей на кусок: x0, y0, x1, y1, уровень0, уровень1, полуширина глади0, полуширина глади1, пена0, пена1,
## доля озера0, доля озера1 (1 — цвет и рябь озера, 0 — реки).
const F := 12
## Полуширина глади = STEP_HW0 + STEP_HW1 · ширина дна (_water при своём уровне).
const STEP_HW0 := FILL * RiverNet.BED_DEPTH_M / RiverCarve.BANK_K
const STEP_HW1 := 0.5 + FILL * RiverNet.BED_DEPTH_K / RiverCarve.BANK_K
## Вид куска: обычный, пороги, водопад (RiverNet.KIND_*), продлённое устье.
const KIND_TAIL := 3
## Быстрина от озера к реке: здесь озеро реку не перекрывает (fresh_water_mesh.gd point_level; в шейдер — как пороги).
const KIND_OUTLET := 5
## Река на уровне озера: вид — как у озера (FreshWaterMesh.KIND_LAKE), иначе на озере виден зелёный шов русла.
const KIND_LAKE_LEVEL := 4
## Уклон быстрины сверх уклона самой реки (падение глади на метр).
const OUTLET_SLOPE := 0.5
## Начало реки ближе этого к озеру — тоже на уровне озера, м.
const OUTLET_NEAR_M := 24.0
## Быстрина с падением от стольких метров пенится в полную силу, ниже — слабее.
const OUTLET_FOAM_DROP_M := 2.0
## Озеро выше реки меньше чем на столько — стены нет, быстрина не нужна, м.
const OUTLET_MIN_M := 0.02
## Река подошла к озеру ниже его глади больше чем на столько — она прорезала его насквозь, а не вытекает из него, м.
const UPHILL_M := 0.05
## Река впадает в озеро выше его глади (озеро опущено до настоящего берега, LakeMap.extend) — вода реки сходит к нему с таким
## уклоном; озеро должно заливать русло хотя бы на столько, иначе река просто течёт по берегу, м.
const MOUTH_SLOPE := 0.1
const MOUTH_MIN_M := 0.1
## Воронка у истока (funnel): гладь озера поднимается от края быстрины и реки под ней не круче этого (положе бортов
## русла 1:2 — вода упирается в землю обычным берегом); дальше FUNNEL_FULL_M от быстрины сходит на нет.
const FUNNEL_SLOPE := 0.3
const FUNNEL_FULL_M := 24.0
## Воронке (и переходу «река ↔ озеро») нужна река не дальше этого от края глади, м.
const FUNNEL_REACH_M := 40.0
## Переход вида «река ↔ озеро» вдоль русла и поперёк от края реки, м.
const LAKE_FADE_M := 14.0
## Пена, входящая в слияние, гаснет вверх по второй реке за столько, м.
const FOAM_BACK_M := 25.0
## Пена (этап 7.3 Г1), 0…1 на концах кусков. На водопаде — FOAM_FALLS + FOAM_FALLS_K · уклон, на порогах —
## FOAM_RAPIDS + FOAM_RAPIDS_K · уклон (уклон — падение уровня на метр, по участку), не выше FOAM_*_MAX.
## Под водопадом и порогами — пятно: пена конца ряда гаснет вниз по течению за FOOT_*_M метров как
## (1 − путь / длина)^FOOT_POW. Где сходятся несколько пятен — берётся большее.
const FOAM_FALLS := 0.85
const FOAM_FALLS_K := 0.3
const FOAM_FALLS_MAX := 1.0
const FOAM_RAPIDS := 0.45
const FOAM_RAPIDS_K := 0.8
const FOAM_RAPIDS_MAX := 0.9
const FOOT_FALLS_M := 50.0
const FOOT_RAPIDS_M := 35.0
const FOOT_POW := 1.5

var count : int = 0
var piece := PackedFloat32Array()
var chain := PackedInt32Array()
var kind := PackedByteArray()
## Ступени водопадов (общие с прорезом) и каскад куска (0 — нет).
var cascade : RiverCascade = null
var casc := PackedInt32Array()
var grid_n : int = 0
var cell_start := PackedInt32Array()
var cell_items := PackedInt32Array()
## Сколько концов кусков на уровне озера или моря (дно + FILL · глубина ниже него).
var at_floor : int = 0
## Сколько кусков с пеной (хоть на одном конце) и из них в пятне под водопадом или порогами.
var foam_pieces : int = 0
var foot_pieces : int = 0
## Быстрин у озёр и наибольшее падение на них, м.
var outlets : int = 0
var outlet_max : float = 0.0
var build_time : float = 0.0
## Только на время build: участки у озёр по метрам (_make_lines).
var _lines : Array = []
const LINES_PART := 64


## seed_mask — море прохода воды (HydroMap.seed_mask): цепочки в море держатся на sea_level, а не на дне
## клетки моря (поверхность стока там — рельеф). lakes — озёра: быстрины у истоков (без них — как раньше).
func build(rn: RiverNet, rc: RiverCarve, world_size: float, sea_level: float, seed_mask: PackedByteArray,
		lakes: LakeMap = null) -> void:
	var t0 := Time.get_ticks_usec()
	var m := rn.nodes.size()
	var ne := rn.edge_count()
	var per := RiverNet.CURVE_PARTS + 1
	# нижний уровень по узлам: озеро устья — floor_level, море — уровень моря
	var floor_ := rn.floor_level.duplicate()
	var order := rn._topo()
	var sea_end := PackedByteArray()
	sea_end.resize(m)
	for i in range(m - 1, -1, -1):
		var k := order[i]
		var d := rn.down[k]
		sea_end[k] = seed_mask[rn.nodes[k]] if d < 0 else sea_end[d]
	for k in m:
		if sea_end[k] == 1:
			floor_[k] = maxf(floor_[k], sea_level)
	piece.clear()
	chain.clear()
	kind.clear()
	casc.clear()
	cascade = rc.cascade
	at_floor = 0
	var reach := 0.0
	var foot := _foam(rn, order)
	var pf : PackedFloat32Array = foot[0]
	var node_foot : PackedFloat32Array = foot[1]
	var low := {}
	var headed := {}   # узлы истоков, к которым вода приходит по продлению, → её уровень
	for i in range(0, rc.head_data.size(), RiverCarve.HEAD_F):
		headed[rn.edge_src[int(rc.head_data[i])]] = rc.head_data[i + 6]
	_lines = _make_lines(rn, floor_, lakes)
	var raised := _outlets(rn, order, floor_, lakes, low, headed)
	# лужи, которые река проходит ниже их глади, она спускает; уровни — заново, уже без них
	var gone := false
	for li : int in low:
		gone = lakes.drain(li) or gone
	if gone:
		_lines = _make_lines(rn, floor_, lakes)
		raised = _outlets(rn, order, floor_, lakes, {}, headed)
	var caps := _caps(rn, rc, order, floor_, lakes, sea_end, raised)
	_lines = []
	var sh := _mouth_share(rn, rc, sea_end)
	for e in ne:
		var s := rn.edge_src[e]
		var d := rn.edge_dst[e]
		var fl := minf(floor_[s], floor_[d])
		if raised.has(e) or caps.has(e):
			reach = maxf(reach, _raised_edge(rn, e, fl, pf, sh, raised.get(e, []), caps.get(e, [])))
			continue
		for q in RiverNet.CURVE_PARTS:
			var f0 := rn.curve_frac[e * per + q]
			var f1 := rn.curve_frac[e * per + q + 1]
			var o := (e * per + q) * 2
			var w0 := rn.width[s] * (1.0 - f0) + rn.width[d] * f0
			var w1 := rn.width[s] * (1.0 - f1) + rn.width[d] * f1
			var z0 := rn.level[s] * (1.0 - f0) + rn.level[d] * f0
			var z1 := rn.level[s] * (1.0 - f1) + rn.level[d] * f1
			var a := _water(z0, w0, fl)
			var b := _water(z1, w1, fl)
			piece.append_array([rn.curve[o], rn.curve[o + 1], rn.curve[o + 2], rn.curve[o + 3], a.x, b.x, a.y, b.y,
					pf[e * per + q], pf[e * per + q + 1], sh[e * per + q], sh[e * per + q + 1]])
			chain.append(rn.edge_chain[e])
			kind.append(rn.edge_kind[e])
			casc.append(cascade.of_edge[e])
			reach = maxf(reach, maxf(a.y, b.y))
	# продлённые устья: уровень и ширина — как в устье участка; к опущенному озеру вода сходит вместе с дном
	for t in rc.tails:
		var o := t * RiverCarve.TAIL_F
		var e := int(rc.tail_data[o])
		var d := rn.edge_dst[e]
		var a := _water(rn.level[d], rn.width[d], floor_[d])
		var b := _water(minf(rn.level[d], rn.mouth_level.get(d, INF)), rn.width[d], floor_[d])
		var tl := Vector2(rc.tail_data[o + 3] - rc.tail_data[o + 1], rc.tail_data[o + 4] - rc.tail_data[o + 2]).length()
		var nf := d * 3
		piece.append_array([rc.tail_data[o + 1], rc.tail_data[o + 2], rc.tail_data[o + 3], rc.tail_data[o + 4],
				a.x, b.x, a.y, b.y, _fade(node_foot[nf], node_foot[nf + 1], node_foot[nf + 2]),
				_fade(node_foot[nf], node_foot[nf + 1] + tl, node_foot[nf + 2]),
				0.0 if sea_end[d] == 1 else maxf(0.0, 1.0 - tl / LAKE_FADE_M), 0.0 if sea_end[d] == 1 else 1.0])
		chain.append(rn.edge_chain[e])
		kind.append(KIND_TAIL)
		casc.append(0)
	reach = maxf(reach, _heads(rn, rc))
	count = chain.size()
	foam_pieces = 0
	foot_pieces = 0
	for p in count:
		if piece[p * F + 8] > 0.0 or piece[p * F + 9] > 0.0:
			foam_pieces += 1
			if kind[p] != RiverNet.KIND_FALLS and kind[p] != RiverNet.KIND_RAPIDS:
				foot_pieces += 1
	_group_by_chain()
	_grid(world_size, maxf(reach + MARGIN_M, FAR_REACH_M))
	build_time = (Time.get_ticks_usec() - t0) / 1e6


## Продлённые истоки: вода от озера к реке (уровни — в head_data). Падение на них — быстрина: озеро у русла сходит к ней воронкой.
## Возвращает наибольшую полуширину.
func _heads(rn: RiverNet, rc: RiverCarve) -> float:
	var reach := 0.0
	for i in range(0, rc.head_data.size(), RiverCarve.HEAD_F):
		var h := rc.head_data.slice(i, i + RiverCarve.HEAD_F)
		var e := int(h[0])
		var s := rn.edge_src[e]
		var hw := _water(rn.level[s], rn.width[s], -INF).y
		var len_m := Vector2(h[3] - h[1], h[4] - h[2]).length()
		var slope := maxf(h[5] - h[6], 0.0) / maxf(len_m, 0.01)
		var foam := minf(FOAM_RAPIDS + FOAM_RAPIDS_K * slope, FOAM_RAPIDS_MAX) * minf(slope / OUTLET_SLOPE, 1.0) \
				* minf(h[8] / OUTLET_FOAM_DROP_M, 1.0) if slope > 0.0 else 0.0
		var last := i + RiverCarve.HEAD_F >= rc.head_data.size() or int(rc.head_data[i + RiverCarve.HEAD_F]) != e
		var in_lake := h[7] < 0.0
		piece.append_array([h[1], h[2], h[3], h[4], h[5], h[6], hw, hw, foam, 0.0 if last else foam,
				1.0 if in_lake or h[8] <= 0.0 else maxf(0.0, 1.0 - h[7] / LAKE_FADE_M),
				1.0 if in_lake or h[8] <= 0.0 else maxf(0.0, 1.0 - (h[7] + len_m) / LAKE_FADE_M)])
		chain.append(rn.edge_chain[e])
		kind.append(KIND_LAKE_LEVEL if in_lake or h[8] <= 0.0 else KIND_OUTLET)
		casc.append(0)
		reach = maxf(reach, hw)
	return reach


## Доля озера по точкам кривых (как пена, CURVE_PARTS + 1 на участок): у устья в озеро — от 1 на конце продлённого
## устья (или в самом устье) до 0 за LAKE_FADE_M вверх по реке.
func _mouth_share(rn: RiverNet, rc: RiverCarve, sea_end: PackedByteArray) -> PackedFloat32Array:
	var per := RiverNet.CURVE_PARTS + 1
	var sh := PackedFloat32Array()
	sh.resize(rn.edge_count() * per)
	var tail := {}   # узел устья → длина продлённого устья, м
	for t in rc.tails:
		var o := t * RiverCarve.TAIL_F
		tail[rn.edge_dst[int(rc.tail_data[o])]] = Vector2(rc.tail_data[o + 3] - rc.tail_data[o + 1],
				rc.tail_data[o + 4] - rc.tail_data[o + 2]).length()
	for e in rn.edge_count():
		var d := rn.edge_dst[e]
		if rn.down[d] >= 0 or sea_end[d] == 1:
			continue
		var dist : float = tail.get(d, 0.0)
		sh[e * per + per - 1] = maxf(0.0, 1.0 - dist / LAKE_FADE_M)
		for q in range(RiverNet.CURVE_PARTS - 1, -1, -1):
			dist += _part_len(rn, e, q)
			sh[e * per + q] = maxf(0.0, 1.0 - dist / LAKE_FADE_M)
	return sh


## Длина куска q кривой участка e, м.
static func _part_len(rn: RiverNet, e: int, q: int) -> float:
	var o := (e * (RiverNet.CURVE_PARTS + 1) + q) * 2
	return Vector2(rn.curve[o + 2] - rn.curve[o], rn.curve[o + 3] - rn.curve[o + 1]).length()


## Подъём глади у озёр: участок → [уровень через каждый метр пути (−INF — своя вода), пена, быстрина 0/1, доля озера].
## По участкам вниз по течению; быстрина и пена под ней переходят на следующие участки через узел.
## В low — номера озёр, к которым река сверху по течению подошла уже ниже их глади (подъём до них — течение вверх).
func _outlets(rn: RiverNet, order: PackedInt32Array, floor_: PackedFloat64Array, lakes: LakeMap, low: Dictionary,
		headed: Dictionary) -> Dictionary:
	var out := {}
	outlets = 0
	outlet_max = 0.0
	if lakes == null or lakes.count == 0:
		return out
	var m := rn.nodes.size()
	var per := RiverNet.CURVE_PARTS + 1
	var edge_of := PackedInt32Array()
	edge_of.resize(m)
	edge_of.fill(-1)
	var has_up := PackedByteArray()
	has_up.resize(m)
	for e in rn.edge_count():
		edge_of[rn.edge_src[e]] = e
		has_up[rn.edge_dst[e]] = 1
	var carry := {}   # узел → [путь от конца озера, м, подъём над своей водой в конце озера, м]
	for k in order:
		var e := edge_of[k]
		if e < 0:
			continue
		var d := rn.edge_dst[e]
		var fl := minf(floor_[k], floor_[d])
		var st : Array = carry.get(k, [])
		if st.is_empty() and _lines[e] == null:
			continue
		# точки через ~1 м: своя вода и озеро над ней
		var line := _line(rn, e, fl, lakes)
		var own : PackedFloat64Array = line[0]
		var pts : PackedVector2Array = line[2]
		var over : PackedFloat32Array = line[3]
		var lake := PackedFloat64Array()
		for i in own.size():
			var ll := over[i]
			lake.append(ll if ll > own[i] + OUTLET_MIN_M else -INF)
		var cnt := own.size()
		# к началу реки вода приходит по продлению: на её уровне (плитка берега озера её не поднимает) или на уровне озера
		if headed.has(k):
			if headed[k] > own[0] + OUTLET_MIN_M:
				lake[0] = headed[k]
			else:
				for i in cnt:
					if lake[i] == -INF:
						break
					lake[i] = -INF
		# река начинается у самой кромки, не задев озера осью: первая точка — на его уровне
		if has_up[k] == 0 and lake[0] == -INF and not headed.has(k):
			lake[0] = _lake_beside(Vector2(rn.curve[e * per * 2], rn.curve[e * per * 2 + 1]), own[0], rn.surface0[k], lakes)
		# разрывы внутри одного озера — тоже озеро; начало реки у самого озера — на его уровне
		var last := -1
		for i in cnt:
			if lake[i] == -INF:
				continue
			if last >= 0 and i > last + 1 and lake[last] == lake[i]:
				for q in range(last + 1, i):
					lake[q] = lake[i]
			elif last < 0 and has_up[k] == 0 and i <= OUTLET_NEAR_M and not headed.has(k):
				for q in i:
					lake[q] = lake[i]
			last = i
		var up := PackedFloat64Array()
		up.resize(cnt)
		up.fill(-INF)
		var foam := PackedFloat64Array()
		foam.resize(cnt)
		var ramp := PackedByteArray()
		ramp.resize(cnt)
		var share := PackedFloat64Array()
		share.resize(cnt)
		var any := false
		for i in cnt:
			if lake[i] > -INF:
				# гладь метром выше по течению (у первой точки — в том же узле): поднятая или своя
				var before := INF
				if i > 0:
					before = maxf(up[i - 1], own[i - 1])
				elif has_up[k] == 1:
					before = own[0] + (maxf(0.0, st[1] - OUTLET_SLOPE * st[0]) if not st.is_empty() else 0.0)
				if before < lake[i] - UPHILL_M:
					low[lakes.id_at(pts[i])] = true
				up[i] = lake[i]
				share[i] = 1.0
				st = [0.0, lake[i] - own[i]]
				any = true
				continue
			if st.is_empty():
				continue
			any = true
			if i > 0:   # шаг пути ~1 м; начало участка — тот же узел
				st[0] += 1.0
			share[i] = maxf(0.0, 1.0 - st[0] / LAKE_FADE_M)
			var drop : float = st[1]
			var amp := minf(drop / OUTLET_FOAM_DROP_M, 1.0)
			var peak := minf(FOAM_RAPIDS + FOAM_RAPIDS_K * OUTLET_SLOPE, FOAM_RAPIDS_MAX) * amp
			if i > 0 and st[0] == 1.0:
				outlets += 1
				outlet_max = maxf(outlet_max, drop)
			# подъём над своей водой убывает: на склоне круче быстрины гладь идёт за рекой, а не повисает
			var lift : float = drop - OUTLET_SLOPE * st[0]
			ramp[i] = 1 if st[0] - 1.0 < drop / OUTLET_SLOPE else 0
			if lift > 0.0:
				up[i] = own[i] + lift
				foam[i] = peak
				continue
			var fo := _fade(peak, st[0] - drop / OUTLET_SLOPE, FOOT_RAPIDS_M * amp)
			if fo <= 0.0 and share[i] <= 0.0:
				st = []
				continue
			foam[i] = fo
		if any:
			out[e] = [up, foam, ramp, share]
		if not st.is_empty():
			var old : Array = carry.get(d, [])
			if old.is_empty() or st[1] - OUTLET_SLOPE * st[0] > old[1] - OUTLET_SLOPE * old[0]:
				carry[d] = st
	return out


## Участки у озёр по метрам (_metres; null — озера рядом нет): нужны и _outlets, и _caps. Группой задач; каждой — свои
## ссылки на массивы: обращения к чужому объекту из многих потоков идут через общий замок движка.
func _make_lines(rn: RiverNet, floor_: PackedFloat64Array, lakes: LakeMap) -> Array:
	var ne := rn.edge_count()
	var out := []
	out.resize(ne)
	if lakes == null or lakes.count == 0 or ne == 0:
		return out
	var parts : Array[Array] = []
	parts.resize(ceili(ne / float(LINES_PART)))
	var g := WorkerThreadPool.add_group_task(func(p: int) -> void:
		var src := rn.edge_src
		var dst := rn.edge_dst
		var curve := rn.curve
		var frac := rn.curve_frac
		var width := rn.width
		var level := rn.level
		var id := lakes.id
		var ln := lakes.n
		var step := lakes.step_m
		var got := []
		for e in range(p * LINES_PART, mini((p + 1) * LINES_PART, ne)):
			got.append(_metres(e, src[e], dst[e], minf(floor_[src[e]], floor_[dst[e]]), curve, frac, width, level, lakes) \
					if _near_lake(e, curve, id, ln, step) else null)
		parts[p] = got, parts.size(), -1, true, "вода рек: участки у озёр")
	WorkerThreadPool.wait_for_group_task_completion(g)
	var e := 0
	for p in parts:
		for l : Variant in p:
			out[e] = l
			e += 1
	return out


func _line(rn: RiverNet, e: int, fl: float, lakes: LakeMap) -> Array:
	if _lines[e] != null:
		return _lines[e]
	return _metres(e, rn.edge_src[e], rn.edge_dst[e], fl, rn.curve, rn.curve_frac, rn.width, rn.level, lakes)


## Участок e (узлы k → d) по метрам: [своя вода, дно, точки, уровень озера в них].
static func _metres(e: int, k: int, d: int, fl: float, curve: PackedFloat64Array, frac: PackedFloat64Array,
		width: PackedFloat64Array, level: PackedFloat64Array, lakes: LakeMap) -> Array:
	var per := RiverNet.CURVE_PARTS + 1
	var own := PackedFloat64Array()
	var bed := PackedFloat64Array()
	var pts := PackedVector2Array()
	for q in RiverNet.CURVE_PARTS:
		var o := (e * per + q) * 2
		var a := Vector2(curve[o], curve[o + 1])
		var b := Vector2(curve[o + 2], curve[o + 3])
		var c := _steps(a, b)
		for i in range(0 if q == 0 else 1, c + 1):
			var t := float(i) / c
			var f := lerpf(frac[e * per + q], frac[e * per + q + 1], t)
			var w := lerpf(width[k], width[d], f)
			var dep := RiverNet.BED_DEPTH_M + w * RiverNet.BED_DEPTH_K
			bed.append(lerpf(level[k], level[d], f) - dep)
			own.append(maxf(bed[-1] + FILL * dep, fl))
			pts.append(a.lerp(b, t))
	return [own, bed, pts, lakes.levels_at(pts)]


## Спуск рек к озёрам: участок → [уровень не выше этого через каждый метр (INF — своя вода), 1 — уже в озере]. Где озеро заливает
## русло, река — на его уровне, выше по течению сходит к нему с уклоном MOUTH_SLOPE. По участкам вверх по течению.
## Каскады (их уровень — по таблице ступеней) и поднятые участки (raised) не трогаются.
func _caps(rn: RiverNet, rc: RiverCarve, order: PackedInt32Array, floor_: PackedFloat64Array, lakes: LakeMap, sea_end: PackedByteArray,
		raised: Dictionary) -> Dictionary:
	var out := {}
	if lakes == null or lakes.count == 0:
		return out
	var edge_of := PackedInt32Array()
	edge_of.resize(rn.nodes.size())
	edge_of.fill(-1)
	for e in rn.edge_count():
		edge_of[rn.edge_src[e]] = e
	var at := {}   # узел → уровень, не выше которого должна прийти река
	for k : int in rn.mouth_level:
		at[k] = floor_[k]
	# к озеру вода сходит уже по продлённому устью
	for t in rc.tails:
		at.erase(rn.edge_dst[int(rc.tail_data[t * RiverCarve.TAIL_F])])
	for i in range(order.size() - 1, -1, -1):
		var k := order[i]
		var e := edge_of[k]
		if e < 0 or cascade.of_edge[e] > 0 or sea_end[k] == 1:
			continue
		var d := rn.edge_dst[e]
		if not at.has(d) and _lines[e] == null:
			continue
		var line := _line(rn, e, minf(floor_[k], floor_[d]), lakes)
		var own : PackedFloat64Array = line[0]
		var bed : PackedFloat64Array = line[1]
		var over : PackedFloat32Array = line[3]
		var up : PackedFloat64Array = raised[e][0] if raised.has(e) else PackedFloat64Array()
		var cap := PackedFloat64Array()
		cap.resize(own.size())
		cap.fill(INF)
		var flat := PackedByteArray()
		flat.resize(own.size())
		var lim : float = at.get(d, INF)
		var any := false
		for j in range(own.size() - 1, -1, -1):
			if j < own.size() - 1:
				lim += MOUTH_SLOPE
			var ll := over[j]
			if ll > LakeMap.NO_LAKE and ll < own[j] and ll > bed[j] + MOUTH_MIN_M and ll < lim:
				lim = ll
				flat[j] = 1
			if lim >= own[j] - OUTLET_MIN_M or (not up.is_empty() and up[j] > -INF):
				lim = INF
				flat[j] = 0
				continue
			cap[j] = maxf(lim, bed[j] + MOUTH_MIN_M)
			any = true
		if any:
			out[e] = [cap, flat]
		if lim < INF:
			at[k] = minf(lim, at.get(k, INF))
	return out


## Шагов по ~1 м на куске кривой.
static func _steps(a: Vector2, b: Vector2) -> int:
	return maxi(1, roundi(a.distance_to(b)))


## Уровень озера выше lv (но не выше поверхности стока top: иначе это чужое озеро выше по склону) не дальше
## OUTLET_NEAR_M от точки; −INF — нет.
static func _lake_beside(p: Vector2, lv: float, top: float, lakes: LakeMap) -> float:
	for r : float in [OUTLET_NEAR_M / 3.0, OUTLET_NEAR_M * 2.0 / 3.0, OUTLET_NEAR_M]:
		var best := -INF
		for a in 16:
			best = maxf(best, lakes.level_at(p + Vector2.from_angle(a * TAU / 16.0) * r))
		if best > lv + OUTLET_MIN_M and best <= top + OUTLET_MIN_M:
			return best
	return -INF


## Есть ли у участка озеро в клетках рядом с точками кривой (быстрый отбор).
static func _near_lake(e: int, curve: PackedFloat64Array, id: PackedInt32Array, n: int, step_m: float) -> bool:
	var per := RiverNet.CURVE_PARTS + 1
	for q in per:
		var o := (e * per + q) * 2
		var x := floori(curve[o] / step_m)
		var y := floori(curve[o + 1] / step_m)
		for yy in range(maxi(y - 1, 0), mini(y + 2, n)):
			for xx in range(maxi(x - 1, 0), mini(x + 2, n)):
				if id[yy * n + xx] >= 0:
					return true
	return false


## Куски участка с поднятой гладью (_outlets): где вода своя — куски кривой как обычно, где поднята — по метру
## уровней, слитые в прямые. Возвращает наибольшую полуширину.
func _raised_edge(rn: RiverNet, e: int, fl: float, pf: PackedFloat32Array, sh: PackedFloat32Array,
		r: Array, down: Array) -> float:
	var m : int = (down[0] if r.is_empty() else r[0]).size()
	var up := PackedFloat64Array()
	var foam := PackedFloat64Array()
	var ramp := PackedByteArray()
	var share := PackedFloat64Array()
	if r.is_empty():
		up.resize(m)
		up.fill(-INF)
		foam.resize(m)
		ramp.resize(m)
		share.resize(m)
	else:
		up = r[0]
		foam = r[1]
		ramp = r[2]
		share = r[3]
	var cap := PackedFloat64Array()
	var flat := PackedByteArray()
	if down.is_empty():
		cap.resize(m)
		cap.fill(INF)
		flat.resize(m)
	else:
		cap = down[0]
		flat = down[1]
	var per := RiverNet.CURVE_PARTS + 1
	var s := rn.edge_src[e]
	var d := rn.edge_dst[e]
	var reach := 0.0
	var base := 0
	for q in RiverNet.CURVE_PARTS:
		var o := (e * per + q) * 2
		var a := Vector2(rn.curve[o], rn.curve[o + 1])
		var b := Vector2(rn.curve[o + 2], rn.curve[o + 3])
		var c := _steps(a, b)
		var i0 := 0
		while i0 < c:
			# кусок тянется, пока состояние (своя вода, озеро, быстрина) не меняется
			var st := _state(up, ramp, cap, flat, base + i0 + 1)
			var i1 := i0 + 1
			while i1 < c and _state(up, ramp, cap, flat, base + i1 + 1) == st:
				i1 += 1
			var ends := []
			for i : int in [i0, i1]:
				var t := float(i) / c
				var f := lerpf(rn.curve_frac[e * per + q], rn.curve_frac[e * per + q + 1], t)
				var w := lerpf(rn.width[s], rn.width[d], f)
				var v := _water(lerpf(rn.level[s], rn.level[d], f), w, fl)
				var lift := up[base + i]
				if st != 0 and lift > v.x:
					v = Vector2(lift, v.y + (lift - v.x) / RiverCarve.BANK_K)
				elif cap[base + i] < v.x:
					v = Vector2(cap[base + i], maxf(v.y - (v.x - cap[base + i]) / RiverCarve.BANK_K, w * 0.5))
				reach = maxf(reach, v.y)
				ends.append([a.lerp(b, t), v, 0.0 if st == 1 else maxf(lerpf(pf[e * per + q], pf[e * per + q + 1], t), foam[base + i]),
						1.0 if st == 1 else maxf(lerpf(sh[e * per + q], sh[e * per + q + 1], t), share[base + i])])
			var e0 : Array = ends[0]
			var e1 : Array = ends[1]
			piece.append_array([e0[0].x, e0[0].y, e1[0].x, e1[0].y, e0[1].x, e1[1].x, e0[1].y, e1[1].y, e0[2], e1[2],
					e0[3], e1[3]])
			chain.append(rn.edge_chain[e])
			kind.append(KIND_OUTLET if st == 2 else KIND_LAKE_LEVEL if st == 1 else rn.edge_kind[e])
			casc.append(cascade.of_edge[e] if st == 0 or st > 2 else 0)
			i0 = i1
		base += c
	return reach


## Состояние метра: 0 — своя вода, 1 — на уровне озера, 2 — быстрина, 3 — спуск к озеру, 4 — в озере, опущенная до него.
static func _state(up: PackedFloat64Array, ramp: PackedByteArray, cap: PackedFloat64Array, flat: PackedByteArray,
		i: int) -> int:
	if ramp[i] == 1:
		return 2
	if up[i] > -INF:
		return 1
	return 0 if cap[i] == INF else 4 if flat[i] == 1 else 3


## Пена по точкам кривых: [по точкам участков (CURVE_PARTS + 1 на участок), по узлам (пик, путь от конца ряда, м,
## длина пятна, м — пятно, входящее в узел)]. order — узлы сверху вниз по течению (RiverNet._topo).
func _foam(rn: RiverNet, order: PackedInt32Array) -> Array:
	var m := rn.nodes.size()
	var ne := rn.edge_count()
	var per := RiverNet.CURVE_PARTS + 1
	var edge_of := PackedInt32Array()
	edge_of.resize(m)
	edge_of.fill(-1)
	for e in ne:
		edge_of[rn.edge_src[e]] = e
	var pf := PackedFloat32Array()
	pf.resize(ne * per)
	var nf := PackedFloat32Array()   # по узлу: пик, путь, длина (пик 0 — пятна нет)
	nf.resize(m * 3)
	var seg := PackedFloat32Array()
	seg.resize(per)
	for k in order:
		var e := edge_of[k]
		if e < 0:
			continue
		# путь вдоль кривой участка от начала до каждой точки
		seg[0] = 0.0
		for q in RiverNet.CURVE_PARTS:
			var o := (e * per + q) * 2
			seg[q + 1] = seg[q] + Vector2(rn.curve[o + 2] - rn.curve[o], rn.curve[o + 3] - rn.curve[o + 1]).length()
		var d := rn.edge_dst[e]
		var peak := 0.0
		var dist := 0.0
		var foot_m := 0.0
		var ek := rn.edge_kind[e]
		if ek == RiverNet.KIND_FALLS or ek == RiverNet.KIND_RAPIDS:
			var slope := (rn.level[k] - rn.level[d]) / maxf(seg[per - 1], 1.0)
			if ek == RiverNet.KIND_FALLS:
				peak = minf(FOAM_FALLS + FOAM_FALLS_K * slope, FOAM_FALLS_MAX)
				foot_m = FOOT_FALLS_M
			else:
				peak = minf(FOAM_RAPIDS + FOAM_RAPIDS_K * slope, FOAM_RAPIDS_MAX)
				foot_m = FOOT_RAPIDS_M
			for q in per:
				pf[e * per + q] = peak
		else:
			peak = nf[k * 3]
			if peak <= 0.0:
				continue
			foot_m = nf[k * 3 + 2]
			for q in per:
				pf[e * per + q] = _fade(peak, nf[k * 3 + 1] + seg[q], foot_m)
			dist = nf[k * 3 + 1] + seg[per - 1]
		# в узел-конец — пятно, если оно там сильнее прежнего
		var v := _fade(peak, dist, foot_m)
		if v > 0.0 and v > _fade(nf[d * 3], nf[d * 3 + 1], nf[d * 3 + 2]):
			nf[d * 3] = peak
			nf[d * 3 + 1] = dist
			nf[d * 3 + 2] = foot_m
	# слияние: пена одной реки гаснет вверх по другой, а не обрывается на стыке
	for e in ne:
		var d := rn.edge_dst[e]
		var v := _fade(nf[d * 3], nf[d * 3 + 1], nf[d * 3 + 2])
		if v <= 0.0:
			continue
		var back := 0.0
		for q in range(RiverNet.CURVE_PARTS, -1, -1):
			if q < RiverNet.CURVE_PARTS:
				back += _part_len(rn, e, q)
			pf[e * per + q] = maxf(pf[e * per + q], _fade(v, back, FOAM_BACK_M))
	return [pf, nf]


## Пена пятна с пиком peak на пути dist м от конца ряда при длине пятна foot_m.
static func _fade(peak: float, dist: float, foot_m: float) -> float:
	if peak <= 0.0 or dist >= foot_m:
		return 0.0
	return peak * pow(1.0 - dist / foot_m, FOOT_POW)


## Куски одной цепочки — подряд (как у прореза): в клетке сетки поиска они тоже идут группой — видеокарта
## (gpu_terrain.gd water_river) обходит цепочки без словаря.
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
	var nk := PackedByteArray()
	nk.resize(count)
	var ns := PackedInt32Array()
	ns.resize(count)
	var k := 0
	for ch: int in order:
		for p: int in order[ch]:
			for f in F:
				np[k * F + f] = piece[p * F + f]
			nc[k] = ch
			nk[k] = kind[p]
			ns[k] = casc[p]
			k += 1
	piece = np
	chain = nc
	kind = nk
	casc = ns


## Всё для видеокарты одним буфером (uint): [0] кусков, [1] grid_n, [2..5] — где начинаются cell_start,
## cell_items, piece (биты float), цепочка | каскад << 16 | вид << 28; [6] — таблица ступеней; затем сами массивы. Пусто (count 0) — 8 нулей.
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
	var ck := PackedInt32Array()
	ck.resize(count)
	for p in count:
		ck[p] = chain[p] | (casc[p] << 16) | (kind[p] << 28)
	var out := head.to_byte_array()
	out.append_array(cell_start.to_byte_array())
	out.append_array(cell_items.to_byte_array())
	out.append_array(piece.to_byte_array())
	out.append_array(ck.to_byte_array())
	out.append_array(cascade.table.to_byte_array())
	return out


## Vector2(уровень, полуширина глади) при уровне 7.0.7 z, ширине дна w и нижнем уровне fl.
func _water(z: float, w: float, fl: float) -> Vector2:
	var dep := RiverNet.BED_DEPTH_M + w * RiverNet.BED_DEPTH_K
	var lv := z - dep + FILL * dep
	if lv < fl:
		lv = fl
		at_floor += 1
	# у нижнего уровня вода может быть выше FILL — гладь шире по борту
	var hw := w * 0.5 + (lv - (z - dep)) / RiverCarve.BANK_K
	return Vector2(lv, hw)


## Сетка поиска: кусок — в клетки своего прямоугольника, расширенного на r (наибольшая полуширина глади + запас).
func _grid(world_size: float, r: float) -> void:
	grid_n = ceili(world_size / CELL_M)
	cell_start.resize(grid_n * grid_n + 1)
	cell_start.fill(0)
	var boxes := PackedInt32Array()
	boxes.resize(count * 4)
	for p in count:
		var o := p * F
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


func memory_bytes() -> int:
	return piece.size() * 4 + chain.size() * 8 + kind.size() + cell_start.size() * 4 + cell_items.size() * 4


## Вода реки в точке (x, y): [уровень, м; «внутри глади», м (полуширина глади − расстояние, > 0 — в воде);
## течение x, y (единичное, вниз по реке); уклон глади (падение на метр); вид (RiverNet.KIND_*, KIND_TAIL, KIND_OUTLET);
## пена 0…1; у водопадов — уровень самой низкой из рек, чьё русло здесь, м (RiverCascade.shallow), иначе INF;
## доля озера 0…1; у ближайшей к воде реки — расстояние до края глади её быстрины у озера, м (INF — нет);
## полуширина её глади, м]. Пусто — рек рядом нет (ближе reach м от края глади).
func water_at(x: float, y: float, reach: float = MARGIN_M) -> PackedFloat32Array:
	var out := PackedFloat32Array()
	if count == 0:
		return out
	var g := clampi(floori(y / CELL_M), 0, grid_n - 1) * grid_n + clampi(floori(x / CELL_M), 0, grid_n - 1)
	var a := cell_start[g]
	var b := cell_start[g + 1]
	if a == b:
		return out
	var nc := b - a
	var dc := PackedFloat64Array()
	var tc := PackedFloat64Array()
	dc.resize(nc)
	tc.resize(nc)
	var local := {}
	var cc := PackedInt32Array()
	cc.resize(nc)
	for j in nc:
		var p := cell_items[a + j]
		var o := p * F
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
		dc[j] = sqrt(ex * ex + ey * ey)
		tc[j] = t
		var ch := chain[p]
		if not local.has(ch):
			local[ch] = local.size()
		cc[j] = int(local[ch])
	var k := local.size()
	var dmin := PackedFloat64Array()
	dmin.resize(k)
	dmin.fill(INF)
	var near := PackedInt32Array()
	near.resize(k)
	var outlet := PackedFloat64Array()
	outlet.resize(k)
	outlet.fill(INF)
	for j in nc:
		if dc[j] < dmin[cc[j]]:
			dmin[cc[j]] = dc[j]
			near[cc[j]] = j
		if kind[cell_items[a + j]] == KIND_OUTLET:
			var po := cell_items[a + j] * F
			outlet[cc[j]] = minf(outlet[cc[j]], dc[j] - lerpf(piece[po + 6], piece[po + 7], tc[j]))
	# по цепочке: вес, уровень, полуширина, течение x, y, уклон, пена, каскад, доля озера
	const A := 9
	var low := INF   # уровень самой низкой реки с водопадом (RiverCascade.shallow)
	var acc := PackedFloat64Array()
	acc.resize(k * A)
	for j in nc:
		var kk := cc[j]
		var gap := dc[j] - dmin[kk]
		if gap >= BLEND_M:
			continue
		# у каскада кусок быстрины или озера — лишний: участок разрезан только здесь, у дна он один, и вода
		# обрывалась бы позже дна
		if kind[cell_items[a + j]] >= KIND_LAKE_LEVEL and casc[cell_items[a + near[kk]]] > 0:
			continue
		var w := 1.0 - gap / BLEND_M
		w *= w
		var o := cell_items[a + j] * F
		var t := tc[j]
		var dx := piece[o + 2] - piece[o]
		var dy := piece[o + 3] - piece[o + 1]
		var len_m := sqrt(dx * dx + dy * dy)
		acc[kk * A] += w
		acc[kk * A + 1] += w * lerpf(piece[o + 4], piece[o + 5], t)
		acc[kk * A + 2] += w * lerpf(piece[o + 6], piece[o + 7], t)
		acc[kk * A + 6] += w * lerpf(piece[o + 8], piece[o + 9], t)
		acc[kk * A + 8] += w * lerpf(piece[o + 10], piece[o + 11], t)
		acc[kk * A + 7] = maxf(acc[kk * A + 7], casc[cell_items[a + j]])
		if len_m > 0.0:
			acc[kk * A + 3] += w * dx / len_m
			acc[kk * A + 4] += w * dy / len_m
			acc[kk * A + 5] += w * (piece[o + 4] - piece[o + 5]) / len_m
	# по цепочкам: вес — «внутри глади» (> 0); вне воды — ближайшая к воде цепочка
	var best := -1
	var best_in := -INF
	var sw := 0.0
	var lv := 0.0
	var fx := 0.0
	var fy := 0.0
	var sl := 0.0
	var fo := 0.0
	var la := 0.0
	var pool := false
	for kk in k:
		var ws := acc[kk * A]
		var in_pool := false
		if acc[kk * A + 7] > 0.0:
			var sc := _step(acc, kk * A, dmin[kk])
			in_pool = sc.x > 0.0
			low = minf(low, sc.y)
		var ins := acc[kk * A + 2] / ws - dmin[kk]
		if ins > best_in:
			best_in = ins
			best = kk
			pool = in_pool
		if ins > 0.0:
			sw += ins
			lv += ins * acc[kk * A + 1] / ws
			fx += ins * acc[kk * A + 3] / ws
			fy += ins * acc[kk * A + 4] / ws
			sl += ins * acc[kk * A + 5] / ws
			fo += ins * acc[kk * A + 6] / ws
			la += ins * acc[kk * A + 8] / ws
	if best_in < -reach:
		return out
	if sw <= 0.0:
		var ws := acc[best * A]
		sw = 1.0
		lv = acc[best * A + 1] / ws
		fx = acc[best * A + 3] / ws
		fy = acc[best * A + 4] / ws
		sl = acc[best * A + 5] / ws
		fo = acc[best * A + 6] / ws
		la = acc[best * A + 8] / ws
	var fl := sqrt(fx * fx + fy * fy)
	out.resize(11)
	out[0] = lv / sw
	out[1] = best_in
	out[2] = fx / fl if fl > 0.0 else 0.0
	out[3] = fy / fl if fl > 0.0 else 0.0
	out[4] = sl / sw
	out[5] = KIND_TAIL if pool else int(kind[cell_items[a + near[best]]])
	out[6] = fo / sw
	out[7] = low
	out[8] = la / sw
	out[9] = outlet[best]
	out[10] = acc[best * A + 2] / acc[best * A]
	return out


## Уровень озера level с учётом воронки у истока; r — ответ water_at (…, FUNNEL_REACH_M): не выше, чем гладь вытекающей
## реки в ближайшем её месте + FUNNEL_SLOPE · расстояние от края. Только у рек с быстриной рядом (дальше FUNNEL_FULL_M
## от неё — плавно без воронки: + метр уровня на метр расстояния).
static func funnel(r: PackedFloat32Array, level: float) -> float:
	if r.is_empty() or r[9] == INF:
		return level
	return minf(level, r[0] + FUNNEL_SLOPE * maxf(-r[1], 0.0) + maxf(r[9] - FUNNEL_FULL_M, 0.0))


## Ступени водопада (RiverCascade) в накопленных по цепочке числах acc с места o: уровень, полуширина, уклон, пена.
## dist — до оси. Ответ: x — 1, если точка в чаше (вид — как у спокойной воды: пена пятнами, а не полосами);
## y — уровень её воды, если точка в её русле с чашей (INF — нет).
func _step(acc: PackedFloat64Array, o: int, dist: float) -> Vector2:
	var ws := acc[o]
	# ширина дна и глубина русла — обратно из полуширины глади (_water)
	var w := (acc[o + 2] / ws - STEP_HW0) / STEP_HW1
	var dep := RiverNet.BED_DEPTH_M + w * RiverNet.BED_DEPTH_K
	var lv := acc[o + 1] / ws
	var st := cascade.at(int(acc[o + 7]), lv + (1.0 - FILL) * dep, RiverCascade.JET_M, acc[o + 6] / ws)
	if st.z < 0.0:
		return Vector2(0.0, lv if acc[o + 2] / ws > dist else INF)
	var up := cascade.lift(int(acc[o + 7]), lv - st.x)
	acc[o + 1] += (up - st.x) * ws
	acc[o + 2] += (RiverCascade.WIDEN_M * st.y + up / RiverCarve.BANK_K) * ws
	acc[o + 5] = st.w * ws
	acc[o + 6] = st.z * ws
	return Vector2(1.0 if st.w <= 0.0 else 0.0,
			acc[o + 1] / ws if acc[o + 2] / ws + maxf(0.0, st.x) / RiverCascade.WALL_K > dist else INF)
