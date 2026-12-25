extends SceneTree
## Тест расстановки облаков (scripts/world/clouds.gd), без окна:
##   python3 scripts/tools/run_headless.py res://scripts/tools/test_clouds.gd
## Настоящий рельеф мира; расчёт зовётся прямо, без рабочего потока.

const Clouds := preload("res://scripts/world/clouds.gd")
const WeatherMap := preload("res://scripts/world/weather_map.gd")
const Weather := preload("res://scripts/weather.gd")

var _fails: int = 0


func _init() -> void:
	var scene := (load("res://scenes/generated_world.tscn") as PackedScene).instantiate()
	root.add_child.call_deferred(scene)
	_run(scene)


func _check(ok: bool, msg: String) -> void:
	print((">> OK: " if ok else ">> ПРОВАЛ: ") + msg)
	if not ok:
		_fails += 1


func _batch(clouds: Clouds, map: WeatherMap, at: Vector2, t: float, old: Clouds.Batch) -> Clouds.Batch:
	var b := Clouds.Batch.new()
	var shift: Vector2 = map.drift(t)
	b.anchor = Vector2i(((at - shift) / Clouds.CELL_M).floor())
	clouds.call("_compute", b, old, t, shift)
	return b


func _count(b: Clouds.Batch) -> int:
	var n: int = 0
	for buf: PackedFloat32Array in b.buffers:
		n += buf.size() / Clouds.STRIDE
	return n


