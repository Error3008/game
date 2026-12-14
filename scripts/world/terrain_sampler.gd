@tool
class_name TerrainSampler
extends RefCounted
## Выборка рельефа в точке мира: высота, мелкий шум, веса холмов и леса, цвет, биом.
## Поля заполняет генератор (world_generation.gd → _build_sampler) перед генерацией;
## во время генерации они только читаются, поэтому функции можно звать из рабочих потоков.
## Высота height_m() — в метрах, без мелкого шума (его добавляет micro_height()): сумма слоёв материк + горы + холмы.

enum BiomeType {
	OCEAN,
	PLAINS,
	FOREST,
	HILLS,
}

const OCEAN_COLOR := Color(0.08, 0.35, 0.65, 1.0)
const PLAINS_COLOR := Color(0.44, 0.73, 0.26, 1.0)  # луговой салатовый
const HILLS_COLOR := Color(0.68, 0.54, 0.33, 1.0)   # охристо-холмистый
const FOREST_COLOR := Color(0.13, 0.42, 0.17, 1.0)  # тёмная хвоя/листва
const ROCK_COLOR := Color(0.47, 0.44, 0.41, 1.0)    # камень гор (временный)
const SNOW_COLOR := Color(0.94, 0.95, 0.97, 1.0)    # снег на вершинах (временный)

## Размер пятна каждого шума, м (частота шума = 1 / размер). Частота в самих шумах сцены не используется.
var micro_noise_size: float = 66.66667
var forest_noise_size: float = 100000.0

var micro_noise: FastNoiseLite

## Уровень воды, м.
var water_level: float = 0.0
## Сторона мира, м.
var world_size: float = 64000.0

var forest_noise: FastNoiseLite
var forest_curve: Curve
var forest_threshold: float = 0.5
var forest_blend_margin: float = 0.08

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
## Цвет гор: камень выше rock_height_m или круче rock_slope_deg, снег выше snow_height_m.
var rock_height_m: float = 400.0
var rock_slope_deg: float = 35.0
var snow_height_m: float = 1100.0
## Где доля камня и снега в цвете больше этого — деревьев и травы нет (до биомов гор, этап 4).
var bare_cover_limit: float = 0.5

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


## Запекает кривые в основном потоке, чтобы первый sample_baked() в потоках не гонялся.
func bake_curves() -> void:
	if forest_curve:
		forest_curve.bake()


func micro_height(pos: Vector2) -> float:
	return micro_noise.get_noise_2dv(pos)


## Вес леса: 0.0 — открытое место, 1.0 — лес.
func forest_weight(pos: Vector2) -> float:
	if not forest_noise:
		return 0.0
	var raw_f := (forest_noise.get_noise_2dv(pos) + 1.0) * 0.5
	if forest_curve:
		raw_f = forest_curve.sample_baked(raw_f)
	return smoothstep(forest_threshold - forest_blend_margin, forest_threshold + forest_blend_margin, raw_f)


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


## Цвет рельефа; h — высота из height_m(), м.
func color(pos: Vector2, h: float) -> Color:
	return color_with_cover(pos, h, mountain_cover(pos, h))


## То же, когда покров гор уже посчитан (mountain_cover) — без повторного расчёта крутизны.
func color_with_cover(pos: Vector2, h: float, cover: Vector2) -> Color:
	if h <= water_level:
		return OCEAN_COLOR
	var w_hills := hill_area(pos)
	var w_forest := forest_weight(pos)
	# Плавный переход от лугов к холмам, лесной покров поверх
	var base_terrain_color := PLAINS_COLOR.lerp(HILLS_COLOR, w_hills)
	var c := base_terrain_color.lerp(FOREST_COLOR, w_forest * 0.85)
	return c.lerp(ROCK_COLOR, cover.x).lerp(SNOW_COLOR, cover.y)


## Покров гор (камень, снег), 0…1 каждый: камень по высоте и крутизне, снег по высоте
## (временно, до настоящих биомов гор). Ниже гор — (0, 0).
func mountain_cover(pos: Vector2, h: float) -> Vector2:
	# Ниже этой высоты гор нет (только материк) — крутизну не считаем.
	if not _has_mountain_cover(h):
		return Vector2.ZERO
	const STEP := 1.0
	var dx := (height_m(pos + Vector2(STEP, 0.0)) - height_m(pos - Vector2(STEP, 0.0))) / (2.0 * STEP)
	var dz := (height_m(pos + Vector2(0.0, STEP)) - height_m(pos - Vector2(0.0, STEP))) / (2.0 * STEP)
	return mountain_cover_by_slope(h, rad_to_deg(atan(sqrt(dx * dx + dz * dz))))


## Нужен ли покров гор на этой высоте (выше материка). Если нет — mountain_cover даёт (0, 0).
func _has_mountain_cover(h: float) -> bool:
	return h >= water_level + continent_land_height_m


## Покров гор, когда крутизна уже известна (сетка чанка считает её по соседним точкам).
func mountain_cover_by_slope(h: float, slope_deg: float) -> Vector2:
	if not _has_mountain_cover(h):
		return Vector2.ZERO
	var rock := maxf(smoothstep(rock_height_m - 100.0, rock_height_m + 100.0, h),
			smoothstep(rock_slope_deg - 5.0, rock_slope_deg + 5.0, slope_deg))
	# Снег не держится на отвесных склонах.
	var snow := smoothstep(snow_height_m - 80.0, snow_height_m + 80.0, h) * (1.0 - smoothstep(45.0, 60.0, slope_deg))
	return Vector2(rock, snow)


## Доля камня и снега в цвете точки (0…1): больше bare_cover_limit — голая гора, без деревьев и травы.
static func bare_amount(cover: Vector2) -> float:
	# Снег ложится поверх камня: итоговая доля «не травы» = 1 − (1 − камень)(1 − снег).
	return 1.0 - (1.0 - cover.x) * (1.0 - cover.y)


func biome(pos: Vector2, h: float) -> BiomeType:
	if h <= water_level:
		return BiomeType.OCEAN
	if forest_weight(pos) > 0.5:
		return BiomeType.FOREST
	if hill_area(pos) > 0.5:
		return BiomeType.HILLS
	return BiomeType.PLAINS
