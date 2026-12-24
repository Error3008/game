@tool
class_name TerrainSampler
extends RefCounted
## Выборка рельефа в точке мира: высота, мелкий шум, климат, веса биомов, цвет.
## Поля заполняет генератор (world_generation.gd → _build_sampler) перед генерацией;
## во время генерации они только читаются, поэтому функции можно звать из рабочих потоков.
## Высота height_m() — в метрах, без мелкого шума (его добавляет micro_height()): сумма слоёв материк + горы + холмы.

## Биомы (BiomeData); задаёт генератор через set_biomes(). Только читаются.
var biomes: Array[BiomeData] = []
## Индекс водного биома и биомы суши по убыванию приоритета (собирает set_biomes()).
var _water_index: int = -1
var _land_order: PackedInt32Array = PackedInt32Array()
## Сколько верхних слоёв суши рисуются с «границей в пикселе» (BiomeData.pixel_edge), 0…PIXEL_MAX.
const PIXEL_MAX := 3
var _pixel_count: int = 0

## Размер пятна каждого шума, м (частота шума = 1 / размер). Частота в самих шумах сцены не используется.
var micro_noise_size: float = 66.66667
var forest_noise_size: float = 100000.0

var micro_noise: FastNoiseLite

## Уровень воды, м.
var water_level: float = 0.0
## Сторона мира, м.
var world_size: float = 64000.0

## Мелкие пятна влажности (прежний шум леса): поляны и рощи внутри климатических областей.
var forest_noise: FastNoiseLite

## Климат (этап 4.2). Температура: крупный шум 0…1, с высотой падает на temperature_lapse_per_km за км над водой.
var temperature_noise: FastNoiseLite
var temperature_noise_size: float = 16000.0
var temperature_lapse_per_km: float = 0.5
## Влажность: крупный шум 0…1, смешанный с пятнами forest_noise в доле humidity_patch_mix.
var humidity_noise: FastNoiseLite
var humidity_noise_size: float = 20000.0
var humidity_patch_mix: float = 0.5

## Материк (этап 2.2). Мир — квадрат от 0 до world_size, материк вокруг центра.
var continent_noise: FastNoiseLite
var continent_noise_size: float = 20000.0
## Шум искажения координат (рваный берег) и сила сдвига, м.
var continent_warp_noise: FastNoiseLite
var continent_warp_noise_size: float = 3000.0
var continent_warp_m: float = 1500.0
## Сколько суши: прибавка к шуму материка (больше — суши больше).
var continent_land_bias: float = 0.25
## Купол: насколько суша тянется к центру мира (вычитается dome × r², r — доля пути от центра к краю).
var continent_dome: float = 0.8
## Ширина края мира, м: в этой полосе материк гарантированно уходит в океан.
var continent_edge_width_m: float = 8000.0
## Высота суши в глубине материка, м, и глубина океана, м.
var continent_land_height_m: float = 50.0
var continent_ocean_depth_m: float = 60.0

## Горы (этап 2.3). Маска «где горы» = область из крупного шума × глубина суши.
var mountain_mask_noise: FastNoiseLite
var mountain_mask_noise_size: float = 12000.0
## Порог шума маски и ширина мягкого края (на краю — предгорья).
var mountain_mask_threshold: float = 0.1
var mountain_mask_margin: float = 0.15
## Глубина суши (continent_land), от которой горы начинают расти и на которой выходят в полную силу.
var mountain_inland_from: float = 0.05
var mountain_inland_to: float = 0.3
## Гребневый шум хребтов, искажение координат (изгиб хребтов) и его сила, м.
var mountain_ridge_noise: FastNoiseLite
var mountain_ridge_noise_size: float = 12000.0
var mountain_warp_noise: FastNoiseLite
var mountain_warp_noise_size: float = 2500.0
var mountain_warp_m: float = 700.0
## Подъём всей горной области, м (основание массива), и высота хребтов над ним, м.
var mountain_base_m: float = 150.0
var mountain_ridge_height_m: float = 1210.0
## Степень гребня: больше — вершины острее, долины шире.
var mountain_sharpness: float = 3.0
## Где доля голых биомов (камень, снег) больше этого — объектов нет (траву убирает плотность травы биома).
var bare_cover_limit: float = 0.5
## Цвет издали (этап 4.5): насколько трава закрывает землю, когда травинки не рисуются (0…1,
## множитель плотности травы), и тон травы между корнем (0) и верхушкой (1).
var far_grass_cover: float = 0.8
var far_grass_tone: float = 0.6

