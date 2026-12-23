@tool
class_name WorldGenStats
extends RefCounted
## Замер генерации мира (этап 0 roadmap мира): время по частям в потоках и в основном потоке,
## счётчики объектов, худший кадр за время генерации. Потокобезопасно (через Mutex).
## Сводку печатает print_summary() после того, как игрок поставлен на землю.

## Части работы над чанком. Порядок = порядок в сводке.
const THREAD_PHASES : Array[String] = ["высоты", "сетка+коллизия", "гладь рек и озёр", "край глубины", "объекты", "текстура травы", "травинки", "чанк в потоке всего"]
const MAIN_PHASES : Array[String] = ["spawn_chunk", "стволы (коллизия)", "загрузка травы", "край глубины (дозаполнение)"]

var _mutex := Mutex.new()
var _sum_usec : Dictionary = {}   # фаза -> суммарные микросекунды
var _max_usec : Dictionary = {}   # фаза -> худший случай
var _count : Dictionary = {}      # фаза -> сколько раз
var _counters : Dictionary = {}   # имя -> число (объекты, стволы, травинки, ...)

var _t_start : int = 0
var _marks : Array = []           # [имя, мс от старта]
var _worst_frame_ms : float = 0.0
var _frames : int = 0
var _frame_ms_sum : float = 0.0


func start() -> void:
	_mutex.lock()
	_sum_usec.clear()
	_max_usec.clear()
	_count.clear()
	_counters.clear()
	_marks.clear()
	_worst_frame_ms = 0.0
	_frames = 0
	_frame_ms_sum = 0.0
	_t_start = Time.get_ticks_usec()
	_mutex.unlock()


## Записать длительность фазы (usec — от Time.get_ticks_usec()).
func add_time(phase: String, usec: int) -> void:
	_mutex.lock()
	_sum_usec[phase] = int(_sum_usec.get(phase, 0)) + usec
	_max_usec[phase] = maxi(int(_max_usec.get(phase, 0)), usec)
	_count[phase] = int(_count.get(phase, 0)) + 1
	_mutex.unlock()


func add_count(counter: String, amount: int) -> void:
	_mutex.lock()
	_counters[counter] = int(_counters.get(counter, 0)) + amount
	_mutex.unlock()


## Отметка момента («потоки закончили», «игрок на земле»). Только из основного потока.
func mark(label: String) -> void:
	_marks.append([label, (Time.get_ticks_usec() - _t_start) / 1000.0])


## Кадр во время генерации (вызывать из _process, пока генерация идёт).
func add_frame(delta: float) -> void:
	var ms := delta * 1000.0
	_frames += 1
	_frame_ms_sum += ms
	_worst_frame_ms = maxf(_worst_frame_ms, ms)


func print_summary(title: String) -> void:
	_mutex.lock()
	var lines : PackedStringArray = []
	lines.append("========== ЗАМЕР МИРА: %s ==========" % title)
	for m: Array in _marks:
		lines.append("  %-28s %8.0f мс от старта" % [m[0], m[1]])
	if _frames > 0:
		lines.append("  кадры во время генерации:   %d, среднее %.1f мс, худший %.1f мс" % [_frames, _frame_ms_sum / _frames, _worst_frame_ms])
	lines.append("  --- в потоках (на чанк): среднее / худшее, мс ---")
	for p: String in THREAD_PHASES:
		_append_phase(lines, p)
	lines.append("  --- в основном потоке (на чанк): среднее / худшее, мс ---")
	for p: String in MAIN_PHASES:
		_append_phase(lines, p)
	lines.append("  --- счётчики ---")
	var keys := _counters.keys()
	keys.sort()
	for k: String in keys:
		lines.append("  %-28s %d" % [k, _counters[k]])
	lines.append("====================================================")
	_mutex.unlock()
	print("\n".join(lines))


func _append_phase(lines: PackedStringArray, p: String) -> void:
	var n := int(_count.get(p, 0))
	if n == 0:
		return
	lines.append("  %-28s %7.2f / %7.2f   (раз: %d, всего %.0f мс)" % [
			p, int(_sum_usec[p]) / 1000.0 / n, int(_max_usec[p]) / 1000.0, n, int(_sum_usec[p]) / 1000.0])
