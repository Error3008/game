extends RefCounted
## Озёра мира (этап 7.3, шаг А): список озёр и карта уровня по сетке прохода воды (64 м). Только в памяти.
## Озеро — связанные (8 соседей) клетки с водой (HydroMap.water > 0) одного уровня, кроме моря. Гладь — ровная плоскость на
## уровне озера, лишнее закрывает рельеф (как у моря); карта нужна, чтобы вода не появлялась в чужих ямах:
## в клетках озера и в кольце RING клеток вокруг (берег между центрами клеток) — уровень озера, иначе NO_LAKE.

## «Озера нет» в карте уровня, м.
const NO_LAKE := -10000.0
## Кольцо вокруг клеток озера, клеток.
const RING := 1
## Клетки одного озера — с одним уровнем (каскад озёр рядом — разные озёра), м.
const SAME_M := 0.01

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
var build_time : float = 0.0


func build(hm: RefCounted) -> void:
	var t0 := Time.get_ticks_usec()
	n = int(hm.get("n"))
	step_m = float(hm.get("step_m"))
	var water : PackedFloat64Array = hm.get("water")
	var surf : PackedFloat64Array = hm.get("surface")
	var seeds : PackedByteArray = hm.get("seed_mask")
	var nn := n * n
	id.resize(nn)
	id.fill(-1)
	level.clear()
	area_km2.clear()
	max_depth.clear()
	cells.clear()
	spread.clear()
	box.clear()
	var stack := PackedInt32Array()
	var cell_km2 := step_m * step_m / 1e6
	for i0 in nn:
		if id[i0] >= 0 or water[i0] <= 0.0 or seeds[i0] == 1:
			continue
		var li := level.size()
		var lo := INF
		var hi := -INF
		var dep := 0.0
		var c := 0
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
					if id[j] < 0 and water[j] > 0.0 and seeds[j] == 0 and absf(surf[j] - surf[i]) < SAME_M:
						id[j] = li
						stack.append(j)
		level.append(hi)
		spread.append(hi - lo)
		area_km2.append(c * cell_km2)
		max_depth.append(dep)
		cells.append(c)
		box.append_array(bx)
	count = level.size()
	# карта уровня: клетки озера и кольцо вокруг (не море); у двух озёр рядом — выше
	map.resize(nn)
	map.fill(NO_LAKE)
	for i in nn:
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
				if seeds[j] == 1:
					continue
				if (id[j] < 0 or j == i) and lv > map[j]:
					map[j] = lv
	build_time = (Time.get_ticks_usec() - t0) / 1e6


## Уровень глади озера в точке (м мира), NO_LAKE — озера нет. Озеро достаёт только до центров клеток, соседних
## с его собственными (доля > 0, как share_at, но по каждому озеру отдельно): иначе у каскада доля нижнего озера
## продолжала бы верхнее за перевал — стена воды над склоном (этап 7.3Е, шаг 3). Два озера — выше. В клетке моря озера нет.
func level_at(p: Vector2) -> float:
	var x := clampi(floori(p.x / step_m), 0, n - 1)
	var y := clampi(floori(p.y / step_m), 0, n - 1)
	if map[y * n + x] <= NO_LAKE:
		return NO_LAKE
	var fx := p.x / step_m - 0.5
	var fy := p.y / step_m - 0.5
	var x0 := floori(fx)
	var y0 := floori(fy)
	var tx := fx - x0
	var ty := fy - y0
	var lv := NO_LAKE
	for k in 4:
		var c := clampi(y0 + (k >> 1), 0, n - 1) * n + clampi(x0 + (k & 1), 0, n - 1)
		if id[c] >= 0 and (tx if (k & 1) == 1 else 1.0 - tx) * (ty if (k >> 1) == 1 else 1.0 - ty) > 0.0:
			lv = maxf(lv, map[c])
	return lv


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
## [3] где начинаются признаки «клетка озера» (по байту на клетку, 4 в uint); n = 0 — озёр нет.
func gpu_bytes() -> PackedByteArray:
	var head := PackedInt32Array([n if count > 0 else 0, 0, 4, 4 + n * n])
	var hb := head.to_byte_array()
	hb.encode_float(4, step_m)
	if count == 0:
		return hb
	var flags := PackedByteArray()
	flags.resize(ceili(n * n / 4.0) * 4)
	for i in n * n:
		flags[i] = 1 if id[i] >= 0 else 0
	hb.append_array(map.to_byte_array())
	hb.append_array(flags)
	return hb


func memory_bytes() -> int:
	return id.size() * 4 + map.size() * 4 + count * 4 * 10