## Холмы и мелкий рельеф (этап 2.4). Холмистые области — из крупного шума (порог и мягкий край).
var hill_area_noise: FastNoiseLite
var hill_area_noise_size: float = 8000.0
var hill_area_threshold: float = 0.05
var hill_area_margin: float = 0.25
## Холмы: высота в холмистых областях и лёгкие волны на равнинах, м.
var hill_noise: FastNoiseLite
var hill_noise_size: float = 1200.0
var hill_height_m: float = 80.0
var hill_plains_height_m: float = 5.0
## Отроги на горах (гребневый шум), растут вместе с маской гор, м.
var spur_noise: FastNoiseLite
var spur_noise_size: float = 2000.0
var spur_height_m: float = 200.0
## Мелкий рельеф по всей суше: ± м.
var detail_noise: FastNoiseLite
var detail_noise_size: float = 150.0
var detail_height_m: float = 1.5
## Затухание к берегу по continent_land: от нуля (берег) до полной силы.
var hill_coast_from: float = 0.0
var hill_coast_to: float = 0.15


## Применяет сид мира: заменяет шумы их копиями с производными сидами и частотой 1 / размер пятна
## (сид и частота в самих шумах сцены не используются) и берёт уровень воды из конфига.
## Звать в основном потоке после заполнения полей.
func apply_world_config(config: WorldConfig) -> void:
	water_level = config.water_level
	world_size = config.world_size
	micro_noise = noise_copy(micro_noise, config.noise_seed(WorldConfig.SEED_MICRO), micro_noise_size)
	forest_noise = noise_copy(forest_noise, config.noise_seed(WorldConfig.SEED_FOREST), forest_noise_size)
	continent_noise = noise_copy(continent_noise if continent_noise else default_fbm(5),
			config.noise_seed(WorldConfig.SEED_CONTINENT), continent_noise_size)
	continent_warp_noise = noise_copy(continent_warp_noise if continent_warp_noise else default_fbm(3),
			config.noise_seed(WorldConfig.SEED_CONTINENT_WARP), continent_warp_noise_size)
	mountain_mask_noise = noise_copy(mountain_mask_noise if mountain_mask_noise else default_fbm(3),
			config.noise_seed(WorldConfig.SEED_MOUNTAIN_MASK), mountain_mask_noise_size)
	mountain_ridge_noise = noise_copy(mountain_ridge_noise if mountain_ridge_noise else default_ridged(3),
			config.noise_seed(WorldConfig.SEED_MOUNTAIN_RIDGE), mountain_ridge_noise_size)
	mountain_warp_noise = noise_copy(mountain_warp_noise if mountain_warp_noise else default_fbm(2),
			config.noise_seed(WorldConfig.SEED_MOUNTAIN_WARP), mountain_warp_noise_size)
	hill_area_noise = noise_copy(hill_area_noise if hill_area_noise else default_fbm(3),
			config.noise_seed(WorldConfig.SEED_HILL_AREA), hill_area_noise_size)
	hill_noise = noise_copy(hill_noise if hill_noise else default_fbm(3),
			config.noise_seed(WorldConfig.SEED_HILL), hill_noise_size)
	spur_noise = noise_copy(spur_noise if spur_noise else default_ridged(3),
			config.noise_seed(WorldConfig.SEED_SPUR), spur_noise_size)
	detail_noise = noise_copy(detail_noise if detail_noise else default_fbm(3),
			config.noise_seed(WorldConfig.SEED_DETAIL), detail_noise_size)
	temperature_noise = noise_copy(temperature_noise if temperature_noise else default_fbm(3),
			config.noise_seed(WorldConfig.SEED_TEMPERATURE), temperature_noise_size)
	humidity_noise = noise_copy(humidity_noise if humidity_noise else default_fbm(3),
			config.noise_seed(WorldConfig.SEED_HUMIDITY), humidity_noise_size)


