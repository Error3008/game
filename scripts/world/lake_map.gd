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
## Дотягивание до берега (extend): плитка, м; плиток в стороне квадрата между центрами клеток; мельче этого у границы
## квадрата, м, — не дотягивать; залив больше стольких плиток или дальше стольких шагов от озера — не залив, а чужой склон.
const TILE_M := 4.0
const TILES := 16
const EXT_MIN_M := 0.1
const EXT_MAX_TILES := 400
const EXT_MAX_STEPS := 32
## Глубже — уже не залив: склон за перевалом (отбор раньше, чем разлив дойдёт до предела), м.
const EXT_MAX_DEPTH_M := 12.0
## Чем кончился разлив: ушёл за предел, замкнулся берегом, не хватило высот.
enum {OPEN, CLOSED, WAIT}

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
## Заливы за границей квадратов (extend): номер квадрата по возрастанию (y · n + x клетки его верхнего левого центра),
## его уровень и маска плиток TILES × TILES (по 8 чисел на квадрат, бит = плитка); ext_flag — по квадрату: есть ли залив.
var ext_key := PackedInt32Array()
var ext_level := PackedFloat32Array()
var ext_mask := PackedInt32Array()
var ext_flag := PackedByteArray()
## Заливов принято / отвергнуто: вода ушла бы дальше предела или к другому озеру.
var ext_ok : int = 0
var ext_open : int = 0
var ext_time : float = 0.0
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
	ext_key.clear()
	ext_level.clear()
	ext_mask.clear()
	ext_flag.resize(nn)
	ext_flag.fill(0)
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


## Дотянуть озёра до берега. Озеро кончается на линиях между центрами клеток (level_at), а берег местами на несколько
## метров дальше — вода обрывалась стенкой. От таких мест вода разливается по плиткам TILE_M ниже уровня озера (земля —
## с прорезом русел); если разлив замкнулся берегом — это залив, уровень озера действует и в нём (и на плитку вокруг, чтобы
## гладь дошла до земли). Не замкнулся (склон за перевалом, русло вниз, другое озеро) — всё остаётся как было.
## heights(sections, k, t0, step) — высоты рельефа по отрезкам (WorldWater._section_heights); carve — RiverCarve или null.
func extend(heights: Callable, carve: RefCounted) -> void:
	var t0 := Time.get_ticks_usec()
	ext_ok = 0
	ext_open = 0
	# границы: сухой квадрат рядом с озёрным; ряд плиток вдоль общей стороны
	var top := PackedFloat32Array()   # уровень озера в квадрате (NO_LAKE — сухой)
	top.resize(n * n)
	top.fill(NO_LAKE)
	for i in n * n:
		if id[i] < 0:
			continue
		@warning_ignore("integer_division")
		var y := i / n
		var x := i - y * n
		for q : int in [i, i - 1 if x > 0 else i, i - n if y > 0 else i, i - n - 1 if x > 0 and y > 0 else i]:
			top[q] = maxf(top[q], map[i])
	var sec := PackedFloat32Array()
	var side := PackedInt32Array()   # по отрезку: первая плитка x, y, шаг по x (иначе по y), квадрат озера
	for y in range(1, n - 2):
		for x in range(1, n - 2):
			var i := y * n + x
			if top[i] <= NO_LAKE:
				continue
			var bx := x * TILES + 8
			var by := y * TILES + 8
			for k in 4:
				if top[i + [-1, 1, -n, n][k]] > NO_LAKE:
					continue
				var tx : int = bx + [-1, TILES, 0, 0][k]
				var ty : int = by + [0, 0, -1, TILES][k]
				sec.append_array([(tx + 0.5) * TILE_M, (ty + 0.5) * TILE_M, 1.0 if k >= 2 else 0.0, 0.0 if k >= 2 else 1.0])
				side.append_array([tx, ty, 1 if k >= 2 else 0, i])
	var h : PackedFloat32Array = heights.call(sec, TILES, 0.0, TILE_M)
	if h.size() < sec.size() / 4 * TILES:
		return
	var seeds := []   # [плитка, уровень]
	for s in side.size() / 4:
		var lv := top[side[s * 4 + 3]]
		for j in TILES:
			if h[s * TILES + j] < lv - EXT_MIN_M:
				var hz := side[s * 4 + 2] == 1
				seeds.append([Vector2i(side[s * 4] + (j if hz else 0), side[s * 4 + 1] + (0 if hz else j)), lv])
	# разлив; высоты квадратов досчитываются пачками, пока каждому хватит
	var ground := {}
	var done := {}   # плитка -> уровень разлива, который её уже занял или отверг
	var got := {}    # квадрат -> [уровень, маска]
	while not seeds.is_empty():
		var need := {}
		var later := []
		var wait := {}   # плитки разливов, которым не хватило высот: их семена второй раз не разливать
		for sd : Array in seeds:
			if done.get(sd[0], NAN) == sd[1] or wait.get(sd[0], NAN) == sd[1]:
				continue
			var fl := _flood(sd[0], sd[1], top, ground, need, carve)
			if fl[0] == WAIT:
				later.append(sd)
				for t : Vector2i in fl[1]:
					wait[t] = sd[1]
				continue
			for t : Vector2i in fl[1]:
				done[t] = sd[1]
			if fl[0] == CLOSED and _claim(fl[1], sd[1], top, got):
				ext_ok += 1
			else:
				ext_open += 1
		if not need.is_empty() and not _fetch(need, ground, heights):
			break
		seeds = later
	var keys := got.keys()
	keys.sort()
	for q : int in keys:
		ext_key.append(q)
		ext_level.append(got[q][0])
		ext_mask.append_array(got[q][1])
		ext_flag[q] = 1
	ext_time = (Time.get_ticks_usec() - t0) / 1e6


