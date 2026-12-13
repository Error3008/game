class_name TelegraphComponent
extends Node
## Телеграф: видимое предупреждение о ударе. Вешается на актора (CombatCharacter3D) и сама
## слушает его attack_phase_changed: с первого кадра замаха показывает вид телеграфа из
## WeaponData.telegraph, в активной фазе гасит (дальше читается след меча, SwordTrail).
## Виды: glow_blade (свечение клинка), ground_line (линия удара по земле), ring_wave (кольцо-волна),
## ring_gather (кольцо стягивается к актору: «заряжает», Заряд клинка).
## Свечение клинка у Заряда клинка нарастает от тёмно-красного к оранжевому синхронно с клипом.
## Время по реальным часам (как SwordTrail), чтобы не зависеть от замедления мира.

const GLOW_BLADE: StringName = &"glow_blade"
const GROUND_LINE: StringName = &"ground_line"
const RING_WAVE: StringName = &"ring_wave"
const RING_GATHER: StringName = &"ring_gather"
const OVERLAY_KEY: StringName = &"telegraph"
## Метки, у которых свечение клинка не пульсирует, а нарастает (подготовка баффа).
const RAMP_TAGS: Array[StringName] = [&"blade_charge"]

## Какие виды показывать для метки телеграфа.
const KINDS_BY_TELEGRAPH: Dictionary = {
	&"unblockable": [GLOW_BLADE, GROUND_LINE],
	&"uninterruptible": [GLOW_BLADE],
	&"unparryable": [GLOW_BLADE, GROUND_LINE],
	&"blade_charge": [GLOW_BLADE, RING_GATHER],
	&"pushback": [RING_WAVE],
	&"riposte": [GLOW_BLADE],
}

@export var enabled: bool = true
@export var line_length: float = 2.4
@export var line_width: float = 0.35
@export var ring_radius: float = 1.8
## Заряд клинка: кольцо стягивается с gather_radius_from до gather_radius_to.
@export var gather_radius_from: float = 1.7
@export var gather_radius_to: float = 0.45
## Начальный цвет нарастания (тёмно-красный) = цвет метки × этот множитель по каналам; к концу — цвет метки.
@export var ramp_start_tint: Color = Color(0.45, 0.08, 0.1, 0.35)
## Конечный цвет = цвет метки × этот множитель (больше зелёного = оранжевее).
@export var ramp_end_tint: Color = Color(1.0, 1.5, 1.2, 1.1)

var palette: TelegraphPalette = null
var _actor: CombatCharacter3D = null
## kind -> {start: int, duration: float, color: Color, node: Node}
var _effects: Dictionary = {}
var _clock_msec: int = 0  ## игровые мс (растёт на delta * time_scale), не реальное время
var _glow_meshes: Array[MeshInstance3D] = []
var _glow_mat: StandardMaterial3D = null
var _line: MeshInstance3D = null
var _line_len: float = 0.0
var _ring: MeshInstance3D = null
var _gather: MeshInstance3D = null
var _tech_hooked: bool = false


func _ready() -> void:
	if DisplayServer.get_name() == "headless":
		enabled = false
	palette = TelegraphPalette.get_default()
	_actor = get_parent() as CombatCharacter3D
	if _actor == null:
		return
	_actor.attack_phase_changed.connect(_on_phase_changed)
	_actor.action_started.connect(_on_action_started)


func _exit_tree() -> void:
	_effects.clear()


func is_showing(kind: StringName) -> bool:
	return _effects.has(kind)


func color_of(kind: StringName) -> Color:
	return _effects[kind]["color"] if _effects.has(kind) else Color(0.0, 0.0, 0.0, 0.0)


## Приёмы без удара (Отбив): телеграф на всю длительность приёма.
func _on_action_started(action: StringName, data: Variant) -> void:
	if action != &"technique" or not (data is TechniqueData):
		return
	var tech: TechniqueData = data
	_hook_technique()
	if tech.kind == TechniqueData.Kind.ATTACK_VARIANT or tech.telegraph == &"":
		return
	for kind: StringName in KINDS_BY_TELEGRAPH.get(tech.telegraph, [GLOW_BLADE]):
		show(kind, tech.duration, palette.color_for(tech.telegraph), -1, tech.telegraph)


## Прерванный приём (hit-react, stagger) гасит свой телеграф сразу.
func _hook_technique() -> void:
	if _tech_hooked or _actor == null or not is_instance_valid(_actor.technique_component):
		return
	_tech_hooked = true
	_actor.technique_component.technique_finished.connect(_on_technique_finished)