## Задаёт биомы: ровно один водный, хотя бы один биом суши. Звать в основном потоке.
## Порядок слоёв суши — по убыванию приоритета (при равном — по порядку в списке).
func set_biomes(list: Array[BiomeData]) -> void:
	biomes = list
	_water_index = -1
	var land: Array[int] = []
	for i in range(list.size()):
		if list[i].water:
			assert(_water_index < 0, "Биомы: водный биом должен быть один")
			_water_index = i
		else:
			land.append(i)
	assert(_water_index >= 0 and not land.is_empty(), "Биомы: нужен один водный и хотя бы один биом суши")
	land.sort_custom(func(a: int, b: int) -> bool:
		return list[a].priority > list[b].priority or (list[a].priority == list[b].priority and a < b))
	_land_order = PackedInt32Array(land)
	_pixel_count = 0
	for k in range(_land_order.size() - 1):
		var b := list[_land_order[k]]
		if not b.pixel_edge:
			break
		if _pixel_count >= PIXEL_MAX or not _pixel_ok(b):
			push_warning("Биом «%s»: граница в пикселе не поддерживается (нужно: среди трёх верхних слоёв, " % b.name
					+ "без условий влажности, холмистости и сырости, без травы) — рисуется по узлам")
			break
		_pixel_count += 1
	for k in range(_pixel_count, _land_order.size()):
		if list[_land_order[k]].pixel_edge:
			push_warning("Биом «%s»: граница в пикселе — только у верхних слоёв подряд, здесь не действует" % list[_land_order[k]].name)


static func _pixel_ok(b: BiomeData) -> bool:
	return b.humidity_range.x <= -1.0 and b.humidity_range.y >= 2.0 \
			and b.hilliness_range.x <= -1.0 and b.hilliness_range.y >= 2.0 \
			and b.wetness_range.x <= -1.0 and b.wetness_range.y >= 2.0 and b.grass_density <= 0.0


## Шум по умолчанию, если в инспекторе не задан: гладкий симплекс с октавами.
static func default_fbm(octaves: int) -> FastNoiseLite:
	var n := FastNoiseLite.new()
	n.noise_type = FastNoiseLite.TYPE_SIMPLEX_SMOOTH
	n.fractal_type = FastNoiseLite.FRACTAL_FBM
	n.fractal_octaves = octaves
	return n


## Гребневый шум по умолчанию: острые гребни там, где обычный шум проходит через ноль.
static func default_ridged(octaves: int) -> FastNoiseLite:
	var n := default_fbm(octaves)
	n.fractal_type = FastNoiseLite.FRACTAL_RIDGED
	return n


## Копия шума с заданным сидом и частотой 1 / size_m (size_m — размер пятна в метрах).
static func noise_copy(noise: FastNoiseLite, seed_val: int, size_m: float) -> FastNoiseLite:
	if noise == null:
		return null
	var copy := noise.duplicate() as FastNoiseLite
	copy.seed = seed_val
	copy.frequency = 1.0 / size_m
	return copy


func micro_height(pos: Vector2) -> float:
	return micro_noise.get_noise_2dv(pos)


## Вес объектов в точке 0…1: Σ вес биома × множитель биома (factors — по порядку biomes,
## см. object_factors). Без учёта крутизны — голые склоны отсекает bare_at() при расстановке.
func objects_weight(pos: Vector2, factors: PackedFloat32Array) -> float:
	var w := biome_weights(pos, height_m(pos), 0.0)
	var t := 0.0
	for i in range(w.size()):
		t += factors[i] * w[i]
	return t


## Множители биомов для objects_weight: плотность объектов биома (× множитель объекта в этом биоме),
## если в его списке есть item (item = null — любой объект), иначе 0.
func object_factors(item: SpawnableItem) -> PackedFloat32Array:
	var f := PackedFloat32Array()
	f.resize(biomes.size())
	for i in range(biomes.size()):
		var b: BiomeData = biomes[i]
		if item == null and not b.objects.is_empty():
			f[i] = b.object_density
		elif item != null and b.objects.has(item):
			f[i] = b.object_density * float(b.object_multipliers.get(item, 1.0))
	return f


