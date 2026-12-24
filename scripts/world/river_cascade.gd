extends RefCounted
## Водопады каскадом (этап 7.3Е, шаг 6): наклонное дно водопада (RiverNet.KIND_FALLS) превращается в ступени —
## отвесная струя, чаша, снова струя. Линия реки и уровни узлов не меняются: ступени только опускают дно и воду
## ниже прежнего наклона (поднимать рельеф нельзя), у верха и низа водопада всё сходится с рекой.
## Место на ступени узнаётся по прежнему уровню реки в точке (z, уже смешанному по кускам цепочки) — поэтому края
## ступеней ровно поперёк реки, а дно и вода совпадают. То же считает видеокарта (gpu_terrain.gd CASCADE).

const RiverNet := preload("res://scripts/world/river_net.gd")
## Ступени в среднем STEP_M м (с разбросом ±STEP_VAR — выходит 3–6 м).
const STEP_M := 4.5
const STEP_VAR := 0.25
## Первая ступень самых крупных водопадов, м (решение владельца: 10–12).
const FIRST_M := 11.0
## Самый крупный — перепад от стольких метров.
const BIG_M := 85.0
## Струя: на сколько метров вниз по реке растянут обрыв (сетка рельефа 1 м, круче не выйдет); на сколько вода
## отстоит от скалы.
const FACE_RUN_M := 1.2
const JET_M := 0.6
## Ближе этого к краю каскада ступеней уже нет, м: ровный плёс под водопадом стоит точно на краю, и округление решало бы за него.
const EDGE_M := 0.001
## Обрыв занимает не больше этой доли ступени (на очень крутых водопадах).
const FACE_MAX := 0.5
## Чаша под струёй: глубже дна реки и шире русла в середине ступени, м.
const BOWL_M := 0.3
## Вода занимает эту долю глубины русла (river_water.gd). Чаша широкой реки мельче: глубина воды в ней — до WADE_M
## (край глубины — 1,2 м, глубже игрок не зайдёт и не выйдет вниз).
const FILL := 0.7
const WADE_M := 1.18
const WIDEN_M := 1.5
## Стенки чаши — на 1 м вбок столько метров вверх (выше прежнего дна — обычный борт 1:2).
const WALL_K := 2.0
## Скала у струй (цвет и грани — pixel_edge.gdshaderinc pe_rock): стенки чаши и ещё ROCK_OUT_M метров за ними.
const ROCK_OUT_M := 1.5
## Пена: в чаше гаснет от струи за FOOT_M метров до POOL_FOAM.
const FOOT_M := 7.0
const POOL_FOAM := 0.12
## Пена струи: чуть меньше сплошной — видны полосы воды. У струи ниже LOW_M м — меньше.
const FACE_FOAM := 0.88
const LOW_M := 2.0
## У верха, где сливаются реки, первая струя начинается на столько метров дальше края самого широкого притока; у истока
## из озера — на столько дальше истока (там гладь ещё на уровне озера).
const MOUTH_M := 3.0
## Водопад в озеро: где склон уходит ниже наклона реки, дно чаши — на столько ниже склона, м.
const SINK_M := 0.3
## У водопада прямо в озеро вода ступеней — чуть ниже глади: там рисуется озеро, а не река (LAKE_OVER_M), м.
const UNDER_LAKE_M := 0.01

## Участок RiverNet → номер каскада (с 1; 0 — нет).
var of_edge := PackedInt32Array()
## Сначала по каскаду — начало его строк в table и число ступеней; затем строки по ROW чисел: уровень верха ступени, м;
## падение прежнего наклона на длине обрыва, м; на сколько уровень над струёй ниже этого верха, м (не 0 только у
## водопадов в озеро, _sink). Последняя строка каскада — уровень низа; уровень озера ниже по реке: вода ступеней не ниже его.
const ROW := 3
var table := PackedFloat32Array()
var count : int = 0
## По каскадам (с 0): наибольшее опускание дна (без чаши), м.
var step_max := PackedFloat32Array()


