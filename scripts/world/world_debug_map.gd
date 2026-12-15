@tool
class_name WorldDebugMap
extends RefCounted
## Отладочная 2D-карта мира (кнопки get_map_image и get_world_maps в инспекторе, scripts/tools/render_world_maps.gd):
## биомы, высоты, маски леса и холмов, режим «по высоте» с изолиниями; поверх — сетка км, линейка масштаба,
## зона генерации и точка старта. Только чтение выборки рельефа; высоты и цвета считаются построчно в WorkerThreadPool.

enum Mode {
	BIOMES,
	BIOMES_SHADED,
	HEIGHTMAP,
	FOREST_SPAWN_MASK,
	ROUGHNESS_MAP,
	ELEVATION,  ## цвет по высоте в метрах + затенение склонов + изолинии
}

## Цвета режима «по высоте»: [высота, м; цвет]. Ниже уровня воды — оттенки синего по глубине.
const ELEVATION_STOPS : Array = [
	[0.0, Color(0.78, 0.74, 0.55)],     # берег
	[5.0, Color(0.42, 0.62, 0.32)],     # низины
	[60.0, Color(0.58, 0.70, 0.36)],    # равнины
	[200.0, Color(0.80, 0.74, 0.46)],   # предгорья
	[500.0, Color(0.66, 0.50, 0.32)],   # горы
	[1000.0, Color(0.52, 0.45, 0.42)],  # скалы
	[1300.0, Color(0.95, 0.96, 0.98)],  # снег
]
## Шаги сетки, м: берётся наименьший, при котором линий не больше GRID_MAX_LINES.
const GRID_STEPS : Array[float] = [50.0, 100.0, 200.0, 500.0, 1000.0, 2000.0, 5000.0, 10000.0, 20000.0, 50000.0]
const GRID_MAX_LINES := 8
const TEXT_SCALE := 2

var sampler : TerrainSampler
## Уровень воды, м.
var water_level : float = 0.0
var mode : Mode = Mode.BIOMES_SHADED
var image_size : int = 1024
## Мировые координаты левого верхнего пикселя.
var offset : Vector2 = Vector2.ZERO
## Метров на пиксель.
var zoom : float = 128.0
var draw_zone : bool = true
## Зона генерации: центр (мировые координаты) и радиус (м).
var zone_center : Vector2 = Vector2.ZERO
var zone_radius : float = 0.0
## Сетка км с подписями и линейка масштаба.
var draw_grid : bool = false
## Шаг изолиний, м (режим ELEVATION); каждая пятая — толще. 0 — без изолиний.
var contour_step_m : float = 10.0
## Точка старта игрока (мировые координаты); отмечается красным кругом.
var draw_start : bool = false
var start_point : Vector2 = Vector2.ZERO
## Подпись для вывода хода работы в консоль (каждые 10% строк); пусто — молча.
var progress_label : String = ""

# Ход работы: сколько строк готово в текущей стадии (строки считаются в разных потоках).
var _progress_mutex := Mutex.new()
var _rows_done : int = 0
var _phase : String = ""
var _t_start : int = 0
var _t_last_print : int = 0

# Высоты по пикселям, м: без мелкого шума (цвет биомов) и с ним (режим «по высоте»).
var _h_norm : PackedFloat32Array
var _h_m : PackedFloat32Array
## Множители биомов для маски объектов (любой объект), считаются в начале render().
var _object_factors : PackedFloat32Array


func render() -> Image:
	# Без выборки рельефа каждый пиксель дал бы ошибку — миллион строк в консоль и замерший редактор.
	if sampler == null:
		push_error("WorldDebugMap: нет выборки рельефа (sampler), карта не строится.")
		return Image.create(image_size, image_size, false, Image.FORMAT_RGB8)
	_t_start = Time.get_ticks_msec()
	_t_last_print = _t_start
	_object_factors = sampler.object_factors(null)
	_compute_heights()
	var map := _compute_colors()
	if draw_grid:
		_draw_grid(map)
	if draw_zone:
		_draw_zone(map)
	if draw_start:
		_draw_start(map)
	return map


