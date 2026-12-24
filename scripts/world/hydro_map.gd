class_name HydroMap
extends RefCounted
## Вода всего мира на грубой сетке (этап 7, перенос пробы 7.0 в игру). Считается один раз по сиду, только в памяти.
## Вход — сетка высот n×n (центры клеток шага step_m, строки по y). Шаги:
## 1) заливка по приоритету (8 соседей) → озёра 7.0.2;
## 2) какие озёра оставить, какие прорезать (решение владельца 7.0.3): равнины — прорезать мельче plain_cut_m,
##    горы — оставить глубже mount_keep_m, вода не глубже mount_depth_k·√площади (дно поднимается);
##    болото (равнинная яма со средней глубиной меньше swamp_mean_m) — прорезать до дна; в спущенных равнинных ямах
##    воды нет, река идёт насквозь руслом (решение владельца 2026-12-24);
##    горную яму мельче — прорезать не глубже mount_cut_m, остаток ямы — озеро (решение владельца 2026-12-23);
##    уровень ямы не ниже озера дальше по стоку, иначе её прорез прошёл бы сквозь то озеро ниже его воды;
## 3) поверхность стока S (вода озёр, дно прорезов);
## 4) сток (7.0.4): самый крутой спуск, на плоском и в озёрах — дерево заливки к выходу; водосбор, км².
## Пока не подключено к миру (шаг 7.0.8 — замер и сверка с пробой).

## Уровень моря: всё не выше — море (и край карты).
var sea_level: float = 0.0
## Низина ниже уровня моря вдали от моря — море, если не меньше этой площади, км² (внутреннее море, шаг 7.1 В);
## меньшие — обычные ямы (озеро или прорез).
var inland_sea_min_km2: float = 10.0
## Равнинные ямы мельче этого — прорезать, м.
var plain_cut_m: float = 1.0
## Болота: равнинные ямы со средней глубиной меньше этого — прорезать, м.
var swamp_mean_m: float = 1.0
## Горное озеро оставить, если глубже, м.
var mount_keep_m: float = 40.0
## Прорез горной ямы не глубже, м; что глубже — остаётся озером.
var mount_cut_m: float = 8.0
## Глубина воды горного озера не больше этой доли от √площади.
var mount_depth_k: float = 0.1
## Горы: в радиусе mount_radius_cells клеток есть высота от mount_height_m, а уровень озера от mount_lake_min_m.
var mount_height_m: float = 500.0
var mount_radius_cells: int = 16
var mount_lake_min_m: float = 100.0

var n: int = 0
var step_m: float = 64.0
## Сырые высоты.
var h: PackedFloat64Array
## Море и край карты (сюда стекает всё).
var seed_mask: PackedByteArray
## Поверхность стока: вода озёр, дно прорезов, иначе рельеф.
var surface: PackedFloat64Array
## Глубина воды озёр (0 — не озеро), прорез, подъём дна.
var water: PackedFloat64Array
var cut: PackedFloat64Array
var raised: PackedFloat64Array
## Куда стекает клетка (-1 — море/край) и водосбор, км².
var receiver: PackedInt32Array
var accum: PackedFloat64Array
## Время шагов, с.
var times: Dictionary = {}

const _DY: Array[int] = [-1, -1, -1, 0, 0, 1, 1, 1]
const _DX: Array[int] = [-1, 0, 1, -1, 1, -1, 0, 1]

