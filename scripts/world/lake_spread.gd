extends RefCounted
## Разлив одного озера (LakeMap.extend) плитками 4 м при уровне lv — см. там. Отдельный объект на озеро, а не функции LakeMap:
## обращение к чужому объекту и вызов обычной функции (даже своей) идут через общий замок движка — из 12 потоков в 10–20 раз
## медленнее. Поэтому в горячих местах проверки вписаны прямо в цикл, а функции зовутся только для редких случаев.
## Массивы карты — общие, только чтение. То же самое на C++ — addons/hydro/src/lake_native.cpp (обычно считает он): правила
## менять в обоих местах.

const RiverCarve := preload("res://scripts/world/river_carve.gd")
## Разлив: плитка, м; плиток в стороне квадрата между центрами клеток; залив за озёрными квадратами больше стольких
## плиток или дальше стольких шагов — уже не залив, а перелив через край.
const TILE_M := 4.0
const TILES := 16
const EXT_MAX_TILES := 400
const EXT_MAX_STEPS := 32
## Глубже — уже склон за перевалом (отбор раньше, чем разлив дойдёт до предела), м.
const EXT_MAX_DEPTH_M := 12.0
## Запас вокруг квадратов озера, плиток (заливы и берег).
const MARGIN := EXT_MAX_STEPS + 4
## Врез русла больше этого — плитка в русле (преграда заливу), м.
const CHANNEL_CUT_M := 0.05
## Клетки одного озера — с одним уровнем, м.
const SAME_M := 0.01
## Чем кончился залив: ушёл за предел, замкнулся берегом, не хватило высот.
enum {OPEN, CLOSED, WAIT}

var n : int = 0
var li : int = -1
var lv : float = 0.0
## Из LakeMap: номера озёр и их уровни, прямоугольники, чьи квадраты, залитые целиком, краевые квадраты этого озера,
## где лежат высоты квадрата, высоты и «достают ли русла».
var id : PackedInt32Array
var level : PackedFloat32Array
var box : PackedInt32Array
var own_of : PackedInt32Array
var full : PackedByteArray
var quads : PackedInt32Array
var slot : PackedInt32Array
var ground : PackedFloat32Array   # с мелким шумом
var micro : PackedFloat32Array    # сам мелкий шум
var near : PackedByteArray
var carve : RiverCarve = null
## st — по плиткам прямоугольника озера с запасом (0 — не смотрели, 1 — вода, 2 — берег).
var x0 : int = 0
var y0 : int = 0
var w : int = 0
var st := PackedByteArray()
var water := PackedInt32Array()   # плитки воды по порядку разлива (номера в st)
var next : int = 0                # первая, от которой ещё не разливались
var edge := PackedInt32Array()    # плитки воды у суши
var exits := {}                   # плитки за краем озёрных квадратов
var wait := {}                    # квадраты, чьих высот не хватило
var leak : bool = false
## Маску сделает вызывающий (make_mask), когда решит, что этот уровень подходит.
var mask_later : bool = false
var mask := {}                    # квадрат -> 8 чисел маски
var wet_mask := {}                # то же, но без плиток берега (для расстояния до воды, LakeNear)


