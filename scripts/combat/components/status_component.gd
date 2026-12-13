class_name StatusComponent
extends Node
## Статусы актора: заряд клинка (бафф на следующие удары) и горение (периодический магический урон).
## Тикается из CombatCharacter3D._physics_process; горение идёт мимо блока и i-frames, не вызывает hit-react.

signal charge_changed(hits_left: int)
signal burn_changed(active: bool)
signal burn_ticked(amount: float)
## Заряженный удар засчитан (заряд потрачен): для FX. Идёт до hit_received цели.
signal charged_hit(target: Node3D, blocked: bool)

## Источники ударов, которые тратят заряд клинка и получают бонус (пинок, горение и прямой урон — нет).
const CHARGE_SOURCES: Array[StringName] = [&"heavy", &"light", &"riposte"]

var actor: CombatCharacter3D = null

## Заряд клинка: оставшиеся удары/секунды и параметры.
var charge_hits: int = 0
var charge_left: float = 0.0
var charge_bonus: float = 0.0
var charge_burn_dps: float = 0.0
var charge_burn_time: float = 0.0
var charge_burn_time_blocked: float = 0.0
var charge_tag: StringName = &""

## Горение: оставшиеся секунды, урон в секунду, интервал тика.
var burn_left: float = 0.0
var burn_dps: float = 0.0
var burn_tick: float = 0.5
var burn_attacker: Node3D = null
var _burn_acc: float = 0.0


func setup(parent_actor: CombatCharacter3D) -> void:
	actor = parent_actor


func has_charge() -> bool:
	return charge_hits > 0 and charge_left > 0.0


func is_burning() -> bool:
	return burn_left > 0.0


## Выдаёт заряд клинка по данным приёма (повторный вызов обновляет заряд).
func grant_charge(data: TechniqueData) -> void:
	charge_hits = data.buff_hits
	charge_left = data.buff_duration
	charge_bonus = data.damage_bonus
	charge_burn_dps = data.burn_dps
	charge_burn_time = data.burn_duration
	charge_burn_time_blocked = data.burn_duration_blocked
	burn_tick = data.burn_tick
	charge_tag = data.telegraph
	charge_changed.emit(charge_hits)


func clear_charge() -> void:
	if charge_hits != 0 or charge_left != 0.0:
		charge_hits = 0
		charge_left = 0.0
		charge_changed.emit(0)


## Вызывается перед расчётом удара владельцем заряда: усиливает урон. true — удар заряжен.
func charge_info(info: DamageInfo) -> bool:
	if not has_charge() or not CHARGE_SOURCES.has(info.source):
		return false
	info.amount *= 1.0 + charge_bonus
	return true


## Вызывается после расчёта заряженного удара: тратит заряд и поджигает цель.
## Уклон и парирование заряд не тратят; блок поджигает ненадолго.
func on_charged_hit(target: CombatCharacter3D, result: Dictionary) -> void:
	if result.get("dodged", false) or result.get("was_parried", false):
		return
	charge_hits -= 1
	var blocked: bool = result.get("was_blocked", false)
	if is_instance_valid(target) and target.is_alive() and is_instance_valid(target.status_component):
		target.status_component.ignite(charge_burn_dps, charge_burn_time_blocked if blocked else charge_burn_time, burn_tick, actor)
	charged_hit.emit(target, blocked)
	charge_changed.emit(maxi(charge_hits, 0))
	if charge_hits <= 0:
		clear_charge()


## Поджигает актора. Повторное попадание обновляет таймер (берётся большее), урон не суммируется.
func ignite(dps: float, duration: float, tick: float, attacker: Node3D) -> void:
	if dps <= 0.0 or duration <= 0.0:
		return
	var was := is_burning()
	burn_dps = maxf(burn_dps if was else 0.0, dps)
	burn_left = maxf(burn_left, duration)
	burn_tick = maxf(tick, 0.05)
	burn_attacker = attacker
	if not was:
		_burn_acc = 0.0
		burn_changed.emit(true)


func extinguish() -> void:
	if is_burning():
		burn_left = 0.0
		burn_dps = 0.0
		burn_changed.emit(false)


func update(delta: float) -> void:
	if charge_left > 0.0:
		charge_left = maxf(charge_left - delta, 0.0)
		if charge_left <= 0.0:
			clear_charge()
	if not is_burning() or not is_instance_valid(actor):
		return
	var step: float = minf(delta, burn_left)
	burn_left -= step
	_burn_acc += step
	while _burn_acc >= burn_tick - 0.0001:
		_burn_acc -= burn_tick
		_tick_burn(burn_dps * burn_tick)
		if not actor.is_alive():
			break
	if burn_left <= 0.0 or not actor.is_alive():
		extinguish()


func _tick_burn(amount: float) -> void:
	# Добивание: оба неуязвимы, горение тоже не жжёт.
	if actor.is_finisher_immune():
		return
	var final_damage: float = amount * actor.damage_multiplier(DamageInfo.DamageType.MAGIC)
	if is_instance_valid(actor.health_component):
		var att: Node3D = burn_attacker if is_instance_valid(burn_attacker) else null
		actor.health_component.take_damage(final_damage, att)
	if is_instance_valid(actor.posture_component):
		actor.posture_component.add(PostureComponent.BURN_TICK_BREAK, burn_attacker if is_instance_valid(burn_attacker) else null)
	burn_ticked.emit(final_damage)


func reset() -> void:
	clear_charge()
	extinguish()