func build(heights: PackedFloat64Array, size: int, step: float) -> void:
	n = size
	step_m = step
	h = heights
	var nn := n * n
	var t0 := Time.get_ticks_usec()
	seed_mask = _sea_cells()
	for i in n:
		seed_mask[i] = 1
		seed_mask[(n - 1) * n + i] = 1
		seed_mask[i * n] = 1
		seed_mask[i * n + n - 1] = 1
	# 1) Заливка по сырой высоте: порядок, родитель, уровень заливки.
	var parent := PackedInt32Array()
	var order := PackedInt32Array()
	_flood(h, true, parent, order)
	var fill := h.duplicate()
	for c in order:
		var p := parent[c]
		if p >= 0 and fill[p] > fill[c]:
			fill[c] = fill[p]
	times["заливка"] = _lap(t0)
	t0 = Time.get_ticks_usec()
	# 2) Озёра: связные области (8 соседей), уровень, дно, площадь; горы.
	var lab := PackedInt32Array()
	lab.resize(nn)
	var lk_s := PackedFloat64Array([0.0])
	var lk_min := PackedFloat64Array([0.0])
	var lk_mean := PackedFloat64Array([0.0])
	var lk_cells := PackedInt32Array([0])
	var queue := PackedInt32Array()
	queue.resize(nn)
	for s in nn:
		if lab[s] != 0 or not (fill[s] > h[s] and fill[s] > sea_level):
			continue
		var cur := lk_s.size()
		lab[s] = cur
		var qh := 0
		var qt := 1
		queue[0] = s
		var smax := -INF
		var hmin := INF
		var hsum := 0.0
		while qh < qt:
			var idx := queue[qh]
			qh += 1
			smax = maxf(smax, fill[idx])
			hmin = minf(hmin, h[idx])
			hsum += h[idx]
			@warning_ignore("integer_division")
			var y := idx / n
			var x := idx - y * n
			for d in 8:
				var yy := y + _DY[d]
				var xx := x + _DX[d]
				if yy < 0 or yy >= n or xx < 0 or xx >= n:
					continue
				var k := yy * n + xx
				if lab[k] == 0 and fill[k] > h[k] and fill[k] > sea_level:
					lab[k] = cur
					queue[qt] = k
					qt += 1
		lk_s.append(smax)
		lk_min.append(hmin)
		lk_mean.append(smax - hsum / qt)
		lk_cells.append(qt)
	var nl := lk_s.size()
	var mz := _mount_zone()
	var mount := PackedByteArray()
	mount.resize(nl)
	for i in nn:
		if lab[i] > 0 and mz[i] == 1:
			mount[lab[i]] = 1
	# Уровень каждого озера и предел глубины воды.
	var level := PackedFloat64Array()
	level.resize(nl)
	var cap := PackedFloat64Array()
	cap.resize(nl)
	# спущенные равнинные ямы: воды в них нет
	var dry := PackedByteArray()
	dry.resize(nl)
	var cell_m2 := step_m * step_m
	for l in range(1, nl):
		var is_mount := mount[l] == 1 and lk_s[l] >= mount_lake_min_m
		var depth := lk_s[l] - lk_min[l]
		var keep := depth > mount_keep_m if is_mount else (depth > plain_cut_m and lk_mean[l] >= swamp_mean_m)
		if keep:
			level[l] = lk_s[l]
		elif is_mount:
			level[l] = maxf(lk_min[l], lk_s[l] - mount_cut_m)
		else:
			level[l] = lk_min[l]
			dry[l] = 1
		cap[l] = mount_depth_k * sqrt(lk_cells[l] * cell_m2) if is_mount else INF
	# Вниз по стоку уровни не растут: яма не ниже озёр на своём пути к морю. Порядок заливки — от моря вверх,
	# в каждую яму она входит через одну клетку, поэтому нижние озёра к этому времени уже посчитаны.
	var below := PackedFloat64Array()
	below.resize(nn)
	var seen := PackedByteArray()
	seen.resize(nl)
	for c in order:
		var p := parent[c]
		var b := below[p] if p >= 0 else -INF
		var l := lab[c]
		if l > 0:
			if seen[l] == 0:
				seen[l] = 1
				level[l] = maxf(level[l], b)
			b = level[l]
		below[c] = b
	times["озёра"] = _lap(t0)
	t0 = Time.get_ticks_usec()
	# 3) Поверхность: дно (поднятое), вода, затем прорез выходов вниз по дереву заливки.
	var hb := h.duplicate()
	var g := h.duplicate()
	for i in nn:
		var l := lab[i]
		if l > 0:
			hb[i] = maxf(h[i], level[l] - cap[l])
			g[i] = maxf(hb[i], level[l])
	var on := PackedByteArray()
	on.resize(nn)
	for i in nn:
		if seed_mask[i] == 1:
			continue
		@warning_ignore("integer_division")
		var y := i / n
		var x := i - y * n
		var lowest := INF
		for d in 8:
			var yy := y + _DY[d]
			var xx := x + _DX[d]
			if yy >= 0 and yy < n and xx >= 0 and xx < n:
				lowest = minf(lowest, g[yy * n + xx])
		if lowest >= g[i]:
			on[i] = 1
	surface = g.duplicate()
	for j in range(nn - 1, -1, -1):
		var c := order[j]
		if on[c] == 1:
			var p := parent[c]
			if p >= 0:
				if surface[c] < surface[p]:
					surface[p] = surface[c]
				on[p] = 1
	water = PackedFloat64Array()
	water.resize(nn)
	cut = PackedFloat64Array()
	cut.resize(nn)
	raised = PackedFloat64Array()
	raised.resize(nn)
	for i in nn:
		if lab[i] > 0 and dry[lab[i]] == 0:
			water[i] = maxf(g[i] - hb[i], 0.0)
		cut[i] = maxf(h[i] - surface[i], 0.0)
		raised[i] = hb[i] - h[i]
	times["прорез"] = _lap(t0)
	t0 = Time.get_ticks_usec()
	# 4) Сток по поверхности: заливка (порядок и родитель для плоского), самый крутой спуск, водосбор.
	_flood(surface, false, parent, order)
	receiver = PackedInt32Array()
	receiver.resize(nn)
	var diag := sqrt(2.0)
	for i in nn:
		if seed_mask[i] == 1:
			receiver[i] = -1
			continue
		if water[i] > 0.0:
			receiver[i] = parent[i]
			continue
		@warning_ignore("integer_division")
		var y := i / n
		var x := i - y * n
		var best := 0.0
		var r := -1
		for d in 8:
			var yy := y + _DY[d]
			var xx := x + _DX[d]
			if yy < 0 or yy >= n or xx < 0 or xx >= n:
				continue
			var k := yy * n + xx
			var sl := surface[i] - surface[k]
			if _DY[d] != 0 and _DX[d] != 0:
				sl /= diag
			if sl > best:
				best = sl
				r = k
		receiver[i] = r if r >= 0 else parent[i]
	accum = PackedFloat64Array()
	accum.resize(nn)
	for i in nn:
		accum[i] = 0.0 if seed_mask[i] == 1 else 1.0
	for j in range(nn - 1, -1, -1):
		var c := order[j]
		var p := receiver[c]
		if p >= 0:
			accum[p] += accum[c]
	var km2 := cell_m2 / 1e6
	for i in nn:
		accum[i] *= km2
	times["сток"] = _lap(t0)


