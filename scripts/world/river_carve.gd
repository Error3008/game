extends RefCounted
## Прорез русел в рельефе (этап 7.2, шаг А): по готовым рекам (river_net.gd) — куски плавной линии
## и сетка поиска; cut_grid / cut_at говорят, на сколько опустить землю в точке. Только в памяти.
## Правило 7.0.7: дно = уровень воды − (1 + W/50), борта 1:2; врез не глубже нужного в центре и сходит
## бортом (иначе на склонах круче 1:2 срезается гора); врез точки — от ближайшего места каждой цепочки
## (главный приток продолжает цепочку), по цепочкам — наибольший.
## Кусок — четверть кривой участка; на его концах: дно, полуширина, врез в центре (по доле длины дуги:
## узел-начало → середина участка → узел-конец). Читается из нескольких потоков сразу (только чтение).

const RiverNet := preload("res://scripts/world/river_net.gd")
## Сторона клетки сетки поиска, м.
const CELL_M := 128.0
## Борт 1:2 — на 1 м вверх 2 м вбок.
const BANK_K := 0.5
## Полей на кусок: x0, y0, x1, y1, дно0, дно1, полуширина0, полуширина1, врез0, врез1.
const F := 10

## Кусков (с врезом > 0 хотя бы на одном конце; куски без вреза ничего не режут и не хранятся).
var count : int = 0
var piece := PackedFloat32Array()
## Цепочка куска (номер её верхнего участка в RiverNet).
var chain := PackedInt32Array()
## Сетка поиска: grid_n × grid_n клеток по CELL_M; в клетке — куски, чья цепочка может резать в ней.
## Кусок ставится в клетки своего прямоугольника, расширенного на досягаемость цепочки (наибольшая
## по её кускам: полуширина + врез / BANK_K) — так ближайший кусок цепочки всегда среди найденных.
var grid_n : int = 0
var cell_start := PackedInt32Array()
var cell_items := PackedInt32Array()
## Наибольший врез в центре, м; время сборки, с.
var max_cut : float = 0.0
var build_time : float = 0.0


func build(rn: RiverNet, world_size: float) -> void:
	var t0 := Time.get_ticks_usec()
	var ne := rn.edge_count()
	var per := RiverNet.CURVE_PARTS + 1
	piece.clear()
	chain.clear()
	var reach_of := {}   # цепочка → досягаемость, м
	for e in ne:
		var s := rn.edge_src[e]
		var d := rn.edge_dst[e]
		var fm := rn.curve_frac[e * per + 2]
		var cs := rn.carve[s]
		var cm := rn.carve_mid[e]
		var cd := rn.carve[d]
		if cs <= 0.0 and cm <= 0.0 and cd <= 0.0:
			continue
		var ch := rn.edge_chain[e]
		for q in RiverNet.CURVE_PARTS:
			var f0 := rn.curve_frac[e * per + q]
			var f1 := rn.curve_frac[e * per + q + 1]
			var c0 := _cut_along(cs, cm, cd, fm, f0)
			var c1 := _cut_along(cs, cm, cd, fm, f1)
			if c0 <= 0.0 and c1 <= 0.0:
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
			var r := maxf(w0, w1) * 0.5 + maxf(c0, c1) / BANK_K
			reach_of[ch] = maxf(float(reach_of.get(ch, 0.0)), r)
			max_cut = maxf(max_cut, maxf(c0, c1))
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
	var k := 0
	for ch: int in order:
		for p: int in order[ch]:
			for f in F:
				np[k * F + f] = piece[p * F + f]
			nc[k] = ch
			k += 1
	piece = np
	chain = nc


## Всё для видеокарты одним буфером (uint): [0] кусков, [1] grid_n, [2..5] — где начинаются cell_start,
## cell_items, piece (биты float), chain; затем сами массивы. Пусто (count 0) — 8 нулей.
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
	var out := head.to_byte_array()
	out.append_array(cell_start.to_byte_array())
	out.append_array(cell_items.to_byte_array())
	out.append_array(piece.to_byte_array())
	out.append_array(chain.to_byte_array())
	return out


## Врез в центре по доле длины дуги f: узел-начало (0) → середина (fm) → узел-конец (1).
static func _cut_along(cs: float, cm: float, cd: float, fm: float, f: float) -> float:
	if f <= fm:
		return lerpf(cs, cm, f / maxf(fm, 1e-6))
	return lerpf(cm, cd, (f - fm) / maxf(1.0 - fm, 1e-6))


