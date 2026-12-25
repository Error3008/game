extends SceneTree
## Тест погоды у игрока (scripts/world/weather_fx.gd, scripts/fx/weather_audio.gd), без окна:
##   python3 scripts/tools/run_headless.py res://scripts/tools/test_weather_fx.gd

const WeatherFx := preload("res://scripts/world/weather_fx.gd")
const WeatherAudio := preload("res://scripts/fx/weather_audio.gd")
const WeatherMap := preload("res://scripts/world/weather_map.gd")
const DT := 1.0 / 60.0

var _fails: int = 0


func _init() -> void:
	_run()


func _check(ok: bool, msg: String) -> void:
	print((">> OK: " if ok else ">> ПРОВАЛ: ") + msg)
	if not ok:
		_fails += 1


func _target(map: WeatherMap, stage: WeatherMap.Stage, snow: float) -> WeatherMap.Sample:
	var s := WeatherMap.Sample.new()
	var v: float = map.middle_of(stage)
	s.fall = map.fall_of(v)
	s.gale = map.gale_of(v)
	s.snow = snow
	s.wind = Vector2(10.0, 0.0)
	return s


func _go(fx: WeatherFx, target: WeatherMap.Sample, seconds: float) -> void:
	fx.set("_target", target)
	for i in int(seconds / DT):
		fx.advance(DT)


func _run() -> void:
	var map := WeatherMap.new()
	var last: float = 0.0
	var grows := true
	for i in 101:
		var g: float = map.gale_of(i / 100.0)
		grows = grows and g >= last and g <= 1.0
		last = g
	_check(grows and map.gale_of(0.3) == 0.0 and last == 1.0, "ветер: в ясную погоду 0, растёт до 1 в грозу")

	var fx := WeatherFx.new()
	_go(fx, _target(map, WeatherMap.Stage.CLEAR, 0.0), 10.0)
	_check(fx.gale_now == 0.0 and fx.sway_extra_s == 0.0 and fx.fall == 0.0, "ясно: ветер и осадки ровно 0, качание как было")

	# Ветер разгоняется: часы качания не прыгают и не идут назад.
	fx.set("_target", _target(map, WeatherMap.Stage.STORM, 0.0))
	var worst: float = 0.0
	var before: float = 0.0
	var forward := true
	for i in 1200:
		var was: float = fx.sway_extra_s
		fx.advance(DT)
		var step: float = fx.sway_extra_s - was
		forward = forward and step >= 0.0
		worst = maxf(worst, absf(step - before))
		before = step
	_check(forward and worst < DT * 0.05, "разгон ветра без рывка: изменение шага не больше %.4f кадра" % (worst / DT))
	_check(fx.fall > 0.99 and fx.gale > 0.99, "гроза: осадки %.2f, ветер %.2f" % [fx.fall, fx.gale])
	var v: Vector3 = fx.rain_velocity()
	_check(v.x > 3.0 and v.y < -9.0, "дождь наклонён по ветру: %.0f°" % rad_to_deg(atan2(v.x, -v.y)))

	# Путь капли заворачивается без скачка при любой своей скорости и в обоих коробах.
	var over: Vector3 = WeatherFx.BOX * WeatherFx.WRAP_BOXES
	var off: float = 0.0
	for far: float in [1.0, 2.0]:
		for k in 6:
			var turns: Vector3 = over * (0.85 + 0.05 * k) / (WeatherFx.BOX * far)
			off = maxf(off, (turns - turns.round()).abs().x)
	_check(off < 0.001, "заворот пути капель без скачка: %.5f короба" % off)

	for id: StringName in WeatherAudio.IDS:
		var began := Time.get_ticks_msec()
		var wav := WeatherAudio.make_loop(id)
		var took: int = Time.get_ticks_msec() - began
		var n: int = wav.data.size() / 4
		var sum: float = 0.0
		var step_sum: float = 0.0
		var cut: int = 0
		for i in n:
			var x: int = wav.data.decode_s16(i * 4)
			sum += float(x) * x
			cut += int(absi(x) >= 32767)
			if i > 0:
				step_sum += absf(x - wav.data.decode_s16(i * 4 - 4))
		var seam: float = absf(wav.data.decode_s16(0) - wav.data.decode_s16((n - 1) * 4))
		_check(wav.loop_end == n and cut < n / 1000 and seam < 8.0 * step_sum / n,
				"петля %s: %.1f с, средняя громкость %.3f, стык %.1f обычного шага, срезано %d, расчёт %d мс" % [
				id, wav.get_length(), sqrt(sum / n) / 32767.0, seam / (step_sum / n), cut, took])
	var audio := WeatherAudio.new()
	audio.set_levels(0.0, 0.0, 0.0)
	_check(audio.levels.values().max() == 0.0, "ясно: тишина")
	audio.set_levels(0.0, 1.0, 1.0)
	_check(audio.levels[WeatherAudio.RAIN] == 0.0 and audio.levels[WeatherAudio.WIND] == 1.0, "снег: слышен только ветер")
	audio.free()
	fx.free()
	print("test_weather_fx PASSED" if _fails == 0 else "test_weather_fx FAILED")
	quit(1 if _fails > 0 else 0)
