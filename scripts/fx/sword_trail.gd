class_name SwordTrail
extends Node
## След меча: лента между основанием и остриём клинка, пока длится активная фаза удара.
## Точки пишутся по реальным часам (Time.get_ticks_msec), поэтому лента не рвётся и не мерцает
## при замедлении времени (CombatFeedback). Цвет берётся из WeaponData.telegraph.
## Вешается на актора (CombatCharacter3D) и сама слушает его attack_phase_changed.

const COLORS: Dictionary = {
	&"": Color(0.85, 0.9, 1.0, 0.55),  ## обычный удар: бледный след
	&"unblockable": Color(1.0, 0.1, 0.08, 0.9),  ## красный: только уходить
	&"uninterruptible": Color(1.0, 0.5, 0.1, 0.9),  ## оранжевый: не прерывается
	&"blade_charge": Color(1.0, 0.35, 0.1, 0.9),
}

@export var enabled: bool = true
@export var lifetime: float = 0.18  ## сколько секунд точка живёт после записи (реальные)
@export var base_offset: float = 0.15  ## от рукояти вдоль клинка, м
@export var tip_offset: float = 1.15
@export var max_points: int = 40

var _actor: CombatCharacter3D = null
var _mesh: ImmediateMesh = ImmediateMesh.new()
var _instance: MeshInstance3D = null
var _recording: bool = false
var _color: Color = COLORS[&""]
## Точки: Array[Dictionary] {base: Vector3, tip: Vector3, msec: int}
var _points: Array[Dictionary] = []


func _ready() -> void:
	if DisplayServer.get_name() == "headless":
		enabled = false
	_actor = get_parent() as CombatCharacter3D
	if _actor == null:
		return
	_actor.attack_phase_changed.connect(_on_phase_changed)
	_instance = MeshInstance3D.new()
	_instance.name = "TrailMesh"
	_instance.mesh = _mesh
	_instance.top_level = true  # вершины в мировых координатах
	_instance.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	var mat := StandardMaterial3D.new()
	mat.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
	mat.vertex_color_use_as_albedo = true
	mat.transparency = BaseMaterial3D.TRANSPARENCY_ALPHA
	mat.cull_mode = BaseMaterial3D.CULL_DISABLED
	_instance.material_override = mat
	add_child(_instance)


func _exit_tree() -> void:
	_points.clear()


func color_for(telegraph: StringName) -> Color:
	return COLORS.get(telegraph, COLORS[&""])


func is_recording() -> bool:
	return _recording


func point_count() -> int:
	return _points.size()


func _on_phase_changed(phase: StringName) -> void:
	if phase == &"active":
		_points.clear()
		_recording = true
		var profile: WeaponData = _actor.get_current_attack_profile() if _actor != null else null
		_color = color_for(profile.telegraph if profile != null else &"")
	else:
		_recording = false  # лента догорает сама


func _blade_ends() -> Variant:
	if _actor == null or not is_instance_valid(_actor.attack_component):
		return null
	var hb: Hitbox = _actor.attack_component.weapon_hitbox
	if not is_instance_valid(hb) or not hb.is_inside_tree():
		return null
	var xf: Transform3D = hb.global_transform
	return [xf * Vector3(0.0, base_offset, 0.0), xf * Vector3(0.0, tip_offset, 0.0)]


## Записывает точку (если идёт активная фаза), выкидывает старые и перестраивает меш.
## В игре вызывается из _process, в тестах — вручную.
func tick(now_msec: int = -1) -> void:
	if not enabled:
		return
	if now_msec < 0:
		now_msec = Time.get_ticks_msec()
	if _recording:
		var ends: Variant = _blade_ends()
		if ends != null:
			_points.append({"base": ends[0], "tip": ends[1], "msec": now_msec})
	var cutoff: int = now_msec - int(lifetime * 1000.0)
	while not _points.is_empty() and (_points[0]["msec"] < cutoff or _points.size() > max_points):
		_points.pop_front()
	_rebuild(now_msec)


func _rebuild(now_msec: int) -> void:
	_mesh.clear_surfaces()
	if _points.size() < 2:
		return
	_mesh.surface_begin(Mesh.PRIMITIVE_TRIANGLE_STRIP)
	for p: Dictionary in _points:
		var age: float = float(now_msec - int(p["msec"])) / 1000.0
		var k: float = clampf(1.0 - age / lifetime, 0.0, 1.0)
		var c := Color(_color.r, _color.g, _color.b, _color.a * k)
		_mesh.surface_set_color(c)
		_mesh.surface_add_vertex(p["base"])
		_mesh.surface_set_color(Color(c.r, c.g, c.b, c.a * 0.6))  # у острия чуть прозрачнее
		_mesh.surface_add_vertex(p["tip"])
	_mesh.surface_end()


func _process(_delta: float) -> void:
	tick()
