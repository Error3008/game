extends SceneTree
## Тест грозы (scripts/world/lightning.gd, scripts/fx/thunder_audio.gd), без окна:
##   python3 scripts/tools/run_headless.py res://scripts/tools/test_lightning.gd

const Lightning := preload("res://scripts/world/lightning.gd")
const ThunderAudio := preload("res://scripts/fx/thunder_audio.gd")
const WeatherMap := preload("res://scripts/world/weather_map.gd")

var _fails: int = 0


func _init() -> void:
	_run()


func _check(ok: bool, msg: String) -> void:
	print((">> OK: " if ok else ">> ПРОВАЛ: ") + msg)
	if not ok:
		_fails += 1


func _run() -> void:
	# Форма: от тучи до земли, каждый раз другая, ствол уходит вбок в меру.
	var rng := RandomNumberGenerator.new()
	rng.seed = 5
	var shapes: Dictionary = {}
	var reaches := true
	var widest: float = 0.0
	var most: int = 0
	var began := Time.get_ticks_usec()
	for i in 200:
		var a: Array = Lightning.build_mesh(900.0, rng).surface_get_arrays(0)
		var v: PackedVector3Array = a[Mesh.ARRAY_VERTEX]
		shapes[hash(v)] = true
		var low: float = INF
		var high: float = -INF
		for p: Vector3 in v:
			low = minf(low, p.y)
			high = maxf(high, p.y)
			widest = maxf(widest, Vector2(p.x, p.z).length())
			reaches = reaches and p.is_finite()
		reaches = reaches and v[0].y == 900.0 and v.has(Vector3.ZERO) and low > -60.0 and high < 1000.0
		most = maxi(most, v.size())
	var took: float = (Time.get_ticks_usec() - began) / 200.0
	_check(reaches, "молния идёт от тучи до земли")
	_check(shapes.size() == 200, "200 молний — %d разных" % shapes.size())
	_check(widest < 700.0, "дальше всего вбок %.0f м при высоте 900; вершин до %d, построить с проверкой %.0f мкс" % [widest, most, took])

	# Вспышка: мягкая, короткая, не чаще трёх всполохов в секунду.
	var peaks: int = 0
	var top: float = 0.0
	var was: float = 0.0
	var climbing := false
	for i in 1000:
		var b: float = Lightning.brightness(i * 0.001, 0.2)
		top = maxf(top, b)
		if b > was:
			climbing = true
		elif b < was and climbing:
			climbing = false
			peaks += 1
		was = b
	_check(top > 0.9 and top <= 1.0 and peaks == 2 and was == 0.0, "вспышка: всполохов %d, наибольшая %.2f, в конце %.2f" % [peaks, top, was])
	_check(Lightning.brightness(0.016, 0.2) < 0.5, "разгорается не за один кадр")

	# Где гроза: только в грозу, в снегу нет.
	var map := WeatherMap.new()
	_check(map.storm_of(map.middle_of(WeatherMap.Stage.RAIN)) == 0.0 and map.storm_of(map.middle_of(WeatherMap.Stage.STORM)) == 1.0,
			"молнии: в дождь нет, в грозу есть")

	# Гром: опаздывает и слабеет с расстоянием.
	_check(absf(ThunderAudio.delay(3400.0) - 10.0) < 0.01, "3,4 км — гром через 10 с")
	_check(ThunderAudio.loudness(300.0) > ThunderAudio.loudness(3000.0) + 5.0, "далёкий гром тише")
	var audio := ThunderAudio.new()
	audio.clap(3400.0, Vector3.RIGHT)
	audio.clap(680.0, Vector3.LEFT)
	_check(audio.waiting.size() == 2 and audio.waiting[0].left_s > audio.waiting[1].left_s, "два грома в пути, ближний придёт раньше")
	audio.free()
	for id: StringName in ThunderAudio.IDS:
		var t0 := Time.get_ticks_msec()
		var wav := ThunderAudio.make_clap(id)
		var ms: int = Time.get_ticks_msec() - t0
		var n: int = wav.data.size() / 2
		var loud: Array[float] = [0.0, 0.0, 0.0]   # первая секунда, вторая, последняя
		for i in n:
			var x: float = wav.data.decode_s16(i * 2) / 32767.0
			var k: int = 0 if i < ThunderAudio.RATE else (1 if i < 2 * ThunderAudio.RATE else 2)
			if k < 2 or i >= n - ThunderAudio.RATE:
				loud[k] += x * x / ThunderAudio.RATE
		_check(loud[0] > 0.003 and loud[2] < loud[0] * 0.1 and absi(wav.data.decode_s16(n * 2 - 2)) < 50,
				"гром %s: %.1f с, громкость %.3f → %.3f → %.3f, расчёт %d мс" % [id, wav.get_length(), sqrt(loud[0]), sqrt(loud[1]), sqrt(loud[2]), ms])
	print("test_lightning PASSED" if _fails == 0 else "test_lightning FAILED")
	quit(1 if _fails > 0 else 0)