## Температура 0…1 (может уйти ниже 0 высоко в горах); h — высота из height_m(), м.
func temperature(pos: Vector2, h: float) -> float:
	return temperature_base(pos) - maxf(h - water_level, 0.0) * 0.001 * temperature_lapse_per_km


## Температура без поправки на высоту (только крупный шум), 0…1. Её видеокарта интерполирует между узлами,
## а высоту берёт свою, в точке экрана (граница в пикселе).
func temperature_base(pos: Vector2) -> float:
	return (temperature_noise.get_noise_2dv(pos) + 1.0) * 0.5


## Влажность 0…1: крупный шум, смешанный с мелкими пятнами forest_noise.
func humidity(pos: Vector2) -> float:
	var hum := (humidity_noise.get_noise_2dv(pos) + 1.0) * 0.5
	if forest_noise:
		hum = lerpf(hum, (forest_noise.get_noise_2dv(pos) + 1.0) * 0.5, humidity_patch_mix)
	return hum


## Высота точки, м, без мелкого шума.
func height_m(pos: Vector2) -> float:
	# «Сколько суши» считаем один раз: оно нужно всем трём слоям.
	var land := continent_land(pos)
	var mask := _mountain_mask_at(pos, land)
	return _continent_m_at(land) + _mountains_m_at(pos, mask) + _hills_m_at(pos, land, mask)


## «сколько здесь суши». > 0 — суша (чем больше, тем глубже в материке), < 0 — море.
## Пригодится и горам (2.3): их ставим там, где значение велико.
func continent_land(pos: Vector2) -> float:
	var p := pos
	if continent_warp_noise:
		# Две независимые выборки (сдвиг по второй — просто другое место того же шума).
		p += Vector2(continent_warp_noise.get_noise_2d(pos.x, pos.y),
				continent_warp_noise.get_noise_2d(pos.x + 51713.0, pos.y - 23071.0)) * continent_warp_m
	var half := world_size * 0.5
	var r := p.distance_to(Vector2(half, half)) / half
	var land := continent_noise.get_noise_2dv(p) + continent_land_bias - continent_dome * r * r
	# Край мира: к r = 1 (середина стороны квадрата) и дальше — только океан.
	var edge := smoothstep(1.0 - continent_edge_width_m / half, 1.0, r)
	return lerpf(land, -0.5, edge)


## Слой 1 — материк и край мира (этап 2.2), м. Берег на уровне воды,
## суша поднимается к continent_land_height_m, дно опускается к −continent_ocean_depth_m.
func continent_m(pos: Vector2) -> float:
	return _continent_m_at(continent_land(pos))


func _continent_m_at(land: float) -> float:
	# Кривая t·(2 − t): наклон сразу от берега (иначе у воды широкая ровная полоса, и мелкий шум рвёт её на крапинки).
	if land >= 0.0:
		var t := minf(land / 0.4, 1.0)
		return water_level + continent_land_height_m * t * (2.0 - t)
	var d := minf(-land / 0.3, 1.0)
	return water_level - continent_ocean_depth_m * d * (2.0 - d)


## «где горы», 0…1. Горная область из крупного шума, только в глубине суши;
## мягкий край маски — предгорья.
func mountain_mask(pos: Vector2) -> float:
	return _mountain_mask_at(pos, continent_land(pos))


func _mountain_mask_at(pos: Vector2, land: float) -> float:
	var inland := smoothstep(mountain_inland_from, mountain_inland_to, land)
	if inland <= 0.0:
		return 0.0
	var n := mountain_mask_noise.get_noise_2dv(pos)
	return inland * smoothstep(mountain_mask_threshold - mountain_mask_margin,
			mountain_mask_threshold + mountain_mask_margin, n)


## Слой 2 — горные хребты и предгорья (этап 2.3), м.
func mountains_m(pos: Vector2) -> float:
	return _mountains_m_at(pos, mountain_mask(pos))


