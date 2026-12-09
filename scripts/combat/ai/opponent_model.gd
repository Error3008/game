class_name OpponentModel
extends RefCounted
## Модель противника для ИИ (этап 4.3, «читаемый ИИ»): короткая память привычек цели в текущем бою.
## Слушает `action_started` цели и копит счётчики привычек с экспоненциальным затуханием (~10 с).
## Удержание блока тоже копится (блок — состояние, а не нажатие). ИИ читает историю, а не текущую кнопку.

enum Habit { BLOCK, DODGE_BACK, DODGE_SIDE, PARRY, LIGHT, HEAVY }
const HABIT_COUNT: int = 6

const DECAY_TIME: float = 10.0        ## постоянная затухания, с: событие 10 с назад весит ~0.37
const BLOCK_HOLD_RATE: float = 1.0    ## удержание обычного блока = столько событий «блок» в секунду
## Сглаживание доли: пока событий мало, тенденции малы (одно действие ещё не привычка).
const PRIOR: float = 2.0

var actor: CombatCharacter3D = null
var counts: PackedFloat32Array


func _init() -> void:
	counts.resize(HABIT_COUNT)


## Следить за новой целью (старая отписывается, память сбрасывается). null — никого.
func watch(new_actor: CombatCharacter3D) -> void:
	if new_actor == actor:
		return
	if is_instance_valid(actor) and actor.action_started.is_connected(_on_action_started):
		actor.action_started.disconnect(_on_action_started)
	actor = new_actor
	reset()
	if is_instance_valid(actor):
		actor.action_started.connect(_on_action_started)


func reset() -> void:
	counts.fill(0.0)


## Затухание и учёт удержания блока; звать каждый физический тик.
func tick(delta: float) -> void:
	var k: float = exp(-delta / DECAY_TIME)
	for i in HABIT_COUNT:
		counts[i] *= k
	if is_instance_valid(actor) and is_instance_valid(actor.defense_component) \
			and actor.defense_component.block_state == DefenseComponent.BlockState.PASSIVE_BLOCK:
		counts[Habit.BLOCK] += delta * BLOCK_HOLD_RATE


func note(habit: Habit, amount: float = 1.0) -> void:
	counts[habit] += amount


func total() -> float:
	var t: float = 0.0
	for c: float in counts:
		t += c
	return t


## Доля привычки среди всех действий цели 0–1 (со сглаживанием PRIOR).
func tendency(habit: Habit) -> float:
	return counts[habit] / (total() + PRIOR)


func _on_action_started(action: StringName, data: Variant) -> void:
	match action:
		&"block":
			note(Habit.BLOCK)
		&"parry":
			note(Habit.PARRY)
		&"attack_light":
			note(Habit.LIGHT)
		&"attack_heavy":
			note(Habit.HEAVY)
		&"technique":
			# Приёмы — тоже удары: многоударные (Серия) — привычка лёгких, одиночные варианты
			# тяжёлой (Напролом, Выпад) и Финт — тяжёлых. Отбив/Контрудар/Заряд — не замахи, не считаем.
			var td := data as TechniqueData
			if td == null:
				return
			if td.attacks.size() > 1:
				note(Habit.LIGHT)
			elif td.kind == TechniqueData.Kind.ATTACK_VARIANT or td.kind == TechniqueData.Kind.FEINT:
				note(Habit.HEAVY)
		&"dash":
			match data:
				DashComponent.DashDirection.BACKWARD:
					note(Habit.DODGE_BACK)
				DashComponent.DashDirection.LEFT, DashComponent.DashDirection.RIGHT:
					note(Habit.DODGE_SIDE)


## Строка для отладки (оверлей bot_duel, подпись над врагом).
func describe() -> String:
	return "blk %.2f back %.2f side %.2f par %.2f L %.2f H %.2f" % [
		tendency(Habit.BLOCK), tendency(Habit.DODGE_BACK), tendency(Habit.DODGE_SIDE),
		tendency(Habit.PARRY), tendency(Habit.LIGHT), tendency(Habit.HEAVY)]
