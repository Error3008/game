class_name StatusFX
extends Node
## Визуал статусов актора (StatusComponent): заряд клинка и горение. Вешается на актора
## (создаёт CombatFX для каждого актора со StatusComponent) и только слушает сигналы статусов.
## * Заряд клинка: тлеющее оранжевое свечение клинка, пока has_charge(); на каждом заряженном
##   ударе — короткая яркая вспышка; заряд кончился/вышло время — затухание за charge_fade_time.
## * Горение: пульсирующее огненное свечение по модели (кромка + бегущие вверх полосы),
##   лёгкие угольки вверх от тела, на каждый тик — вспышка свечения и искры из пула CombatFX.
## Оверлеи кладутся через OverlayStack: телеграф поверх заряда, заряд поверх горения,
## прежний оверлей меша возвращается. Цвет — один на всё: метка палитры fire_tag.
## Время игровое (_process delta), чтобы замедление мира замедляло и огонь.

const NODE_NAME: StringName = &"StatusFX"
const KEY_CHARGE: StringName = &"blade_charge"
const KEY_BURN: StringName = &"burn"
const EMBERS_SCENE: PackedScene = preload("res://scenes/fx/burn_embers.tscn")

const BURN_SHADER_CODE: String = """
shader_type spatial;
render_mode unshaded, blend_add, depth_draw_never, cull_back, shadows_disabled;

uniform vec4 fire_color : source_color = vec4(1.0, 0.35, 0.1, 1.0);
uniform float intensity = 0.0;
uniform float grow = 0.008;
uniform float band_speed = 2.5;
uniform float band_scale = 7.0;

varying vec3 world_pos;

void vertex() {
	VERTEX += NORMAL * grow;
	world_pos = (MODEL_MATRIX * vec4(VERTEX, 1.0)).xyz;
}

void fragment() {
	float fres = pow(1.0 - clamp(dot(NORMAL, VIEW), 0.0, 1.0), 2.0);
	float bands = 0.5 + 0.5 * sin(world_pos.y * band_scale - TIME * band_speed * 3.0 + sin(world_pos.x * 5.0 + TIME * 2.0));
	float glow = 0.18 + fres * 0.9 + bands * 0.25;
	ALBEDO = mix(fire_color.rgb, vec3(1.0, 0.75, 0.35), fres * 0.4) * glow * intensity;
	ALPHA = clamp(fire_color.a * glow * intensity, 0.0, 1.0);
}
"""

static var _burn_shader: Shader = null

@export var enabled: bool = true
@export var fire_tag: StringName = &"blade_charge"
@export_group("Заряд клинка")
## Тление: базовая прозрачность свечения и размах пульса (0..1).
@export var charge_alpha: float = 0.42
@export var charge_pulse: float = 0.25
@export var charge_pulse_speed: float = 4.0
@export var charge_grow: float = 0.01
## Вспышка на заряженном ударе: прибавка к прозрачности и к grow, длительность.
@export var charge_flash_alpha: float = 0.75
@export var charge_flash_grow: float = 0.02
@export var charge_flash_time: float = 0.18
@export var charge_fade_time: float = 0.3
@export_group("Горение")
@export var burn_intensity: float = 0.9
@export var burn_pulse: float = 0.3
@export var burn_pulse_speed: float = 7.0
@export var burn_fade_in: float = 0.15
@export var burn_fade_time: float = 0.3
## Вспышка на тик горения: прибавка к интенсивности и длительность.
@export var burn_tick_flash: float = 0.9
@export var burn_tick_flash_time: float = 0.15
@export var chest_height: float = 1.1

var combat_fx: CombatFX = null
var _actor: CombatCharacter3D = null
var _status: StatusComponent = null
var _color: Color = Color(1.0, 0.35, 0.1, 0.9)
var _time: float = 0.0

var _sword_meshes: Array[MeshInstance3D] = []
var _charge_mat: StandardMaterial3D = null
var _charge_level: float = 0.0  ## 0..1, затухает за charge_fade_time
var _charge_flash: float = 0.0  ## 1 → 0 за charge_flash_time
var _charge_applied: bool = false

var _body_meshes: Array[MeshInstance3D] = []
var _burn_mat: ShaderMaterial = null
var _burn_level: float = 0.0
var _burn_flash: float = 0.0
var _burn_applied: bool = false
var _embers: GPUParticles3D = null


func _ready() -> void:
	if DisplayServer.get_name() == "headless":
		enabled = false
	_actor = get_parent() as CombatCharacter3D
	if _actor == null or not is_instance_valid(_actor.status_component):
		set_process(false)
		return
	_status = _actor.status_component
	_color = TelegraphPalette.get_default().color_for(fire_tag)
	_status.charge_changed.connect(_on_charge_changed)
	_status.charged_hit.connect(_on_charged_hit)
	_status.burn_changed.connect(_on_burn_changed)
	_status.burn_ticked.connect(_on_burn_ticked)
	_collect_meshes()
	set_process(false)


func _exit_tree() -> void:
	_remove_charge_overlay()
	_remove_burn_overlay()


func is_charge_glowing() -> bool:
	return _charge_applied


func is_burn_glowing() -> bool:
	return _burn_applied


func _collect_meshes() -> void:
	var sword: Node = _actor.find_child("greatsword", true, false)
	if sword != null:
		for n: Node in [sword] + sword.find_children("*", "MeshInstance3D", true, false):
			if n is MeshInstance3D:
				_sword_meshes.append(n as MeshInstance3D)
	var pawn: Node = _actor.get_node_or_null("pawn")
	if pawn != null:
		for n: Node in pawn.find_children("*", "MeshInstance3D", true, false):
			_body_meshes.append(n as MeshInstance3D)