func run() -> void:
	if st.is_empty():
		var o := li * 4
		x0 = (box[o] - 1) * TILES + 8 - MARGIN
		y0 = (box[o + 1] - 1) * TILES + 8 - MARGIN
		w = (box[o + 2] - box[o] + 2) * TILES + 2 * MARGIN
		st.resize(w * ((box[o + 3] - box[o + 1] + 2) * TILES + 2 * MARGIN))
		_seeds()
	var side : Array[Vector2i] = [Vector2i.LEFT, Vector2i.RIGHT, Vector2i.UP, Vector2i.DOWN]
	while true:
		while next < water.size():
			var i := water[next]
			next += 1
			@warning_ignore("integer_division")
			var ty := y0 + i / w
			var tx := x0 + i % w
			var shore := false
			# внутри своего квадрата вдали от русел соседи проверяются сразу
			var lx := (tx - 8) & 15
			var ly := (ty - 8) & 15
			if lx > 0 and lx < 15 and ly > 0 and ly < 15:
				var c := ((ty - 8) >> 4) * n + ((tx - 8) >> 4)
				if own_of[c] == li:
					var k := slot[c] * 256 + ly * TILES + lx
					if near[k - 1] + near[k + 1] + near[k - 16] + near[k + 16] == 0:
						if st[i - 1] != 1:
							if ground[k - 1] < lv:
								st[i - 1] = 1
								water.append(i - 1)
							else:
								shore = true
						if st[i + 1] != 1:
							if ground[k + 1] < lv:
								st[i + 1] = 1
								water.append(i + 1)
							else:
								shore = true
						if st[i - w] != 1:
							if ground[k - 16] < lv:
								st[i - w] = 1
								water.append(i - w)
							else:
								shore = true
						if st[i + w] != 1:
							if ground[k + 16] < lv:
								st[i + w] = 1
								water.append(i + w)
							else:
								shore = true
						if shore:
							edge.append(i)
						continue
			for d in side:
				var ux := tx + d.x
				var uy := ty + d.y
				var j := i + d.y * w + d.x
				if st[j] == 1:
					continue
				var q := ((uy - 8) >> 4) * n + ((ux - 8) >> 4)
				var own := own_of[q]
				if own == li or (own == -2 and (id[q] == li or id[q + 1] == li or id[q + n] == li or id[q + n + 1] == li)):
					if full[q] == 1:
						continue
					var k := slot[q] * 256 + ((uy - 8) & 15) * TILES + ((ux - 8) & 15)
					if ground[k] < lv if near[k] == 0 else wet(q, ux, uy, own != -2):
						st[j] = 1
						water.append(j)
						if own == -2 and _in_lower(q, ux, uy):
							leak = true
							return
					else:
						shore = true
				elif own == -1:
					exits[Vector2i(ux, uy)] = true
					shore = true
				else:
					# квадрат другого озера: ниже — вода ушла бы в него, выше — там его гладь
					shore = true
					if full[q] == 1 or wet(q, ux, uy, false):
						if _lowest(q) < lv - SAME_M:
							leak = true
							return
			if shore:
				edge.append(i)
		var again := {}
		var seen := {}
		for e : Vector2i in exits:
			if seen.has(e) or st[(e.y - y0) * w + e.x - x0] == 1:
				continue
			var q := ((e.y - 8) >> 4) * n + ((e.x - 8) >> 4)
			if slot[q] < 0:
				wait[q] = true
				again[e] = true
				continue
			var k := slot[q] * 256 + ((e.y - 8) & 15) * TILES + ((e.x - 8) & 15)
			if ground[k] >= lv if near[k] == 0 else not wet(q, e.x, e.y, false):
				continue
			var tiles : Array[Vector2i] = [e]
			var r := _bay(tiles)
			if r == OPEN:
				leak = true
				return
			if r == WAIT:
				again[e] = true
				continue
			for t in tiles:
				seen[t] = true
				var j := (t.y - y0) * w + t.x - x0
				if st[j] == 0:
					st[j] = 1
					water.append(j)
		exits = again
		if next >= water.size():
			break
	if wait.is_empty() and not mask_later:
		make_mask()


## Ни одной плитки воды.
func is_dry() -> bool:
	return water.is_empty()