func _run(scene: Node) -> void:
	var weather := scene.get_node("World/Weather") as Weather
	var clouds := scene.get_node("World/Clouds") as Clouds
	while weather.map.sampler == null:
		await process_frame
	clouds.set("_world_m", 64000.0)
	clouds.set_process(false)
	weather.set_process(false)
	await process_frame
	var task: int = clouds.get("_task")
	if task >= 0:
		WorkerThreadPool.wait_for_task_completion(task)
		clouds.set("_task", -1)
	var map: WeatherMap = weather.map
	var began := Time.get_ticks_msec()
	if (clouds.get("_base_map") as PackedFloat32Array).is_empty():
		clouds.call("_build_base_map", map.sampler)
	print("карта высоты облаков: %d мс" % (Time.get_ticks_msec() - began))
	var peak: Vector2 = scene.get_node("ChunkContainer").call("start_point") as Vector2
	var plain := Vector2(31950, 47184)

	var cells: int = (clouds.get("_offsets") as Array).size()
	map.force_share = 1.0
	var shares: Array[float] = []
	for stage: int in WeatherMap.Stage.size():
		map.force_value = map.middle_of(stage as WeatherMap.Stage)
		shares.append(float(_count(_batch(clouds, map, plain, 0.0, null))) / cells)
	print("доля клеток с облаком по погодам: ", shares)
	_check(shares[0] > 0.005 and shares[0] < 0.1, "ясно — единичные облака")
	_check(shares[1] > shares[0] * 2.0 and shares[1] < 0.6, "облачно — часть неба")
	_check(shares[2] > 0.75 and shares[3] > 0.95 and shares[5] > 0.95, "пасмурно и хуже — почти всё небо")

	# Низ облака выше земли под ним, во всех погодах
	var worst: float = INF
	for stage: int in [WeatherMap.Stage.OVERCAST, WeatherMap.Stage.STORM]:
		map.force_value = map.middle_of(stage as WeatherMap.Stage)
		for at: Vector2 in [peak, plain, peak + Vector2(9000, 0), peak + Vector2(0, -9000)]:
			var b := _batch(clouds, map, at, 0.0, null)
			for buf: PackedFloat32Array in b.buffers:
				for i in range(0, buf.size(), Clouds.STRIDE):
					var c: Vector2 = Vector2(b.anchor) * Clouds.CELL_M + Vector2(buf[i + 3], buf[i + 11])
					var half: float = Vector2(buf[i], buf[i + 8]).length() * buf[i + 17]
					for k: Vector2 in [Vector2.ZERO, Vector2(0.7, 0), Vector2(-0.7, 0), Vector2(0, 0.7), Vector2(0, -0.7)]:
						worst = minf(worst, buf[i + 19] - map.sampler.height_m(c + k * half))
	print("самый маленький просвет между облаком и землёй: %.0f м" % worst)
	_check(worst > 100.0, "облака не задевают горы")

	# Настоящая погода: одно и то же место и время дают одно и то же, за шаг облака меняются плавно
	map.force_share = 0.0
	var a := _batch(clouds, map, plain, 5000.0, null)
	var same := _batch(clouds, map, plain, 5000.0, null)
	_check(a.buffers == same.buffers, "повтор расчёта совпадает")
	var next := _batch(clouds, map, plain, 5000.0 + Clouds.STEP_S, a)
	var jump: float = 0.0
	var lift: float = 0.0
	for buf: PackedFloat32Array in next.buffers:
		for i in range(0, buf.size(), Clouds.STRIDE):
			jump = maxf(jump, absf(buf[i + 17] - buf[i + 16]))
			lift = maxf(lift, absf(buf[i + 19] - buf[i + 18]))
	print("наибольшее изменение за шаг: рост %.4f, высота %.1f м" % [jump, lift])
	_check(jump < 0.06 and lift < 15.0, "рост и высота меняются плавно")
	var from := Time.get_ticks_usec()
	_batch(clouds, map, plain, 6000.0, a)
	print("расчёт в рабочем потоке: %.1f мс" % ((Time.get_ticks_usec() - from) / 1000.0))

	# Пелена и тень туч
	map.force_share = 1.0
	var veils: Array[float] = []
	var lights: Array[float] = []
	for stage: int in [WeatherMap.Stage.CLEAR, WeatherMap.Stage.OVERCAST, WeatherMap.Stage.STORM]:
		map.force_value = map.middle_of(stage as WeatherMap.Stage)
		var b := _batch(clouds, map, plain, 0.0, null)
		var low: float = 1.0
		var high: float = 0.0
		var light: float = 0.0
		for i in range(0, b.sky.size(), 2):
			low = minf(low, b.sky[i])
			high = maxf(high, b.sky[i])
		for open: float in b.shade:
			light += Clouds.SkyVeil.sun_share(open) / b.shade.size()
		veils.append(high if stage == WeatherMap.Stage.CLEAR else low)
		lights.append(light)
	print("пелена (ясно — самая плотная, дальше — самая редкая): ", veils, ", солнца на земле: ", lights)
	_check(veils[0] == 0.0 and lights[0] > 0.9, "в ясную погоду небо и солнце не тронуты")
	_check(veils[1] > 0.6 and veils[2] > 0.95, "в пасмурную и грозу просветов нет")
	_check(lights[1] < 0.35 and lights[2] < 0.15, "под сплошными тучами солнца почти нет")

	# Смена расчёта солнце не дёргает, даже когда круг клеток сдвигается: до и после неё в одной точке одно и то же
	map.force_share = 0.0
	map.time_s = 5000.0
	var at: Vector2 = plain
	var old: Clouds.Batch = _batch(clouds, map, at, map.time_s, null)
	var leap: float = 0.0
	var moved: int = 0
	var seen := Vector2(1.0, 0.0)
	for step in 20:
		at += Vector2(170.0, 90.0)
		map.time_s += Clouds.STEP_S
		var b := _batch(clouds, map, at, map.time_s, old)
		moved += int(b.anchor != old.anchor)
		var pair: Array[float] = []
		for shown: Clouds.Batch in [old, b]:
			clouds.set("_shown", shown)
			clouds.set("_blend", 1.0 if shown == old else 0.0)
			clouds.call("_place")
			pair.append(clouds.sun_share(weather.world.to_global(Vector3(at.x, 800.0, at.y)), Vector2(0.5, 0.3)))
		leap = maxf(leap, absf(pair[1] - pair[0]))
		seen = Vector2(minf(seen.x, pair[0]), maxf(seen.y, pair[0]))
		old = b
	print("скачок солнца при смене расчёта: %.4f, сдвигов круга: %d, солнце по пути от %.2f до %.2f" % [leap, moved, seen.x, seen.y])
	_check(leap < 0.005 and moved > 3 and seen.y - seen.x > 0.05, "солнце меняется плавно")

	print("PASSED" if _fails == 0 else "FAILED: %d" % _fails)
	quit(0 if _fails == 0 else 1)
