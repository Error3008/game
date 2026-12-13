class_name FinisherComponent
extends Node
## Добивание (этап 5): удар по сломленной цели (шкала слома полна) спереди и вблизи.
## Снимает долю макс. HP (убивает, если HP не больше этой доли). Пока идёт — неуязвимы оба.
## Заглушка анимации: у атакующего клип тяжёлого удара, у жертвы hit_react (или death).

signal finisher_started(victim: CombatCharacter3D)
signal finisher_struck(victim: CombatCharacter3D, damage: float)
signal finisher_ended

## Доля макс. HP жертвы (решение владельца: 40%).
const HP_SHARE: float = 0.4
const SOURCE: StringName = &"finisher"

## Дальность центр-центр по горизонтали.
@export var finisher_range: float = 2.0
## Атакующий должен быть в передней полусфере жертвы: dot(взгляд жертвы, к атакующему) ≥ порога.
@export var front_dot: float = 0.0

var actor: CombatCharacter3D = null
var victim: CombatCharacter3D = null
var is_finishing: bool = false
var elapsed: float = 0.0
var contact_time: float = 0.625
var total_time: float = 1.40
var _struck: bool = false


func setup(p_actor: CombatCharacter3D) -> void:
	actor = p_actor


## Можно ли сейчас добить цель (без проверки занятости самого актора — её делает cmd_finisher).
func can_finish(target: Node3D) -> bool:
	if is_finishing or not (target is CombatCharacter3D) or target == actor:
		return false
	var t := target as CombatCharacter3D
	if not t.is_alive() or not t.is_posture_broken() or t.is_being_finished():
		return false
	var to_actor := actor.global_position - t.global_position
	to_actor.y = 0.0
	if to_actor.length() > finisher_range:
		return false
	if to_actor.length_squared() < 0.0001:
		return true
	return t.get_facing_direction().dot(to_actor.normalized()) >= front_dot


func start(target: CombatCharacter3D) -> bool:
	if not can_finish(target):
		return false
	victim = target
	is_finishing = true
	elapsed = 0.0
	_struck = false
	_read_timings()
	actor.abort_action()
	actor.play_action(CombatCharacter3D.ACTION_HEAVY, 1.0)
	victim.hold_for_finisher(total_time, actor)
	finisher_started.emit(victim)
	return true


## Тайминги заглушки — из тяжёлого удара владельца: контакт в середине активной фазы.
func _read_timings() -> void:
	var w: WeaponData = null
	if is_instance_valid(actor.attack_component):
		w = actor.attack_component.heavy_weapon_data
		if w == null:
			w = actor.attack_component.weapon_data
	if w != null:
		contact_time = (w.windup_time + w.active_end_time) * 0.5
		total_time = w.total_duration


func update(delta: float) -> void:
	if not is_finishing:
		return
	elapsed += delta
	if is_instance_valid(victim):
		actor.cmd_face_point(victim.global_position, delta)
	if not _struck and elapsed >= contact_time:
		_strike()
	if elapsed >= total_time:
		_finish()


func _strike() -> void:
	_struck = true
	if not is_instance_valid(victim) or not victim.is_alive():
		return
	var amount := victim.max_health * HP_SHARE
	var info := DamageInfo.make(amount, Vector3.ZERO, actor, SOURCE)
	info.unblockable = true
	info.unparryable = true
	var result: Dictionary = victim.take_hit(info)
	finisher_struck.emit(victim, float(result.get("final_damage", 0.0)))


func _finish() -> void:
	is_finishing = false
	var v := victim
	victim = null
	if is_instance_valid(v):
		v.release_finisher(actor)
	finisher_ended.emit()


## Обрыв (сброс актора, смерть). Жертву отпускает.
func cancel() -> void:
	if is_finishing:
		_finish()