## Высоты всех пикселей; строки — в WorkerThreadPool (выборка только читает поля).
func _compute_heights() -> void:
	var n := image_size * image_size
	_h_norm = PackedFloat32Array()
	_h_norm.resize(n)
	_h_m = PackedFloat32Array()
	_h_m.resize(n)
	var rows : Array = []
	rows.resize(image_size)
	_start_phase("высоты")
	var task := WorkerThreadPool.add_group_task(_height_row.bind(rows), image_size)
	WorkerThreadPool.wait_for_group_task_completion(task)
	for y in range(image_size):
		var row : Array = rows[y]
		var rn : PackedFloat32Array = row[0]
		var rm : PackedFloat32Array = row[1]
		for x in range(image_size):
			_h_norm[y * image_size + x] = rn[x]
			_h_m[y * image_size + x] = rm[x]


func _height_row(y: int, rows: Array) -> void:
	var rn := PackedFloat32Array()
	rn.resize(image_size)
	var rm := PackedFloat32Array()
	rm.resize(image_size)
	for x in range(image_size):
		var pos := _world_pos(x, y)
		var h := sampler.height_m(pos)
		rn[x] = h
		rm[x] = h + sampler.micro_height(pos)
	rows[y] = [rn, rm]
	_row_done()


## Цвета всех пикселей; строки — в WorkerThreadPool, картинка собирается из готовых строк.
func _compute_colors() -> Image:
	var rows : Array = []
	rows.resize(image_size)
	_start_phase("цвета")
	var task := WorkerThreadPool.add_group_task(_color_row.bind(rows), image_size)
	WorkerThreadPool.wait_for_group_task_completion(task)
	var data := PackedByteArray()
	for y in range(image_size):
		data.append_array(rows[y] as PackedByteArray)
	return Image.create_from_data(image_size, image_size, false, Image.FORMAT_RGB8, data)


func _color_row(y: int, rows: Array) -> void:
	var row := PackedByteArray()
	row.resize(image_size * 3)
	for x in range(image_size):
		var c := _pixel_color(x, y)
		# Как Image.set_pixel для RGB8: отбрасывание дробной части.
		row[x * 3] = int(clampf(c.r * 255.0, 0.0, 255.0))
		row[x * 3 + 1] = int(clampf(c.g * 255.0, 0.0, 255.0))
		row[x * 3 + 2] = int(clampf(c.b * 255.0, 0.0, 255.0))
	rows[y] = row
	_row_done()


func _start_phase(phase: String) -> void:
	_phase = phase
	_rows_done = 0


## Строка готова; не чаще раза в секунду — строка в консоль (если задана подпись).
func _row_done() -> void:
	if progress_label.is_empty():
		return
	_progress_mutex.lock()
	_rows_done += 1
	var now := Time.get_ticks_msec()
	var report := now - _t_last_print >= 1000
	if report:
		_t_last_print = now
	var done := _rows_done
	_progress_mutex.unlock()
	if report:
		print("%s: %s %d%% (%.0f с)" % [progress_label, _phase, floori(done * 100.0 / image_size), (now - _t_start) / 1000.0])


func _world_pos(x: int, y: int) -> Vector2:
	return Vector2(offset.x + x * zoom, offset.y + y * zoom)


## Высота пикселя без мелкого шума, м; за краем картинки — прямо из выборки.
func _norm_at(x: int, y: int) -> float:
	if x >= 0 and x < image_size and y >= 0 and y < image_size:
		return _h_norm[y * image_size + x]
	return sampler.height_m(_world_pos(x, y))


## Высота пикселя в метрах; за краем картинки — ближайший пиксель.
func _m_at(x: int, y: int) -> float:
	return _h_m[clampi(y, 0, image_size - 1) * image_size + clampi(x, 0, image_size - 1)]