## Начало разлива: плитки у центров клеток озера и вдоль целиком залитых квадратов.
func _seeds() -> void:
	for q in quads:
		@warning_ignore("integer_division")
		var ay := q / n * TILES + 8
		var ax := q % n * TILES + 8
		var t := PackedInt32Array()
		for k in 4:
			if id[q + (k & 1) + (k >> 1) * n] == li:
				t.append_array([ax + 15 * (k & 1), ay + 15 * (k >> 1)])
		for j in TILES:
			if full[q - 1] == 1 and own_of[q - 1] == li:
				t.append_array([ax, ay + j])
			if full[q + 1] == 1 and own_of[q + 1] == li:
				t.append_array([ax + 15, ay + j])
			if full[q - n] == 1 and own_of[q - n] == li:
				t.append_array([ax + j, ay])
			if full[q + n] == 1 and own_of[q + n] == li:
				t.append_array([ax + j, ay + 15])
		for k in range(0, t.size(), 2):
			var i := (t[k + 1] - y0) * w + t[k] - x0
			if st[i] == 0 and _raw(q, t[k], t[k + 1]) < lv:
				st[i] = 1
				water.append(i)


## Залив за озёрными квадратами от плитки tiles[0]: OPEN — не замкнулся (дальше предела или в озеро ниже), CLOSED — замкнут
## берегом (его плитки — в tiles), WAIT — не хватило высот.
func _bay(tiles: Array[Vector2i]) -> int:
	var seen := {tiles[0]: true}
	var steps := PackedInt32Array([0])
	var missing := false
	var i := 0
	while i < tiles.size():
		if steps[i] >= EXT_MAX_STEPS or tiles.size() > EXT_MAX_TILES:
			return OPEN
		for d : Vector2i in [Vector2i.LEFT, Vector2i.RIGHT, Vector2i.UP, Vector2i.DOWN]:
			var u := tiles[i] + d
			if seen.has(u):
				continue
			seen[u] = true
			if u.x < 24 or u.y < 24 or u.x >= (n - 2) * TILES or u.y >= (n - 2) * TILES:
				return OPEN
			var q := ((u.y - 8) >> 4) * n + ((u.x - 8) >> 4)
			if own_of[q] != -1:
				if own_of[q] != li and not _has(q, li) and _lowest(q) < lv - SAME_M:
					return OPEN
				continue
			if slot[q] < 0:
				wait[q] = true
				missing = true
				continue
			var k := slot[q] * 256 + ((u.y - 8) & 15) * TILES + ((u.x - 8) & 15)
			if ground[k] < lv - EXT_MAX_DEPTH_M:
				return OPEN
			if ground[k] < lv if near[k] == 0 else wet(q, u.x, u.y, false):
				tiles.append(u)
				steps.append(steps[i] + 1)
		i += 1
	return WAIT if missing else CLOSED


## Маска озера: плитки воды и берег — сухие плитки вокруг неё (8 соседей) и вдоль целиком залитых квадратов. Плитка ниже
## уровня, до которой вода не дошла (за гребнем), в маску не идёт.
func make_mask() -> void:
	for q in quads:
		var m := PackedInt32Array()
		m.resize(8)
		mask[q] = m
	var bits := PackedInt32Array()   # по квадрату подряд: чтобы не искать в словаре на каждую плитку
	bits.resize(8)
	var last := -1
	for i in water:
		@warning_ignore("integer_division")
		var uy := y0 + i / w - 8
		var ux := x0 + i % w - 8
		var q := (uy >> 4) * n + (ux >> 4)
		if q != last:
			_put(last, bits)
			last = q
		var b := (uy & 15) * TILES + (ux & 15)
		bits[b >> 5] |= 1 << (b & 31)
	_put(last, bits)
	for q : int in mask:
		wet_mask[q] = (mask[q] as PackedInt32Array).duplicate()
	for i in edge:
		@warning_ignore("integer_division")
		var ty := y0 + i / w
		var tx := x0 + i % w
		for uy in range(ty - 1, ty + 2):
			for ux in range(tx - 1, tx + 2):
				if st[(uy - y0) * w + ux - x0] == 0:
					_shore(ux, uy)
	for q in quads:
		@warning_ignore("integer_division")
		var ay := q / n * TILES + 8
		var ax := q % n * TILES + 8
		for j in TILES:
			if full[q - 1] == 1 and own_of[q - 1] == li:
				_shore(ax, ay + j)
			if full[q + 1] == 1 and own_of[q + 1] == li:
				_shore(ax + 15, ay + j)
			if full[q - n] == 1 and own_of[q - n] == li:
				_shore(ax + j, ay)
			if full[q + n] == 1 and own_of[q + n] == li:
				_shore(ax + j, ay + 15)
		# озерцо уже плитки: вода только у центра клетки
		if water.is_empty():
			for k in 4:
				if id[q + (k & 1) + (k >> 1) * n] == li:
					_shore(ax + 15 * (k & 1), ay + 15 * (k >> 1))


