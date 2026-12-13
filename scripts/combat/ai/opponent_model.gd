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
## Парирования против своих тяжёлых замахов (для Финта): сколько замахов цель видела и сколько из них
## пыталась спарировать. Затухают так же. Доля не глушится блоком, в отличие от tendency(PARRY).
var heavy_faced: float = 0.0
var heavy_parried: float = 0.0
var _own_swing_open: bool = false     ## идёт свой парируемый тяжёлый замах, парирование ещё не засчитано
## Финты цели среди её замахов, похожих на тяжёлый (обычная тяжёлая и Финт). Затухают так же.
var heavy_looking: float = 0.0
var feints: float = 0.0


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
	heavy_faced = 0.0
	heavy_parried = 0.0
	_own_swing_open = false
	heavy_looking = 0.0
	feints = 0.0


## Свой парируемый тяжёлый замах начался (звать один раз на замах).
func note_own_heavy() -> void:
	heavy_faced += 1.0
	_own_swing_open = true


## Свой замах кончился: парирование после него уже не к нему.
func close_own_swing() -> void:
	_own_swing_open = false


## Доля своих тяжёлых замахов, которые цель пыталась спарировать, 0–1 (со сглаживанием PRIOR).
func parry_vs_heavy() -> float:
	return heavy_parried / (heavy_faced + PRIOR)


## Доля Финтов среди замахов цели, похожих на тяжёлый, 0–1 (со сглаживанием PRIOR: 1 Финт → 0.33, 2 из 3 → 0.4).
func feint_rate() -> float:
	return feints / (heavy_looking + PRIOR)


## Затухание и учёт удержания блока; звать каждый физический тик.
func tick(delta: float) -> void:
	var k: float = exp(-delta / DECAY_TIME)
	for i in HABIT_COUNT:
		counts[i] *= k
	heavy_faced *= k
	heavy_parried *= k
	heavy_looking *= k
	feints *= k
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
			if _own_swing_open:
				heavy_parried += 1.0
				_own_swing_open = false
		&"attack_light":
			note(Habit.LIGHT)
		&"attack_heavy":
			note(Habit.HEAVY)
			heavy_looking += 1.0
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
				if td.kind == TechniqueData.Kind.FEINT:
					heavy_looking += 1.0
					feints += 1.0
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
