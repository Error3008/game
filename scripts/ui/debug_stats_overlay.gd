class_name DebugStatsOverlay
extends CanvasLayer
## Панель замера (F3): кадры, худший кадр за секунду, отрисовка, узлы, память, очереди генерации мира.
## Создаётся миром в _ready (world_generation.gd). Обновляется раз в секунду.
## F4 — замер на RUN_SECONDS секунд (например, во время бега), сводка печатается в консоль.
## T — телепорт в случайную точку суши не ближе TELEPORT_MIN_KM от старта, Y — назад к старту.
## [ и ] (держать) — мотать время суток назад и вперёд, \ — остановить или пустить время.
## ; и ' — включить предыдущую или следующую погоду (по кругу с «по карте»), N — ускорить ход погоды.
## M — карта мира (world_map_view.gd).
## B — следующий способ сглаживания (SMOOTH_MODES), Shift+B — предыдущий: для выбора глазами.
## (Не F7/F8: в игре, запущенной из редактора, F8 — «остановить проект», F7 — «пауза».)

const TOGGLE_KEY := KEY_F3
const RUN_KEY := KEY_F4
const TELEPORT_KEY := KEY_T
const HOME_KEY := KEY_Y
const TIME_BACK_KEY := KEY_BRACKETLEFT     # по месту на клавиатуре: работает в любой раскладке
const TIME_FORWARD_KEY := KEY_BRACKETRIGHT
const TIME_STOP_KEY := KEY_BACKSLASH
const WEATHER_PREV_KEY := KEY_SEMICOLON
const WEATHER_NEXT_KEY := KEY_APOSTROPHE
const WEATHER_SPEED_KEY := KEY_N
const MAP_KEY := KEY_M
const SMOOTH_KEY := KEY_B
# Способы сглаживания: имя, по готовой картинке, накопление прошлых кадров, кратность, способ увеличения.
const SMOOTH_MODES : Array[Array] = [
	["нет", Viewport.SCREEN_SPACE_AA_DISABLED, false, Viewport.MSAA_DISABLED, Viewport.SCALING_3D_MODE_BILINEAR],
	["быстрое", Viewport.SCREEN_SPACE_AA_FXAA, false, Viewport.MSAA_DISABLED, Viewport.SCALING_3D_MODE_BILINEAR],
	["точное", Viewport.SCREEN_SPACE_AA_SMAA, false, Viewport.MSAA_DISABLED, Viewport.SCALING_3D_MODE_BILINEAR],
	["двойное", Viewport.SCREEN_SPACE_AA_DISABLED, false, Viewport.MSAA_2X, Viewport.SCALING_3D_MODE_BILINEAR],
	["двойное + быстрое", Viewport.SCREEN_SPACE_AA_FXAA, false, Viewport.MSAA_2X, Viewport.SCALING_3D_MODE_BILINEAR],
	["накопление простое", Viewport.SCREEN_SPACE_AA_DISABLED, true, Viewport.MSAA_DISABLED, Viewport.SCALING_3D_MODE_BILINEAR],
	["накопление умное", Viewport.SCREEN_SPACE_AA_DISABLED, false, Viewport.MSAA_DISABLED, Viewport.SCALING_3D_MODE_FSR2],
]
const WEATHER_SPEEDS: Array[float] = [1.0, 20.0, 100.0]
const WeatherMap := preload("res://scripts/world/weather_map.gd")
const WorldMapView := preload("res://scripts/ui/world_map_view.gd")
const TIME_SCROLL_H := 3.0                 # часов суток за секунду удержания
const TELEPORT_MIN_KM := 20.0
const UPDATE_INTERVAL := 1.0
const RUN_SECONDS := 20.0

var world : Node = null   # world_generation.gd: читаем очереди и число чанков

var _label := Label.new()
var _map_view : WorldMapView = null
var _smooth := 0   # номер в SMOOTH_MODES
var _acc := 0.0
var _frames := 0
var _frame_sum_ms := 0.0
var _frame_max_ms := 0.0

# Замер по F4: все кадры за RUN_SECONDS, отрисовка по секундам.
var _run_active := false
var _run_time := 0.0
var _run_frames : PackedFloat32Array = []
var _run_draw_max := 0
var _run_draw_sum := 0
var _run_tris_max := 0
var _run_samples := 0
var _run_number := 0
var _rng := RandomNumberGenerator.new()


func _ready() -> void:
	layer = 100
	process_mode = Node.PROCESS_MODE_ALWAYS
	_label.position = Vector2(12, 12)
	_label.add_theme_font_size_override("font_size", 16)
	_label.add_theme_color_override("font_outline_color", Color.BLACK)
	_label.add_theme_constant_override("outline_size", 4)
	add_child(_label)
	_label.text = "замер: F3"
	_smooth = _find_smooth()


