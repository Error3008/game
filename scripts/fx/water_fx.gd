extends Node3D
## Круги и брызги у ног в воде (7.5). Создаёт CombatFX; персонаж даёт касания стоп сигналом wading.stepped.
## Шаг — круг и горсть капель, стоя — слабые круги от ног по очереди. Всё в двух MultiMesh по кругу: на шаг ничего
## не создаётся, движение считает шейдер от времени рождения, без кругов узел не работает вовсе.

const ORIGIN_SHIFT_GROUP := &"origin_shift"   ## как в world_generation.gd
const RING_SHADER := preload("res://shaders/water_ring.gdshader")
const DROP_SHADER := preload("res://shaders/water_drop.gdshader")
const RINGS := 64
const DROPS := 192
const GRAVITY := 9.8
## Круг чуть выше глади, м.
const LIFT_M := 0.01
## Мельче — луж не видно, эффекта нет, м.
const MIN_DEPTH_M := 0.03

@export var ring_life_s: float = 1.3
@export var ring_radius_m: float = 0.75       ## в конце жизни, шаг ходьбой
@export var ring_run_radius_m: float = 1.1    ## …бегом
@export var idle_every_s: float = 1.1         ## стоя: круг раз в столько
@export var idle_radius_m: float = 0.5
@export var idle_strength: float = 0.45
@export var drops_walk: int = 5
@export var drops_run: int = 12
@export var side_shallow_m: float = 0.12       ## капли рождаются сбоку от ноги на столько: мелко
@export var side_deep_m: float = 0.22          ## …и по бедро и глубже
@export var fan_deg: float = 110.0             ## ширина веера капель
@export var run_speed: float = 4.0            ## при ней всплеск полный
@export var max_distance_m: float = 60.0      ## дальше от камеры не рисуем

var rings_spawned: int = 0
var drops_spawned: int = 0

var _rings: MultiMesh = null
var _drops: MultiMesh = null
var _ring_mat := ShaderMaterial.new()
var _drop_mat := ShaderMaterial.new()
var _now: float = 0.0
var _until: float = 0.0      ## когда погаснет последний круг
var _next_ring: int = 0
var _next_drop: int = 0
var _actors: Dictionary = {} ## CombatCharacter3D -> [с до слабого круга, какая нога]
var _rng := RandomNumberGenerator.new()


func _ready() -> void:
	top_level = true
	global_transform = Transform3D.IDENTITY
	add_to_group(ORIGIN_SHIFT_GROUP)
	_ring_mat.shader = RING_SHADER
	_ring_mat.render_priority = 1
	_drop_mat.shader = DROP_SHADER
	_drop_mat.render_priority = 2
	var plane := PlaneMesh.new()
	plane.size = Vector2(2.0, 2.0)
	plane.material = _ring_mat
	_rings = _make(plane, RINGS, false)
	var drop := SphereMesh.new()   # восьмигранник радиусом 1
	drop.radius = 1.0
	drop.height = 2.0
	drop.radial_segments = 4
	drop.rings = 1
	drop.material = _drop_mat
	_drops = _make(drop, DROPS, true)
	visible = false


func _make(mesh: Mesh, count: int, colors: bool) -> MultiMesh:
	var mm := MultiMesh.new()
	mm.transform_format = MultiMesh.TRANSFORM_3D
	mm.use_custom_data = true
	mm.use_colors = colors
	mm.mesh = mesh
	mm.instance_count = count
	for i in count:
		mm.set_instance_transform(i, Transform3D.IDENTITY)
		mm.set_instance_custom_data(i, Color(-100.0, 1.0, 0.0, 0.0))
	var node := MultiMeshInstance3D.new()
	node.multimesh = mm
	node.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	node.gi_mode = GeometryInstance3D.GI_MODE_DISABLED
	# Узел в начале координат, а круги — где персонажи: иначе отсечение по кадру их теряет.
	node.custom_aabb = AABB(Vector3(-1e5, -1e4, -1e5), Vector3(2e5, 2e4, 2e5))
	add_child(node)
	return mm


func watch(actor: CombatCharacter3D) -> void:
	if _actors.has(actor):
		return
	_actors[actor] = [idle_every_s, 0]
	actor.wading.stepped.connect(_on_stepped.bind(actor))
	actor.tree_exiting.connect(func() -> void: _actors.erase(actor))


## Перенос начала координат мира: живые круги едут вместе с ним.
func shift_origin(offset: Vector3) -> void:
	for mm: MultiMesh in [_rings, _drops]:
		for i in mm.instance_count:
			var x := mm.get_instance_transform(i)
			x.origin += offset
			mm.set_instance_transform(i, x)