func _put(q: int, bits: PackedInt32Array) -> void:
	if q < 0:
		return
	var m : PackedInt32Array = mask.get(q, PackedInt32Array())
	if m.is_empty():
		m.resize(8)
	for k in 8:
		m[k] |= bits[k]
		bits[k] = 0
	mask[q] = m


func _shore(ux: int, uy: int) -> void:
	if st[(uy - y0) * w + ux - x0] != 0:
		return
	st[(uy - y0) * w + ux - x0] = 2
	var q := ((uy - 8) >> 4) * n + ((ux - 8) >> 4)
	if full[q] == 1:
		return
	if slot[q] >= 0:
		var g := _raw(q, ux, uy)
		if g < lv and not (own_of[q] == -1 and _cut(q, ux, uy, g) > CHANNEL_CUT_M):
			return
	var m : PackedInt32Array = mask.get(q, PackedInt32Array())
	if m.is_empty():
		m.resize(8)
	var b := ((uy - 8) & 15) * TILES + ((ux - 8) & 15)
	m[b >> 5] |= 1 << (b & 31)
	mask[q] = m


## Есть ли озеро li в углах квадрата.
func _has(q: int, li: int) -> bool:
	return id[q] == li or id[q + 1] == li or id[q + n] == li or id[q + n + 1] == li


## Уровень самого низкого из озёр в углах квадрата.
func _lowest(q: int) -> float:
	var lv := INF
	for c : int in [q, q + 1, q + n, q + n + 1]:
		if id[c] >= 0:
			lv = minf(lv, level[id[c]])
	return lv


## Плитка — у центра клетки другого озера, которое ниже разлива: вода ушла в него.
func _in_lower(q: int, tx: int, ty: int, ) -> bool:
	var x := (tx - 8) & 15
	var y := (ty - 8) & 15
	if (x != 0 and x != 15) or (y != 0 and y != 15):
		return false
	var o := id[q + (1 if x == 15 else 0) + (n if y == 15 else 0)]
	return o >= 0 and o != li and level[o] < lv - SAME_M


static func tile_quad(t: Vector2i, nn: int) -> int:
	return ((t.y - 8) >> 4) * nn + ((t.x - 8) >> 4)


## Высота земли в центре плитки без прореза русел (высоты квадрата уже есть).
func _raw(q: int, tx: int, ty: int) -> float:
	return ground[slot[q] * 256 + ((ty - 8) & 15) * TILES + ((tx - 8) & 15)]


## Врез русла в центре плитки при её высоте g (с мелким шумом), м (точный — только где русла достают, near).
func _cut(q: int, tx: int, ty: int, g: float) -> float:
	var k := slot[q] * 256 + ((ty - 8) & 15) * TILES + ((tx - 8) & 15)
	if near[k] == 0:
		return 0.0
	return carve.cut_at((tx + 0.5) * TILE_M, (ty + 0.5) * TILE_M, g - micro[k]).x


## Вода ли в плитке при уровне lv: channel — русло тоже (в квадратах озера), иначе русло — преграда.
func wet(q: int, tx: int, ty: int, channel: bool) -> bool:
	var k := slot[q] * 256 + ((ty - 8) & 15) * TILES + ((tx - 8) & 15)
	var g := ground[k]
	if near[k] == 0:
		return g < lv
	if g < lv and channel:
		return true
	if g >= lv and not channel:
		return false
	var c := _cut(q, tx, ty, g)
	return g - c < lv if channel else c <= CHANNEL_CUT_M