func _unhandled_input(event: InputEvent) -> void:
	var key := event as InputEventKey
	if key != null and key.pressed and not key.echo and key.keycode == TOGGLE_KEY:
		_label.visible = not _label.visible
	elif key != null and key.pressed and not key.echo and key.keycode == RUN_KEY and not _run_active:
		_run_active = true
		_run_time = 0.0
		_run_frames.clear()
		_run_draw_max = 0
		_run_draw_sum = 0
		_run_tris_max = 0
		_run_samples = 0
		_run_number += 1
		print("[замер] №%d начат, %.0f с — двигайся как обычно" % [_run_number, RUN_SECONDS])
	elif key != null and key.pressed and not key.echo and key.keycode == TELEPORT_KEY and is_instance_valid(world):
		var p : Vector2 = world.call("random_land_point", TELEPORT_MIN_KM * 1000.0, _rng)
		world.call("teleport_to", p)
	elif key != null and key.pressed and not key.echo and key.keycode == HOME_KEY and is_instance_valid(world):
		world.call("teleport_to", world.call("start_point"))
	elif key != null and key.pressed and not key.echo and key.physical_keycode == TIME_STOP_KEY:
		var day := _day()
		if day != null:
			day.set("running", not bool(day.get("running")))
	elif key != null and key.pressed and not key.echo and key.physical_keycode == MAP_KEY:
		_toggle_map()
	elif key != null and key.pressed and not key.echo and key.physical_keycode == SMOOTH_KEY:
		_set_smooth(_smooth + (-1 if key.shift_pressed else 1))
	elif key != null and key.pressed and not key.echo:
		_weather_key(key.physical_keycode)


func _toggle_map() -> void:
	if not is_instance_valid(world):
		return
	if _map_view == null:
		_map_view = WorldMapView.new()
		_map_view.world = world as Node3D
		_map_view.weather = _weather()
		add_child(_map_view)
	if _map_view.visible:
		_map_view.close()
	else:
		_map_view.open()


func _set_smooth(index: int) -> void:
	_smooth = wrapi(index, 0, SMOOTH_MODES.size())
	var mode := SMOOTH_MODES[_smooth]
	var view := get_tree().root
	view.screen_space_aa = mode[1]
	view.use_taa = mode[2]
	view.msaa_3d = mode[3]
	view.scaling_3d_mode = mode[4]
	_acc = UPDATE_INTERVAL   # строка на панели — сразу


# Какой способ включён на самом деле (при запуске — из настроек проекта).
func _find_smooth() -> int:
	var view := get_tree().root
	for i in SMOOTH_MODES.size():
		var mode := SMOOTH_MODES[i]
		if view.screen_space_aa == mode[1] and view.use_taa == mode[2] and view.msaa_3d == mode[3] and view.scaling_3d_mode == mode[4]:
			return i
	return 0


func _weather() -> Node:
	return get_tree().get_first_node_in_group(&"weather")


func _weather_key(code: Key) -> void:
	var weather := _weather()
	if weather == null:
		return
	match code:
		WEATHER_PREV_KEY, WEATHER_NEXT_KEY:
			# −1 — «по карте», дальше погоды по порядку
			var step := 1 if code == WEATHER_NEXT_KEY else -1
			weather.set("forced", wrapi(int(weather.get("forced")) + step, -1, WeatherMap.NAMES.size()))
		WEATHER_SPEED_KEY:
			var i := WEATHER_SPEEDS.find(float(weather.get("speed")))
			weather.set("speed", WEATHER_SPEEDS[(i + 1) % WEATHER_SPEEDS.size()])
		_:
			return
	_acc = UPDATE_INTERVAL   # строка погоды — сразу


func _weather_line(pos: Vector3) -> String:
	var weather := _weather()
	if weather == null:
		return ""
	var s := weather.call("weather_at", pos) as WeatherMap.Sample
	var forced := int(weather.get("forced"))
	return "погода: %s (%.2f)   облака %d %%, осадки %d %%, ветер %.0f м/с   %s, ход ×%d   (; и ' — выбрать, N — ход, M — карта мира)" % [
			s.title(), s.value, roundi(s.clouds * 100.0), roundi(s.fall * 100.0), s.wind.length(),
			"по карте" if forced < 0 else "вручную", int(weather.get("speed"))]


func _day() -> Node:
	return get_tree().get_first_node_in_group(&"day_time")


func _scroll_time(delta: float) -> void:
	var dir := float(Input.is_physical_key_pressed(TIME_FORWARD_KEY)) - float(Input.is_physical_key_pressed(TIME_BACK_KEY))
	if dir == 0.0:
		return
	var day := _day()
	if day != null:
		day.set("hour", float(day.get("hour")) + dir * TIME_SCROLL_H * delta)


