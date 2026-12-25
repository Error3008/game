extends RefCounted
## Что погода делает с небом и солнцем (этап 11, шаг 3). Чистый расчёт для рабочего потока, зовёт его clouds.gd:
##  * пелена — картинка «направление взгляда → сколько неба закрыто и насколько темно»: по ней рисуют себя небо,
##    звёзды, луна и дальние облака, от неба цвет берут туман и рассеянный свет;
##  * карта света — «место на земле → какая доля солнца доходит»: пятна от отдельных облаков и сплошная тень туч.

const GRID := 41           ## узлов погоды на сторону
const GRID_M := 1800.0     ## шаг узлов: сетка видит на 36 км
const GRID_STATE := 4      ## чисел в узле: пелена, темнота, осадки, рост вверх
const AZ := 64             ## направлений по кругу
const EL := 20             ## строк по высоте; строка = корень из синуса высоты, у горизонта строки чаще
const DIST_M: PackedFloat32Array = [1500.0, 2500.0, 4000.0, 6000.0, 8500.0, 11500.0, 15000.0, 19000.0, 24000.0, 30000.0]
const FRONT_HAZE_M := 26000.0  ## дальше этого фронт почти теряется в дымке
const LAYER_HAZE_M := 9000.0   ## дальше этого слой туч у горизонта сливается в ровный тон
const SHADE := 96          ## точек карты света на сторону
const SHADE_M := 200.0     ## размер точки; клетка облаков делится на него нацело
const SPOT_DARK := 0.72    ## сколько солнца закрывает одно облако
const SUN_LEFT := 0.10     ## сколько солнца пробивается сквозь самую тяжёлую тучу


## Сколько закрывает пелена при доле облаков cover: в облачную погоду её почти нет, к пасмурной — сплошная.
static func veil_of(cover: float) -> float:
	return smoothstep(0.4, 0.95, cover)


## Значение поля в точке сетки (координаты в шагах сетки).
static func _field(grid: PackedFloat32Array, x: float, y: float, k: int) -> float:
	x = clampf(x, 0.0, GRID - 1.001)
	y = clampf(y, 0.0, GRID - 1.001)
	var xi: int = int(x)
	var yi: int = int(y)
	var i: int = (xi * GRID + yi) * GRID_STATE + k
	var fy: float = y - yi
	return lerpf(lerpf(grid[i], grid[i + GRID_STATE], fy),
			lerpf(grid[i + GRID * GRID_STATE], grid[i + (GRID + 1) * GRID_STATE], fy), x - xi)


## Пелена по направлениям: пары (закрыто, темно), строка за строкой от горизонта к зениту.
## [param base] — низ туч над глазом, м. Середина сетки — глаз.
static func panorama(grid: PackedFloat32Array, base: float) -> PackedFloat32Array:
	var out := PackedFloat32Array()
	out.resize(AZ * EL * 2)
	var mid: float = (GRID - 1) * 0.5
	var steps: int = DIST_M.size()
	# у самого горизонта слой туч не разобрать: там средняя погода вокруг, без полос
	var mean := Vector2.ZERO
	for x in range(-6, 7):
		for y in range(-6, 7):
			mean += Vector2(_field(grid, mid + x, mid + y, 0), _field(grid, mid + x, mid + y, 1)) / 169.0
	for a in AZ:
		var dir := Vector2.from_angle(TAU * a / AZ)
		# тучи вдоль этого направления: насколько плотный столб и до какой высоты
		var solid := PackedFloat32Array()
		var top := PackedFloat32Array()
		var dark := PackedFloat32Array()
		for s: float in DIST_M:
			var p: Vector2 = dir * (s / GRID_M)
			var fall: float = _field(grid, mid + p.x, mid + p.y, 2)
			solid.append(smoothstep(0.0, 0.7, fall) * exp(-s / FRONT_HAZE_M))
			top.append(base + 500.0 + 700.0 * fall + 1600.0 * _field(grid, mid + p.x, mid + p.y, 3))
			dark.append(_field(grid, mid + p.x, mid + p.y, 1) * exp(-s / FRONT_HAZE_M))
		for e in EL:
			var up: float = pow(float(e) / (EL - 1), 2.0)  # синус высоты взгляда
			var slope: float = up / sqrt(maxf(1.0 - up * up, 1.0e-6))
			# сплошной слой туч над головой: где луч его пересекает
			var far: float = minf(base / maxf(slope, 1.0e-4), GRID_M * mid)
			var q: Vector2 = dir * (far / GRID_M)
			var near: float = exp(-pow(far / LAYER_HAZE_M, 2.0))
			var cover: float = lerpf(mean.x, _field(grid, mid + q.x, mid + q.y, 0), near)
			var weight: float = cover
			var sum: float = cover * lerpf(mean.y, _field(grid, mid + q.x, mid + q.y, 1), near)
			# стена дождя и туч вдали: луч проходит ниже её верха
			for j in steps:
				var h: float = DIST_M[j] * slope
				if h >= top[j] or solid[j] <= 0.0:
					continue
				var wall: float = solid[j] * smoothstep(top[j], top[j] * 0.2, h) * 0.7
				cover = 1.0 - (1.0 - cover) * (1.0 - wall)
				weight += wall
				sum += wall * dark[j]
			var i: int = (e * AZ + a) * 2
			out[i] = cover
			out[i + 1] = sum / maxf(weight, 1.0e-4)
	return _smooth(_smooth(out))


