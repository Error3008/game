class_name RiposteHandler
extends TechniqueHandler
## Контрудар (PARRY_FOLLOWUP): быстрый удар по цели, оглушённой парированием.
## В момент effect_time наносит data.damage, если цель в досягаемости и перед актором. Блок остаётся поднятым.

const MIN_FACING_DOT: float = 0.25

var _applied: bool = false
var _swinging: bool = false


func begin(a: CombatCharacter3D, d: TechniqueData) -> bool:
	super.begin(a, d)
	_applied = false
	_swinging = false
	if d.action_anim_name != &"":
		a.play_action(d.action_anim_name, 1.0)
	return true


func process(delta: float) -> void:
	elapsed += delta
	if not is_instance_valid(actor):
		return
	# Фазы взмаха для FX (след меча): active на время взмаха, затем recovery.
	if not _swinging and elapsed >= data.swing_start and elapsed < data.swing_end:
		_swinging = true
		actor.attack_phase_changed.emit(&"active")
	elif _swinging and elapsed >= data.swing_end:
		_swinging = false
		actor.attack_phase_changed.emit(&"recovery")
	if not _applied:
		if is_instance_valid(actor.current_target):
			actor.cmd_face_point(actor.current_target.global_position, delta)
		if elapsed >= data.effect_time:
			_applied = true
			_strike(actor.current_target)


func cancel() -> void:
	if _swinging and is_instance_valid(actor):
		_swinging = false
		actor.attack_phase_changed.emit(&"idle")


func _strike(target: CombatCharacter3D) -> void:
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
	var info: DamageInfo = DamageInfo.make(_damage(), dir * data.knockback, actor, &"riposte")
	info.break_damage = _break_damage()
	var res: Dictionary = target.take_hit(info)
	if res.get("dodged", false) or res.get("was_blocked", false) or res.get("was_parried", false):
		return
	# Цель уже оглушена парированием и hit-react не сыграет: перезапускаем оглушение с отбросом.
	if target.is_alive() and data.stagger_duration > 0.0:
		target.stagger(data.stagger_duration, actor)
		target.velocity.x = dir.x * data.knockback
		target.velocity.z = dir.z * data.knockback


## Вклад в шкалу слома: break_damage тяжёлой владельца × break_multiplier (20 × 1.5 = 30).
func _break_damage() -> float:
	if is_instance_valid(actor.attack_component) and is_instance_valid(actor.attack_component.heavy_weapon_data):
		return actor.attack_component.heavy_weapon_data.break_damage * data.break_multiplier
	return 0.0


## Урон Контрудара: доля тяжёлой владельца (damage_scale > 0) или своё число data.damage.
func _damage() -> float:
	if data.damage_scale > 0.0 and is_instance_valid(actor.attack_component) \
			and is_instance_valid(actor.attack_component.heavy_weapon_data):
		return actor.attack_component.heavy_weapon_data.damage * data.damage_scale
	return data.damage
