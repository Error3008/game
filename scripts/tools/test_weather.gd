extends SceneTree
## Тест карты погоды (этап 11): python3 scripts/tools/run_headless.py res://scripts/tools/test_weather.gd
## Повторяемость по сиду, доли погод, размер туч, плавность, снос по ветру, включение вручную, снег по температуре.

const WeatherMap := preload("res://scripts/world/weather_map.gd")
const WeatherNode := preload("res://scripts/weather.gd")

var fails := 0


func _init() -> void:
	var a := _make(7)
	_same_seed(a)
	_shares(a)
	_smooth(a)
	_drift(a)
	_curves(a)
	_force()
	print("ИТОГ: %s" % ("PASSED" if fails == 0 else "ПРОВАЛОВ %d" % fails))
	quit(0 if fails == 0 else 1)


func _check(ok: bool, msg: String) -> void:
	print((">> OK: " if ok else ">> ПРОВАЛ: ") + msg)
	if not ok:
		fails += 1


func _make(world_seed: int) -> WeatherMap:
	var m := WeatherMap.new()
	m.setup(world_seed)
	return m


func _same_seed(a: WeatherMap) -> void:
	var b := _make(7)
	var c := _make(8)
	var same := true
	var differ := 0
	for i in 200:
		var p := Vector2(i * 331.0, i * 197.0)
		a.time_s = i * 50.0
		b.time_s = a.time_s
		c.time_s = a.time_s
		same = same and a.value_now(p) == b.value_now(p)
		differ += int(absf(a.value_now(p) - c.value_now(p)) > 0.05)
	_check(same, "один сид — одна погода")
	_check(differ > 120, "другой сид — другая погода (%d из 200)" % differ)


## Доли времени по погодам и сколько смен видит стоящий игрок за сутки 40 мин.
func _shares(m: WeatherMap) -> void:
	var count := PackedInt32Array()
	count.resize(6)
	var changes := 0
	var spots := 400
	for s in spots:
		var p := Vector2(s % 20, floorf(s / 20.0)) * 90000.0
		var wet := false
		for k in 81:
			var t: float = k * 30.0
			var v: float = m.value(p, t, m.drift(t), 0.0)
			count[m.stage_of(v)] += 1
			var now: bool = v >= m.limits[WeatherMap.Stage.CLOUDY]
			changes += int(k > 0 and now != wet)
			wet = now
	var total: float = spots * 81.0
	var line := ""
	var ok := true
	for i in 6:
		var want: float = m.limits[i] - (m.limits[i - 1] if i > 0 else 0.0)
		ok = ok and absf(count[i] / total - want) < 0.05
		line += "%s %.0f %%  " % [WeatherMap.NAMES[i], 100.0 * count[i] / total]
	_check(ok, "доли погод: " + line)
	var per_day: float = float(changes) / spots
	_check(per_day > 1.0 and per_day < 5.0, "смен хмурого и светлого за сутки: %.1f" % per_day)


func _smooth(m: WeatherMap) -> void:
	var by_step := 0.0
	var by_time := 0.0
	for i in 2000:
		var p := Vector2(i * 911.0, i * 577.0)
		var v: float = m.value(p, 1000.0, m.drift(1000.0), 0.0)
		by_step = maxf(by_step, absf(v - m.value(p + Vector2(10.0, 0.0), 1000.0, m.drift(1000.0), 0.0)))
		by_time = maxf(by_time, absf(v - m.value(p, 1001.0, m.drift(1001.0), 0.0)))
	_check(by_step < 0.02 and by_time < 0.02, "без скачков: за 10 м %.4f, за 1 с %.4f" % [by_step, by_time])


func _drift(m: WeatherMap) -> void:
	# За минуту рисунок сдвигается на drift: вслед за ветром погода почти та же, на месте — другая
	var along := 0.0
	var still := 0.0
	var move: Vector2 = m.drift(60.0) - m.drift(0.0)
	for i in 500:
		var p := Vector2(i * 911.0, i * 577.0)
		var v: float = m.value(p, 0.0, m.drift(0.0), 0.0)
		along += absf(v - m.value(p + move, 60.0, m.drift(60.0), 0.0))
		still += absf(v - m.value(p, 60.0, m.drift(60.0), 0.0))
	_check(along < still * 0.7, "тучи плывут по ветру: вслед %.3f, на месте %.3f" % [along / 500, still / 500])
	var got: Vector2 = (m.drift(500.5) - m.drift(499.5))
	_check(got.distance_to(m.wind(500.0)) < 0.05, "ветер равен скорости туч: %.1f м/с" % got.length())


func _curves(m: WeatherMap) -> void:
	var ok := true
	var last := Vector3.ZERO
	for i in 1001:
		var v: float = i / 1000.0
		var now := Vector3(m.clouds_of(v), m.fall_of(v), m.storm_of(v))
		ok = ok and now.x >= last.x and now.y >= last.y and now.z >= last.z and (now - last).length() < 0.06
		ok = ok and (now.y == 0.0 or now.x == 1.0)
		last = now
	_check(ok and last == Vector3.ONE, "облака, осадки и гроза растут плавно; дождь — только из сплошных туч")
	_check(WeatherMap.snow_of(-0.2) == 1.0 and WeatherMap.snow_of(0.3) == 0.0, "в холоде снег, в тепле дождь")


func _force() -> void:
	var w := WeatherNode.new()
	root.add_child(w)
	w._ready()
	w.running = false
	for stage in 6:
		w.forced = stage
		for i in 300:
			w._process(1.0 / 60.0)
		var s: WeatherMap.Sample = w.weather_at(Vector3(5000.0 * stage, 0.0, 100.0))
		if s.stage != stage:
			_check(false, "вручную включена «%s», а стоит «%s»" % [WeatherMap.NAMES[stage], s.title()])
	_check(w.map.force_share == 1.0, "вручную включается любая погода")
	w.forced = WeatherNode.AUTO
	for i in 300:
		w._process(1.0 / 60.0)
	_check(w.map.force_share == 0.0, "возврат к карте")
	w.free()
