extends RefCounted
## Где лежит утренний туман (этап 11, шаг 6): картинка на весь мир, клетка CELL × шаг сетки воды (256 м).
## r — дно низины, м над морем: от него слой тумана отсчитывает высоту; g — сколько тумана, 0…1.
## Туман — у рек и озёр и в низинах (земля заметно ниже окрестностей). Открытое море и сухие равнины чистые.
## Чистый расчёт по готовому проходу воды, один раз за загрузку, в рабочем потоке.

const CELL := 4             ## клеток сетки воды на сторону
const LOW_REACH := 5        ## с чем сравнивается низина: ± клеток (1,3 км)
const LOW_FROM_M := 25.0    ## на столько ниже окрестностей — туман начинается
const LOW_TO_M := 90.0      ## и на столько — полный
const LOW_SHARE := 0.75     ## в сухой низине тумана меньше, чем у воды
const WATER_FULL := 0.60    ## доля воды в клетке, при которой туман полный
const RIVER_FROM_M := 8.0   ## река уже этого тумана не даёт
const RIVER_TO_M := 30.0    ## с этой ширины — полный
const FLOOR_BLUR := 2

var side: int = 0
var floor_m: PackedFloat32Array = []
var amount: PackedFloat32Array = []


## [param land] — высоты, [param water] — глубина озёр, [param sea] — 1 у клеток моря, [param river_cells] — номера клеток рек, [param widths] — их ширина, м.
func build(land: PackedFloat64Array, water: PackedFloat64Array, sea: PackedByteArray, river_cells: PackedInt32Array,
		widths: PackedFloat64Array, n: int, sea_level: float) -> void:
	@warning_ignore("integer_division")
	side = n / CELL
	var count: int = side * side
	var low := PackedFloat32Array()
	low.resize(count)
	low.fill(INF)
	var mean := PackedFloat32Array()
	mean.resize(count)
	var wet := PackedFloat32Array()
	wet.resize(count)
	var dry := PackedFloat32Array()  # доля суши
	dry.resize(count)
	var each: float = 1.0 / (CELL * CELL)
	for y in side * CELL:
		@warning_ignore("integer_division")
		var row: int = y / CELL * side
		for x in side * CELL:
			var i: int = y * n + x
			@warning_ignore("integer_division")
			var c: int = row + x / CELL
			var top: float = maxf(land[i] + water[i], sea_level)
			low[c] = minf(low[c], top)
			mean[c] += top * each
			if water[i] > 0.0:
				wet[c] += each
			if sea[i] == 0 or land[i] > sea_level:
				dry[c] += each
	for k in river_cells.size():
		var i: int = river_cells[k]
		@warning_ignore("integer_division")
		var c: int = mini(i / n / CELL, side - 1) * side + mini(i % n / CELL, side - 1)
		wet[c] = maxf(wet[c], WATER_FULL * smoothstep(RIVER_FROM_M, RIVER_TO_M, widths[k]))
	floor_m = low
	for k in FLOOR_BLUR:
		floor_m = blur(floor_m, side, 1)
	var around: PackedFloat32Array = blur(blur(mean, side, LOW_REACH), side, LOW_REACH)
	amount.resize(count)
	for c in count:
		var by_water: float = minf(wet[c] / WATER_FULL, 1.0)
		var by_low: float = LOW_SHARE * smoothstep(LOW_FROM_M, LOW_TO_M, around[c] - floor_m[c])
		amount[c] = maxf(by_water, by_low) * smoothstep(0.0, 0.6, dry[c] + wet[c])
	amount = blur(widest(amount, side), side, 1)


## Наибольшее среди соседей: иначе полоса в одну клетку (река) при сглаживании почти пропадает.
static func widest(src: PackedFloat32Array, size: int) -> PackedFloat32Array:
	var out: PackedFloat32Array = src.duplicate()
	for a in size:
		for b in size:
			for y in range(maxi(a - 1, 0), mini(a + 2, size)):
				for x in range(maxi(b - 1, 0), mini(b + 2, size)):
					out[a * size + b] = maxf(out[a * size + b], src[y * size + x])
	return out


## Среднее по квадрату ± reach клеток (сначала вдоль строк, потом вдоль столбцов).
static func blur(src: PackedFloat32Array, size: int, reach: int) -> PackedFloat32Array:
	var half := PackedFloat32Array()
	half.resize(src.size())
	var out := PackedFloat32Array()
	out.resize(src.size())
	var share: float = 1.0 / (2 * reach + 1)
	for a in size:
		var sum: float = 0.0
		for k in range(-reach, reach + 1):
			sum += src[a * size + clampi(k, 0, size - 1)]
		for b in size:
			half[a * size + b] = sum * share
			sum += src[a * size + mini(b + reach + 1, size - 1)] - src[a * size + maxi(b - reach, 0)]
	for b in size:
		var sum: float = 0.0
		for k in range(-reach, reach + 1):
			sum += half[clampi(k, 0, size - 1) * size + b]
		for a in size:
			out[a * size + b] = sum * share
			sum += half[mini(a + reach + 1, size - 1) * size + b] - half[maxi(a - reach, 0) * size + b]
	return out


func image() -> Image:
	var data := PackedFloat32Array()
	data.resize(side * side * 2)
	for c in side * side:
		data[c * 2] = floor_m[c]
		data[c * 2 + 1] = amount[c]
	return Image.create_from_data(side, side, false, Image.FORMAT_RGF, data.to_byte_array())
