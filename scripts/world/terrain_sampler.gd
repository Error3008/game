class_name TerrainSampler
extends RefCounted
## Выборка рельефа в точке мира: высота, мелкий шум, веса холмов и леса, цвет, биом.
## Поля заполняет генератор (world_generation.gd → _build_sampler) перед генерацией;
## во время генерации они только читаются, поэтому функции можно звать из рабочих потоков.
## Высота height() — нормированная (до умножения на height_scale), как раньше get_point_height().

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

## Размер пятна каждого шума, м (частота шума = 1 / размер). Частота в самих шумах сцены не используется.
var micro_noise_size: float = 66.66667
var base_noise_size: float = 50000.0
var plains_gen_noise_size: float = 200.0
var hills_spawn_noise_size: float = 66666.67
var hills_gen_noise_size: float = 133.3333
var forest_noise_size: float = 100000.0

var micro_noise: FastNoiseLite

var base_noise: FastNoiseLite
var water_level: float = 0.0

var plains_gen_noise: FastNoiseLite
var plains_amplitude: float = 0.04
var plains_curve: Curve

var hills_spawn_noise: FastNoiseLite
var hills_threshold: float = 0.25
var hills_blend_margin: float = 0.1
var hills_gen_noise: FastNoiseLite
var hills_amplitude: float = 0.35
var hills_curve: Curve
var hills_inland_curve: Curve  # усиление холмов в глубине материка

var forest_noise: FastNoiseLite
var forest_curve: Curve
var forest_threshold: float = 0.5
var forest_blend_margin: float = 0.08


## Применяет сид мира: заменяет шумы их копиями с производными сидами и частотой 1 / размер пятна
## (сид и частота в самих шумах сцены не используются) и берёт уровень воды из конфига.
## Звать в основном потоке после заполнения полей.
func apply_world_config(config: WorldConfig) -> void:
	water_level = config.water_level
	micro_noise = noise_copy(micro_noise, config.noise_seed(WorldConfig.SEED_MICRO), micro_noise_size)
	base_noise = noise_copy(base_noise, config.noise_seed(WorldConfig.SEED_BASE), base_noise_size)
	plains_gen_noise = noise_copy(plains_gen_noise, config.noise_seed(WorldConfig.SEED_PLAINS), plains_gen_noise_size)
	hills_spawn_noise = noise_copy(hills_spawn_noise, config.noise_seed(WorldConfig.SEED_HILLS_SPAWN), hills_spawn_noise_size)
	hills_gen_noise = noise_copy(hills_gen_noise, config.noise_seed(WorldConfig.SEED_HILLS_GEN), hills_gen_noise_size)
	forest_noise = noise_copy(forest_noise, config.noise_seed(WorldConfig.SEED_FOREST), forest_noise_size)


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
	for c: Curve in [plains_curve, hills_curve, hills_inland_curve, forest_curve]:
		if c:
			c.bake()


func micro_height(pos: Vector2) -> float:
	return micro_noise.get_noise_2dv(pos)


## Вес холмов: 0.0 — равнина, 1.0 — холмы.
func hills_weight(pos: Vector2) -> float:
	if not hills_spawn_noise:
		return 0.0
	var raw_spawn := (hills_spawn_noise.get_noise_2dv(pos) + 1.0) * 0.5
	return smoothstep(hills_threshold - hills_blend_margin, hills_threshold + hills_blend_margin, raw_spawn)


## Вес леса: 0.0 — открытое место, 1.0 — лес.
func forest_weight(pos: Vector2) -> float:
	if not forest_noise:
		return 0.0
	var raw_f := (forest_noise.get_noise_2dv(pos) + 1.0) * 0.5
	if forest_curve:
		raw_f = forest_curve.sample_baked(raw_f)
	return smoothstep(forest_threshold - forest_blend_margin, forest_threshold + forest_blend_margin, raw_f)


## Нормированная высота точки (без мелкого шума и без height_scale).
func height(pos: Vector2) -> float:
	var base_val := 0.0
	if base_noise:
		base_val = base_noise.get_noise_2dv(pos)

	var w_hills := hills_weight(pos)
	var w_plains := 1.0 - w_hills

	# 1. Рельеф равнины
	var plains_relief := 0.0
	if plains_gen_noise:
		var p_noise := plains_gen_noise.get_noise_2dv(pos)
		if plains_curve:
			p_noise = plains_curve.sample_baked((p_noise + 1.0) * 0.5) * 2.0 - 1.0
		plains_relief = p_noise * plains_amplitude

	# 2. Рельеф холмов
	var hills_relief := 0.0
	if hills_gen_noise:
		var h_noise := (hills_gen_noise.get_noise_2dv(pos) + 1.0) * 0.5
		if hills_curve:
			h_noise = hills_curve.sample_baked(h_noise)
		var inland_factor := 1.0
		if hills_inland_curve:
			inland_factor = hills_inland_curve.sample_baked(maxf(0.0, base_val))
		hills_relief = h_noise * hills_amplitude * inland_factor

	var blended_relief := (w_plains * plains_relief) + (w_hills * hills_relief)
	return base_val + blended_relief


## Цвет рельефа; h — нормированная высота из height().
func color(pos: Vector2, h: float) -> Color:
	if h <= water_level:
		return OCEAN_COLOR
	var w_hills := hills_weight(pos)
	var w_forest := forest_weight(pos)
	# Плавный переход от лугов к холмам, лесной покров поверх
	var base_terrain_color := PLAINS_COLOR.lerp(HILLS_COLOR, w_hills)
	return base_terrain_color.lerp(FOREST_COLOR, w_forest * 0.85)


func biome(pos: Vector2, h: float) -> BiomeType:
	if h <= water_level:
		return BiomeType.OCEAN
	if forest_weight(pos) > 0.5:
		return BiomeType.FOREST
	if hills_weight(pos) > 0.5:
		return BiomeType.HILLS
	return BiomeType.PLAINS