func _process(delta: float) -> void:
	_scroll_time(delta)
	var ms := delta * 1000.0
	_frames += 1
	_frame_sum_ms += ms
	_frame_max_ms = maxf(_frame_max_ms, ms)
	if _run_active:
		_run_frames.append(ms)
		_run_time += delta
		if _run_time >= RUN_SECONDS:
			_finish_run()
	_acc += delta
	if _acc < UPDATE_INTERVAL:
		return
	if _run_active:
		var draws := RenderingServer.get_rendering_info(RenderingServer.RENDERING_INFO_TOTAL_DRAW_CALLS_IN_FRAME)
		_run_draw_max = maxi(_run_draw_max, draws)
		_run_draw_sum += draws
		_run_tris_max = maxi(_run_tris_max, RenderingServer.get_rendering_info(RenderingServer.RENDERING_INFO_TOTAL_PRIMITIVES_IN_FRAME))
		_run_samples += 1
	var lines : PackedStringArray = []
	lines.append("кадров/с %d   кадр ср %.1f мс, худший %.1f мс" % [Engine.get_frames_per_second(), _frame_sum_ms / _frames, _frame_max_ms])
	lines.append("отрисовка: вызовов %d, треугольников %d" % [
			RenderingServer.get_rendering_info(RenderingServer.RENDERING_INFO_TOTAL_DRAW_CALLS_IN_FRAME),
			RenderingServer.get_rendering_info(RenderingServer.RENDERING_INFO_TOTAL_PRIMITIVES_IN_FRAME)])
	lines.append("узлов %d   память %.0f МБ   видеопамять %.0f МБ" % [
			Performance.get_monitor(Performance.OBJECT_NODE_COUNT),
			Performance.get_monitor(Performance.MEMORY_STATIC) / 1048576.0,
			Performance.get_monitor(Performance.RENDER_VIDEO_MEM_USED) / 1048576.0])
	lines.append("сглаживание: %s (%d из %d)   (B — следующее, Shift+B — предыдущее)" % [SMOOTH_MODES[_smooth][0], _smooth + 1, SMOOTH_MODES.size()])
	var day := _day()
	if day != null:
		var h := float(day.get("hour"))
		lines.append("время %02d:%02d%s   ([ и ] — мотать, \\ — стоп)" % [floori(h), floori(fmod(h, 1.0) * 60.0),
				"" if bool(day.get("running")) else " (стоит)"])
	if is_instance_valid(world):
		lines.append("чанков %d   очередь чанков %d   очередь травы %d" % [
				(world.get("streamer") as ChunkStreamer).loaded_count(),
				(world.get("streamer") as ChunkStreamer).spawn_queue_size(),
				(world.get("streamer") as ChunkStreamer).grass_queue_size()])
		var player := get_tree().get_first_node_in_group("player") as Node3D
		if player != null:
			lines.append(_weather_line(player.global_position))
			var local := (world as Node3D).to_local(player.global_position)
			lines.append("игрок: мир (%.0f, %.0f) м, высота %.0f м   от нуля сцены %.2f км   переносов нуля %d" % [
					local.x, local.z, local.y, player.global_position.length() / 1000.0,
					int(world.get("rebase_count"))])
		var cam := get_viewport().get_camera_3d()
		if cam is DebugFreeCamera:   # свободная камера F2 — где она сама
			var cl := (world as Node3D).to_local(cam.global_position)
			lines.append("камера: мир (%.0f, %.0f) м, высота %.0f м   до игрока %.0f м   (P — игрок сюда, J — к координатам)" % [
					cl.x, cl.z, cl.y,
					cam.global_position.distance_to(player.global_position) if player != null else 0.0])
	_label.text = "\n".join(lines)
	_acc = 0.0
	_frames = 0
	_frame_sum_ms = 0.0
	_frame_max_ms = 0.0


func _finish_run() -> void:
	_run_active = false
	var n := _run_frames.size()
	if n == 0:
		return
	var sorted := _run_frames.duplicate()
	sorted.sort()
	var sum := 0.0
	var over_33 := 0
	for ms: float in sorted:
		sum += ms
		if ms > 33.3:
			over_33 += 1
	# «1% худших»: среднее по худшему проценту кадров — показывает рывки лучше, чем среднее.
	var worst_n := maxi(1, floori(n / 100.0))
	var worst_sum := 0.0
	for i in worst_n:
		worst_sum += sorted[n - 1 - i]
	var lines : PackedStringArray = []
	lines.append("========== ЗАМЕР НА ХОДУ №%d: %.0f с ==========" % [_run_number, _run_time])
	lines.append("  кадров %d, кадров/с ср %.0f" % [n, n / _run_time])
	lines.append("  кадр: ср %.1f мс, медиана %.1f, 1%% худших %.1f, худший %.1f" % [sum / n, sorted[floori(n / 2.0)], worst_sum / worst_n, sorted[n - 1]])
	lines.append("  кадров дольше 33 мс (рывки): %d" % over_33)
	if _run_samples > 0:
		lines.append("  вызовов отрисовки: ср %d, макс %d; треугольников макс %d" % [roundi(float(_run_draw_sum) / _run_samples), _run_draw_max, _run_tris_max])
	lines.append("  узлов %d, память %.0f МБ, видеопамять %.0f МБ" % [
			Performance.get_monitor(Performance.OBJECT_NODE_COUNT),
			Performance.get_monitor(Performance.MEMORY_STATIC) / 1048576.0,
			Performance.get_monitor(Performance.RENDER_VIDEO_MEM_USED) / 1048576.0])
	lines.append("====================================================")
	print("\n".join(lines))