func _pixel_color(x: int, y: int) -> Color:
	var world_pos := _world_pos(x, y)
	var height := _norm_at(x, y)
	match mode:
		Mode.BIOMES, Mode.BIOMES_SHADED:
			var c := sampler.color(world_pos, height)
			if mode == Mode.BIOMES_SHADED and height > water_level:
				# Псевдо-затенение рельефа (свет падает с северо-запада)
				var slope := (_norm_at(x - 1, y - 1) - height) * 0.08
				var shade := clampf(1.0 + slope, 0.45, 1.4)
				c = Color(clampf(c.r * shade, 0.0, 1.0), clampf(c.g * shade, 0.0, 1.0), clampf(c.b * shade, 0.0, 1.0))
			return c
		Mode.HEIGHTMAP:
			var norm_h := clampf((height + 50.0) / 150.0, 0.0, 1.0)
			if height <= water_level:
				return Color(0.0, 0.1, 0.3).lerp(Color(0.1, 0.4, 0.7), norm_h)
			return Color(norm_h, norm_h, norm_h)
		Mode.FOREST_SPAWN_MASK:
			var w_f := sampler.objects_weight(world_pos, _object_factors)
			return Color(w_f * 0.1, 0.08 + w_f * 0.7, w_f * 0.15)
		Mode.ROUGHNESS_MAP:
			var w_h := sampler.hill_area(world_pos)
			return Color(w_h * 0.85, w_h * 0.55, w_h * 0.2)
		Mode.ELEVATION:
			return _elevation_color(x, y)
	return Color.MAGENTA


## Режим «по высоте»: цвет по метрам, затенение склонов (свет с северо-запада), изолинии.
func _elevation_color(x: int, y: int) -> Color:
	var h := _m_at(x, y)
	if h <= water_level:
		var depth := clampf((water_level - h) / 60.0, 0.0, 1.0)
		return Color(0.25, 0.55, 0.80).lerp(Color(0.05, 0.15, 0.40), depth)

	var c : Color = ELEVATION_STOPS[-1][1]
	for i in range(ELEVATION_STOPS.size() - 1):
		var h1 : float = ELEVATION_STOPS[i + 1][0]
		if h < h1:
			var h0 : float = ELEVATION_STOPS[i][0]
			c = (ELEVATION_STOPS[i][1] as Color).lerp(ELEVATION_STOPS[i + 1][1], clampf((h - h0) / (h1 - h0), 0.0, 1.0))
			break

	# Затенение: нормаль по соседям; на мелком масштабе склоны усилены, иначе карта мира плоская.
	var exag := clampf(zoom * 0.5, 1.0, 20.0)
	var dx := (_m_at(x + 1, y) - _m_at(x - 1, y)) / (2.0 * zoom) * exag
	var dz := (_m_at(x, y + 1) - _m_at(x, y - 1)) / (2.0 * zoom) * exag
	var n := Vector3(-dx, 1.0, -dz).normalized()
	var light := Vector3(-1.0, 1.4, -1.0).normalized()
	var shade := clampf(0.35 + 0.85 * n.dot(light), 0.4, 1.25)
	c = Color(clampf(c.r * shade, 0.0, 1.0), clampf(c.g * shade, 0.0, 1.0), clampf(c.b * shade, 0.0, 1.0))

	# Изолиния: соседний пиксель справа или снизу в другой полосе высот.
	if contour_step_m > 0.0:
		var band := floori(h / contour_step_m)
		var band_r := floori(_m_at(x + 1, y) / contour_step_m)
		var band_d := floori(_m_at(x, y + 1) / contour_step_m)
		if band_r != band or band_d != band:
			var top := maxi(band, maxi(band_r, band_d))
			var strength := 0.55 if top % 5 == 0 else 0.25
			c = c.lerp(Color(0.25, 0.15, 0.08), strength)
	return c


