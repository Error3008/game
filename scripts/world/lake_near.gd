extends RefCounted
## Расстояние до воды одного озера (LakeMap.finish) — по углам плиток 4 м в квадратах у берега, до REACH плиток.
## Отдельный объект на озеро, а не функции LakeMap: на общем объекте потоки ждали бы друг друга (как LakeSpread).
## Строка плиток — биты целого числа: сдвиг строки на k разом даёт все углы, у которых вода в k плитках.

const TILES := 16
const TILE_M := 4.0
## Углов в стороне квадрата; байт на запись (17 · 17 и добивка до целых uint).
const SIDE := TILES + 1
const BYTES := 292
## Вода дальше стольких плиток не ищется; расстояние хранится в 1/SCALE м, FAR — дальше предела.
const REACH := 8
const SCALE := 8.0
const FAR := 255
const ROWS := TILES + 2 * REACH

var n : int = 0
## Плитки воды по краевым квадратам: квадрат -> 8 чисел (LakeSpread.wet_mask); целиком залитые квадраты у края.
var wet := {}
var full := {}
## Из LakeMap по квадрату: 2 — залит целиком, расстояние там не нужно.
var flag : PackedByteArray
## Ответ: квадраты и по BYTES байт на каждый.
var key := PackedInt32Array()
var dist := PackedByteArray()


func run() -> void:
	var around := {}
	for src : Dictionary in [wet, full]:
		for q : int in src:
			for dy in range(-1, 2):
				for dx in range(-1, 2):
					around[q + dy * n + dx] = true
	# сдвиги (по строкам и столбцам, плиток) по возрастанию расстояния
	var order : Array[Vector2i] = []
	for a in REACH:
		for b in REACH:
			if a * a + b * b < REACH * REACH:
				order.append(Vector2i(a, b))
	order.sort_custom(func(u: Vector2i, v: Vector2i) -> bool: return u.length_squared() < v.length_squared())
	var code := PackedByteArray()
	for o in order:
		code.append(mini(roundi(o.length() * TILE_M * SCALE), FAR - 1))
	var all := (1 << SIDE) - 1
	var rows := PackedInt64Array()
	rows.resize(ROWS)
	var shifted := PackedInt64Array()   # [k · ROWS + строка]: углы, у которых вода в строке на k плиток левее или правее
	shifted.resize(REACH * ROWS)
	var out := PackedByteArray()
	out.resize(BYTES)
	for q : int in around:
		if flag[q] == 2 or not _rows(q, rows):
			continue
		for k in REACH:
			for r in ROWS:
				# угол i: плитка i + k справа (бит i + k + REACH) и i − 1 − k слева
				shifted[k * ROWS + r] = ((rows[r] >> (REACH + k)) | (rows[r] >> (REACH - 1 - k))) & all
		out.fill(FAR)
		var any := false
		for y in SIDE:
			var done := 0
			for j in order.size():
				var o := order[j]
				var at := o.y * ROWS + y + REACH
				var fresh := (shifted[at + o.x] | shifted[at - 1 - o.x]) & ~done
				if fresh == 0:
					continue
				done |= fresh
				for x in SIDE:
					if (fresh >> x) & 1 == 1:
						out[y * SIDE + x] = code[j]
				if done == all:
					break
			any = any or done != 0
		if any:
			key.append(q)
			dist.append_array(out)


## Строки плиток вокруг квадрата q с запасом REACH: бит j — плитка j − REACH. false — воды нет.
func _rows(q: int, rows: PackedInt64Array) -> bool:
	rows.fill(0)
	var any := false
	for dy in range(-1, 2):
		for dx in range(-1, 2):
			var s := q + dy * n + dx
			var whole := full.has(s)
			if not whole and not wet.has(s):
				continue
			var m : PackedInt32Array = PackedInt32Array() if whole else wet[s]
			for r in TILES:
				var row := dy * TILES + r + REACH
				if row < 0 or row >= ROWS:
					continue
				var bits := 0xffff if whole else (m[r >> 1] >> ((r & 1) * 16)) & 0xffff
				var sh := dx * TILES + REACH
				bits = (bits << sh if sh >= 0 else bits >> -sh) & 0xffffffff
				rows[row] |= bits
				any = any or bits != 0
	return any
