class_name PushbackHandler
extends TechniqueHandler
## Отбив (BLOCK_ACTION): толчок из блока. В момент effect_time отбрасывает и оглушает цель перед актором.
## Блок остаётся поднятым. Не прерывает hyper armor и неблокируемые атаки; блокирующую цель только отодвигает.

const RESIST_KNOCKBACK: float = 0.3
const MIN_FACING_DOT: float = 0.25

var _applied: bool = false


func begin(a: CombatCharacter3D, d: TechniqueData) -> bool:
	super.begin(a, d)
	_applied = false
	if d.action_anim_name != &"":
		a.play_action(d.action_anim_name, 1.0)
	return true


func process(delta: float) -> void:
	elapsed += delta
	if not is_instance_valid(actor):
		return
	if not _applied:
		if is_instance_valid(actor.current_target):
			actor.cmd_face_point(actor.current_target.global_position, delta)
		if elapsed >= data.effect_time:
			_applied = true
			_push(actor.current_target)


func _push(target: CombatCharacter3D) -> void:
	if not is_instance_valid(target) or not target.is_alive():
		return
	var to_target: Vector3 = target.global_position - actor.global_position
	to_target.y = 0.0
	var dist: float = to_target.length()
	if dist > data.reach or dist < 0.001:
		return
	var dir: Vector3 = to_target / dist
	var forward: Vector3 = actor.get_forward_basis()
	forward.y = 0.0
	if dir.dot(forward.normalized()) < MIN_FACING_DOT:
		return
	if target.is_dashing and is_instance_valid(target.dash_component) and target.dash_component.is_in_iframe():
		return
	var profile: WeaponData = target.get_current_attack_profile()
	var resists: bool = target.has_hyper_armor() or (profile != null and profile.unblockable) or target.is_blocking()
	if resists:
		target.velocity.x = dir.x * data.knockback * RESIST_KNOCKBACK
		target.velocity.z = dir.z * data.knockback * RESIST_KNOCKBACK
		return
	target.stagger(data.stagger_duration, actor)
	target.velocity.x = dir.x * data.knockback
	target.velocity.z = dir.z * data.knockback