func _on_technique_finished(_data: TechniqueData, cancelled: bool) -> void:
	if cancelled:
		clear()


func _on_phase_changed(phase: StringName) -> void:
	if phase == &"windup":
		var profile: WeaponData = _actor.get_current_attack_profile() if _actor != null else null
		if profile == null or profile.telegraph == &"":
			return
		var speed: float = 1.0
		if is_instance_valid(_actor.attack_component):
			speed = maxf(_actor.attack_component.attack_speed_scale, 0.1)
		var kinds: Array = KINDS_BY_TELEGRAPH.get(profile.telegraph, [GLOW_BLADE])
		for kind: StringName in kinds:
			show(kind, profile.windup_time / speed, palette.color_for(profile.telegraph))
	else:
		clear()


## Запускает телеграф вида kind на duration секунд игрового времени. Повторный вызов перезапускает.
## tag — метка телеграфа (для особой анимации, например нарастания у Заряда клинка).
func show(kind: StringName, duration: float, color: Color = Color.WHITE, now_msec: int = -1, tag: StringName = &"") -> void:
	if not enabled or _actor == null:
		return
	if now_msec < 0:
		now_msec = _clock_msec
	if not _prepare(kind, color):
		return
	_effects[kind] = {"start": now_msec, "duration": maxf(duration, 0.05), "color": color, "tag": tag}
	tick(now_msec)  # первый кадр виден сразу, без задержки на _process


func clear() -> void:
	for kind: StringName in _effects.keys():
		_hide(kind)
	_effects.clear()


func tick(now_msec: int = -1) -> void:
	if _effects.is_empty():
		return
	if now_msec < 0:
		now_msec = _clock_msec
	for kind: StringName in _effects.keys():
		var e: Dictionary = _effects[kind]
		var age: float = float(now_msec - int(e["start"])) / 1000.0
		if age >= float(e["duration"]):
			_hide(kind)
			_effects.erase(kind)
			continue
		_update(kind, age, float(e["duration"]), e["color"], e.get("tag", &""))


func _process(delta: float) -> void:
	_clock_msec += int(delta * 1000.0)  # delta уже учитывает Engine.time_scale: телеграф идёт в игровом времени
	tick()


# --- подготовка и скрытие -------------------------------------------------------------------

func _prepare(kind: StringName, color: Color) -> bool:
	match kind:
		GLOW_BLADE:
			if _glow_meshes.is_empty():
				var weapon: Node = _actor.find_child("greatsword", true, false)
				if weapon == null:
					return false
				_collect_meshes(weapon)
				if _glow_meshes.is_empty():
					return false
				_glow_mat = StandardMaterial3D.new()
				_glow_mat.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
				_glow_mat.blend_mode = BaseMaterial3D.BLEND_MODE_ADD
				_glow_mat.transparency = BaseMaterial3D.TRANSPARENCY_ALPHA
				_glow_mat.grow = true
				_glow_mat.grow_amount = 0.012
			_glow_mat.albedo_color = color
			_glow_mat.grow_amount = 0.012
			for m: MeshInstance3D in _glow_meshes:
				OverlayStack.push(m, OVERLAY_KEY, _glow_mat, OverlayStack.PRIORITY_TELEGRAPH)
			return true
		GROUND_LINE:
			var profile: WeaponData = _actor.get_current_attack_profile()
			_line_len = profile.telegraph_length if profile != null and profile.telegraph_length > 0.0 else line_length
			if _line == null:
				_line = _make_flat(QuadMesh.new(), color)
				(_line.mesh as QuadMesh).orientation = PlaneMesh.FACE_Y
			(_line.mesh as QuadMesh).size = Vector2(line_width, _line_len)
			_place_line()
			_line.visible = true
			return true
		RING_WAVE:
			if _ring == null:
				var torus := TorusMesh.new()
				torus.inner_radius = 0.9
				torus.outer_radius = 1.0
				torus.rings = 32
				torus.ring_segments = 6
				_ring = _make_flat(torus, color)
			_ring.global_position = _actor.global_position + Vector3(0.0, 0.1, 0.0)
			_ring.visible = true
			return true
		RING_GATHER:
			if _gather == null:
				var t2 := TorusMesh.new()
				t2.inner_radius = 0.92
				t2.outer_radius = 1.0
				t2.rings = 32
				t2.ring_segments = 6
				_gather = _make_flat(t2, color)
				(_gather.material_override as StandardMaterial3D).blend_mode = BaseMaterial3D.BLEND_MODE_ADD
			_gather.global_position = _actor.global_position + Vector3(0.0, 0.06, 0.0)
			_gather.visible = true
			return true
	return false


