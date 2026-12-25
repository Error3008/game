extends RefCounted
## Карта погоды: одно число 0…1 в любой точке мира в любой момент, от ясного неба до грозы.
## Ничего не хранит: ответ зависит только от места, времени и сида. Рисунок туч плывёт по ветру и медленно меняется.
## Число — это доля: 0.9 значит «хмурее, чем в 90 % случаев». Поэтому границы погод ниже — прямо доли времени.
## Чистый расчёт без узлов: считать можно и в рабочих потоках (value() с готовым временем).

enum Stage { CLEAR, CLOUDY, OVERCAST, RAIN, DOWNPOUR, STORM }

const NAMES: PackedStringArray = ["ясно", "облачно", "пасмурно", "дождь", "ливень", "гроза"]
const COLD_NAMES: PackedStringArray = ["ясно", "облачно", "пасмурно", "снег", "снегопад", "метель"]

const SNOW_T := 0.0        ## температура (шкала рельефа), при которой осадки наполовину снег; снежный биом — ниже −0.05
const SNOW_BLEND := 0.05
const MOUNTAIN_BOOST := 0.1  ## на сколько хмурее в горах (сильнее всего у средней погоды, края не сдвигаются)
const TURN_PERIOD_S := 3000.0  ## за сколько ветер отклоняется в обе стороны и возвращается
const TURN_SHARE := 0.4        ## боковая скорость при отклонении, доля основной (≈ ±22°)
const RANK_SIZE := 256         ## таблица «значение шума → доля»
const RANK_SAMPLES := 16384

## Погода в точке. Все доли 0…1.
class Sample extends RefCounted:
	var value: float = 0.0
	var stage: Stage = Stage.CLEAR
	var clouds: float = 0.0  ## сколько неба закрыто
	var fall: float = 0.0    ## сила осадков (дождь или снег)
	var snow: float = 0.0    ## 0 — дождь, 1 — снег
	var storm: float = 0.0   ## сила грозы (в снегу молний нет)
	var gale: float = 0.0    ## сила ветра у земли: ясно — 0, гроза — 1
	var wind: Vector2 = Vector2.ZERO  ## м/с, оси мира x и z

	func title() -> String:
		return COLD_NAMES[stage] if snow > 0.5 else NAMES[stage]


## Верхняя граница каждой погоды, доля времени: ясно 40 %, облачно 25, пасмурно 15, дождь 10, ливень 5, гроза 5.
var limits: PackedFloat32Array = [0.40, 0.65, 0.80, 0.90, 0.95, 1.0]
var spot_m: float = 8000.0       ## размер одной тучи с дождём и пасмурным краем
var wind_mps: float = 10.0       ## скорость, с которой плывут тучи
var change_min: float = 40.0     ## за сколько минут рисунок туч становится другим
var sampler: TerrainSampler = null  ## рельеф: горы и холод; без него — ровная тёплая земля

var time_s: float = 0.0
## Погода, включённая вручную: число и насколько она заменяет карту (0 — карта, 1 — везде одно и то же).
var force_value: float = 0.0
var force_share: float = 0.0

var _noise := FastNoiseLite.new()
var _rank: PackedFloat32Array = []
var _wind_dir := Vector2.RIGHT


func setup(world_seed: int) -> void:
	_noise.seed = world_seed + WorldConfig.SEED_WEATHER
	_noise.noise_type = FastNoiseLite.TYPE_SIMPLEX_SMOOTH
	_noise.fractal_type = FastNoiseLite.FRACTAL_FBM
	_noise.fractal_octaves = 3
	_noise.fractal_gain = 0.4
	_noise.frequency = 1.0 / (spot_m * 2.0)  # волна шума — туча и просвет
	var rng := RandomNumberGenerator.new()
	rng.seed = _noise.seed
	_wind_dir = Vector2.from_angle(rng.randf() * TAU)
	_build_rank(rng)


