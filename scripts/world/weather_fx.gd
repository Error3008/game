extends Node3D
## Погода у игрока (этап 11): дождь и снег вокруг камеры, общий ветер деревьев и травы, круги на воде, звуки.
## Раз в SAMPLE_S спрашивает погоду у камеры и плавно ведёт к ней силы. Всё движение — в шейдерах, а скорости
## входят в них накопленным путём: ветер крепчает и меняет сторону без рывков.

const Weather := preload("res://scripts/weather.gd")
const WeatherMap := preload("res://scripts/world/weather_map.gd")
const Clouds := preload("res://scripts/world/clouds.gd")
const WeatherAudio := preload("res://scripts/fx/weather_audio.gd")
const SHADER := preload("res://shaders/rain.gdshader")

const ORIGIN_SHIFT_GROUP := &"origin_shift"   ## как в world_generation.gd
const DROPS := 9000            ## в самый сильный ливень
const BOX := Vector3(20.0, 14.0, 20.0)
const WRAP_BOXES := 40.0       ## 20 больших коробов: см. own в rain.gdshader
const SAMPLE_S := 0.2
const SMOOTH_S := 1.2          ## за сколько силы догоняют погоду

@export var weather: Weather
@export var clouds: Clouds
@export_group("Rain")
@export var rain_fall_mps: float = 9.5
@export var rain_wind_mps: float = 6.5    ## снос капель в самый сильный ветер
@export var snow_fall_mps: float = 1.5
@export var snow_wind_mps: float = 6.0
@export_group("Wind")
@export var sway_speedup: float = 1.3     ## в самый сильный ветер качание быстрее на столько долей
@export var gust: float = 0.3             ## порывы: ± доля силы ветра

var fall: float = 0.0        ## сила осадков у камеры, 0…1
var snow: float = 0.0
var gale: float = 0.0        ## сила ветра без порывов, 0…1
var gale_now: float = 0.0    ## с порывами
var sway_extra_s: float = 0.0

var _dir := Vector2.RIGHT
var _target := WeatherMap.Sample.new()
var _left_s: float = 0.0
var _clock: float = 0.0
var _rain_path := Vector3.ZERO
var _snow_path := Vector3.ZERO
var _grid := Vector3.ZERO
var _mat := ShaderMaterial.new()
var _drops := MultiMesh.new()
var _node := MultiMeshInstance3D.new()
var _audio := WeatherAudio.new()


func _ready() -> void:
	add_to_group(ORIGIN_SHIFT_GROUP)
	top_level = true
	global_transform = Transform3D.IDENTITY
	_mat.shader = SHADER
	_mat.render_priority = 3   # поверх воды: она прозрачная и глубину не пишет
	_mat.set_shader_parameter(&"box_m", BOX)
	_drops.transform_format = MultiMesh.TRANSFORM_3D
	_drops.mesh = _rhomb()
	_drops.instance_count = DROPS
	var one: PackedFloat32Array = [1.0, 0.0, 0.0, 0.0, 0.0, 1.0, 0.0, 0.0, 0.0, 0.0, 1.0, 0.0]
	var all: PackedFloat32Array = []
	for i in DROPS:
		all.append_array(one)
	_drops.buffer = all
	_node.multimesh = _drops
	_node.material_override = _mat
	_node.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	_node.gi_mode = GeometryInstance3D.GI_MODE_DISABLED
	_node.custom_aabb = AABB(Vector3(-1e5, -1e4, -1e5), Vector3(2e5, 2e4, 2e5))
	_node.visible = false
	add_child(_node)
	add_child(_audio)


func _exit_tree() -> void:
	RenderingServer.global_shader_parameter_set(&"weather_wind", Vector4.ZERO)
	RenderingServer.global_shader_parameter_set(&"rain_rings", 0.0)