func _mountains_m_at(pos: Vector2, mask: float) -> float:
	if mask <= 0.0:
		return 0.0
	var p := pos
	if mountain_warp_noise:
		p += Vector2(mountain_warp_noise.get_noise_2d(pos.x, pos.y),
				mountain_warp_noise.get_noise_2d(pos.x - 37117.0, pos.y + 61331.0)) * mountain_warp_m
	# Гребневый шум: −1…1, гребни у +1 → 0…1, степень заостряет вершины.
	var ridge := clampf((mountain_ridge_noise.get_noise_2dv(p) + 1.0) * 0.5, 0.0, 1.0)
	return mask * (mountain_base_m + mountain_ridge_height_m * pow(ridge, mountain_sharpness))


## «где холмы», 0…1 (0 — равнина, 1 — холмистая область).
func hill_area(pos: Vector2) -> float:
	var n := hill_area_noise.get_noise_2dv(pos)
	return smoothstep(hill_area_threshold - hill_area_margin, hill_area_threshold + hill_area_margin, n)


## Слой 3 — холмы, отроги на горах и мелкий рельеф (этап 2.4), м. У берега затухает, под водой — 0.
func hills_m(pos: Vector2) -> float:
	var land := continent_land(pos)
	return _hills_m_at(pos, land, _mountain_mask_at(pos, land))


func _hills_m_at(pos: Vector2, land: float, mountain: float) -> float:
	var coast := smoothstep(hill_coast_from, hill_coast_to, land)
	if coast <= 0.0:
		return 0.0
	# Холмы: шум 0…1 (только вверх), высота — от волн равнины до холмов по области.
	var hill := clampf((hill_noise.get_noise_2dv(pos) + 1.0) * 0.5, 0.0, 1.0)
	var h := hill * lerpf(hill_plains_height_m, hill_height_m, hill_area(pos))
	h += detail_noise.get_noise_2dv(pos) * detail_height_m
	if mountain > 0.0:
		# Отроги: гребни 0…1, квадрат — узкие гребни и широкие ложбины.
		var spur := clampf((spur_noise.get_noise_2dv(pos) + 1.0) * 0.5, 0.0, 1.0)
		h += mountain * spur_height_m * spur * spur
	return coast * h


## Точка старта — первая подходящая на квадратной спирали от центра мира (порядок обхода
## постоянный, так что тот же сид — та же точка): суша выше воды на min_above_m, вне гор, склон положе
## max_slope_deg. Не нашли в max_radius_m — центр мира (с предупреждением).
func find_start_point(min_above_m: float = 3.0, max_slope_deg: float = 10.0,
		step_m: float = 64.0, max_radius_m: float = 12000.0) -> Vector2:
	var center := Vector2(world_size, world_size) * 0.5
	var rings := int(max_radius_m / step_m)
	for r in range(rings + 1):
		# Кольцо r — периметр квадрата со стороной 2r шагов (при r = 0 — сам центр).
		var side := 2 * r
		for i in range(maxi(side * 4, 1)):
			var k := i % maxi(side, 1)
			var off : Vector2i
			match floori(float(i) / maxi(side, 1)):
				0: off = Vector2i(-r + k, -r)
				1: off = Vector2i(r, -r + k)
				2: off = Vector2i(r - k, r)
				_: off = Vector2i(-r, r - k)
			var p := center + Vector2(off) * step_m
			if _is_good_start(p, min_above_m, max_slope_deg):
				return p
	push_warning("Точка старта не найдена в %.0f м от центра мира — старт в центре" % max_radius_m)
	return center