## Сколько раз шум бывает ниже каждого своего значения — чтобы доли погод были точными.
func _build_rank(rng: RandomNumberGenerator) -> void:
	var hits := PackedInt32Array()
	hits.resize(RANK_SIZE)
	var far: float = spot_m * 2000.0
	for i in RANK_SAMPLES:
		var n: float = _noise.get_noise_3d(rng.randf_range(-far, far), rng.randf_range(-far, far), rng.randf_range(-far, far))
		hits[clampi(int((n * 0.5 + 0.5) * RANK_SIZE), 0, RANK_SIZE - 1)] += 1
	_rank.resize(RANK_SIZE + 1)
	var sum := 0
	for i in RANK_SIZE:
		_rank[i] = float(sum) / RANK_SAMPLES
		sum += hits[i]
	_rank[RANK_SIZE] = 1.0


## На сколько метров рисунок уплыл к моменту t.
func drift(t: float) -> Vector2:
	var w: float = TAU / TURN_PERIOD_S
	return _wind_dir * wind_mps * t + _wind_dir.orthogonal() * (wind_mps * TURN_SHARE / w * sin(w * t))


## Ветер, м/с: скорость, с которой плывёт рисунок.
func wind(t: float) -> Vector2:
	return _wind_dir * wind_mps + _wind_dir.orthogonal() * (wind_mps * TURN_SHARE * cos(TAU / TURN_PERIOD_S * t))


## Главное число погоды. pos — координаты мира (x, z), shift — drift(t), mountain — горы здесь, 0…1.
func value(pos: Vector2, t: float, shift: Vector2, mountain: float) -> float:
	var n: float = _noise.get_noise_3d(pos.x - shift.x, pos.y - shift.y, t / (change_min * 60.0) * spot_m)
	var f: float = clampf(n * 0.5 + 0.5, 0.0, 1.0) * RANK_SIZE
	var i: int = mini(int(f), RANK_SIZE - 1)
	var v: float = lerpf(_rank[i], _rank[i + 1], f - i)
	v += MOUNTAIN_BOOST * mountain * 4.0 * v * (1.0 - v)
	return lerpf(v, force_value, force_share)


func value_now(pos: Vector2) -> float:
	return value(pos, time_s, drift(time_s), sampler.mountain_mask(pos) if sampler != null else 0.0)


func stage_of(v: float) -> Stage:
	for i in Stage.STORM:
		if v < limits[i]:
			return i as Stage
	return Stage.STORM


## Середина полосы погоды: это число включает её вручную.
func middle_of(stage: Stage) -> float:
	return ((limits[stage - 1] if stage > 0 else 0.0) + limits[stage]) * 0.5


## Сколько неба закрыто: ясно — единичные облака, к концу «облачно» — половина, к концу «пасмурно» — всё.
func clouds_of(v: float) -> float:
	if v < limits[Stage.CLEAR]:
		return 0.12 * v / limits[Stage.CLEAR]
	if v < limits[Stage.CLOUDY]:
		return remap(v, limits[Stage.CLEAR], limits[Stage.CLOUDY], 0.12, 0.55)
	return minf(remap(v, limits[Stage.CLOUDY], limits[Stage.OVERCAST], 0.55, 1.0), 1.0)


## Сила осадков: с начала дождя растёт от нуля, в грозу полная.
func fall_of(v: float) -> float:
	return smoothstep(limits[Stage.OVERCAST], limits[Stage.DOWNPOUR], v)


func storm_of(v: float) -> float:
	return smoothstep(limits[Stage.DOWNPOUR], lerpf(limits[Stage.DOWNPOUR], 1.0, 0.5), v)


## Сила ветра у земли: в ясную погоду нет, крепнет к дождю, в грозу полная.
func gale_of(v: float) -> float:
	return pow(clampf(inverse_lerp(limits[Stage.CLEAR], middle_of(Stage.STORM), v), 0.0, 1.0), 3.0)


## Доля снега в осадках по температуре рельефа.
static func snow_of(temperature: float) -> float:
	return smoothstep(SNOW_T + SNOW_BLEND, SNOW_T - SNOW_BLEND, temperature)


## Погода в точке сейчас, целиком.
func at(pos: Vector2) -> Sample:
	var s := Sample.new()
	s.value = value_now(pos)
	s.stage = stage_of(s.value)
	s.clouds = clouds_of(s.value)
	s.fall = fall_of(s.value)
	if sampler != null:
		s.snow = snow_of(sampler.temperature(pos, sampler.height_m(pos)))
	s.storm = storm_of(s.value) * (1.0 - s.snow)
	s.gale = gale_of(s.value)
	s.wind = wind(time_s)
	return s