## Байт в памяти (массивы данных).
func memory_bytes() -> int:
	return piece.size() * 4 + chain.size() * 4 + cell_start.size() * 4 + cell_items.size() * 4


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
## (номер точки iy · side + ix). Ответ — 2 · side² чисел: врезы, затем «внутри русла» (как у cut_at).
## Пустой массив — в этом квадрате ничего не режется.
func cut_grid(ox: float, oy: float, side: int, step: float, heights: PackedFloat32Array) -> PackedFloat32Array:
	var span := (side - 1) * step
	var cand := pieces_in_rect(ox, oy, ox + span, oy + span)
	var out := PackedFloat32Array()
	if cand.is_empty():
		return out
	# цепочки кандидатов — местные номера 0..k-1
	var local := {}
	var cand_chain := PackedInt32Array()
	cand_chain.resize(cand.size())
	for j in cand.size():
		var ch := chain[cand[j]]
		if not local.has(ch):
			local[ch] = local.size()
		cand_chain[j] = int(local[ch])
	var k := local.size()
	var best_d2 := PackedFloat64Array()
	var best_j := PackedInt32Array()
	var best_t := PackedFloat64Array()
	best_d2.resize(k)
	best_j.resize(k)
	best_t.resize(k)
	var nn := side * side
	out.resize(nn * 2)
	var any := false
	for iy in side:
		var y := oy + iy * step
		for ix in side:
			var x := ox + ix * step
			best_d2.fill(INF)
			_nearest(x, y, cand, cand_chain, best_d2, best_j, best_t)
			var c := _cut_from(x, y, heights[iy * side + ix], cand, best_d2, best_j, best_t)
			out[iy * side + ix] = c.x
			out[nn + iy * side + ix] = c.y
			if c.x > 0.0:
				any = true
	if not any:
		out.clear()
	return out


## Врез и русло в одной точке (x, y) при высоте рельефа h: Vector2(врез, м; насколько точка внутри
## русла, м — полуширина − расстояние до линии, > 0 — в русле; -INF — рек рядом нет).
func cut_at(x: float, y: float, h: float) -> Vector2:
	var cand := pieces_in_rect(x, y, x, y)
	if cand.is_empty():
		return Vector2(0.0, -INF)
	var local := {}
	var cand_chain := PackedInt32Array()
	cand_chain.resize(cand.size())
	for j in cand.size():
		var ch := chain[cand[j]]
		if not local.has(ch):
			local[ch] = local.size()
		cand_chain[j] = int(local[ch])
	var best_d2 := PackedFloat64Array()
	var best_j := PackedInt32Array()
	var best_t := PackedFloat64Array()
	best_d2.resize(local.size())
	best_j.resize(local.size())
	best_t.resize(local.size())
	best_d2.fill(INF)
	_nearest(x, y, cand, cand_chain, best_d2, best_j, best_t)
	return _cut_from(x, y, h, cand, best_d2, best_j, best_t)


## Ближайший кусок каждой цепочки к точке: квадрат расстояния, номер среди кандидатов, доля на куске.
func _nearest(x: float, y: float, cand: PackedInt32Array, cand_chain: PackedInt32Array,
		best_d2: PackedFloat64Array, best_j: PackedInt32Array, best_t: PackedFloat64Array) -> void:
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
		var d2 := ex * ex + ey * ey
		var kk := cand_chain[j]
		if d2 < best_d2[kk]:
			best_d2[kk] = d2
			best_j[kk] = j
			best_t[kk] = t


## Врез по ближайшим местам цепочек: Vector2(наибольший по цепочкам врез; наибольшее «внутри русла»,
## м — полуширина − расстояние, по всем цепочкам).
func _cut_from(_x: float, _y: float, h: float, cand: PackedInt32Array, best_d2: PackedFloat64Array,
		best_j: PackedInt32Array, best_t: PackedFloat64Array) -> Vector2:
	var cut := 0.0
	var inside := -INF
	for kk in best_d2.size():
		if best_d2[kk] == INF:
			continue
		var o := cand[best_j[kk]] * F
		var t := best_t[kk]
		var hw := lerpf(piece[o + 6], piece[o + 7], t)
		var dist := sqrt(best_d2[kk])
		inside = maxf(inside, hw - dist)
		var side := maxf(0.0, dist - hw) * BANK_K
		var c := lerpf(piece[o + 8], piece[o + 9], t) - side
		if c <= cut:
			continue
		var bed := lerpf(piece[o + 4], piece[o + 5], t)
		c = minf(c, h - (bed + side))
		if c > cut:
			cut = c
	return Vector2(cut, inside)