## Заливка по приоритету от моря и края. by_index: при равной высоте раньше меньший номер клетки,
## иначе — кто раньше попал в очередь. Ключ соседа: by_index — его высота, иначе max(его высота, текущий уровень).
## Куча (ключ, второй ключ при равенстве, клетка) — прямо в цикле, в локальных массивах (так быстрее вызовов).
## Соседи внутренних клеток — сдвигами номера без проверки края (клетки края — затравки, их обходим с проверкой).
func _flood(z: PackedFloat64Array, by_index: bool, parent: PackedInt32Array, order: PackedInt32Array) -> void:
	var nn := n * n
	parent.resize(nn)
	parent.fill(-1)
	order.resize(nn)
	var done := seed_mask.duplicate()
	var hk := PackedFloat64Array()
	hk.resize(nn)
	var hs := PackedInt64Array()
	hs.resize(nn)
	var hv := PackedInt32Array()
	hv.resize(nn)
	var hn := 0
	var off := PackedInt32Array([-n - 1, -n, -n + 1, -1, 1, n - 1, n, n + 1])
	var cnt := 0
	var oi := 0
	for i in nn:
		if seed_mask[i] == 1:
			hn = _heap_push(hk, hs, hv, hn, z[i], i if by_index else cnt, i)
			cnt += 1
	while hn > 0:
		var lvl := hk[0]
		var idx := hv[0]
		# Выборка: последний элемент — в корень и вниз.
		hn -= 1
		if hn > 0:
			var key := hk[hn]
			var sec := hs[hn]
			var val := hv[hn]
			var i := 0
			var half := hn >> 1
			while i < half:
				var c := 2 * i + 1
				var ck := hk[c]
				var cs := hs[c]
				var r := c + 1
				if r < hn:
					var rk := hk[r]
					if rk < ck or (rk == ck and hs[r] < cs):
						c = r
						ck = rk
						cs = hs[r]
				if key < ck or (key == ck and sec < cs):
					break
				hk[i] = ck
				hs[i] = cs
				hv[i] = hv[c]
				i = c
			hk[i] = key
			hs[i] = sec
			hv[i] = val
		order[oi] = idx
		oi += 1
		var col := idx % n
		var inner := idx >= n and idx < nn - n and col != 0 and col != n - 1
		for d in 8:
			var k := idx + off[d]
			if not inner:
				@warning_ignore("integer_division")
				var yy := idx / n + _DY[d]
				var xx := col + _DX[d]
				if yy < 0 or yy >= n or xx < 0 or xx >= n:
					continue
				k = yy * n + xx
			if done[k] == 1:
				continue
			done[k] = 1
			parent[k] = idx
			var key2 := z[k]
			var sec2 := k
			if not by_index:
				if key2 < lvl:
					key2 = lvl
				sec2 = cnt
				cnt += 1
			# Вставка: вверх от конца.
			var j := hn
			hn += 1
			while j > 0:
				var p := (j - 1) >> 1
				var pk := hk[p]
				if pk < key2 or (pk == key2 and hs[p] < sec2):
					break
				hk[j] = pk
				hs[j] = hs[p]
				hv[j] = hv[p]
				j = p
			hk[j] = key2
			hs[j] = sec2
			hv[j] = k