## Капля: острый хвост вверх, голова вниз. Длина и ширина — в шейдере.
func _rhomb() -> ArrayMesh:
	var arrays: Array = []
	arrays.resize(Mesh.ARRAY_MAX)
	arrays[Mesh.ARRAY_VERTEX] = PackedVector3Array([Vector3(0, 1, 0), Vector3(1, -0.4, 0), Vector3(-1, -0.4, 0),
			Vector3(1, -0.4, 0), Vector3(0, -1, 0), Vector3(-1, -0.4, 0)])
	arrays[Mesh.ARRAY_NORMAL] = PackedVector3Array([Vector3.UP, Vector3.UP, Vector3.UP, Vector3.UP, Vector3.UP, Vector3.UP])
	var mesh := ArrayMesh.new()
	mesh.add_surface_from_arrays(Mesh.PRIMITIVE_TRIANGLES, arrays)
	return mesh


## Перенос начала координат мира: капли остаются на месте относительно камеры.
func shift_origin(offset: Vector3) -> void:
	_grid = _wrap(_grid + offset)


func _process(delta: float) -> void:
	_left_s -= delta
	if _left_s <= 0.0:
		_left_s = SAMPLE_S
		_sample()
	advance(delta)
	_apply()


func _sample() -> void:
	var cam: Camera3D = get_viewport().get_camera_3d()
	if cam == null or weather.map.sampler == null:
		return
	_target = weather.weather_at(cam.global_position)
	if clouds != null and clouds.is_shown() and cam.global_position.y > clouds.base_height():
		_target.fall = 0.0   # камера над тучами


## Шаг сил и накопленных путей (без показа).
func advance(delta: float) -> void:
	var k: float = 1.0 - exp(-delta / SMOOTH_S)
	fall = lerpf(fall, _target.fall, k)
	snow = lerpf(snow, _target.snow, k)
	gale = lerpf(gale, _target.gale, k)
	if _target.wind != Vector2.ZERO:
		_dir = _target.wind.normalized()
	_clock += delta
	var wave: float = sin(_clock * 0.61) * 0.5 + sin(_clock * 1.37 + 2.0) * 0.3 + sin(_clock * 0.23 + 4.0) * 0.2
	gale_now = clampf(gale * (1.0 + gust * wave), 0.0, 1.0 + gust)
	sway_extra_s += delta * gale_now * sway_speedup
	_rain_path = _wrap(_rain_path + rain_velocity() * delta)
	_snow_path = _wrap(_snow_path + snow_velocity() * delta)


func rain_velocity() -> Vector3:
	return Vector3(_dir.x, 0.0, _dir.y) * (0.4 + rain_wind_mps * gale_now) + Vector3.DOWN * rain_fall_mps


func snow_velocity() -> Vector3:
	return Vector3(_dir.x, 0.0, _dir.y) * (0.3 + snow_wind_mps * gale_now) + Vector3.DOWN * snow_fall_mps


static func _wrap(v: Vector3) -> Vector3:
	return v.posmodv(BOX * WRAP_BOXES)


func _apply() -> void:
	RenderingServer.global_shader_parameter_set(&"weather_wind", Vector4(_dir.x * gale_now, _dir.y * gale_now, sway_extra_s, gale_now))
	RenderingServer.global_shader_parameter_set(&"rain_rings", fall * (1.0 - snow))
	_audio.set_levels(fall * (1.0 - snow), gale, gale_now)
	_node.visible = fall > 0.01
	if not _node.visible:
		return
	_drops.visible_instance_count = int(DROPS * clampf(fall, 0.0, 1.0))
	_mat.set_shader_parameter(&"rain_shift", _rain_path)
	_mat.set_shader_parameter(&"snow_shift", _snow_path)
	_mat.set_shader_parameter(&"grid_shift", _grid)
	_mat.set_shader_parameter(&"rain_velocity", rain_velocity())
	_mat.set_shader_parameter(&"snow", snow)
	_mat.set_shader_parameter(&"strength", smoothstep(0.0, 0.15, fall))