static func _tile_quad(t: Vector2i, nn: int) -> int:
	return ((t.y - 8) >> 4) * nn + ((t.x - 8) >> 4)


## Разлив от плитки: [OPEN / CLOSED / WAIT — не хватило высот (квадраты добавлены в need), плитки].
func _flood(from: Vector2i, lv: float, top: PackedFloat32Array, ground: Dictionary, need: Dictionary, carve: RefCounted) -> Array:
	var seen := {from: true}
	var tiles : Array[Vector2i] = [from]
	var steps := PackedInt32Array([0])
	var missing := false
	var i := 0
	while i < tiles.size():
		var t := tiles[i]
		if steps[i] >= EXT_MAX_STEPS or tiles.size() > EXT_MAX_TILES:
			return [OPEN, tiles]
		for dy in range(-1, 2):
			for dx in range(-1, 2):
				var u := t + Vector2i(dx, dy)
				if seen.has(u):
					continue
				seen[u] = true
				if u.x < 8 or u.y < 8 or u.x >= n * TILES - 8 or u.y >= n * TILES - 8:
					return [OPEN, tiles]
				var q := _tile_quad(u, n)
				if top[q] > NO_LAKE:
					# в своё озеро или под озеро выше — можно; озеро ниже — вода утекла бы в него
					if top[q] < lv - SAME_M:
						return [OPEN, tiles]
					continue
				if not ground.has(q):
					need[q] = true
					missing = true
					continue
				var g : float = ground[q][((u.y - 8) & 15) * TILES + ((u.x - 8) & 15)]
				# врез русла нужен, только где без него суша
				if g >= lv and carve != null:
					g -= (carve.call("cut_at", (u.x + 0.5) * TILE_M, (u.y + 0.5) * TILE_M, g) as Vector2).x
				if g < lv - EXT_MAX_DEPTH_M:
					return [OPEN, tiles]
				if g < lv:
					tiles.append(u)
					steps.append(steps[i] + 1)
		i += 1
	return [WAIT if missing else CLOSED, tiles]