## height — рельеф без прореза (Callable, Vector2 → м): нужен водопадам, которые кончаются в озере.
func build(rn: RiverNet, height: Callable = Callable()) -> void:
	var ne := rn.edge_count()
	var per := RiverNet.CURVE_PARTS + 1
	of_edge.resize(ne)
	of_edge.fill(0)
	step_max.clear()
	var edge_of := {}
	var inflow := {}   # узел → число притоков
	var mouth := {}    # узел → полуширина самого широкого притока, м
	for e in ne:
		edge_of[rn.edge_src[e]] = e
		inflow[rn.edge_dst[e]] = int(inflow.get(rn.edge_dst[e], 0)) + 1
		mouth[rn.edge_dst[e]] = maxf(float(mouth.get(rn.edge_dst[e], 0.0)), rn.width[rn.edge_src[e]] * 0.5)
	var all : Array[PackedFloat32Array] = []
	for e0 in ne:
		if rn.edge_kind[e0] != RiverNet.KIND_FALLS:
			continue
		# каскад — ряд участков водопада одной цепочки (вниз по главному притоку). Не RiverNet.falls: там ряд может
		# начаться на боковом притоке и делить низ с водопадом главной реки
		var u := rn.up[rn.edge_src[e0]]
		if u >= 0 and edge_of.has(u) and rn.edge_kind[edge_of[u]] == RiverNet.KIND_FALLS:
			continue
		var run := PackedInt32Array()
		var e := e0
		while e >= 0 and rn.edge_kind[e] == RiverNet.KIND_FALLS and rn.edge_chain[e] == rn.edge_chain[e0]:
			run.append(e)
			of_edge[e] = all.size() + 1
			e = int(edge_of.get(rn.edge_dst[e], -1))
		# уклон участков ряда: падение уровня на метр кривой
		var slope := PackedFloat64Array()
		for r in run:
			var len_m := 0.0
			for q in RiverNet.CURVE_PARTS:
				var o := (r * per + q) * 2
				len_m += Vector2(rn.curve[o + 2] - rn.curve[o], rn.curve[o + 3] - rn.curve[o + 1]).length()
			slope.append((rn.level[rn.edge_src[r]] - rn.level[rn.edge_dst[r]]) / maxf(len_m, 1.0))
		var top := rn.edge_src[e0]
		var skip := 0.0
		if int(inflow.get(top, 0)) != 1:
			skip = slope[0] * (float(mouth.get(top, 0.0)) + MOUTH_M)
		var rows := _rows(rn, run, slope, skip)
		var end := rn.edge_dst[run[run.size() - 1]]
		var to_lake := rn.down[end] < 0
		if height.is_valid() and to_lake:
			_sink(rn, run, rows, height)
		rows[rows.size() - ROW + 1] = rn.floor_level[end] - (UNDER_LAKE_M if to_lake else 0.0)
		var deep := 0.0
		for i in range(0, rows.size() - ROW, ROW):
			deep = maxf(deep, rows[i] - rows[i + ROW] + rows[i + ROW + 2])
		step_max.append(deep)
		all.append(rows)
	count = all.size()
	table.clear()
	var at := count * 2
	for rows in all:
		@warning_ignore("integer_division")
		table.append_array([at, rows.size() / ROW - 1])
		at += rows.size()
	for rows in all:
		table.append_array(rows)


func _rows(rn: RiverNet, run: PackedInt32Array, slope: PackedFloat64Array, skip: float) -> PackedFloat32Array:
	var rng := RandomNumberGenerator.new()
	rng.seed = rn.nodes[rn.edge_src[run[0]]]
	var steps := PackedFloat64Array()
	var z := rn.level[rn.edge_src[run[0]]] - skip
	var drop := z - rn.level[rn.edge_dst[run[run.size() - 1]]]
	var left := drop
	if drop >= BIG_M:
		steps.append(FIRST_M)
		left -= FIRST_M
	var k := maxi(1, roundi(left / STEP_M))
	var w := PackedFloat64Array()
	var sum := 0.0
	for i in k:
		w.append(rng.randf_range(1.0 - STEP_VAR, 1.0 + STEP_VAR))
		sum += w[i]
	for i in k:
		steps.append(left * w[i] / sum)
	var out := PackedFloat32Array()
	var j := 0
	for h in steps:
		while j < run.size() - 1 and z <= rn.level[rn.edge_dst[run[j]]] + 0.01:
			j += 1
		out.append_array([z, minf(slope[j] * FACE_RUN_M, h * FACE_MAX), 0.0])
		z -= h
	out.append_array([rn.level[rn.edge_dst[run[run.size() - 1]]], 0.0, 0.0])
	return out


## Водопад в озеро: ближе к низу склон уходит под воду круче, чем падает уровень реки, и вода висела бы над ним.
## Чаша опускается до склона, но не ниже озера (уровня низа): последняя струя падает прямо в озеро.
func _sink(rn: RiverNet, run: PackedInt32Array, rows: PackedFloat32Array, height: Callable) -> void:
	@warning_ignore("integer_division")
	var n := rows.size() / ROW - 1
	var low := PackedFloat64Array()   # по ступени: наименьший «рельеф + глубина русла» у чаши
	low.resize(n)
	low.fill(INF)
	var per := RiverNet.CURVE_PARTS + 1
	for e in run:
		var s := rn.edge_src[e]
		var d := rn.edge_dst[e]
		for q in RiverNet.CURVE_PARTS:
			var o := (e * per + q) * 2
			var a := Vector2(rn.curve[o], rn.curve[o + 1])
			var b := Vector2(rn.curve[o + 2], rn.curve[o + 3])
			var c := maxi(1, ceili(a.distance_to(b)))
			for k in c:
				var t := float(k) / c
				var f := lerpf(rn.curve_frac[e * per + q], rn.curve_frac[e * per + q + 1], t)
				var z := lerpf(rn.level[s], rn.level[d], f)
				var i := 0
				while i < n - 1 and z <= rows[(i + 1) * ROW]:
					i += 1
				if z > rows[i * ROW] - rows[i * ROW + 1]:
					continue
				var dep := RiverNet.BED_DEPTH_M + lerpf(rn.width[s], rn.width[d], f) * RiverNet.BED_DEPTH_K
				low[i] = minf(low[i], float(height.call(a.lerp(b, t))) + dep - SINK_M)
	var lake := rows[n * ROW]
	var prev := INF
	for i in n - 1:
		var z := rows[(i + 1) * ROW]
		var v := maxf(lake, minf(minf(z, low[i]), prev))
		rows[(i + 1) * ROW + 2] = z - v
		prev = v