func _collect_meshes(node: Node) -> void:
	if node is MeshInstance3D:
		_glow_meshes.append(node as MeshInstance3D)
	for child: Node in node.get_children():
		_collect_meshes(child)


func _make_flat(mesh: Mesh, color: Color) -> MeshInstance3D:
	var inst := MeshInstance3D.new()
	inst.mesh = mesh
	inst.top_level = true
	inst.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	var mat := StandardMaterial3D.new()
	mat.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
	mat.transparency = BaseMaterial3D.TRANSPARENCY_ALPHA
	mat.cull_mode = BaseMaterial3D.CULL_DISABLED
	mat.albedo_color = color
	inst.material_override = mat
	inst.visible = false
	add_child(inst)
	return inst


func _place_line() -> void:
	var fwd: Vector3 = _actor.get_facing_direction()
	fwd.y = 0.0
	fwd = fwd.normalized() if fwd.length() > 0.001 else Vector3.FORWARD
	var origin: Vector3 = _actor.global_position + fwd * (_line_len * 0.5) + Vector3(0.0, 0.04, 0.0)
	_line.global_transform = Transform3D(Basis.looking_at(fwd, Vector3.UP), origin)
	# QuadMesh FACE_Y: длинная сторона (size.y) идёт по локальному Z, т.е. вдоль взгляда.


func _hide(kind: StringName) -> void:
	match kind:
		GLOW_BLADE:
			for m: MeshInstance3D in _glow_meshes:
				OverlayStack.remove(m, OVERLAY_KEY)
		GROUND_LINE:
			if _line != null:
				_line.visible = false
		RING_WAVE:
			if _ring != null:
				_ring.visible = false
		RING_GATHER:
			if _gather != null:
				_gather.visible = false


# --- анимация -------------------------------------------------------------------------------

func _update(kind: StringName, age: float, duration: float, color: Color, tag: StringName = &"") -> void:
	var t: float = clampf(age / duration, 0.0, 1.0)
	match kind:
		GLOW_BLADE when RAMP_TAGS.has(tag):
			# Нарастает от тёмно-красного к цвету метки, к концу мерцает чаще и ярче.
			var from := Color(color.r * ramp_start_tint.r, color.g * ramp_start_tint.g, color.b * ramp_start_tint.b, color.a * ramp_start_tint.a)
			var k: float = t * t * (3.0 - 2.0 * t)
			var to := Color(color.r * ramp_end_tint.r, color.g * ramp_end_tint.g, color.b * ramp_end_tint.b, color.a * ramp_end_tint.a)
			var c: Color = from.lerp(to, k)
			var flicker: float = 0.85 + 0.15 * sin(age * (10.0 + 26.0 * t))
			_glow_mat.albedo_color = Color(c.r, c.g, c.b, minf(c.a * flicker * (1.0 + 0.1 * k), 1.0))
			_glow_mat.grow_amount = lerpf(0.006, 0.02, k)
		GLOW_BLADE:
			# Вспыхивает сразу и пульсирует всё быстрее к концу замаха.
			var pulse: float = 0.75 + 0.25 * sin(age * (18.0 + 30.0 * t))
			_glow_mat.albedo_color = Color(color.r, color.g, color.b, color.a * pulse)
		GROUND_LINE:
			var mat := _line.material_override as StandardMaterial3D
			mat.albedo_color = Color(color.r, color.g, color.b, color.a * (0.35 + 0.45 * t))
		RING_WAVE:
			_ring.global_position = _actor.global_position + Vector3(0.0, 0.1, 0.0)
			var s: float = lerpf(0.25, ring_radius, t)
			_ring.scale = Vector3(s, 1.0, s)
			var mat2 := _ring.material_override as StandardMaterial3D
			mat2.albedo_color = Color(color.r, color.g, color.b, color.a * (1.0 - t))
		RING_GATHER:
			# Стягивается к ногам и разгорается: «копит силу».
			_gather.global_position = _actor.global_position + Vector3(0.0, 0.06, 0.0)
			var k2: float = 1.0 - pow(1.0 - t, 2.0)
			var r: float = lerpf(gather_radius_from, gather_radius_to, k2)
			_gather.scale = Vector3(r, 1.0, r)
			var mat3 := _gather.material_override as StandardMaterial3D
			var a: float = color.a * lerpf(0.2, 0.85, t) * (0.85 + 0.15 * sin(age * 20.0))
			mat3.albedo_color = Color(color.r, color.g, color.b, a)