static func _heap_push(hk: PackedFloat64Array, hs: PackedInt64Array, hv: PackedInt32Array, hn: int,
		key: float, sec: int, val: int) -> int:
	var i := hn
	while i > 0:
		var p := (i - 1) >> 1
		var pk := hk[p]
		if pk < key or (pk == key and hs[p] < sec):
			break
		hk[i] = pk
		hs[i] = hs[p]
		hv[i] = hv[p]
		i = p
	hk[i] = key
	hs[i] = sec
	hv[i] = val
	return hn + 1


## Клетки гор: в квадрате ±mount_radius_cells есть высота от mount_height_m (с переносом через край, как в пробе).
## Скользящий счёт «высоких» клеток по столбцу, затем по строке.
func _mount_zone() -> PackedByteArray:
	var nn := n * n
	var rr := mount_radius_cells
	var col := PackedInt32Array()
	col.resize(nn)
	for x in n:
		var cnt := 0
		for s in range(-rr, rr + 1):
			if h[((s + n) % n) * n + x] >= mount_height_m:
				cnt += 1
		for y in n:
			col[y * n + x] = cnt
			if h[((y + rr + 1) % n) * n + x] >= mount_height_m:
				cnt += 1
			if h[((y - rr + n) % n) * n + x] >= mount_height_m:
				cnt -= 1
	var out := PackedByteArray()
	out.resize(nn)
	for y in n:
		var row := y * n
		var cnt := 0
		for s in range(-rr, rr + 1):
			cnt += col[row + (s + n) % n]
		for x in n:
			if cnt > 0:
				out[row + x] = 1
			cnt += col[row + (x + rr + 1) % n] - col[row + (x - rr + n) % n]
	return out


func _lap(t0: int) -> float:
	return (Time.get_ticks_usec() - t0) / 1e6


## Море: клетки не выше sea_level, связанные (8 соседей) с краем карты или в связной области
## не меньше inland_sea_min_km2. Край карты сюда не входит (его метит build).
func _sea_cells() -> PackedByteArray:
	var nn := n * n
	var mask := PackedByteArray()
	mask.resize(nn)
	var seen := PackedByteArray()
	seen.resize(nn)
	var queue := PackedInt32Array()
	queue.resize(nn)
	var min_cells := inland_sea_min_km2 * 1e6 / (step_m * step_m)
	for s in nn:
		if seen[s] == 1 or h[s] > sea_level:
			continue
		seen[s] = 1
		queue[0] = s
		var qh := 0
		var qt := 1
		var edge := false
		while qh < qt:
			var idx := queue[qh]
			qh += 1
			@warning_ignore("integer_division")
			var y := idx / n
			var x := idx - y * n
			if y == 0 or x == 0 or y == n - 1 or x == n - 1:
				edge = true
			for d in 8:
				var yy := y + _DY[d]
				var xx := x + _DX[d]
				if yy < 0 or yy >= n or xx < 0 or xx >= n:
					continue
				var k := yy * n + xx
				if seen[k] == 0 and h[k] <= sea_level:
					seen[k] = 1
					queue[qt] = k
					qt += 1
		if edge or qt >= min_cells:
			for j in qt:
				mask[queue[j]] = 1
	return mask
