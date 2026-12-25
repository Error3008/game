extends Node
## Погода мира: ведёт время погоды и отвечает, какая она в любой точке (расчёт — weather_map.gd).
## Любая система спрашивает так: узел группы «weather», weather_at(точка сцены).
## Клавиши проверки — на панели F3 (debug_stats_overlay.gd).

const GROUP := &"weather"
const WeatherMap := preload("res://scripts/world/weather_map.gd")
const AUTO := -1
const FORCE_S := 4.0  ## за сколько секунд включается погода, выбранная вручную

@export var world: Node3D                ## узел мира (world_generation.gd): сид, рельеф, сдвиг нуля сцены
@export var running: bool = true
@export_range(1000.0, 30000.0, 100.0, "suffix:м") var spot_m: float = 8000.0
@export_range(0.0, 50.0, 0.5, "suffix:м/с") var wind_mps: float = 10.0
@export_range(5.0, 240.0, 1.0, "suffix:мин") var change_min: float = 40.0
## Время погоды с начала мира, с. От него и сида зависит всё; пригодится сохранениям.
@export var time_s: float = 0.0

var speed: float = 1.0      ## ускорение хода погоды (для проверки)
var forced: int = AUTO      ## погода, включённая вручную (WeatherMap.Stage), или AUTO — по карте
var map := WeatherMap.new()


func _ready() -> void:
	add_to_group(GROUP)
	map.spot_m = spot_m
	map.wind_mps = wind_mps
	map.change_min = change_min
	map.time_s = time_s
	map.setup(map_seed())


## Сид мира: от него рисунок погоды и облака.
func map_seed() -> int:
	var cfg := world.get("config") as WorldConfig if world != null else null
	return cfg.world_seed if cfg != null else 0


func _process(delta: float) -> void:
	if map.sampler == null and world != null:
		map.sampler = world.call("terrain_sampler") as TerrainSampler
	if running:
		time_s += delta * speed
		map.time_s = time_s
	_update_force(delta / FORCE_S)


func _update_force(step: float) -> void:
	if forced == AUTO:
		map.force_share = move_toward(map.force_share, 0.0, step)
		return
	var target: float = map.middle_of(forced as WeatherMap.Stage)
	if map.force_share == 0.0:
		map.force_value = target
	map.force_value = move_toward(map.force_value, target, step)
	map.force_share = move_toward(map.force_share, 1.0, step)


## Погода в точке сцены (координаты узлов).
func weather_at(pos: Vector3) -> WeatherMap.Sample:
	var local: Vector3 = world.to_local(pos) if world != null else pos
	return map.at(Vector2(local.x, local.z))
