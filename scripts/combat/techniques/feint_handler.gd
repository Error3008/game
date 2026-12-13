class_name FeintHandler
extends TechniqueHandler
## Финт (FEINT): замах тяжёлой (обычная атака через MeleeAttackComponent, поэтому враг видит замах),
## который в feint_time замирает в верхней точке (пауза-ожидание, враг успевает «купиться» на замах):
## атака -> после feint_hold_min замах продолжается ускоренным ударом (feint_strike), блок -> сразу
## поднять защиту, ничего до feint_hold_max -> блеф. Атаку можно нажать заранее: она ждёт feint_hold_min.
## Отмена без резкого обрыва клипа: блеф откатывает замах назад (клип в обратную сторону, его
## начальная поза = стойка), блок плавно гасит клип (fadeout), удар просто ускоряет клип.

const CHOICE_ATTACK: StringName = &"attack"
const CHOICE_BLOCK: StringName = &"block"
## Частота дрожи замаха во время паузы, Гц.
const HOLD_TREMOR_HZ: float = 7.0

var _started: bool = false
## Выбор сделан, замах отменён.
var _decided: bool = false
var _done: bool = false
var _choice: StringName = &""
## Блеф: сколько секунд ещё откатывается клип замаха.
var _rewind_left: float = 0.0
## Замах заморожен в верхней точке (ждёт выбора).
var _holding: bool = false
var _hold_time: float = 0.0  ## время оружия в момент заморозки
var _hold_since: float = 0.0  ## реальные секунды паузы
var _saved_scale: float = 1.0


func begin(a: CombatCharacter3D, d: TechniqueData) -> bool:
	if d.attacks.is_empty() or d.attacks[0] == null or not is_instance_valid(a.attack_component):
		return false
	super.begin(a, d)
	_decided = false
	_done = false
	_choice = &""
	_rewind_left = 0.0
	_holding = false
	_hold_since = 0.0
	_started = a.attack_component.start_attack(false, d.attacks[0])
	return _started


## Запоминает выбор игрока (или ИИ). false — выбор уже сделан.
func decide(choice: StringName) -> bool:
	if _decided or (choice != CHOICE_ATTACK and choice != CHOICE_BLOCK):
		return false
	_choice = choice
	return true


## Ждёт ли финт выбора (замах ещё идёт).
func awaiting_choice() -> bool:
	return not _decided


## Сколько реальных секунд замах уже висит в верхней точке; −1 — ещё не завис (или выбор сделан).
func hold_time() -> float:
	return _hold_since if _holding and not _decided else -1.0


## Пауза держит этот удар (feint_hold_light_armor): замах завис, выбор не сделан, удар лёгкий —
## обычная лёгкая (source light) или приём на основе лёгкой владельца (Серия, удар Финта).
func armors_against(info: DamageInfo) -> bool:
	if not (data != null and data.feint_hold_light_armor and _holding and not _decided):
		return false
	if info.source == &"light":
		return true
	var attacker := info.attacker as CombatCharacter3D
	var profile: WeaponData = attacker.get_current_attack_profile() if is_instance_valid(attacker) else null
	return profile != null and profile.damage_base == WeaponData.DamageBase.OWNER_LIGHT


## Идёт откат замаха после блефа.
func is_rewinding() -> bool:
	return _decided and not _done and _rewind_left > 0.0


func process(delta: float) -> void:
	elapsed += delta
	if _done:
		return
	if _decided and followup == &"" and _choice == CHOICE_ATTACK:
		# Ускоренный удар идёт как обычная атака; приём кончается вместе с ней.
		_done = not is_instance_valid(actor) or not actor.is_attacking
		return
	if _decided:
		_rewind_left -= delta
		if _rewind_left <= 0.0:
			# Клип вернулся к стойке: заморозить и плавно погасить.
			actor.set_action_time_scale(0.0)
			actor.fade_out_action()
			_done = true
		return
	if not is_instance_valid(actor) or not actor.is_attacking:
		_decided = true
		_done = true
		return
	var atk: MeleeAttackComponent = actor.attack_component
	if not _holding:
		if atk.attack_time_elapsed < data.feint_time:
			return
		_holding = true
		_hold_time = atk.attack_time_elapsed
		_hold_since = 0.0
		_saved_scale = atk.attack_speed_scale
		atk.attack_speed_scale = 0.0
		actor.set_action_time_scale(0.0)
		return
	_hold_since += delta
	if _choice == CHOICE_BLOCK or (_choice == CHOICE_ATTACK and _hold_since >= data.feint_hold_min) \
			or _hold_since >= data.feint_hold_max:
		_cancel_swing(_choice, _hold_time)
		return
	# Дрожь натянутого замаха: клип качается вокруг позы, в среднем стоит на месте.
	actor.set_action_time_scale(data.feint_hold_tremor * sin(TAU * HOLD_TREMOR_HZ * _hold_since))


func _cancel_swing(choice: StringName, t: float) -> void:
	_decided = true
	if choice == CHOICE_ATTACK and _accelerate():
		return
	if choice == CHOICE_ATTACK:
		choice = &""  # нет профиля или стамины: блеф
		_choice = &""
	followup = choice
	actor.attack_component.cancel_attack()
	match choice:
		CHOICE_BLOCK:
			actor.set_action_time_scale(0.0)
			actor.fade_out_action()
			_done = true
		_:
			# Блеф: позиция клипа = время оружия (клип играет со скоростью удара).
			var speed: float = maxf(data.feint_rewind_speed, 0.1)
			_rewind_left = t / speed
			actor.set_action_time_scale(-speed)


## Продолжает замах ускоренным ударом: профиль feint_strike, скорость ×feint_strike_speed. false — нельзя.
func _accelerate() -> bool:
	var strike: WeaponData = data.feint_strike
	if strike == null:
		return false
	var stam: StaminaComponent = actor.stamina_component
	if strike.stamina_cost > 0.0:
		if not (is_instance_valid(stam) and stam.can_afford(strike.stamina_cost)):
			return false
		stam.consume(strike.stamina_cost)
	var atk: MeleeAttackComponent = actor.attack_component
	atk.weapon_data = strike
	atk.attack_speed_scale = _saved_scale * maxf(data.feint_strike_speed, 0.1)
	actor.set_action_time_scale(atk.attack_speed_scale)
	return true


func is_finished() -> bool:
	return _done


func cancel() -> void:
	if (not _decided or _choice == CHOICE_ATTACK) and _started and is_instance_valid(actor) and actor.is_attacking:
		actor.attack_component.cancel_attack()
	if is_rewinding() and is_instance_valid(actor):
		actor.set_action_time_scale(1.0)
	_decided = true
	_done = true


## Во время отката блефа актор стоит (цена блефа); замах идёт как обычная атака.
func owns_actor() -> bool:
	return is_rewinding()