## Чаша каскада id глубже дна русла глубиной dep на столько, м; z — уровень реки на этой ступени. У озера вода стоит
## выше обычных FILL глубины — чаша мельче.
func bowl(id: int, z: float, dep: float) -> float:
	return clampf(WADE_M - FILL * dep - lift(id, z - (1.0 - FILL) * dep), 0.0, BOWL_M)


## На сколько поднять воду ступени с уровня lv, чтобы она не была ниже озера, куда течёт река, м.
func lift(id: int, lv: float) -> float:
	return maxf(0.0, table[int(table[id * 2 - 2]) + int(table[id * 2 - 1]) * ROW + 1] - lv)


## Слияние у водопада: одна река уже спустилась в чашу, соседняя ещё нет, дно — по глубокой, а вода — смесь двух.
## Уровень lv над землёй g — не глубже WADE_M, но и не ниже воды спустившейся реки low (INF — предела нет).
static func shallow(lv: float, low: float, g: float) -> float:
	return minf(lv, maxf(low, g + WADE_M))


## Скала 0…1 (0,5 — её край) в dist м от оси: st — ответ at() для дна, bowl_m — глубина чаши (bowl), wide — полуширина с чашей. На обрыве под струёй —
## вся ширина, дно чаши — галька.
static func rock(st: Vector4, bowl_m: float, wide: float, dist: float) -> float:
	if st.z < 0.0:
		return 0.0
	var deep := st.x + bowl_m * st.y
	if dist < wide:
		return 1.0 if st.w > 0.0 else 0.0
	return clampf(0.5 + deep / WALL_K + ROCK_OUT_M - (dist - wide), 0.0, 1.0)


## Ступень каскада id в месте, где прежний уровень реки z; jet — отставание (0 — дно, JET_M — вода);
## foam0 — пена реки без каскада (к ней сходится пена у верха первой ступени и у низа последней):
## x — на сколько опустить, м; y — насколько это середина чаши, 0…1; z — пена 0…1; w — уклон (от края ступени до низа струи большой, в чаше 0).
func at(id: int, z: float, jet: float, foam0: float = 0.0) -> Vector4:
	var o := int(table[id * 2 - 2])
	var n := int(table[id * 2 - 1])
	if z >= table[o] - EDGE_M or z <= table[o + n * ROW] + EDGE_M:
		return Vector4(0.0, 0.0, -1.0, 0.0)
	var i := 0
	while i < n - 1 and z <= table[o + (i + 1) * ROW]:
		i += 1
	var top := table[o + i * ROW]
	var h := top - table[o + (i + 1) * ROW]
	var k := FACE_RUN_M / table[o + i * ROW + 1]   # метров пути на метр прежнего падения
	var x := (top - z) * k
	var pool := h * k - FACE_RUN_M
	var s := clampf((x - jet) / FACE_RUN_M, 0.0, 1.0)
	var u := clampf((x - FACE_RUN_M) / pool, 0.0, 1.0)
	# струя от своего уровня до уровня чаши; h — падение прежнего наклона на ступени
	var off := table[o + i * ROW + 2]
	var fall := h - off + table[o + (i + 1) * ROW + 2]
	var face := lerpf(POOL_FOAM, FACE_FOAM, minf(1.0, fall / LOW_M))
	var foam := face
	if x < jet:
		foam = lerpf(foam0 if i == 0 else POOL_FOAM, face, x / jet)
	elif s >= 1.0 and i == n - 1:
		foam = lerpf(face, foam0, clampf((x - jet - FACE_RUN_M) / (pool - jet), 0.0, 1.0))
	elif s >= 1.0:
		foam = maxf(POOL_FOAM, face * pow(maxf(0.0, 1.0 - (x - jet - FACE_RUN_M) / minf(FOOT_M, pool)), 1.5))
	return Vector4(z - top + off + fall * s, 4.0 * u * (1.0 - u), foam, fall / FACE_RUN_M if s < 1.0 else 0.0)