func _wake() -> void:
	if enabled:
		set_process(true)


# --- заряд клинка ---------------------------------------------------------------------------

func _on_charge_changed(_hits_left: int) -> void:
	if _status.has_charge():
		_wake()


func _on_charged_hit(_target: Node3D, _blocked: bool) -> void:
	_charge_flash = 1.0
	_wake()


func _update_charge(delta: float) -> void:
	var on: bool = _status.has_charge()
	if on:
		_charge_level = 1.0
	else:
		_charge_level = maxf(_charge_level - delta / maxf(charge_fade_time, 0.01), 0.0)
	_charge_flash = maxf(_charge_flash - delta / maxf(charge_flash_time, 0.01), 0.0)
	if _charge_level <= 0.0 and _charge_flash <= 0.0:
		_remove_charge_overlay()
		return
	if _sword_meshes.is_empty():
		return
	if _charge_mat == null:
		_charge_mat = StandardMaterial3D.new()
		_charge_mat.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
		_charge_mat.blend_mode = BaseMaterial3D.BLEND_MODE_ADD
		_charge_mat.transparency = BaseMaterial3D.TRANSPARENCY_ALPHA
		_charge_mat.grow = true
	var pulse: float = 1.0 - charge_pulse * (0.5 + 0.5 * sin(_time * charge_pulse_speed))
	var flash: float = _charge_flash * _charge_flash  # резкий пик и быстрый спад
	var a: float = charge_alpha * pulse * _charge_level + charge_flash_alpha * flash
	var c: Color = _color.lerp(Color(1.0, 0.7, 0.3), flash * 0.6)  # на вспышке светлее, к жёлтому
	_charge_mat.albedo_color = Color(c.r, c.g, c.b, clampf(a, 0.0, 1.0))
	_charge_mat.grow_amount = charge_grow * _charge_level + charge_flash_grow * flash
	if not _charge_applied:
		_charge_applied = true
		for m: MeshInstance3D in _sword_meshes:
			OverlayStack.push(m, KEY_CHARGE, _charge_mat, OverlayStack.PRIORITY_CHARGE)


func _remove_charge_overlay() -> void:
	if not _charge_applied:
		return
	_charge_applied = false
	for m: MeshInstance3D in _sword_meshes:
		OverlayStack.remove(m, KEY_CHARGE)


# --- горение --------------------------------------------------------------------------------

func _on_burn_changed(active: bool) -> void:
	if active:
		_wake()
	if _embers != null:
		_embers.emitting = active and enabled


func _on_burn_ticked(_amount: float) -> void:
	if not enabled:
		return
	_burn_flash = 1.0
	if is_instance_valid(combat_fx) and is_instance_valid(_actor):
		var p: Vector3 = _actor.global_position + Vector3.UP * chest_height
		p += Vector3(randf_range(-0.15, 0.15), randf_range(-0.3, 0.3), randf_range(-0.15, 0.15))
		combat_fx.spawn(CombatFX.Kind.BURN_TICK, p)
	_wake()


func _update_burn(delta: float) -> void:
	var on: bool = _status.is_burning() and _actor.is_alive()
	if on:
		_burn_level = minf(_burn_level + delta / maxf(burn_fade_in, 0.01), 1.0)
		_ensure_embers()
	else:
		_burn_level = maxf(_burn_level - delta / maxf(burn_fade_time, 0.01), 0.0)
	if _embers != null:
		_embers.emitting = on
	_burn_flash = maxf(_burn_flash - delta / maxf(burn_tick_flash_time, 0.01), 0.0)
	if _burn_level <= 0.0:
		_remove_burn_overlay()
		return
	if _body_meshes.is_empty():
		return
	if _burn_mat == null:
		if _burn_shader == null:
			_burn_shader = Shader.new()
			_burn_shader.code = BURN_SHADER_CODE
		_burn_mat = ShaderMaterial.new()
		_burn_mat.shader = _burn_shader
	var pulse: float = 1.0 - burn_pulse * (0.5 + 0.5 * sin(_time * burn_pulse_speed))
	var k: float = burn_intensity * pulse * _burn_level + burn_tick_flash * _burn_flash * _burn_level
	_burn_mat.set_shader_parameter(&"fire_color", _color)
	_burn_mat.set_shader_parameter(&"intensity", k)
	if not _burn_applied:
		_burn_applied = true
		for m: MeshInstance3D in _body_meshes:
			OverlayStack.push(m, KEY_BURN, _burn_mat, OverlayStack.PRIORITY_BURN)


func _ensure_embers() -> void:
	if _embers != null or not is_instance_valid(_actor):
		return
	_embers = EMBERS_SCENE.instantiate() as GPUParticles3D
	_embers.name = "BurnEmbers"
	# Ребёнок актора (StatusFX — не Node3D): эмиттер идёт за телом, частицы в мировых
	# координатах, поэтому угольки отстают при движении.
	_embers.position = Vector3(0.0, 1.0, 0.0)
	_actor.add_child.call_deferred(_embers)
	_embers.emitting = true


func _remove_burn_overlay() -> void:
	if not _burn_applied:
		return
	_burn_applied = false
	for m: MeshInstance3D in _body_meshes:
		OverlayStack.remove(m, KEY_BURN)


# --- такт -----------------------------------------------------------------------------------

func _process(delta: float) -> void:
	if not enabled or _status == null:
		set_process(false)
		return
	_time += delta
	_update_charge(delta)
	_update_burn(delta)
	if not _charge_applied and not _burn_applied and not _status.has_charge() and not _status.is_burning() \
			and (_embers == null or not _embers.emitting):
		set_process(false)
