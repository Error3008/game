class_name TechniqueData
extends Resource
## Описание приёма школы. Данные, не логика: исполняет TechniqueComponent.
## Приёмы общие для игрока и врагов (универсальный арсенал).

enum Kind {
	ATTACK_VARIANT, ## вариант базовой атаки: исполняет MeleeAttackComponent с другим WeaponData
	COMBO,          ## серия ударов
	BLOCK_ACTION,   ## действие из блока (Отбив)
	PARRY_FOLLOWUP, ## ответ после удачного парирования (Контрудар)
	FEINT,          ## отменяемый замах
	BUFF,           ## усиление следующих ударов
}

## Стабильный английский id (`crush`, `flurry`, `repel`, ...). Код ссылается только на него.
@export var id: StringName = &""
## Рабочее русское название; меняется без правки кода.
@export var display_name: String = ""
## id школы (`onslaught`, `stance`, `tricks`).
@export var school: StringName = &""
@export var kind: Kind = Kind.ATTACK_VARIANT
## Как вызывается: TRIGGER_SLOT — клавиши 1–4, остальные — контекстно (PlayerController).
const TRIGGER_SLOT: StringName = &"slot"
const TRIGGER_HEAVY_HOLD: StringName = &"heavy_hold"   # удержание атаки (Напролом)
const TRIGGER_LIGHT_CHAIN: StringName = &"light_chain" # лёгкая в буфере (Серия)
const TRIGGER_BLOCK_FEINT: StringName = &"block_feint" # блок в замахе тяжёлой (Финт)
const TRIGGER_AFTER_PARRY: StringName = &"after_parry" # атака после парирования (Контрудар)
const TRIGGER_BLOCK_KICK: StringName = &"block_kick"   # пинок в блоке (Отбив)
@export var trigger: StringName = TRIGGER_SLOT
## Удары приёма. Для ATTACK_VARIANT берётся удар по номеру шага (цепочка: шаг растёт от тапа к тапу); стамину за него списывает сам удар (WeaponData.stamina_cost).
@export var attacks: Array[WeaponData] = []
## Для цепочки (несколько attacks): сколько секунд после удара можно нажать следующий.
@export var chain_window: float = 0.35
## Стамина приёма. Для ATTACK_VARIANT не используется (цена в WeaponData).
@export var stamina_cost: float = 0.0
@export var focus_cost: float = 0.0
## Откат в секундах, отсчитывается от старта приёма.
@export var cooldown: float = 0.0
## Длительность приёма без собственного удара (BLOCK_ACTION, BUFF и др.), пока нет анимаций.
@export var duration: float = 0.5
## Метка телеграфа для FX и ИИ (этап 2).
@export var telegraph: StringName = &""

@export_group("Pushback")
## BLOCK_ACTION (Отбив) и PARRY_FOLLOWUP (Контрудар): клип действия; момент эффекта (толчок/удар) от старта, с; дальность, м; нокбэк; оглушение цели, с (только Отбив).
@export var action_anim_name: StringName = &""
@export var effect_time: float = 0.17
@export var reach: float = 1.8
@export var knockback: float = 3.0
@export var stagger_duration: float = 0.5

@export_group("Buff")
## BUFF (Заряд клинка): заряд на buff_hits ударов или buff_duration секунд (что раньше); +damage_bonus к урону;
## горение цели burn_dps в секунду на burn_duration (на заблокированном ударе — burn_duration_blocked), тик burn_tick.
## Момент выдачи заряда — effect_time, клип — action_anim_name.
@export var buff_hits: int = 3
@export var buff_duration: float = 8.0
@export var damage_bonus: float = 0.25
@export var burn_dps: float = 4.0
@export var burn_duration: float = 4.0
@export var burn_duration_blocked: float = 2.0
@export var burn_tick: float = 0.5

@export_group("Feint")
## FEINT: в feint_time (время оружия, меньше windup_time) замах замирает в верхней точке.
## Атака срабатывает не раньше feint_hold_min реальных секунд паузы (враг успевает промахнуться парированием),
## без выбора за feint_hold_max пауза кончается блефом. Блок срабатывает сразу.
@export var feint_time: float = 0.3
@export var feint_hold_min: float = 0.35
@export var feint_hold_max: float = 0.5
## Живость паузы: амплитуда покачивания клипа (масштаб времени). Качает всё тело, включая ноги,
## поэтому выключено (0) до своих клипов финта (ROADMAP 8.1).
@export var feint_hold_tremor: float = 0.0
## Блеф: замах откатывается назад (клип играет в обратную сторону) с этой скоростью, затем гаснет.
@export var feint_rewind_speed: float = 3.0
## Атака из финта: тот же замах продолжается ускоренным ударом с этим профилем (урон/цена как у лёгкой),
## скорость удара ×feint_strike_speed. Клип не сменяется, поэтому стыка нет.
@export var feint_strike: WeaponData = null
@export var feint_strike_speed: float = 2.0
## Пауза защищена от лёгких (4.7, 2026-12-13): лёгкий удар (лёгкая, Серия, удар Финта) по замаху,
## застывшему в паузе, ранит, но не прерывает его — как броня Напролома. Тяжёлые и пинок прерывают.
@export var feint_hold_light_armor: bool = false

@export_group("Riposte")
## PARRY_FOLLOWUP (Контрудар): сколько секунд после удачного парирования приём доступен.
@export var followup_window: float = 1.0
## Не раньше стольких секунд после парирования (доигрывает удар клипа парирования); нажатие раньше запоминается.
@export var followup_delay: float = 0.2
@export var damage: float = 30.0
## > 0: урон = тяжёлая владельца × damage_scale вместо damage (решение 2026-12-10, ROADMAP 4.6).
@export var damage_scale: float = 0.0
## Взмах клинка (след меча) от старта приёма, с.
@export var swing_start: float = 0.167
@export var swing_end: float = 0.35
## Множитель вклада в шкалу слома: Контрудар = break_damage тяжёлой владельца × это число (1.5 → 30).
@export var break_multiplier: float = 1.0