## Отладка: самая высокая точка в квадрате ±radius_m вокруг from — грубо сеткой step_m, затем
## подъём по склону всё более мелкими шагами до 1 м.
func find_peak_near(from: Vector2, radius_m: float = 8000.0, step_m: float = 64.0) -> Vector2:
	var best := from
	var best_h := height_m(from)
	var n := int(radius_m / step_m)
	for iz in range(-n, n + 1):
		for ix in range(-n, n + 1):
			var p := from + Vector2(ix, iz) * step_m
			var h := height_m(p)
			if h > best_h:
				best_h = h
				best = p
	var step := step_m * 0.5
	while step >= 1.0:
		var moved := true
		while moved:
			moved = false
			for d: Vector2 in [Vector2(step, 0.0), Vector2(-step, 0.0), Vector2(0.0, step), Vector2(0.0, -step)]:
				var h := height_m(best + d)
				if h > best_h:
					best_h = h
					best += d
					moved = true
		step *= 0.5
	print("Старт на вершине: (%.0f, %.0f), высота %.0f м" % [best.x, best.y, best_h])
	return best


func _is_good_start(p: Vector2, min_above_m: float, max_slope_deg: float) -> bool:
	var land := continent_land(p)
	if land <= 0.0 or _mountain_mask_at(p, land) > 0.0:
		return false
	var h := height_m(p)
	if h < water_level + min_above_m:
		return false
	# Склон по центральным разностям ±4 м: и место ровное, и не на одиночном бугорке.
	const STEP := 4.0
	var dx := (height_m(p + Vector2(STEP, 0.0)) - height_m(p - Vector2(STEP, 0.0))) / (2.0 * STEP)
	var dz := (height_m(p + Vector2(0.0, STEP)) - height_m(p - Vector2(0.0, STEP))) / (2.0 * STEP)
	return rad_to_deg(atan(sqrt(dx * dx + dz * dz))) <= max_slope_deg


## Крутизна склона в точке, °, по центральным разностям ±1 м.
func slope_deg(pos: Vector2) -> float:
	const STEP := 1.0
	var dx := (height_m(pos + Vector2(STEP, 0.0)) - height_m(pos - Vector2(STEP, 0.0))) / (2.0 * STEP)
	var dz := (height_m(pos + Vector2(0.0, STEP)) - height_m(pos - Vector2(0.0, STEP))) / (2.0 * STEP)
	return rad_to_deg(atan(sqrt(dx * dx + dz * dz)))


## Цвет рельефа; h — высота из height_m(), м (крутизну считает сам).
func color(pos: Vector2, h: float) -> Color:
	return color_from_weights(biome_weights(pos, h, slope_deg(pos)))


## Доля голых биомов в точке 0…1; h — высота из height_m(), м (крутизну считает сам).
func bare_at(pos: Vector2, h: float) -> float:
	return bare_from_weights(biome_weights(pos, h, slope_deg(pos)))


## Веса биомов в точке (порядок списка biomes), в сумме 1; h — высота из height_m(), м; slope — крутизна, °.
## Под водой — только водный биом. На суше биомы ложатся слоями по приоритету: каждый берёт
## долю (вес своих условий) от того, что осталось; самый нижний забирает остаток.
## wet — сырость точки 0…1 (water_near.gd wetness); 0 — вдали от воды или вода не нужна.
func biome_weights(pos: Vector2, h: float, slope: float, wet: float = 0.0) -> PackedFloat32Array:
	return _layer_weights(pos, h, slope, 0, wet)


## Веса «под» слоями с границей в пикселе: как если бы этих слоёв не было (их рисует видеокарта поверх).
## w — веса из biome_weights() для той же точки. Без таких слоёв — сами w.
func under_weights(w: PackedFloat32Array, pos: Vector2, h: float, slope: float, wet: float = 0.0) -> PackedFloat32Array:
	if _pixel_count == 0 or h <= water_level:
		return w
	var rest := 1.0
	for k in range(_pixel_count):
		rest -= w[_land_order[k]]
	if rest < 0.01:
		return _layer_weights(pos, h, slope, _pixel_count, wet)
	var u := w.duplicate()
	for k in range(_pixel_count):
		u[_land_order[k]] = 0.0
	for i in range(u.size()):
		u[i] /= rest
	return u