## Шаг сетки для текущего охвата карты, м.
func grid_step() -> float:
	var span := image_size * zoom
	for s: float in GRID_STEPS:
		if span / s <= GRID_MAX_LINES:
			return s
	return GRID_STEPS[-1]


## Сетка в мировых координатах с подписями (км) у верхнего и левого края, линейка масштаба внизу слева.
func _draw_grid(map: Image) -> void:
	var step := grid_step()
	var line_color := Color(1.0, 1.0, 1.0)
	var first_x := ceilf(offset.x / step) * step
	var gx := first_x
	while gx < offset.x + image_size * zoom:
		var px := roundi((gx - offset.x) / zoom)
		for py in range(image_size):
			_blend(map, px, py, line_color, 0.35)
		_draw_label(map, _km_text(gx, step), px + 3, 3)
		gx += step
	var gy := ceilf(offset.y / step) * step
	while gy < offset.y + image_size * zoom:
		var py := roundi((gy - offset.y) / zoom)
		for px in range(image_size):
			_blend(map, px, py, line_color, 0.35)
		if py > 20:  # не налезать на подписи верхнего края
			_draw_label(map, _km_text(gy, step), 3, py + 3)
		gy += step

	# Линейка: один шаг сетки, чёрно-белая полоса.
	var bar_px := roundi(step / zoom)
	var bx := 12
	var by := image_size - 20
	_fill_rect(map, bx - 4, by - 18, bar_px + 8, 30, Color(0.0, 0.0, 0.0), 0.55)
	_fill_rect(map, bx, by, bar_px, 6, Color(1.0, 1.0, 1.0), 1.0)
	_fill_rect(map, bx, by, floori(bar_px * 0.5), 6, Color(0.0, 0.0, 0.0), 1.0)
	var ruler_text := ("%d м" % roundi(step)) if step < 1000.0 else ("%s км" % _num_text(step / 1000.0))
	_draw_text(map, ruler_text, bx, by - 14, Color(1.0, 1.0, 1.0))


func _km_text(m: float, step: float) -> String:
	if step >= 1000.0:
		return "%d" % roundi(m / 1000.0)
	return "%.1f" % (m / 1000.0)


func _num_text(v: float) -> String:
	if is_equal_approx(v, roundf(v)):
		return "%d" % roundi(v)
	return "%.1f" % v


## Точка старта: красный круг с белой обводкой.
func _draw_start(map: Image) -> void:
	var cx := roundi((start_point.x - offset.x) / zoom)
	var cy := roundi((start_point.y - offset.y) / zoom)
	for dy in range(-8, 9):
		for dx in range(-8, 9):
			var d := sqrt(float(dx * dx + dy * dy))
			if d <= 5.5:
				_blend(map, cx + dx, cy + dy, Color(0.9, 0.05, 0.05), 1.0)
			elif d <= 7.5:
				_blend(map, cx + dx, cy + dy, Color(1.0, 1.0, 1.0), 1.0)


func _blend(map: Image, x: int, y: int, c: Color, a: float) -> void:
	if x < 0 or x >= image_size or y < 0 or y >= image_size:
		return
	map.set_pixel(x, y, map.get_pixel(x, y).lerp(c, a))


func _fill_rect(map: Image, x0: int, y0: int, w: int, h: int, c: Color, a: float) -> void:
	for y in range(y0, y0 + h):
		for x in range(x0, x0 + w):
			_blend(map, x, y, c, a)