func _process(delta: float) -> void:
	_now += delta
	for a: CombatCharacter3D in _actors:
		_idle_rings(a, delta)
	visible = _now < _until
	if visible:
		_ring_mat.set_shader_parameter(&"now", _now)
		_drop_mat.set_shader_parameter(&"now", _now)
	else:
		_now = 0.0   # часы с нуля, пока ничего не видно: точность во float
		if _until > 0.0:
			_until = 0.0
			_clear()


func _clear() -> void:
	for mm: MultiMesh in [_rings, _drops]:
		for i in mm.instance_count:
			mm.set_instance_custom_data(i, Color(-100.0, 1.0, 0.0, 0.0))


func _idle_rings(actor: CombatCharacter3D, delta: float) -> void:
	if actor.wading.measured_m < MIN_DEPTH_M or not actor.is_alive():
		return
	var st: Array = _actors[actor]
	st[0] = float(st[0]) - delta
	if float(st[0]) > 0.0:
		return
	st[0] = idle_every_s * _rng.randf_range(0.85, 1.15)
	st[1] = 1 - int(st[1])
	var p := actor.wading.leg_point(actor, int(st[1]))
	if _in_range(p):
		_ring(p, idle_radius_m, ring_life_s * 1.3, idle_strength)


func _on_stepped(point: Vector3, speed: float, actor: CombatCharacter3D) -> void:
	if not _actors.has(actor) or actor.wading.measured_m < MIN_DEPTH_M:
		return
	(_actors[actor] as Array)[0] = idle_every_s   # после шага слабые круги ждут
	if not _in_range(point):
		return
	var k := clampf(speed / run_speed, 0.0, 1.0)
	# По бедро и глубже стопа ложится далеко под гладью: брызг меньше.
	var deep := smoothstep(0.4, 0.9, actor.wading.depth_m)
	_ring(point, lerpf(ring_radius_m, ring_run_radius_m, k), ring_life_s, lerpf(0.7, 1.0, k))
	_splash(point, _outer_side(actor, point), actor.velocity, k, deep)


func _in_range(p: Vector3) -> bool:
	var cam := get_viewport().get_camera_3d()
	return cam == null or cam.global_position.distance_to(p) < max_distance_m


func _ring(p: Vector3, radius: float, life: float, strength: float) -> void:
	_rings.set_instance_transform(_next_ring, Transform3D(Basis.IDENTITY, p + Vector3.UP * LIFT_M))
	_rings.set_instance_custom_data(_next_ring, Color(_now, life, radius, strength))
	_next_ring = (_next_ring + 1) % RINGS
	_until = maxf(_until, _now + life)
	rings_spawned += 1


## Куда от тела наружу у шагнувшей ноги: вбок от персонажа (по горизонтали, длина 1).
func _outer_side(actor: CombatCharacter3D, point: Vector3) -> Vector3:
	var right := actor.get_right_basis()
	right = Vector3(right.x, 0.0, right.z).normalized()
	return right if (point - actor.global_position).dot(right) >= 0.0 else -right


## Капли летят веером вбок от тела и рождаются уже за краем ноги, а по бедро и глубже — за краем юбки:
## иначе на медленном ходу они выходят из самого персонажа.
func _splash(p: Vector3, side: Vector3, velocity: Vector3, k: float, deep: float) -> void:
	var n := roundi(lerpf(drops_walk, drops_run, k) * lerpf(1.0, 0.6, deep))
	var push := Vector3(velocity.x, 0.0, velocity.z) * 0.35
	var from := p + side * lerpf(side_shallow_m, side_deep_m, deep)
	for i in n:
		var a := (float(i) + _rng.randf()) / float(n) - 0.5   # −0,5…0,5 веера
		var out := side.rotated(Vector3.UP, a * deg_to_rad(fan_deg))
		var along := Vector3(-side.z, 0.0, side.x) * -a * 0.25
		var up := lerpf(1.1, 2.2, k) * _rng.randf_range(0.6, 1.15) * lerpf(1.0, 0.75, deep)
		var v := out * lerpf(0.6, 1.0, k) * _rng.randf_range(0.6, 1.2) + push + Vector3.UP * up
		_drops.set_instance_transform(_next_drop, Transform3D(Basis.IDENTITY, from + along))
		_drops.set_instance_color(_next_drop, Color(v.x, v.y, v.z, 1.0))
		_drops.set_instance_custom_data(_next_drop, Color(_now, 2.0 * up / GRAVITY, _rng.randf_range(0.02, 0.04), 0.0))
		_next_drop = (_next_drop + 1) % DROPS
	drops_spawned += n
