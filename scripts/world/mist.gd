extends Node3D
## Утренний туман (этап 11, шаг 6): слой дымки на воде и в низинах. Собирается перед рассветом, к середине утра тает.
## В хмурую и ветреную погоду его нет. Где лежит — mist_map.gd (один раз за загрузку), как выглядит — mist.gdshaderinc:
## землю, деревья и небо кроет прямоугольник на весь экран, вода считает туман сама (она не пишет глубину для него).
## Когда тумана нет, узел скрыт и ничего не стоит.

const Weather := preload("res://scripts/weather.gd")
const WorldWater := preload("res://scripts/world/world_water.gd")
const MistMap := preload("res://scripts/world/mist_map.gd")
const SHADER := preload("res://shaders/mist.gdshader")
const NOISE_SIDE := 128
const REFRESH_S := 0.25

@export var weather: Weather
@export var time_of_day: Node3D            ## time_of_day_manager.gd
@export_range(0.0, 0.02, 0.0005) var density: float = 0.005   ## доля света, что теряется на метре в гуще слоя
@export_range(2.0, 80.0, 1.0, "suffix:м") var height_m: float = 22.0  ## на такой высоте тумана втрое меньше
@export_group("Час")
@export var gather_from_h: float = -1.7    ## часы от восхода: начинает собираться
@export var full_from_h: float = -0.2      ## самый густой
@export var full_to_h: float = 0.9
@export var gone_h: float = 3.2            ## растаял
@export_group("Погода")
@export_range(0.0, 1.0, 0.01) var calm_to: float = 0.55   ## число погоды: до него туман полный
@export_range(0.0, 1.0, 0.01) var windy_from: float = 0.80  ## с него тумана нет

var strength: float = 0.0  ## сейчас, 0…1
var map: MistMap = null

var _task: int = -1
var _made: MistMap = null
var _texture: ImageTexture = null
var _noise: ImageTexture = null
var _quad := MeshInstance3D.new()
var _left_s: float = 0.0


func _ready() -> void:
	var mesh := QuadMesh.new()
	mesh.size = Vector2(2.0, 2.0)
	var mat := ShaderMaterial.new()
	mat.shader = SHADER
	mat.render_priority = -100  # после ночного неба, до воды
	_quad.mesh = mesh
	_quad.material_override = mat
	_quad.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	_quad.gi_mode = GeometryInstance3D.GI_MODE_DISABLED
	_quad.custom_aabb = AABB(Vector3.ONE * -1.0e6, Vector3.ONE * 2.0e6)
	_quad.visible = false
	add_child(_quad)


func _exit_tree() -> void:
	if _task >= 0:
		WorkerThreadPool.wait_for_task_completion(_task)
		_task = -1
	RenderingServer.global_shader_parameter_set(&"mist_shape", Vector4.ZERO)


## Сколько тумана в этот час, 0…1. [param since_h] — часы от восхода.
func by_hour(since_h: float) -> float:
	return smoothstep(gather_from_h, full_from_h, since_h) * (1.0 - smoothstep(full_to_h, gone_h, since_h))


## Сколько оставляет погода: ветер и дождь туман разгоняют.
func by_weather(value: float) -> float:
	return 1.0 - smoothstep(calm_to, windy_from, value)


func _process(delta: float) -> void:
	if map == null:
		_load_map()
		return
	_left_s -= delta
	if _left_s <= 0.0:
		_left_s = REFRESH_S
		_refresh()
	if strength > 0.0:
		_place()


func _load_map() -> void:
	if _task >= 0:
		if WorkerThreadPool.is_task_completed(_task):
			WorkerThreadPool.wait_for_task_completion(_task)
			_task = -1
			_show_map()
		return
	var water := weather.world.get("water") as WorldWater
	if water == null or not water.ready:
		return
	var hydro: RefCounted = water.hydro
	var rivers: PackedInt32Array = water.rivers.nodes if water.rivers != null else PackedInt32Array()
	var widths: PackedFloat64Array = water.rivers.width if water.rivers != null else PackedFloat64Array()
	_made = MistMap.new()
	_task = WorkerThreadPool.add_task(func() -> void:
		_made.build(hydro.get("h"), hydro.get("water"), hydro.get("seed_mask"), rivers, widths, water.n, water.sampler.water_level),
			false, "карта тумана")


func _show_map() -> void:
	map = _made
	_made = null
	_texture = ImageTexture.create_from_image(map.image())
	var noise := FastNoiseLite.new()
	noise.noise_type = FastNoiseLite.TYPE_SIMPLEX_SMOOTH
	noise.fractal_octaves = 3
	noise.frequency = 4.0 / NOISE_SIDE
	_noise = ImageTexture.create_from_image(noise.get_seamless_image(NOISE_SIDE, NOISE_SIDE))
	RenderingServer.global_shader_parameter_set(&"mist_tex", _texture)
	RenderingServer.global_shader_parameter_set(&"mist_noise_tex", _noise)


func _refresh() -> void:
	var cam: Camera3D = get_viewport().get_camera_3d()
	if cam == null or time_of_day == null:
		return
	var at: Vector3 = weather.world.to_local(cam.global_position)
	var since: float = wrapf(float(time_of_day.get("hour")) - float(time_of_day.get("sunrise_hour")), -12.0, 12.0)
	strength = by_hour(since)
	if strength > 0.0:
		strength *= by_weather(weather.map.value_now(Vector2(at.x, at.z)))
	if strength < 0.004:
		strength = 0.0
	_quad.visible = strength > 0.0
	if strength == 0.0:
		RenderingServer.global_shader_parameter_set(&"mist_shape", Vector4.ZERO)
		return
	var colors: Array[Color] = time_of_day.call("haze_colors")
	RenderingServer.global_shader_parameter_set(&"mist_color", _vec(colors[0]))
	RenderingServer.global_shader_parameter_set(&"mist_glow", _vec(colors[1]))
	RenderingServer.global_shader_parameter_set(&"mist_sun_dir", time_of_day.call("sun_direction"))


## Каждый кадр: нуль мира в сцене может переехать, клочья плывут по ветру вдвое медленнее туч.
func _place() -> void:
	var origin: Vector3 = weather.world.to_global(Vector3.ZERO)
	var slip: Vector2 = weather.map.drift(weather.map.time_s) * 0.15
	RenderingServer.global_shader_parameter_set(&"mist_frame", Vector4(origin.x, origin.z,
			1.0 / (map.side * MistMap.CELL * WorldWater.STEP_M), origin.y))
	RenderingServer.global_shader_parameter_set(&"mist_shape", Vector4(density * strength, height_m, slip.x, slip.y))


static func _vec(c: Color) -> Vector3:
	return Vector3(c.r, c.g, c.b)