## Соседние направления сглажены: иначе край дальней тучи идёт ступеньками.
static func _smooth(sky: PackedFloat32Array) -> PackedFloat32Array:
	var out: PackedFloat32Array = sky.duplicate()
	for e in EL:
		var row: int = e * AZ
		for a in AZ:
			var left: int = (row + (a + AZ - 1) % AZ) * 2
			var right: int = (row + (a + 1) % AZ) * 2
			var i: int = (row + a) * 2
			out[i] = sky[i] * 0.5 + (sky[left] + sky[right]) * 0.25
			out[i + 1] = sky[i + 1] * 0.5 + (sky[left + 1] + sky[right + 1]) * 0.25
	return out


## Карта света до облаков: сплошная тень туч. Середина карты — угол клетки anchor, сетка погоды сдвинута на [param eye] м.
static func shade_start(grid: PackedFloat32Array, eye: Vector2) -> PackedFloat32Array:
	var out := PackedFloat32Array()
	out.resize(SHADE * SHADE)
	var mid: float = (GRID - 1) * 0.5
	for x in SHADE:
		var gx: float = mid + ((x + 0.5 - SHADE * 0.5) * SHADE_M - eye.x) / GRID_M
		for y in SHADE:
			out[x * SHADE + y] = 1.0 - _field(grid, gx, mid + ((y + 0.5 - SHADE * 0.5) * SHADE_M - eye.y) / GRID_M, 0)
	return out


## Пятно тени одного облака: at — место от середины карты, м.
static func shade_spot(shade: PackedFloat32Array, at: Vector2, radius: float) -> void:
	var reach: float = radius * 1.25 + SHADE_M * 0.5
	var c: Vector2 = at / SHADE_M + Vector2.ONE * (SHADE * 0.5 - 0.5)
	var r: float = reach / SHADE_M
	for x in range(maxi(ceili(c.x - r), 0), mini(floori(c.x + r), SHADE - 1) + 1):
		for y in range(maxi(ceili(c.y - r), 0), mini(floori(c.y + r), SHADE - 1) + 1):
			var d: float = Vector2(x - c.x, y - c.y).length() * SHADE_M
			shade[x * SHADE + y] *= 1.0 - SPOT_DARK * minf(radius / 150.0, 1.0) * smoothstep(reach, radius * 0.4, d)


## Доля солнца по прозрачности облаков над местом.
static func sun_share(open: float) -> float:
	return lerpf(SUN_LEFT, 1.0, open)


## Картинка «было, стало» из двух наборов пар или чисел.
static func image(was: PackedFloat32Array, now: PackedFloat32Array, width: int, height: int) -> Image:
	var per: int = now.size() / (width * height)
	var data := PackedFloat32Array()
	data.resize(now.size() * 2)
	for i in width * height:
		for k in per:
			data[(i * 2) * per + k] = was[i * per + k]
			data[(i * 2 + 1) * per + k] = now[i * per + k]
	var img := Image.create_from_data(width, height, false, Image.FORMAT_RGBAF if per == 2 else Image.FORMAT_RGF, data.to_byte_array())
	img.convert(Image.FORMAT_RGBAH if per == 2 else Image.FORMAT_RGH)
	return img