## Записать залив (с плиткой вокруг) в маски; false — квадрат уже занят заливом другого уровня.
func _claim(tiles: Array[Vector2i], lv: float, top: PackedFloat32Array, got: Dictionary) -> bool:
	var all := {}
	for t in tiles:
		for dy in range(-1, 2):
			for dx in range(-1, 2):
				var u := t + Vector2i(dx, dy)
				var q := _tile_quad(u, n)
				if top[q] > NO_LAKE:
					continue
				if got.has(q) and got[q][0] != lv:
					return false
				all[u] = q
	for u : Vector2i in all:
		var q : int = all[u]
		if not got.has(q):
			var m := PackedInt32Array()
			m.resize(8)
			got[q] = [lv, m]
		var b := ((u.y - 8) & 15) * TILES + ((u.x - 8) & 15)
		got[q][1][b >> 5] |= 1 << (b & 31)
	return true


## Высоты рельефа (без прореза русел) по плиткам квадратов.
func _fetch(need: Dictionary, ground: Dictionary, heights: Callable) -> bool:
	var sec := PackedFloat32Array()
	for q : int in need:
		@warning_ignore("integer_division")
		var y := q / n
		var x := q - y * n
		for r in TILES:
			sec.append_array([(x * TILES + 8.5) * TILE_M, (y * TILES + 8.5 + r) * TILE_M, 1.0, 0.0])
	var h : PackedFloat32Array = heights.call(sec, TILES, 0.0, TILE_M)
	if h.size() < need.size() * TILES * TILES:
		return false
	var o := 0
	for q : int in need:
		ground[q] = h.slice(o, o + TILES * TILES)
		o += TILES * TILES
	return true


## Уровень глади озера в точке (м мира), NO_LAKE — озера нет. Озеро достаёт только до центров клеток, соседних
## с его собственными (доля > 0, как share_at, но по каждому озеру отдельно): иначе у каскада доля нижнего озера
## продолжала бы верхнее за перевал — стена воды над склоном (этап 7.3Е, шаг 3). Два озера — выше. В клетке моря озера нет.
## Дальше центров — только в заливах, замкнутых берегом (extend).
func level_at(p: Vector2) -> float:
	var fx := p.x / step_m - 0.5
	var fy := p.y / step_m - 0.5
	var x0 := floori(fx)
	var y0 := floori(fy)
	var q := clampi(y0, 0, n - 1) * n + clampi(x0, 0, n - 1)
	if ext_flag[q] == 1:
		var e := ext_key.bsearch(q)
		var b := (floori(p.y / TILE_M - 8.0) & 15) * TILES + (floori(p.x / TILE_M - 8.0) & 15)
		return ext_level[e] if (ext_mask[e * 8 + (b >> 5)] >> (b & 31)) & 1 == 1 else NO_LAKE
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
## [3] где начинаются признаки (по байту на клетку, 4 в uint: 1 — клетка озера, 2 — в квадрате есть залив),
## [4] квадратов с заливами, [5] где начинаются их номера, следом уровни (биты float) и маски по 8; n = 0 — озёр нет.
func gpu_bytes() -> PackedByteArray:
	var head := PackedInt32Array([n if count > 0 else 0, 0, 6, 6 + n * n, ext_key.size(), 6 + n * n + ceili(n * n / 4.0)])
	var hb := head.to_byte_array()
	hb.encode_float(4, step_m)
	if count == 0:
		return hb
	var flags := PackedByteArray()
	flags.resize(ceili(n * n / 4.0) * 4)
	for i in n * n:
		flags[i] = (1 if id[i] >= 0 else 0) + ext_flag[i] * 2
	hb.append_array(map.to_byte_array())
	hb.append_array(flags)
	hb.append_array(ext_key.to_byte_array())
	hb.append_array(ext_level.to_byte_array())
	hb.append_array(ext_mask.to_byte_array())
	return hb


func memory_bytes() -> int:
	return id.size() * 4 + map.size() * 4 + ext_flag.size() + ext_key.size() * 40 + count * 4 * 10
