@tool
extends Node3D
## Время суток: часы, путь солнца и луны, цвет неба. Единственное место, которое управляет этим светом
## (погода позже подключается сюда же). Дети — Sun и Moon; их поворот, сила и видимость выставляются здесь.
## Светит всегда только одно светило: солнце гаснет у горизонта раньше, чем загорается луна, — тени считаются один раз.
## В редакторе вид меняется, только когда двигаешь «hour» в инспекторе.

const GROUP := &"day_time"
const HOURS := 24.0
const NightGrade := preload("res://scripts/world/night_grade.gd")
const APPLY_STEP_H := 0.0025  ## час: реже этого свет не обновляем (0,25 с при сутках 40 мин) — перекраска неба стоит кадра

@export_range(0.0, 24.0, 0.01, "suffix:ч") var hour: float = 9.0:
	set(value):
		hour = fposmod(value, HOURS)
		if is_node_ready():
			apply()
@export var running: bool = true  ## идёт ли время (в игре)
@export_range(1.0, 240.0, 1.0, "suffix:мин") var day_length_min: float = 40.0

@export_group("Солнце и луна")
@export_range(0.0, 12.0, 0.1, "suffix:ч") var sunrise_hour: float = 5.0
@export_range(12.0, 24.0, 0.1, "suffix:ч") var sunset_hour: float = 21.0
@export_range(0.0, 80.0, 1.0, "suffix:°") var arc_tilt_deg: float = 30.0  ## наклон пути: в полдень солнце не в зените, тени видны всегда
@export var sun_energy: float = 1.4
@export var moon_energy: float = 0.9
@export var sun_gradient: Gradient      ## цвет солнца; шкала та же, что у неба

@export_group("Небо")
@export var sky_material: ShaderMaterial    ## day_sky.gdshader: цвет неба и солнце
@export var night_material: ShaderMaterial  ## night_sky.gdshader: звёзды, галактика, луна
@export var top_gradient: Gradient      ## 0 — полночь, 0.25 — восход, 0.5 — полдень, 0.75 — закат
@export var horizon_gradient: Gradient
@export var curve_transition: Curve     ## ширина светлой полосы у горизонта
@export var environment: Environment
## Ночная подсветка теней: синий свет подмешивается к свету неба, чтобы ночь читалась без напряжения.
@export var night_fill_color: Color = Color(0.44, 0.56, 0.74)
@export_range(0.0, 1.0, 0.05) var night_fill: float = 0.5  ## доля подсветки: 0 — только небо, 1 — только этот цвет
@export_range(0.0, 1.0, 0.05) var night_green_to_blue: float = 0.6  ## насколько зелень ночью уходит в синеву
@export_range(0.0, 0.5, 0.05) var night_snow_dim: float = 0.2       ## насколько ночью темнее снег и пена
@export_range(0.0, 180.0, 1.0, "suffix:°") var star_turn_deg: float = 60.0  ## на сколько звёзды поворачиваются за ночь
@export_range(0.0, 1.0, 0.05) var cloud_cover: float = 0.0  ## сколько облаков: задел для погоды, пока лишь прячет светила и звёзды

var _pending_h: float = 0.0  ## время, накопленное с последнего обновления света

var _night_quad: MeshInstance3D
var _grade: NightGrade

@onready var _sun: DirectionalLight3D = $Sun
@onready var _moon: DirectionalLight3D = $Moon


func _ready() -> void:
	add_to_group(GROUP)
	# Диски рисуют шейдеры неба, сами источники в небо не попадают
	_sun.sky_mode = DirectionalLight3D.SKY_MODE_LIGHT_ONLY
	_moon.sky_mode = DirectionalLight3D.SKY_MODE_LIGHT_ONLY
	if not Engine.is_editor_hint():
		_make_night_quad()
		_grade = NightGrade.new(night_green_to_blue, night_snow_dim)
		apply()


func _exit_tree() -> void:
	if _grade != null:
		_grade.finish()


func _process(delta: float) -> void:
	if Engine.is_editor_hint() or not running:
		return
	_pending_h += delta * HOURS / (day_length_min * 60.0)
	if _pending_h >= APPLY_STEP_H:
		var step: float = _pending_h
		_pending_h = 0.0
		hour += step
	_update_night(_pending_h)


## Угол пути солнца, градусы: 0 — восход, 90 — полдень, 180 — закат, 270 — полночь.
func sun_angle(ahead_h: float = 0.0) -> float:
	var day_h: float = sunset_hour - sunrise_hour
	var since: float = fposmod(hour + ahead_h - sunrise_hour, HOURS)
	if since < day_h:
		return 180.0 * since / day_h
	return 180.0 + 180.0 * (since - day_h) / (HOURS - day_h)


