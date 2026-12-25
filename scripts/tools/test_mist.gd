extends SceneTree
## Тест утреннего тумана (scripts/world/mist.gd, mist_map.gd), без окна:
##   python3 scripts/tools/run_headless.py res://scripts/tools/test_mist.gd

const Mist := preload("res://scripts/world/mist.gd")
const MistMap := preload("res://scripts/world/mist_map.gd")
const N := 200

var _fails: int = 0


func _init() -> void:
	_hours()
	_map()
	print("ИТОГ: %s" % ("PASSED" if _fails == 0 else "ПРОВАЛОВ %d" % _fails))
	quit(0 if _fails == 0 else 1)


func _check(ok: bool, msg: String) -> void:
	print((">> OK: " if ok else ">> ПРОВАЛ: ") + msg)
	if not ok:
		_fails += 1


func _hours() -> void:
	var m := Mist.new()
	_check(m.by_hour(0.0) == 1.0 and m.by_hour(7.0) == 0.0 and m.by_hour(-5.0) == 0.0 and m.by_hour(12.0) == 0.0,
			"туман только утром: на восходе полный, днём, вечером и ночью ровно 0")
	var worst: float = 0.0
	for i in 2400:
		worst = maxf(worst, absf(m.by_hour(-12.0 + i * 0.01) - m.by_hour(-11.99 + i * 0.01)))
	_check(worst < 0.02, "собирается и тает плавно: за 0,01 ч не больше %.3f" % worst)
	_check(m.by_weather(0.2) == 1.0 and m.by_weather(0.85) == 0.0, "в ясную погоду полный, в дождь нет")
	m.free()


## Равнина 100 м, по ней долина глубиной 120 м с рекой, озеро на равнине; слева море.
func _map() -> void:
	var land := PackedFloat64Array()
	var water := PackedFloat64Array()
	var sea := PackedByteArray()
	land.resize(N * N)
	water.resize(N * N)
	sea.resize(N * N)
	var rivers := PackedInt32Array()
	for y in N:
		for x in N:
			var i: int = y * N + x
			land[i] = 100.0
			if x < 40:
				land[i] = -30.0
				sea[i] = 1
			elif absi(x - 120) < 12:
				land[i] = 10.0 + 90.0 * absf(x - 120) / 12.0
			if x == 120 and y > 100:
				rivers.append(i)
			if absi(x - 170) < 6 and absi(y - 100) < 6:
				land[i] = 92.0
				water[i] = 5.0
	var widths := PackedFloat64Array()
	widths.resize(rivers.size())
	widths.fill(30.0)
	var map := MistMap.new()
	map.build(land, water, sea, rivers, widths, N, 0.0)
	var at := func(x: int, y: int) -> Vector2:
		@warning_ignore("integer_division")
		var c: int = y / MistMap.CELL * map.side + x / MistMap.CELL
		return Vector2(map.floor_m[c], map.amount[c])
	var open_sea: Vector2 = at.call(10, 100)
	var plain: Vector2 = at.call(75, 100)
	var river: Vector2 = at.call(120, 160)
	var valley: Vector2 = at.call(120, 40)
	var lake: Vector2 = at.call(170, 100)
	_check(open_sea.y < 0.01 and plain.y < 0.1, "открытое море %.2f и сухая равнина %.2f — чистые" % [open_sea.y, plain.y])
	_check(river.y > 0.6 and lake.y > 0.6, "туман у реки %.2f и озера %.2f" % [river.y, lake.y])
	_check(valley.y > 0.2 and valley.y < river.y, "в сухой долине %.2f — меньше, чем у реки" % valley.y)
	_check(absf(lake.x - 97.0) < 3.0, "слой лежит на глади озера: %.1f м" % lake.x)
	var line := PackedFloat32Array([0.0, 0.0, 3.0, 0.0, 0.0, 0.0, 0.0, 0.0, 0.0])
	_check(absf(MistMap.blur(line, 3, 1)[4] - 1.0 / 3.0) < 0.001, "сглаживание — среднее по квадрату")
	var img: Image = map.image()
	_check(img.get_width() == map.side and img.get_format() == Image.FORMAT_RGF, "картинка %d×%d" % [map.side, map.side])
