class_name CameraShake
extends Node
## Тряска камеры по модели «травмы»: add_trauma(0..1) копится, смещение ~ trauma^1.5, затухает само.
## Не трогает логику камеры (camera_spring_arm.gd, camera_follow.gd): двигает только h_offset/v_offset
## и локальный roll самого Camera3D, которые больше никто не пишет. Время реальное, как у остальных FX.

const GROUP: StringName = &"camera_shake"

@export var enabled: bool = true
@export var player_only: bool = true
@export var decay: float = 1.6  ## сколько травмы уходит за секунду
@export var max_offset: float = 0.8  ## м, при trauma = 1
@export var max_roll_deg: float = 6.0
@export var frequency: float = 28.0

@export_group("Травма за событие")
@export var hit_taken: float = 0.35  ## игрок получил чистое попадание
@export var hit_dealt: float = 0.14
@export var blocked: float = 0.18
@export var parry: float = 0.35
@export var riposte: float = 0.5  ## чистое попадание Контрудара
@export var guard_break: float = 0.55
@export var kill: float = 0.6

var _camera: Camera3D = null
var _trauma: float = 0.0
var _last_msec: int = -1
var _seed: float = randf() * 100.0


func _ready() -> void:
	add_to_group(GROUP)
	if DisplayServer.get_name() == "headless":
		enabled = false
	_camera = _find_camera()
	for actor: Node in get_tree().root.find_children("*", "CombatCharacter3D", true, false):
		_watch(actor as CombatCharacter3D)
	get_tree().node_added.connect(_on_node_added)


func _exit_tree() -> void:
	_reset_camera()


func _find_camera() -> Camera3D:
	var p: Node = get_parent()
	if p is Player and is_instance_valid((p as Player).spring_arm_pivot):
		return (p as Player).spring_arm_pivot.get_node_or_null("Camera3D") as Camera3D
	return null


func _on_node_added(node: Node) -> void:
	if node is CombatCharacter3D:
		_watch(node as CombatCharacter3D)


func _watch(actor: CombatCharacter3D) -> void:
	if not actor.hit_received.is_connected(_on_hit_received):
		actor.hit_received.connect(_on_hit_received.bind(actor))


func _on_hit_received(info: DamageInfo, result: Dictionary, victim: CombatCharacter3D) -> void:
	if not enabled or result.get("dodged", false):
		return
	if player_only and not (victim is Player or info.attacker is Player):
		return
	add_trauma(trauma_for(info, result, victim))


## Сколько травмы даёт удар. Выбирается самое сильное из применимых событий.
func trauma_for(info: DamageInfo, result: Dictionary, victim: CombatCharacter3D) -> float:
	if not victim.is_alive() or (info != null and info.source == FinisherComponent.SOURCE):
		return kill
	if result.get("was_guard_broken", false):
		return guard_break
	if result.get("was_parried", false):
		return parry
	if result.get("was_blocked", false):
		return blocked
	if float(result.get("final_damage", 0.0)) <= 0.0:
		return 0.0
	if info != null and info.source == &"riposte":
		return riposte
	return hit_taken if victim is Player else hit_dealt


func add_trauma(amount: float) -> void:
	_trauma = clampf(_trauma + amount, 0.0, 1.0)


func trauma() -> float:
	return _trauma


## Двигает затухание и камеру. В игре вызывается из _process, в тестах — вручную.
func tick(now_msec: int = -1) -> void:
	if now_msec < 0:
		now_msec = Time.get_ticks_msec()
	var dt: float = 0.0 if _last_msec < 0 else float(now_msec - _last_msec) / 1000.0
	_last_msec = now_msec
	_trauma = maxf(0.0, _trauma - decay * dt)
	if not enabled or not is_instance_valid(_camera):
		return
	if _trauma <= 0.0:
		_reset_camera()
		return
	var power: float = pow(_trauma, 1.5)
	var t: float = float(now_msec) / 1000.0 * frequency + _seed
	_camera.h_offset = max_offset * power * sin(t * 1.0)
	_camera.v_offset = max_offset * power * sin(t * 1.37 + 2.0)
	_camera.rotation.z = deg_to_rad(max_roll_deg) * power * sin(t * 0.83 + 4.0)


func _reset_camera() -> void:
	if is_instance_valid(_camera):
		_camera.h_offset = 0.0
		_camera.v_offset = 0.0
		_camera.rotation.z = 0.0


func _process(_delta: float) -> void:
	tick()