func _layer_weights(pos: Vector2, h: float, slope: float, first: int, wet: float) -> PackedFloat32Array:
	var w := PackedFloat32Array()
	w.resize(biomes.size())
	if h <= water_level:
		w[_water_index] = 1.0
		return w
	var above := h - water_level
	var temp := temperature(pos, h)
	var hum := humidity(pos)
	var hills := hill_area(pos)
	var remaining := 1.0
	var last := _land_order.size() - 1
	for k in range(first, last):
		var i := _land_order[k]
		var share := remaining * biomes[i].climate_window(above, slope, temp, hum, hills, wet)
		w[i] = share
		remaining -= share
		if remaining <= 0.0:
			return w
	w[_land_order[last]] = remaining
	return w


## Параметры слоёв с границей в пикселе для шейдеров рельефа (имя uniform → значение).
## Слой k (0 — верхний): px{k}_on, px{k}_color (sRGB), px{k}_h / px{k}_s / px{k}_t — диапазоны высоты над водой,
## крутизны, температуры (x, y) и край (z). Общие: px_water, px_lapse (на метр).
func pixel_edge_params() -> Dictionary:
	var d := {"px_water": water_level, "px_lapse": 0.001 * temperature_lapse_per_km}
	for k in PIXEL_MAX:
		var on := k < _pixel_count
		d["px%d_on" % k] = on
		if not on:
			continue
		var b := biomes[_land_order[k]]
		d["px%d_color" % k] = Vector3(b.ground_color.r, b.ground_color.g, b.ground_color.b)
		d["px%d_h" % k] = Vector3(b.height_range.x, b.height_range.y, b.height_blend)
		d["px%d_s" % k] = Vector3(b.slope_range.x, b.slope_range.y, b.slope_blend)
		d["px%d_t" % k] = Vector3(b.temperature_range.x, b.temperature_range.y, b.temperature_blend)
	return d


## Цвет земли: сумма цветов биомов по весам.
func color_from_weights(w: PackedFloat32Array) -> Color:
	var r := 0.0
	var g := 0.0
	var b := 0.0
	for i in range(w.size()):
		if w[i] > 0.0:
			var c := biomes[i].ground_color
			r += c.r * w[i]
			g += c.g * w[i]
			b += c.b * w[i]
	return Color(r, g, b, 1.0)


## Доля голых биомов (камень, снег) 0…1.
func bare_from_weights(w: PackedFloat32Array) -> float:
	var bare := 0.0
	for i in range(w.size()):
		if biomes[i].bare:
			bare += w[i]
	return bare


## Цвет издали по весам биомов: земля, закрытая травой пропорционально плотности травы
## (far_grass_cover); цвет травы — смесь корня и верхушки (far_grass_tone), по весу × плотность.
## Так выглядит место, где травинки уже не рисуются: ближние чанки за травой и дальний рельеф.
func far_color_from_weights(w: PackedFloat32Array) -> Color:
	var ground := color_from_weights(w)
	var cover := 0.0
	var r := 0.0
	var g := 0.0
	var b := 0.0
	for i in range(w.size()):
		var b_data: BiomeData = biomes[i]
		var k := w[i] * b_data.grass_density
		if k <= 0.0:
			continue
		var gc := b_data.grass_color_root.lerp(b_data.grass_color, far_grass_tone)
		cover += k
		r += gc.r * k
		g += gc.g * k
		b += gc.b * k
	if cover <= 0.0:
		return ground
	var grass := Color(r / cover, g / cover, b / cover, 1.0)
	return ground.lerp(grass, clampf(cover * far_grass_cover, 0.0, 1.0))


## Трава по весам биомов: [плотность, верхушка r, g, b, корень r, g, b] — смешано по весам.
func grass_from_weights(w: PackedFloat32Array) -> PackedFloat32Array:
	var g := PackedFloat32Array()
	g.resize(7)
	for i in range(w.size()):
		var wi := w[i]
		if wi <= 0.0:
			continue
		var b: BiomeData = biomes[i]
		g[0] += b.grass_density * wi
		g[1] += b.grass_color.r * wi
		g[2] += b.grass_color.g * wi
		g[3] += b.grass_color.b * wi
		g[4] += b.grass_color_root.r * wi
		g[5] += b.grass_color_root.g * wi
		g[6] += b.grass_color_root.b * wi
	return g