# --- Крошечный пиксельный шрифт: цифры, точка, «к», «м», пробел. Строки глифа сверху вниз, 1 — пиксель.
const _GLYPHS : Dictionary = {
	"0": ["111", "101", "101", "101", "111"],
	"1": ["010", "110", "010", "010", "111"],
	"2": ["111", "001", "111", "100", "111"],
	"3": ["111", "001", "111", "001", "111"],
	"4": ["101", "101", "111", "001", "001"],
	"5": ["111", "100", "111", "001", "111"],
	"6": ["111", "100", "111", "101", "111"],
	"7": ["111", "001", "001", "001", "001"],
	"8": ["111", "101", "111", "101", "111"],
	"9": ["111", "101", "111", "001", "111"],
	".": ["0", "0", "0", "0", "1"],
	"-": ["000", "000", "111", "000", "000"],
	"к": ["000", "101", "110", "101", "101"],
	"м": ["00000", "10001", "11011", "10101", "10001"],
	" ": ["00", "00", "00", "00", "00"],
}


## Подпись на тёмной подложке.
func _draw_label(map: Image, text: String, x: int, y: int) -> void:
	_fill_rect(map, x - 2, y - 2, _text_width(text) + 4, 5 * TEXT_SCALE + 4, Color(0.0, 0.0, 0.0), 0.55)
	_draw_text(map, text, x, y, Color(1.0, 1.0, 1.0))


func _text_width(text: String) -> int:
	var w := 0
	for ch in text:
		var g : Array = _GLYPHS.get(ch, _GLYPHS[" "])
		w += ((g[0] as String).length() + 1) * TEXT_SCALE
	return w


func _draw_text(map: Image, text: String, x: int, y: int, c: Color) -> void:
	var cx := x
	for ch in text:
		var g : Array = _GLYPHS.get(ch, _GLYPHS[" "])
		for row in range(5):
			var line : String = g[row]
			for col in range(line.length()):
				if line[col] == "1":
					_fill_rect(map, cx + col * TEXT_SCALE, y + row * TEXT_SCALE, TEXT_SCALE, TEXT_SCALE, c, 1.0)
		cx += ((g[0] as String).length() + 1) * TEXT_SCALE


## Зона генерации: жёлтый крестик в центре и красная окружность радиуса.
func _draw_zone(map: Image) -> void:
	var center_px_x := int((zone_center.x - offset.x) / zoom)
	var center_px_y := int((zone_center.y - offset.y) / zoom)
	var radius_px := int(zone_radius / zoom)

	if radius_px < 1:
		radius_px = 1

	var border_color := Color(1.0, 0.15, 0.15, 1.0) # Ярко-красный круг зоны
	var center_color := Color(1.0, 1.0, 0.0, 1.0)  # Желтый крестик центра

	# Отрисовка центра (крестик 5x5)
	for dx in range(-2, 3):
		var px := center_px_x + dx
		var py := center_px_y
		if px >= 0 and px < image_size and py >= 0 and py < image_size:
			map.set_pixel(px, py, center_color)
	for dy in range(-2, 3):
		var px := center_px_x
		var py := center_px_y + dy
		if px >= 0 and px < image_size and py >= 0 and py < image_size:
			map.set_pixel(px, py, center_color)

	# Отрисовка окружности радиуса генерации
	var cx := center_px_x
	var cy := center_px_y
	var r := radius_px

	var x := 0
	var y := r
	var d := 1 - r

	var plot_circle_points := func(plot_x: int, plot_y: int):
		var points := [
			Vector2i(cx + plot_x, cy + plot_y),
			Vector2i(cx - plot_x, cy + plot_y),
			Vector2i(cx + plot_x, cy - plot_y),
			Vector2i(cx - plot_x, cy - plot_y),
			Vector2i(cx + plot_y, cy + plot_x),
			Vector2i(cx - plot_y, cy + plot_x),
			Vector2i(cx + plot_y, cy - plot_x),
			Vector2i(cx - plot_y, cy - plot_x),
		]
		for pt in points:
			if pt.x >= 0 and pt.x < image_size and pt.y >= 0 and pt.y < image_size:
				map.set_pixel(pt.x, pt.y, border_color)

	while x <= y:
		plot_circle_points.call(x, y)
		x += 1
		if d < 0:
			d += 2 * x + 1
		else:
			y -= 1
			d += 2 * (x - y) + 1
