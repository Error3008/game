class_name DebugStatsOverlay
extends CanvasLayer
## Панель замера (F3): кадры, худший кадр за секунду, отрисовка, узлы, память, очереди генерации мира.
## Создаётся миром в _ready (world_generation.gd). Обновляется раз в секунду.
## F4 — замер на RUN_SECONDS секунд (например, во время бега), сводка печатается в консоль.

const TOGGLE_KEY := KEY_F3
const RUN_KEY := KEY_F4
const UPDATE_INTERVAL := 1.0
const RUN_SECONDS := 20.0

var world : Node = null   # world_generation.gd: читаем очереди и число чанков

var _label := Label.new()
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


func _ready() -> void:
	layer = 100
	process_mode = Node.PROCESS_MODE_ALWAYS
	_label.position = Vector2(12, 12)
	_label.add_theme_font_size_override("font_size", 16)
	_label.add_theme_color_override("font_outline_color", Color.BLACK)
	_label.add_theme_constant_override("outline_size", 4)
	add_child(_label)
	_label.text = "замер: F3"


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


func _process(delta: float) -> void:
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
	if is_instance_valid(world):
		lines.append("чанков %d   очередь чанков %d   очередь травы %d" % [
				world.get_child_count() - (world.get("spawner") as WorldSpawner).enemies.size(),
				(world.get("_chunk_spawn_queue") as Array).size(),
				(world.get("_grass_upload_queue") as Array).size()])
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