## Направление на солнце (единичное). Восход — +Z, закат — −Z. Луна — ровно напротив.
## [param ahead_h] — на сколько часов вперёд от [member hour].
func sun_direction(ahead_h: float = 0.0) -> Vector3:
	var a: float = deg_to_rad(sun_angle(ahead_h))
	var tilt: float = deg_to_rad(arc_tilt_deg)
	return Vector3(sin(a) * sin(tilt), sin(a) * cos(tilt), cos(a))


## Высота солнца над горизонтом: 1 — зенит, 0 — горизонт, меньше 0 — под землёй.
func sun_height() -> float:
	return sun_direction().y


func is_night() -> bool:
	return sun_height() < 0.0


## Выставить свет и небо по текущему часу.
func apply() -> void:
	var dir: Vector3 = sun_direction()
	_place(_sun, dir, sun_energy, smoothstep(-0.02, 0.15, dir.y))
	_place(_moon, -dir, moon_energy, smoothstep(0.03, 0.2, -dir.y))
	var t: float = fposmod(sun_angle() / 360.0 + 0.25, 1.0)
	if sun_gradient != null:
		_sun.light_color = sun_gradient.sample(t)
	if environment != null:
		environment.ambient_light_color = night_fill_color
		environment.ambient_light_sky_contribution = 1.0 - night_fill * smoothstep(0.05, -0.15, dir.y)
		if _grade != null:
			_grade.apply(environment, smoothstep(0.0, -0.25, dir.y))
	_apply_sky(t, dir)
	_update_night(0.0)


## [param rise] — насколько светило поднялось: 0 — у горизонта, не светит, 1 — светит в полную силу.
func _place(light: DirectionalLight3D, to_light: Vector3, full_energy: float, rise: float) -> void:
	light.light_energy = full_energy * rise
	light.visible = light.light_energy > 0.001
	light.global_basis = Basis.looking_at(-to_light)


func _apply_sky(t: float, dir: Vector3) -> void:
	if sky_material == null:
		return
	if top_gradient != null:
		sky_material.set_shader_parameter(&"top_color", top_gradient.sample(t))
	if horizon_gradient != null:
		sky_material.set_shader_parameter(&"horizon_color", horizon_gradient.sample(t))
	if curve_transition != null:
		sky_material.set_shader_parameter(&"curve", curve_transition.sample(t))
	var low: float = 1.0 - smoothstep(0.0, 0.35, dir.y)  # 1 — солнце у горизонта
	sky_material.set_shader_parameter(&"sun_dir", dir)
	sky_material.set_shader_parameter(&"sun_color", _sun.light_color.lerp(Color(1.0, 0.42, 0.2), low * 0.7))
	sky_material.set_shader_parameter(&"disc_color", Color(1.0, 0.98, 0.9).lerp(Color(1.0, 0.85, 0.56), low))
	sky_material.set_shader_parameter(&"sun_radius_deg", lerpf(1.5, 2.8, low))
	sky_material.set_shader_parameter(&"dusk", low * smoothstep(-0.3, -0.03, dir.y))
	sky_material.set_shader_parameter(&"cloud_cover", cloud_cover)


## Прямоугольник на весь экран: положение не важно, шейдер ставит его на самую дальнюю глубину.
func _make_night_quad() -> void:
	if night_material == null:
		return
	var mesh := QuadMesh.new()
	mesh.size = Vector2(2.0, 2.0)
	_night_quad = MeshInstance3D.new()
	_night_quad.name = "NightSky"
	_night_quad.mesh = mesh
	_night_quad.material_override = night_material
	_night_quad.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	_night_quad.custom_aabb = AABB(Vector3.ONE * -1.0e6, Vector3.ONE * 2.0e6)
	_night_quad.top_level = true
	add_child(_night_quad)


## Звёзды и луна двигаются каждый кадр (это дёшево), остальной свет — раз в [constant APPLY_STEP_H].
func _update_night(ahead_h: float) -> void:
	if _night_quad == null:
		return
	var dir: Vector3 = sun_direction(ahead_h)
	_night_quad.visible = dir.y < 0.06
	if not _night_quad.visible:
		return
	var tilt: float = deg_to_rad(arc_tilt_deg)
	var pole := Vector3(-cos(tilt), sin(tilt), 0.0)
	var turn: float = (sun_angle(ahead_h) - 270.0) / 180.0 * deg_to_rad(star_turn_deg)
	night_material.set_shader_parameter(&"star_basis", Basis(pole, turn))
	night_material.set_shader_parameter(&"moon_dir", -dir)
	night_material.set_shader_parameter(&"night", smoothstep(-0.03, -0.24, dir.y))
	night_material.set_shader_parameter(&"cloud_cover", cloud_cover)
