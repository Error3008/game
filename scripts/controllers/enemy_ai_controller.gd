class_name EnemyAIController
extends Node

enum State {
	IDLE,
	CHASE,
	COMBAT,
	ATTACK_APPROACH
}

## Тип угрозы в замахе цели (4.1): от него зависит идеальный ответ.
## NORMAL — неизвестный удар (без оружия/профиля): реакция по старым шансам без броска профессионализма.
enum Threat { NORMAL, UNBLOCKABLE, HYPER_ARMOR, SERIES, HEAVY, LIGHT, UNPARRYABLE }

## Реакция на замах выбрана: угроза, идеальный ли ответ (бросок профессионализма) и действие
## (pending_defense_action: 0 = ничего, 1 = уклон, 2 = блок, 3 = парирование, 4 = уклон вбок).
## Для тестов и отладочного оверлея.
signal defense_reaction(threat: int, ideal: bool, action: int)
## Начат удар-наказание по цели, оглушённой своим парированием.
signal punish_started
## Выбран приём школы (4.2): ideal — по правилам ситуации (профессионализм), иначе ошибка (случайный доступный).
signal technique_chosen(id: StringName, ideal: bool)
## Ветеран оборвал цепочку приёма (цель подняла свежий блок).
signal chain_stopped(id: StringName)
## Погоня за дэшем цели: удар в откат её дэша (4.3). id — приём или &"" для обычной лёгкой.
signal dash_punish_started(id: StringName)
## Объяснение решения одной строкой (запись боя, FightRecorder). Шлётся, только если explain = true:
## логику не меняет, кубики бросаются так же.
signal decision(text: String)
## Цель пинает в блок ИИ: read — профи прочитал и уходит (иначе стоит в блоке). Для тестов.
signal kick_read(read: bool)
## Цель начала подготовку (питьё, Заряд клинка): kind — &"heal" или id приёма; plan — &"strike" (успевает,
## идёт бить), &"close" (не успевает — подходит), &"rush" (ошибка: рвётся, не прикинув время), &"none" (не заметил).
signal prep_read(kind: StringName, plan: StringName)
var explain: bool = false

const THREAT_NAMES: Array[String] = ["обычный удар", "НЕБЛОКИРУЕМЫЙ", "Напролом (не прервать)", "Серия", "тяжёлая", "лёгкая", "не спарировать"]
const ACTION_NAMES: Array[String] = ["ничего", "уклон", "блок", "парирование", "уклон вбок", "уклон назад",
	"сбить лёгкой", "размен Напроломом", "шаг назад"]
const STATE_NAMES: Array[String] = ["покой", "погоня", "бой", "подход к удару"]
var _logged_state: State = State.IDLE

# --- Targeting ---
## Группы, в которые должен входить вошедший в DetectionArea узел, чтобы стать целью.
## Обычный враг видит игрока и ботов-союзников; бот-союзник (Enemy.Team.ALLY) видит только "enemy".
@export var target_groups: Array[StringName] = [&"player", &"ally"]

# --- Personality ---
## Кэш множителей личности по ключам AIParams (сбрасывается при смене personality).
var _mult_cache: Dictionary = {}

@export_group("Personality")
## Характер масштабирует базовые параметры ниже (какие именно — см. AIParams). null = параметры как есть.
@export var personality: AIPersonality = null:
	set(value):
		personality = value
		_mult_cache.clear()

# --- Dummy / Training ---
@export_group("Dummy / Training")
@export var is_dummy: bool = false
@export var dummy_can_attack: bool = false
@export var dummy_always_block: bool = false

# --- Combat & Attacks ---
@export_group("Combat & Attacks")
@export var attack_range: float = 3.5
@export var strike_effective_reach: float = 1.85
@export var attack_approach_speed: float = 3.0
@export var attack_approach_timeout: float = 2.5
@export var attack_cooldown_min: float = 2.5
@export var attack_cooldown_max: float = 4.5
## Лёгкая атака: база шанса выбрать её вместо тяжёлой (личность масштабирует), её дальность удара.
## При нехватке стамины на тяжёлую ИИ бьёт лёгкой вместо медленной «изнурённой» атаки.
@export var can_light_attack: bool = true
@export_range(0.0, 1.0, 0.05) var light_attack_chance: float = 0.30
@export var light_strike_reach: float = 1.3

# --- Healing ---
@export_group("Healing")
@export var can_heal_self: bool = true
## Доля HP, ниже которой ИИ хочет выпить флягу (личность масштабирует).
@export_range(0.0, 0.9, 0.05) var heal_hp_threshold: float = 0.35
## Минимальная дистанция до цели для питья, м (личность масштабирует). Ближе — ИИ отступает.
@export var heal_safe_distance: float = 5.0
## Сколько секунд отступать ради питья, прежде чем сдаться и драться дальше.
@export var heal_retreat_timeout: float = 2.5
## Пауза после сдачи, прежде чем снова пытаться отступить и выпить.
@export var heal_retry_delay: float = 5.0

# --- Skill ---
@export_group("Skill")
## Профессионализм (умение, не характер): шанс выбрать идеальный ответ на угрозу (4.1),
## скорость реакции и точность окна парирования. 0 — новобранец, 1 — ветеран.
@export_range(0.0, 1.0, 0.05) var professionalism: float = 0.75

# --- Combat Dodge / Reactions ---
@export_group("Style")
## Доля парирования в ответе «парирование или уклон» (тяжёлый удар, Напролом). Стиль, не умение.
@export_range(0.0, 1.0, 0.05) var parry_over_dodge: float = 0.5
## Доля уклонов назад (остальные — влево/вправо поровну).
@export_range(0.0, 1.0, 0.05) var dodge_back_bias: float = 0.6
## Шанс начать атаку первым. Иначе после перезарядки ждёт окна у цели (восстановление удара/пинка, оглушение, питьё).
@export_range(0.0, 1.0, 0.05) var initiative: float = 1.0
## Сколько секунд ждать окна, прежде чем всё-таки ударить (чтобы два терпеливых не стояли вечно).
@export var initiative_patience: float = 3.0
## Шанс взять приём школы вместо обычного действия, когда приём уместен (4.2). Без школы не используется.
@export_range(0.0, 1.0, 0.05) var technique_chance: float = 0.5
## Тяга к рискованным приёмам: Напролом в упор, Финт, Заряд клинка рядом с целью. Стиль, не умение.
@export_range(0.0, 1.0, 0.05) var risk_taking: float = 0.5
## Осторожность при своей шкале слома >70%: шанс = умение × это (этап 5.3; черты масштабируют).
@export_range(0.0, 2.0, 0.05) var posture_caution: float = 1.0

@export_group("Combat Dodge / Reactions")
@export var can_dodge: bool = true
@export var dodge_chance: float = 0.50
@export var dodge_trigger_distance: float = 3.5
@export var reaction_time_min: float = 0.10
@export var reaction_time_max: float = 0.22
@export var dodge_cooldown_min: float = 0.5
@export var dodge_cooldown_max: float = 1.0

# --- Combat Defense / Block & Parry ---
@export_group("Combat Defense / Block & Parry")
@export var can_block: bool = true
@export var block_chance: float = 0.50
@export var parry_chance: float = 0.25
@export var tactical_block_chance: float = 0.35
@export var block_duration_min: float = 0.6
@export var block_duration_max: float = 1.3

# --- Combat Kick ---
@export_group("Combat Kick")
@export var can_kick: bool = true
@export var kick_chance_on_blocking_player: float = 0.70
@export var kick_cooldown_min: float = 2.0
@export var kick_cooldown_max: float = 4.0
@export var kick_trigger_dist: float = 2.2

# --- Distances ---
@export_group("Distances")
@export var combat_engage_dist: float = 4.0
@export var combat_disengage_dist: float = 6.0
@export var ideal_combat_dist_min: float = 2.0
@export var ideal_combat_dist_max: float = 3.2
@export var lose_player_dist: float = 16.0

## Доля окна парирования, которая приходится ДО момента удара (остаток — после).
const PARRY_LEAD_FRACTION: float = 0.5
## Множитель времени реакции у новобранца (профессионализм 0) и ветерана (1), между ними — линейно.
const REACTION_MULT_NOVICE: float = 1.3
const REACTION_MULT_EXPERT: float = 0.8
## Разброс (±с) начала окна парирования у новобранца и ветерана.
const PARRY_JITTER_NOVICE: float = 0.08
const PARRY_JITTER_EXPERT: float = 0.02
## Уклон: за сколько до контакта начинать дэш (удар приходит в середину неуязвимости 0.04–0.32 с).
const DODGE_LEAD: float = 0.18
## Ошибка времени уклона (±с) у новичка и ветерана: поздно больше чем на ~0.14 с — удар до неуязвимости.
const DODGE_JITTER_NOVICE: float = 0.3
const DODGE_JITTER_EXPERT: float = 0.03
## Сколько ещё держать блок после последнего удара Серии (с).
const SERIES_GUARD_TAIL: float = 0.3
## Серия в блоке: стамины меньше, чем на столько ударов в блок, — пора уходить (иначе слом защиты).
const SERIES_LOW_STAMINA_HITS: float = 2.0
## Запас к досягаемости удара цели (м): не достанет, только если дальше досягаемости на столько (разброс замера, шаги).
const REACH_MARGIN: float = 0.15
## Надбавка к kick_reach в проверке попадания пинка (KickComponent._check_kick_hit).
const KICK_HIT_EXTRA: float = 0.35
## Пауза перед наказанием после парирования (с): осознать успех и снять блок.
const PUNISH_DELAY_MIN: float = 0.08
const PUNISH_DELAY_MAX: float = 0.15
## Сколько после парирования ещё пытаться наказать: оглушение от своего парирования (стат defense.parry_stagger:
## база 0.5 с, у Стойки 0.8 с) минус этот запас — к концу оглушения удар уже не начинать.
const PUNISH_STUN_MARGIN: float = 0.1
## Окно ответа после блока (с), не дольше отката цели.
const PUNISH_WINDOW: float = 0.7

## Край глубокой воды (7.5): слой его полос; упёрся (почти не движется EDGE_STUCK_S) — встаёт лицом к цели и ждёт,
## пока направление на неё не сменится. Обхода воды нет.
const EDGE_LAYER: int = preload("res://scripts/world/deep_water_edge.gd").LAYER
const EDGE_STUCK_S: float = 0.5
const EDGE_STUCK_SPEED: float = 0.25    ## м/с
const EDGE_TURN_DOT: float = 0.94       ## ~20°: цель сместилась настолько — пробует идти снова
const EDGE_MOVED_M: float = 0.7         ## самого сдвинуло от места упора — тоже
var _edge_time: float = 0.0
var _edge_dir: Vector3 = Vector3.ZERO   ## куда упёрся (ноль — не упёрся)
var _edge_pos: Vector3 = Vector3.ZERO

var actor: CombatCharacter3D = null
var current_state: State = State.IDLE
var target: Node3D = null

# Timers
var combat_action_timer: float = 0.0
var attack_cooldown_timer: float = 0.0
var dodge_cooldown_timer: float = 0.0
var kick_cooldown_timer: float = 0.0
var block_hold_timer: float = 0.0
var approach_time_elapsed: float = 0.0
## Выбор типа ближайшей атаки: бросается один раз за цикл перезарядки (чтобы дальность не «мигала» по кадрам).
var _planned_light: bool = false
## Приём школы на ближайшую атаку (&"" — обычный удар) и бросали ли уже кубик в этом цикле.
var _planned_technique: StringName = &""
var _technique_rolled: bool = false
## Цепочка (Серия), которую ИИ ведёт: пока окно открыто, жмёт следующий удар.
var _chain_technique: StringName = &""
var _planned_ideal: bool = false       ## выбранный приём совпал с лучшим (без ошибки оценки)
var _chain_misread: float = 0.0        ## ошибка оценки на эту цепочку (когда обрывать Серию)
## Ошибка оценки вариантов продолжения Финта (attack/block/bluff), бросается при старте Финта.
var _feint_misread: Dictionary = {}
var _feint_bluff: bool = false         ## решил блефовать: больше ничего не жмёт
var _feint_trade_seen: bool = false    ## уже записал в лог «принимает лёгкую в паузу» (одна запись на Финт)
var technique_chooser: AITechniqueChooser = AITechniqueChooser.new()
## Действие из блока (Отбив): решение одно на эпизод блока. 0 — не решено, 1 — ждём момента
## (с ошибкой оценки _block_misread), 3 — не будет (или уже было).
var _block_action_plan: int = 0
var _block_misread: float = 0.0
var _was_blocking: bool = false
## Терпеливый: в этом цикле не начинает первым, а ждёт окна у цели (не дольше _patience_left).
var _wait_for_opening: bool = false
var _patience_left: float = 0.0
var _heal_retreat_elapsed: float = 0.0
var _heal_retry_timer: float = 0.0
var _heal_retreat_start_dist: float = 0.0
## Пинок по блоку цели: до следующего броска кубика (с). 0 — бросит при первой возможности.
var _kick_reroll_left: float = 0.0
const KICK_REROLL: float = 1.0
## Отступление для питья: через сколько секунд проверить, что цель не идёт следом, и на сколько должна вырасти дистанция.
const HEAL_GLUED_CHECK: float = 1.0
const HEAL_GLUED_GAIN: float = 0.8
## Пить в откат цели — только с этой дистанции (вплотную откат короче питья).
const HEAL_WINDOW_DIST: float = 2.5

# Pending reaction
var is_dodge_pending: bool = false
var pending_dodge_timer: float = 0.0
var is_defense_pending: bool = false
var pending_defense_timer: float = 0.0
var pending_defense_action: int = 0 # 1 = dodge, 2 = block, 3 = parry, 4 = side dodge
var _has_reacted_to_attack: bool = false
## Угроза и идеальность ответа на текущий замах цели.
var _current_threat: Threat = Threat.NORMAL
var _ideal_this_swing: bool = false
## Держим блок, пока цель продолжает Серию (идеальный ответ на серию).
var _series_guard: bool = false
## Какой удар Серии (шаг 1 или 2, считая с 0) парировать по ритму; −1 — не пытается в этой цепочке.
var _series_parry_step: int = -1
## Пинок цели: решение по текущему пинку принято / ИИ уходит от него (блок опущен, не поднимает до конца пинка).
var _kick_seen: bool = false
var _kick_evading: bool = false
## Решил, что текущий замах цели не достанет: стоит на месте до конца активной фазы, не защищаясь.
var _watching_whiff: bool = false
## Отходит шагом от неблокируемого удара (рывка нет): до конца его активной фазы.
var _unblockable_backstep: bool = false
## Рискнул блоком против возможного Финта: держит блок до конца замаха цели (удар Финта приходит после паузы).
var _feint_guard: bool = false
## Пауза Финта этого замаха уже замечена (решение «бить лёгкой или нет» — одно на паузу).
var _feint_pause_seen: bool = false
## Наказание после своего парирования: пауза до удара и остаток окна (≤0 — нет наказания).
var _punish_delay: float = 0.0
var _punish_left: float = 0.0
## Текущее наказание — ответ после принятого в блок удара (а не после парирования).
var _counter_after_block: bool = false
## Ответ после блока — только если цели осталось отката не меньше этого (с): наш лёгкий удар успеет.
const BLOCK_COUNTER_MIN_RECOVERY: float = 0.6
var current_orbit_movement: Vector2 = Vector2.ZERO

# --- Модель противника (4.3, «читаемый ИИ») ---
## Привычки цели в текущем бою. Насколько ИИ их замечает — от профессионализма (_read).
var opponent: OpponentModel = OpponentModel.new()
var _target_was_dashing: bool = false
var _target_was_winded: bool = false
var _dash_punish_delay: float = 0.0
var _dash_punish_left: float = 0.0
## С начала дэша цели: дэш 0.42 + откат 0.55 — после этого цель снова может уклониться.
const DASH_PUNISH_WINDOW: float = 1.0
const DASH_PUNISH_GAIN: float = 2.0     ## шанс погони = прочитанная тяга к дэшам × это
const DASH_PUNISH_SPEED: float = 5.0    ## м/с, как бег
const DASH_PUNISH_MIN_TIME: float = 0.3 ## с: меньше этого остаётся от окна после своего удара — не гонится
const DODGER_LIGHT_BIAS: float = 0.6    ## против любителя дэшей доля лёгких тянется к 1 на это × чтение
const PARRIER_LIGHT_BIAS: float = 0.6   ## против любителя парирований — так же (ROADMAP 4.6 шаг 6, решение 2026-12-10)
const DODGER_CLOSE_IN: float = 0.25     ## против дэшей назад полоса дистанции короче на это × чтение

# --- Удар в подготовку цели (питьё, Заряд клинка; 2026-12-08) ---
var _prep_kind: StringName = &""        ## что цель готовит сейчас (для фронта начала)
var _prep_elapsed: float = 0.0          ## сколько длится подготовка приёма (у питья своё время в HealComponent)
var _prep_mode: StringName = &""        ## &"strike" / &"close" / пусто
var _prep_delay: float = 0.0            ## задержка реакции перед рывком
var _prep_strike: StringName = &"light"  ## чем бить: &"light" / &"heavy" / &"lunge"
## Запас по времени: удар должен войти раньше эффекта (или конца подготовки) хотя бы на столько.
const PREP_MARGIN: float = 0.05
## Разгон до скорости бега (accel 8 до 5 м/с ≈ 0.6 с) съедает около этого времени пути.
const PREP_ACCEL_LAG: float = 0.3
## Досягаемость по стоящей цели — замеренная WeaponData.reach минус этот запас.
const PREP_REACH_SAFETY: float = 0.15
## Ответ на неблокируемый удар без рывка (ROADMAP 4.6 шаг 9, правка В).
const UNBLOCKABLE_STRIKE_MARGIN: float = 0.05 ## с: своя лёгкая должна попасть раньше контакта выпада на столько
const UNBLOCKABLE_TRADE_HP: float = 1.5       ## размен Напроломом — только если здоровья ≥ урон выпада × это
const CRUSH_ID: StringName = &"crush"
## Чтение Финтов (правка Г): шанс рискнуть блоком на тяжёлый замах = доля Финтов × умение × GAIN, не выше CAP.
const FEINT_READ_GAIN: float = 1.5
const FEINT_READ_CAP: float = 0.8

# --- Слом и добивание (этап 5.3, решения владельца 2026-12-13) ---
const POSTURE_ENTER: float = 0.7        ## доля шкалы слома: выше — своя осторожность / давление на цель
const POSTURE_EXIT: float = 0.4         ## доля шкалы: не выше — выход из режима (гистерезис)
var _posture_cautious: bool = false     ## своя шкала высока: не парирует, только лёгкая и только в окно, держит дистанцию
var _caution_rolled: bool = false       ## бросок на этот подъём шкалы уже был
var _pressing: bool = false             ## шкала цели высока: бьёт без ожидания окна, тяжёлой / Напроломом
var _press_rolled: bool = false
var _finish_mode: bool = false          ## бежит добивать сломленную цель
var _finish_delay: float = 0.0          ## задержка реакции перед рывком к цели
var _target_was_broken: bool = false


func _ready() -> void:
	actor = get_parent() as CombatCharacter3D
	if not is_instance_valid(actor):
		push_error("[EnemyAIController] Parent node must be a CombatCharacter3D!")
		return

	attack_cooldown_timer = randf_range(1.5, 3.5)
	_plan_next_attack()
	_setup_detection_area()
	actor.hit_received.connect(_on_actor_hit_received)


func _why(text: String) -> void:
	if explain:
		decision.emit(text)


## Имя приёма для записи боя.
func _tech_name(id: StringName) -> String:
	if id == &"":
		return "обычный удар"
	var tc: TechniqueComponent = actor.technique_component if is_instance_valid(actor) else null
	var data: TechniqueData = tc.equipped.get(id) if is_instance_valid(tc) else null
	return data.display_name if data != null and data.display_name != "" else String(id)


## Срез ситуации словами (что ИИ видит у цели) для записи боя.
func _situation_text(s: AITechniqueChooser.Situation) -> String:
	var parts: PackedStringArray = ["дист %.1f" % s.dist]
	if s.target_blocking:
		parts.append("цель в блоке")
	if s.target_parrying:
		parts.append("цель парирует")
	if s.target_windup:
		parts.append("цель замахивается")
	elif s.target_attacking:
		parts.append("цель бьёт")
	if s.target_open:
		parts.append("цель открыта")
	if s.target_staggered:
		parts.append("цель оглушена")
	if s.target_dashing:
		parts.append("цель в дэше")
	if s.target_in_series:
		parts.append("цель ведёт Серию")
	parts.append("ст цели %d%%" % roundi(s.target_stamina * 100.0))
	parts.append("своя ст %.0f" % s.own_stamina)
	if s.self_blocking:
		parts.append("сам в блоке")
	if s.target_cornered > 0.0:
		parts.append("цели некуда уйти")
	if s.foe_blocks > 0.05 or s.foe_dodges_back > 0.05 or s.foe_parries > 0.05:
		parts.append("читает: блок %.2f дэш назад %.2f парир %.2f" % [s.foe_blocks, s.foe_dodges_back, s.foe_parries])
	if s.foe_parries_heavy > 0.05:
		parts.append("парирует тяжёлые %.2f" % s.foe_parries_heavy)
	return ", ".join(parts)


## Почему атака начинается сейчас (после перезарядки).
func _initiate_reason() -> String:
	if _posture_cautious:
		return "осторожность (своя шкала слома высока) — бьёт только в окно цели"
	if _pressing:
		return "давит: шкала слома цели высока — бьёт, не дожидаясь окна"
	if not _wait_for_opening:
		return "перезарядка прошла, бьёт первым"
	if _target_open():
		return "цель открылась (восстановление/оглушение/питьё) — терпеливый дождался"
	if _target_winded():
		return "цель выдохлась — терпеливый бьёт"
	return "терпение кончилось (ждал окна %.0f с)" % initiative_patience


## Базовое значение параметра с учётом личности. Базы (@export) читаются вживую, кэшируются лишь множители.
func _p(key: StringName, base: float) -> float:
	if personality == null:
		return base
	if not _mult_cache.has(key):
		_mult_cache[key] = personality.multiplier_for(key)
	return AIParams.clamp_value(key, base * (_mult_cache[key] as float))


## Случайное значение в [lo, hi], где обе границы масштабируются личностью (паузы, время реакции).
func _roll_scaled(key: StringName, lo: float, hi: float) -> float:
	return randf_range(_p(key, lo), _p(key, hi))


## Итоговый профессионализм (0–1) с учётом личности.
func _skill() -> float:
	return _p(AIParams.PROFESSIONALISM, professionalism)


## Задержка реакции на замах цели: база (с личностью) × множитель профессионализма.
func _roll_reaction_delay() -> float:
	var mult: float = lerpf(REACTION_MULT_NOVICE, REACTION_MULT_EXPERT, _skill())
	return _roll_scaled(AIParams.REACTION_TIME, reaction_time_min, reaction_time_max) * mult


## Насколько цель парирует: привычка парировать вообще или доля спарированных своих тяжёлых — что больше
## (долгий блок размывает первую, вторая видит именно ответ на тяжёлую; 2026-12-13).
func _parry_read() -> float:
	return maxf(_read(OpponentModel.Habit.PARRY), opponent.parry_vs_heavy() * _skill())


## Тяжёлая в того, кто её парирует (2026-12-13): Напролом (его не спарировать), если он есть и хватает
## стамины, иначе лёгкая (короткий замах труднее поймать). Школа цели видна: её школа парирует — шанс
## умения (решение владельца 2026-12-13: за бой всего пара тяжёлых, по привычке не научиться);
## цель без школы (игрок) — шанс прочитанного парирования. Возвращает &"crush", &"light" или &"" (тяжёлая остаётся).
## Давление (pressing): против парирующей цели — Напролом без оглядки на её рывок, иначе тяжёлая (не лёгкая).
func _heavy_vs_parrier(pressing: bool = false) -> StringName:
	var t := target as CombatCharacter3D
	var chance: float = _parry_read()
	if t != null and t.current_school != null:
		chance = _skill() if t.school_allows_parry() else 0.0
	if chance <= 0.0:
		return &""
	var roll: float = randf()
	if roll >= chance:
		return &""
	var crush: StringName = &"crush"
	var tc: TechniqueComponent = actor.technique_component
	var data: TechniqueData = tc.equipped.get(crush) if is_instance_valid(tc) else null
	# Напролом с долгим замахом цель с готовым рывком обходит (проба 2026-12-13: 4 попадания из 56) —
	# тогда лёгкая; Напролом, когда уйти ей нечем: рывок не готов или прижата.
	var escape: bool = not pressing and t != null and is_instance_valid(t.dash_component) and t.dash_component.can_dash() \
			and not _target_cornered(t)
	if data != null and not escape and tc.can_use(crush) and is_instance_valid(actor.stamina_component) \
			and actor.stamina_component.current_stamina >= AITechniqueChooser.CRUSH_STAMINA:
		return crush
	if pressing:
		return &""
	return &"light" if can_light_attack and _has_light_weapon() else &""


## Бросает кубик: лёгкая или тяжёлая атака в следующий раз.
func _plan_next_attack() -> void:
	var light_p: float = _p(AIParams.LIGHT_ATTACK_CHANCE, light_attack_chance)
	var dodges: float = _dodge_read()
	var parries: float = _parry_read()
	# Против любителя дэшей — короткий замах (под него труднее уклониться, промах дешевле);
	# против любителя парирований — тоже (длинный замах тяжёлой проще спарировать).
	# Сдвиги не складываются: берётся больший. Без новых бросков кубика.
	var shift: float = maxf(dodges * DODGER_LIGHT_BIAS, parries * PARRIER_LIGHT_BIAS)
	if shift > 0.0:
		light_p = lerpf(light_p, 1.0, shift)
	_planned_light = can_light_attack and randf() <= light_p
	# Без характера initiative = 1: кубик не бросаем, чтобы не сдвигать поток случайных чисел.
	var ini: float = _p(AIParams.INITIATIVE, initiative)
	_wait_for_opening = ini < 1.0 and randf() >= ini
	_patience_left = initiative_patience
	_planned_technique = &""
	_technique_rolled = false
	if explain:
		var why_light: String = "шанс лёгкой %.2f" % light_p
		if shift > 0.0:
			if parries * PARRIER_LIGHT_BIAS > dodges * DODGER_LIGHT_BIAS:
				why_light += " (поднят: читает парирования %.2f)" % parries
			else:
				why_light += " (поднят: читает дэши %.2f)" % dodges
		_why("план след. удара: %s (%s); %s" % [
			"лёгкая" if _planned_light else "тяжёлая", why_light,
			("ждёт окна у цели до %.0f с (инициатива %.2f)" % [initiative_patience, ini]) if _wait_for_opening
			else "начнёт сам"])


## Можно ли начинать атаку сейчас: инициативный — всегда, терпеливый — в окно цели или когда кончилось терпение.
func _ready_to_initiate(delta: float) -> bool:
	# Осторожность: только в окно цели, без инициативы и без «терпение кончилось».
	if _posture_cautious:
		return _target_open() or _target_winded()
	# Давление: бьёт по графику, окна не ждёт.
	if _pressing:
		return true
	if not _wait_for_opening or _target_open() or _target_winded():
		return true
	_patience_left -= delta
	return _patience_left <= 0.0


## С какой дистанции идти на удар: attack_range, но не ближе края своей полосы (дальний стиль иначе не бил бы).
func _approach_start_dist() -> float:
	return maxf(attack_range, _band(ideal_combat_dist_max) + 0.3)


## Край полосы дистанции: стиль (личность), против привычки дэшить назад — ближе (не даёт отдышаться).
func _band(base: float) -> float:
	return _p(AIParams.PREFERRED_DISTANCE, base) * (1.0 - DODGER_CLOSE_IN * _read(OpponentModel.Habit.DODGE_BACK))


## Цель открыта: восстановление удара/пинка, оглушение или питьё.
func _target_open() -> bool:
	var t := target as CombatCharacter3D
	if t == null:
		return false
	if t.is_staggered or t.is_healing:
		return true
	if t.is_attacking and is_instance_valid(t.attack_component) and t.attack_component.is_in_recovery():
		return true
	return t.is_kicking and is_instance_valid(t.kick_component) and t.kick_component.is_in_recovery()


## Запускает паузу до следующей атаки и планирует её тип.
func _start_attack_cooldown() -> void:
	attack_cooldown_timer = _roll_scaled(AIParams.ATTACK_COOLDOWN, attack_cooldown_min, attack_cooldown_max)
	_why("перезарядка атаки %.1f с" % attack_cooldown_timer)
	_plan_next_attack()


## Лёгкая ли будет ближайшая атака: по плану или вынужденно, если на тяжёлую не хватает стамины.
func _use_light_attack() -> bool:
	if not can_light_attack or not _has_light_weapon():
		return false
	if _posture_cautious:
		return true
	if _planned_light and not _pressing:
		return true
	var atk: MeleeAttackComponent = actor.attack_component
	if actor.stamina_component and is_instance_valid(atk) and is_instance_valid(atk.heavy_weapon_data):
		return not actor.stamina_component.can_afford(atk.heavy_weapon_data.stamina_cost)
	return false


## Цель свободна (ничего не делает, не в блоке), хватает стамины на лёгкую и достаёт ею —
## значит, перебьёт замах нашей тяжёлой своей лёгкой. Цель в откате своего удара, который кончится
## раньше контакта нашей тяжёлой, тоже свободна: успеет спарировать или ударить (2026-12-13).
func _target_can_outspeed(dist: float) -> bool:
	var t := target as CombatCharacter3D
	if t == null:
		return false
	if t.is_attacking and not _target_free_before_heavy(dist):
		return false
	if t.is_staggered or t.is_healing or t.is_dashing or t.is_kicking or t.is_blocking():
		return false
	var atk: MeleeAttackComponent = t.attack_component
	if not is_instance_valid(atk) or not is_instance_valid(atk.light_weapon_data):
		return false
	if is_instance_valid(t.stamina_component) and not t.stamina_component.can_afford(atk.light_weapon_data.stamina_cost):
		return false
	return dist <= atk.light_weapon_data.reach + REACH_MARGIN


## Удар цели в откате и кончится раньше, чем наша тяжёлая с дистанции dist коснётся её.
func _target_free_before_heavy(dist: float) -> bool:
	var t := target as CombatCharacter3D
	var tatk: MeleeAttackComponent = t.attack_component if t != null else null
	if not is_instance_valid(tatk) or not tatk.is_in_recovery() or not is_instance_valid(tatk.weapon_data):
		return false
	var atk: MeleeAttackComponent = actor.attack_component
	if not is_instance_valid(atk) or not is_instance_valid(atk.heavy_weapon_data):
		return false
	var target_left: float = maxf(0.0, (tatk.weapon_data.total_duration - tatk.attack_time_elapsed) / maxf(tatk.attack_speed_scale, 0.1))
	var own_contact: float = _impact_weapon_time_at(atk.heavy_weapon_data, dist) / maxf(actor.stat(StatKeys.ATTACK_SPEED), 0.1)
	return target_left < own_contact


func _has_light_weapon() -> bool:
	return is_instance_valid(actor.attack_component) and is_instance_valid(actor.attack_component.light_weapon_data)


func _planned_strike_reach() -> float:
	_roll_technique(_flat_dist_to_target())
	if _planned_technique != &"":
		return technique_chooser.reach_of(_planned_technique, strike_effective_reach)
	return light_strike_reach if _use_light_attack() else strike_effective_reach


func _execute_planned_attack(reason: String = "") -> bool:
	var dist: float = _flat_dist_to_target()
	# Атака из блока стала бы парированием (cmd_attack в блоке = cmd_parry): сначала опустить блок.
	if actor.is_blocking():
		actor.cmd_block_release()
		block_hold_timer = 0.0
		if actor.is_blocking():
			return false # окно парирования / штраф — блок сейчас не опустить
	if _planned_technique != &"":
		var id := _planned_technique
		_planned_technique = &""
		if actor.cmd_technique(id):
			_why("АТАКА приёмом %s, дист %.1f — %s" % [_tech_name(id), dist, reason])
			var data: TechniqueData = actor.technique_component.equipped.get(id)
			_chain_technique = id if data != null and data.attacks.size() > 1 else &""
			_chain_misread = AITechniqueChooser.misread(_skill())
			if data != null and data.kind == TechniqueData.Kind.FEINT:
				_feint_bluff = false
				_feint_trade_seen = false
				_feint_misread = {}
				for c: StringName in FEINT_CHOICES:
					_feint_misread[c] = AITechniqueChooser.misread(_skill())
			return true
		# Приём стал недоступен (откат, запал) — обычный удар.
		_why("приём %s не начался (откат/запал/стамина) → обычный удар" % _tech_name(id))
	var light: bool = _use_light_attack()
	var outspeed: bool = false
	var vs_parrier: bool = false
	if not light:
		match _heavy_vs_parrier(_pressing):
			&"crush":
				if actor.cmd_technique(&"crush"):
					_why("АТАКА приёмом %s вместо тяжёлой (цель парирует тяжёлые), дист %.1f — %s" % [
						_tech_name(&"crush"), dist, reason])
					_chain_technique = &""
					return true
			&"light":
				light = true
				vs_parrier = true
	if not light and not _pressing and can_light_attack and _has_light_weapon() and _target_can_outspeed(dist):
		# Тяжёлая в упор против свободной цели — её лёгкая быстрее и сбивает замах (2026-12-09).
		var trade_roll: float = randf()
		if trade_roll < _skill():
			light = true
			outspeed = true
			_why("тяжёлую не начал: цель свободна на %.1f м и перебьёт лёгкой — бьёт лёгкой (бросок %.2f < умение %.2f)" % [
				dist, trade_roll, _skill()])
		else:
			_why("тяжёлая в свободную цель на %.1f м — не заметил, что лёгкая её перебьёт (бросок %.2f ≥ умение %.2f)" % [
				dist, trade_roll, _skill()])
	if explain:
		var kind: String = "тяжёлая (давит: ломает шкалу цели)" if _pressing else "тяжёлая"
		if light:
			if _posture_cautious:
				kind = "лёгкая (осторожность: своя шкала слома высока)"
			elif _planned_light:
				kind = "лёгкая"
			elif outspeed:
				kind = "лёгкая (вместо тяжёлой: цель перебила бы)"
			elif vs_parrier:
				kind = "лёгкая (вместо тяжёлой: цель парирует тяжёлые)"
			else:
				kind = "лёгкая (на тяжёлую не хватает стамины)"
		_why("АТАКА: %s, дист %.1f — %s" % [kind, dist, reason])
	if light:
		return actor.cmd_attack_light()
	return actor.cmd_attack()


func _flat_dist_to_target() -> float:
	if not is_instance_valid(target):
		return INF
	var d := target.global_position - actor.global_position
	d.y = 0.0
	return d.length()


# --- Приёмы школы (4.2) ---

## Приёмы, которые ИИ может начать сам как атаку (действия из блока и после парирования — отдельно).
func _technique_candidates() -> Array[TechniqueData]:
	var out: Array[TechniqueData] = []
	var tc: TechniqueComponent = actor.technique_component
	if not is_instance_valid(tc):
		return out
	for data: TechniqueData in tc.equipped.values():
		if data.kind == TechniqueData.Kind.BLOCK_ACTION or data.kind == TechniqueData.Kind.PARRY_FOLLOWUP:
			continue
		if tc.can_use(data.id):
			out.append(data)
	return out


## Срез ситуации для правил выбора приёма.
func _situation(dist: float) -> AITechniqueChooser.Situation:
	var s := AITechniqueChooser.Situation.new()
	s.dist = dist
	s.risk_taking = _p(AIParams.RISK_TAKING, risk_taking)
	if is_instance_valid(actor.stamina_component):
		s.own_stamina = actor.stamina_component.current_stamina
	if actor.max_health > 0.0:
		s.own_hp = actor.current_health / actor.max_health
	var t := target as CombatCharacter3D
	if t != null:
		s.target_blocking = t.is_blocking()
		s.target_attacking = t.is_attacking
		s.target_staggered = t.is_staggered
		s.target_open = _target_open()
		if is_instance_valid(t.stamina_component) and t.stamina_component.max_stamina > 0.0:
			s.target_stamina = t.stamina_component.current_stamina / t.stamina_component.max_stamina
		s.target_in_series = _target_in_series()
		var atk: MeleeAttackComponent = t.attack_component
		s.target_windup = t.is_attacking and is_instance_valid(atk) and is_instance_valid(atk.weapon_data) \
				and atk.attack_time_elapsed < atk.weapon_data.windup_time
		var profile: WeaponData = t.get_current_attack_profile()
		s.target_unstoppable = t.has_hyper_armor() or (profile != null and profile.unblockable)
	s.self_blocking = is_instance_valid(actor.defense_component) and actor.defense_component.is_passive_blocking()
	if t != null and is_instance_valid(t.defense_component):
		var bs: int = t.defense_component.block_state
		s.target_parrying = bs == DefenseComponent.BlockState.ACTIVE_PARRY or bs == DefenseComponent.BlockState.PARRY_PENALTY
	if t != null:
		s.target_dashing = t.is_dashing
	if is_instance_valid(actor.status_component):
		s.own_charged = actor.status_component.has_charge()
	var tc: TechniqueComponent = actor.technique_component
	s.after_parry = is_instance_valid(tc) and tc.followup_open()
	s.foe_blocks = _read(OpponentModel.Habit.BLOCK)
	s.foe_dodges_back = _read(OpponentModel.Habit.DODGE_BACK)
	s.foe_parries = _read(OpponentModel.Habit.PARRY)
	s.foe_parries_heavy = opponent.parry_vs_heavy() * _skill()
	if t != null:
		var cornered: bool = _target_cornered(t)
		s.target_cornered = _skill() if cornered else 0.0
		s.target_escape_ready = 0.0 if cornered else _skill()
	return s


## Цель не успеет уйти рывком от удара, начатого сейчас: рывок на откате дольше LUNGE_ESCAPE_WINDOW, нет стамины
## на рывок, оглушена, пьёт, сама в рывке, в замахе/ударе своего удара или пинка (рывок только из восстановления).
const LUNGE_ESCAPE_WINDOW: float = 0.3
func _target_cornered(t: CombatCharacter3D) -> bool:
	if t.is_staggered or t.is_healing or t.is_dashing:
		return true
	if t.is_attacking and is_instance_valid(t.attack_component) and not t.attack_component.is_in_recovery():
		return true
	if t.is_kicking and is_instance_valid(t.kick_component) and not t.kick_component.is_in_recovery():
		return true
	var dash: DashComponent = t.dash_component
	if not is_instance_valid(dash) or not t.wading.dash_allowed():
		return true
	if dash.dash_cooldown_timer > LUNGE_ESCAPE_WINDOW:
		return true
	if is_instance_valid(t.stamina_component) and not t.stamina_component.can_afford(t.stat(StatKeys.DASH_STAMINA_COST)):
		return true
	return false


## Ответ после своего парирования (Контрудар), если он есть и уместен; иначе null.
func _parry_followup() -> TechniqueData:
	var tc: TechniqueComponent = actor.technique_component
	if not is_instance_valid(tc) or not tc.followup_open():
		return null
	var data: TechniqueData = tc.find_by_trigger(TechniqueData.TRIGGER_AFTER_PARRY)
	if data == null or technique_chooser.utility(data, _situation(_flat_dist_to_target())) <= 0.0:
		return null
	return data


## Действие из блока (Отбив). Решение одно на эпизод блока: с шансом technique_chance (стиль) — будет;
## ветеран (профессионализм) ждёт уместного момента по правилу, новичок жмёт сразу (ошибка). true — начато.
func _process_block_action() -> bool:
	var blocking: bool = actor.is_blocking()
	if blocking and not _was_blocking:
		_block_action_plan = 0
	_was_blocking = blocking
	if not blocking or is_dummy or not is_instance_valid(target):
		return false
	var tc: TechniqueComponent = actor.technique_component
	if not is_instance_valid(tc):
		return false
	var data: TechniqueData = null
	for d: TechniqueData in tc.equipped.values():
		if d.kind == TechniqueData.Kind.BLOCK_ACTION:
			data = d
			break
	if data == null or not tc.can_use(data.id):
		return false
	if _block_action_plan == 0:
		var chance: float = _p(AIParams.TECHNIQUE_CHANCE, technique_chance)
		var roll: float = randf()
		if roll >= chance:
			_block_action_plan = 3
			_why("в блоке: %s в этом блоке не будет (бросок %.2f ≥ шанс приёма %.2f)" % [_tech_name(data.id), roll, chance])
		else:
			_block_action_plan = 1
			_block_misread = AITechniqueChooser.misread(_skill())
			_why("в блоке: готов к %s, ждёт момента (бросок %.2f < шанс %.2f, ошибка оценки %+.2f)" % [
				_tech_name(data.id), roll, chance, _block_misread])
	if _block_action_plan == 3:
		return false
	var s := _situation(_flat_dist_to_target())
	if s.dist > data.reach:
		return false
	var u: float = technique_chooser.utility(data, s)
	if u + _block_misread <= AITechniqueChooser.ACT_THRESHOLD:
		return false
	if actor.cmd_technique(data.id):
		_why("%s из блока: оценка %.2f %+.2f ошибка > порог %.2f (%s) [%s]" % [
			_tech_name(data.id), u, _block_misread, AITechniqueChooser.ACT_THRESHOLD,
			"уместно" if u > AITechniqueChooser.ACT_THRESHOLD else "ОШИБКА оценки", _situation_text(s)])
		technique_chosen.emit(data.id, u > AITechniqueChooser.ACT_THRESHOLD)
		_block_action_plan = 3
		return true
	return false


## Один раз за цикл атаки решает, будет ли вместо обычного удара приём школы.
## С шансом technique_chance (стиль) берётся за приём; какой — по правилам с ошибкой оценки, которая
## растёт с падением профессионализма (ветеран — лучший, средний путает близкие, новичок ошибается чаще).
## Без школы кубик не бросается (поток случайных чисел старых тестов не меняется).
func _roll_technique(dist: float) -> void:
	# Осторожность (только лёгкая) и давление (тяжёлая/Напролом) приёмов не берут; бросок — после выхода из режима.
	if _posture_cautious or _pressing:
		_planned_technique = &""
		return
	if _technique_rolled:
		return
	_technique_rolled = true
	_planned_technique = &""
	_planned_ideal = false
	var candidates := _technique_candidates()
	if candidates.is_empty():
		return
	var chance: float = _p(AIParams.TECHNIQUE_CHANCE, technique_chance)
	var roll: float = randf()
	if roll >= chance:
		_why("приём школы в этот раз не берёт (бросок %.2f ≥ шанс %.2f) → обычный удар" % [roll, chance])
		return
	var s := _situation(dist)
	_planned_technique = technique_chooser.pick(candidates, s, _skill())
	var best_id: StringName = technique_chooser.best(candidates, s)
	_planned_ideal = _planned_technique == best_id
	if explain:
		var opts: PackedStringArray = []
		for row: Array in technique_chooser.last_scores:
			opts.append("%s %.2f%+.2f" % [_tech_name(row[0]), row[1], row[2]])
		_why("выбор приёма [%s]: %s → %s%s" % [
			_situation_text(s), ", ".join(opts), _tech_name(_planned_technique),
			"" if _planned_ideal else " (ОШИБКА оценки: лучшим было %s)" % _tech_name(best_id)])
	if _planned_technique != &"":
		technique_chosen.emit(_planned_technique, _planned_ideal)


## Цепочка приёма (Серия): пока окно открыто, жмёт следующий удар. true — кадр занят.
## Обрывает цепочку, если цель подняла свежий блок (дальше — парирование или Отбив). Ошибка оценки
## (_chain_misread, одна на цепочку): новичок может добить в блок или бросить Серию без повода.
func _process_chain() -> bool:
	if _chain_technique == &"":
		return false
	var tc: TechniqueComponent = actor.technique_component
	if not is_instance_valid(tc):
		_chain_technique = &""
		return false
	# Удар уже кончился, а приём ещё не закрыт (окно цепочки откроется в следующем тике актора) — ждём.
	if tc.current() != null and tc.current().id == _chain_technique:
		return true
	if not tc.chain_pending():
		_chain_technique = &""
		return false
	var cs := _situation(_flat_dist_to_target())
	var stop: float = AITechniqueChooser.chain_stop_score(cs)
	if stop + _chain_misread > AITechniqueChooser.ACT_THRESHOLD:
		_why("обрывает %s: оценка обрыва %.2f %+.2f ошибка (%s) [%s]" % [
			_tech_name(_chain_technique), stop, _chain_misread,
			"свежий блок цели" if stop > 0.0 else "ОШИБКА: без повода", _situation_text(cs)])
		chain_stopped.emit(_chain_technique)
		_chain_technique = &""
		return false
	if actor.cmd_technique(_chain_technique):
		return true
	_chain_technique = &""
	return false


const FEINT_BLUFF: StringName = &"bluff"
const FEINT_CHOICES: Array[StringName] = [FeintHandler.CHOICE_ATTACK, FeintHandler.CHOICE_BLOCK, FEINT_BLUFF]


## Продолжение своего Финта (идёт и пока актор занят замахом). Оценка вариантов по цели:
## бьёт в того, кто купился (парирует, уходит дэшем) или открыт; от встречного удара закрывается блоком;
## в спокойный блок — блеф (откат, стамина цела). К оценке — ошибка, брошенная при старте Финта:
## новичок может ударить вслепую до реакции цели, закрыться без повода или блефовать в открытую цель.
func _process_feint() -> void:
	var tc: TechniqueComponent = actor.technique_component
	if not is_instance_valid(tc) or not tc.feint_active() or _feint_bluff:
		return
	var scores := _feint_scores(tc)
	var choice: StringName = &""
	var top: float = AITechniqueChooser.ACT_THRESHOLD
	for c: StringName in FEINT_CHOICES:
		var v: float = scores.get(c, 0.0) + float(_feint_misread.get(c, 0.0))
		if v > top:
			top = v
			choice = c
	if choice != &"" and explain:
		var opts: PackedStringArray = []
		for c: StringName in FEINT_CHOICES:
			opts.append("%s %.2f%+.2f" % [c, scores.get(c, 0.0), float(_feint_misread.get(c, 0.0))])
		var right: bool = float(scores.get(choice, 0.0)) > 0.0
		_why("Финт → %s: %s%s [%s]" % [choice, ", ".join(opts), "" if right else " (ОШИБКА оценки)",
			_situation_text(_situation(_flat_dist_to_target()))])
	if choice == FEINT_BLUFF:
		_feint_bluff = true  # молчим — пауза кончится блефом
	elif choice != &"":
		tc.feint_input(choice)


## Уместность вариантов Финта сейчас (без ошибки): 1 — правильный, остальные 0; пусто — ждём реакции цели.
func _feint_scores(tc: TechniqueComponent) -> Dictionary:
	if not (target is CombatCharacter3D):
		return {}
	var s := _situation(_flat_dist_to_target())
	var data: TechniqueData = tc.current()
	if s.target_attacking and not s.target_open:
		# Пауза держит лёгкие (2026-12-13): лёгкую цели, что придёт в паузу, принять и ответить ударом.
		match _feint_trade(tc, data):
			FEINT_TRADE_WAIT:
				if not _feint_trade_seen:
					_feint_trade_seen = true
					_why("Финт: цель бьёт лёгкой в паузу — размен, ждёт её удара (контакт через %.2f с)" % _time_to_impact())
				return {}
			FEINT_TRADE_STRIKE:
				return {FeintHandler.CHOICE_ATTACK: 1.0}
		return {FeintHandler.CHOICE_BLOCK: 1.0}
	if s.target_parrying or s.target_dashing:
		return {FeintHandler.CHOICE_ATTACK: 1.0}
	var hold: float = tc.feint_hold_time()
	if data == null or hold < 0.0 or hold < data.feint_hold_min:
		return {}
	return {FEINT_BLUFF: 1.0} if s.target_blocking else {FeintHandler.CHOICE_ATTACK: 1.0}


const FEINT_TRADE_NONE: int = 0
const FEINT_TRADE_WAIT: int = 1    ## лёгкая цели придёт в паузу: стоять, не выбирать
const FEINT_TRADE_STRIKE: int = 2  ## лёгкая цели уже прошла контакт: бить
## Запас по времени, чтобы контакт лёгкой цели точно пришёлся в паузу, а не до/после неё, с.
const FEINT_TRADE_MARGIN: float = 0.05


## Размен в паузе Финта: пауза держит лёгкие (feint_hold_light_armor), цель бьёт лёгкой.
## Лёгкая уже попала/прошла → бить (цель в доборе/откате); контакт придёт внутри паузы → ждать его;
## иначе (до паузы или после её конца) → NONE, закрываться блоком.
func _feint_trade(tc: TechniqueComponent, data: TechniqueData) -> int:
	var t := target as CombatCharacter3D
	if data == null or not data.feint_hold_light_armor or t == null or not _light_swing(t):
		return FEINT_TRADE_NONE
	# Бить только когда лёгкая уже попала или прошла: выбор снимает броню паузы.
	if _target_swing_spent():
		return FEINT_TRADE_STRIKE
	var impact: float = _time_to_impact()
	var hold: float = tc.feint_hold_time()
	if hold >= 0.0:
		# Уже в паузе: контакт должен успеть до её конца.
		return FEINT_TRADE_WAIT if impact <= data.feint_hold_max - hold - FEINT_TRADE_MARGIN else FEINT_TRADE_NONE
	# Замах ещё идёт: контакт должен прийти уже в паузе, не раньше.
	var own: MeleeAttackComponent = actor.attack_component
	var start: float = maxf(0.0, (data.feint_time - own.attack_time_elapsed) / maxf(own.attack_speed_scale, 0.1))
	if impact >= start + FEINT_TRADE_MARGIN and impact <= start + data.feint_hold_max - FEINT_TRADE_MARGIN:
		return FEINT_TRADE_WAIT
	return FEINT_TRADE_NONE


## Цель бьёт лёгким ударом: обычная лёгкая или приём на основе лёгкой (Серия, удар Финта).
func _light_swing(t: CombatCharacter3D) -> bool:
	var atk: MeleeAttackComponent = t.attack_component
	var profile: WeaponData = t.get_current_attack_profile()
	if not is_instance_valid(atk) or profile == null or not is_instance_valid(atk.weapon_data):
		return false
	return profile == atk.light_weapon_data or profile.damage_base == WeaponData.DamageBase.OWNER_LIGHT


## Хочет ли ИИ сейчас лечиться: HP ниже порога, есть заряд, нет паузы после неудачного отступления.
func _wants_heal() -> bool:
	if is_dummy or not can_heal_self:
		return false
	if _heal_retry_timer > 0.0 and _heal_window(_flat_dist_to_target()) == "":
		return false
	var hc: HealComponent = actor.heal_component
	if not is_instance_valid(hc) or not hc.can_heal():
		return false
	if actor.max_health <= 0.0:
		return false
	return actor.current_health / actor.max_health < _p(AIParams.HEAL_HP_THRESHOLD, heal_hp_threshold)


## Окно для питья рядом с целью: она оглушена (любая дистанция) или в откате удара/пинка/питья на ≥ HEAL_WINDOW_DIST.
## Пустая строка — окна нет.
func _heal_window(dist: float) -> String:
	var t := target as CombatCharacter3D
	if t == null:
		return ""
	if t.is_staggered:
		return "цель оглушена — пьёт, пока она не может ответить"
	if dist >= HEAL_WINDOW_DIST and _target_open():
		return "цель в откате на %.1f м — успеет глотнуть" % dist
	return ""


## Лечение: питьё на безопасной дистанции, иначе отступление. true = кадр занят лечением.
func _process_heal(dist: float, delta: float) -> bool:
	if not _wants_heal():
		_heal_retreat_elapsed = 0.0
		return false
	# Блок-реакция на удар цели важнее отступления: не опускать его, пока держится.
	if actor.is_blocking() and (block_hold_timer > 0.0 or _series_guard):
		return true
	if actor.is_blocking():
		actor.cmd_block_release()
	var safe: float = _p(AIParams.HEAL_SAFE_DISTANCE, heal_safe_distance)
	var hp_text: String = "HP %d%% < порог %d%%" % [roundi(actor.current_health / actor.max_health * 100.0),
		roundi(_p(AIParams.HEAL_HP_THRESHOLD, heal_hp_threshold) * 100.0)]
	var window: String = _heal_window(dist)
	if dist >= safe or window != "":
		_heal_retreat_elapsed = 0.0
		var drank: bool = actor.cmd_heal()
		if drank:
			_why("пьёт флягу: %s, %s" % [hp_text, window if window != "" else "цель на %.1f м ≥ %.1f" % [dist, safe]])
		return drank
	if _heal_retreat_elapsed == 0.0:
		_heal_retreat_start_dist = dist
		_why("хочет пить (%s), цель близко %.1f < %.1f м — отступает (до %.1f с)" % [hp_text, dist, safe, heal_retreat_timeout])
	_heal_retreat_elapsed += delta
	# Цель идёт следом (за секунду дистанция почти не выросла) — оторваться не выйдет, ждать нечего.
	var glued: bool = _heal_retreat_elapsed > HEAL_GLUED_CHECK and dist < _heal_retreat_start_dist + HEAL_GLUED_GAIN * actor.wading.speed_factor()
	if _heal_retreat_elapsed > heal_retreat_timeout or glued:
		# Оторваться не вышло: деремся дальше, повторим попытку позже (или выпьем в окно цели).
		_why("оторваться для питья не вышло (%s) — дерётся, снова попробует через %.0f с или в окно цели" % [
			"цель идёт следом: %.1f → %.1f м" % [_heal_retreat_start_dist, dist] if glued else "%.1f с" % heal_retreat_timeout,
			heal_retry_delay])
		_heal_retreat_elapsed = 0.0
		_heal_retry_timer = heal_retry_delay
		return false
	actor.cmd_combat_move(0.0, -1.0)
	return true


func _setup_detection_area() -> void:
	var area := actor.get_node_or_null("DetectionArea") as Area3D
	if is_instance_valid(area):
		if not area.body_entered.is_connected(_on_detection_area_body_entered):
			area.body_entered.connect(_on_detection_area_body_entered)
		if not area.body_exited.is_connected(_on_detection_area_body_exited):
			area.body_exited.connect(_on_detection_area_body_exited)


func _physics_process(delta: float) -> void:
	if not is_instance_valid(actor) or not actor.is_alive():
		return

	_observe_target(delta)
	_process_feint()

	if actor.is_staggered or actor.is_dashing or actor.is_attacking or actor.is_kicking or actor.is_healing \
			or actor.is_using_technique or actor.is_finishing:
		if is_defense_pending or is_dodge_pending:
			_why("реакция (%s) сорвалась: сам занят — %s" % [ACTION_NAMES[pending_defense_action], _busy_text()])
		is_dodge_pending = false
		is_defense_pending = false
		_track_state()
		return

	# Цель сломлена: бежать и добить, пока не встала
	if _process_finish():
		return

	if _process_chain():
		return

	if _heal_retry_timer > 0.0:
		_heal_retry_timer -= delta

	# Перезарядка атаки тикает в любом режиме (отступление, погоня, реакции), а не только в обычном кругу.
	if attack_cooldown_timer > 0.0:
		attack_cooldown_timer -= delta

	if dodge_cooldown_timer > 0.0:
		dodge_cooldown_timer -= delta

	if kick_cooldown_timer > 0.0:
		kick_cooldown_timer -= delta

	# Наказание после своего парирования важнее остального
	if _process_punish(delta):
		return

	# Погоня за дэшем цели: удар в её откат
	if _process_dash_punish():
		return

	# Цель пьёт или заряжает клинок: удар в подготовку (или подойти, если не успеть)
	if _process_prep_punish():
		return

	# Серия: держим блок, пока цель продолжает цепочку
	# (пока блок ещё ждёт задержки реакции, флаг не сбрасываем)
	if _series_guard and not is_defense_pending:
		if actor.is_blocking() and is_instance_valid(target) and (_target_in_series() or target.is_attacking):
			block_hold_timer = maxf(block_hold_timer, SERIES_GUARD_TAIL)
		else:
			_series_guard = false

	# Рискнул блоком против Финта: держим блок, пока цель в замахе (пауза Финта, удар после неё).
	if _feint_guard and not is_defense_pending:
		if actor.is_blocking() and is_instance_valid(target) and target.is_attacking:
			block_hold_timer = maxf(block_hold_timer, SERIES_GUARD_TAIL)
		else:
			_feint_guard = false

	# Цель застыла в паузе Финта: с шансом умения ударить лёгкой в её замах
	if _process_feint_pause():
		return

	# Действие из блока (Отбив): против Серии, замаха, когда прижали
	if _process_block_action():
		return

	# Process block hold countdown
	if block_hold_timer > 0.0:
		block_hold_timer -= delta
		if block_hold_timer <= 0.0:
			if not (is_dummy and dummy_always_block) and actor.is_blocking():
				actor.cmd_block_release()

	# Process delayed reaction defense (dodge, block, parry)
	if is_defense_pending:
		pending_defense_timer -= delta
		if pending_defense_timer <= 0.0:
			is_defense_pending = false
			if not is_dummy and not actor.is_dashing and not actor.is_staggered and not actor.is_kicking:
				_execute_pending_defense()

	# Process delayed reaction dodge
	if is_dodge_pending:
		pending_dodge_timer -= delta
		if pending_dodge_timer <= 0.0:
			is_dodge_pending = false
			if not is_dummy and not actor.is_dashing and not actor.is_staggered and not actor.is_kicking:
				_execute_random_dodge()

	# Пинок цели в блок: профи опускает блок и уходит (пинок ломает любой блок)
	if _process_kick_reaction():
		_track_state()
		return

	# Validate target
	if is_instance_valid(target):
		if not target.is_inside_tree() or (target.has_method("is_alive") and not target.is_alive()):
			target = null
			actor.cmd_clear_target()
			current_state = State.IDLE
			_reacquire_target()

	match current_state:
		State.IDLE:
			_process_idle(delta)
		State.CHASE:
			_process_chase(delta)
		State.COMBAT:
			_process_combat(delta)
		State.ATTACK_APPROACH:
			_process_attack_approach(delta)
	_track_state()


## Запись боя: смена режима ИИ.
func _track_state() -> void:
	if current_state == _logged_state:
		return
	_why("режим: %s → %s" % [STATE_NAMES[_logged_state], STATE_NAMES[current_state]])
	_logged_state = current_state


func _busy_text() -> String:
	if actor.is_staggered:
		return "оглушён"
	if actor.is_finishing:
		return "добивает"
	if actor.is_dashing:
		return "в дэше"
	if actor.is_using_technique:
		return "исполняет приём"
	if actor.is_attacking:
		return "в своей атаке"
	if actor.is_kicking:
		return "пинает"
	if actor.is_healing:
		return "пьёт"
	return "?"


func _process_idle(_delta: float) -> void:
	actor.cmd_clear_target()


func _process_chase(_delta: float) -> void:
	if not is_instance_valid(target):
		current_state = State.IDLE
		return

	var to_target := (target.global_position - actor.global_position)
	to_target.y = 0.0
	var dist := to_target.length()

	if dist > lose_player_dist:
		target = null
		actor.cmd_clear_target()
		current_state = State.IDLE
		return

	if dist <= _p(AIParams.ENGAGE_DIST, combat_engage_dist) or is_dummy:
		current_state = State.COMBAT
		combat_action_timer = 0.0
		actor.cmd_set_target(target)
		return

	# Reaction check during chase
	if _check_dodge_reaction(dist):
		return

	var dir := to_target.normalized()
	if _held_by_deep_water(dir, _delta):
		actor.cmd_move(Vector3.ZERO, false)
		actor.cmd_face_point(target.global_position, _delta)
		return
	actor.cmd_move(dir, true)


## Идти к цели (dir) не даёт край глубокой воды: true — стоять. Скользить вдоль края не мешает.
func _held_by_deep_water(dir: Vector3, delta: float) -> bool:
	if _edge_dir != Vector3.ZERO:
		if dir.dot(_edge_dir) > EDGE_TURN_DOT and actor.global_position.distance_to(_edge_pos) < EDGE_MOVED_M:
			return true
		_edge_dir = Vector3.ZERO
		_edge_time = 0.0
	var v: Vector3 = actor.get_real_velocity()
	if Vector2(v.x, v.z).length() > EDGE_STUCK_SPEED or not _touches_deep_edge():
		_edge_time = 0.0
		return false
	_edge_time += delta
	if _edge_time < EDGE_STUCK_S:
		return false
	_edge_dir = dir
	_edge_pos = actor.global_position
	_why("глубокая вода между ним и целью — стоит у края и ждёт")
	return true


func _touches_deep_edge() -> bool:
	for i: int in actor.get_slide_collision_count():
		var c := actor.get_slide_collision(i)
		for k: int in c.get_collision_count():
			var body := c.get_collider(k) as CollisionObject3D
			if body != null and (body.collision_layer & EDGE_LAYER) != 0:
				return true
	return false


func _process_combat(delta: float) -> void:
	if not is_instance_valid(target):
		current_state = State.IDLE
		return

	actor.cmd_set_target(target)

	var to_target := (target.global_position - actor.global_position)
	to_target.y = 0.0
	var dist := to_target.length()

	# Disengage check
	if not is_dummy and dist > combat_disengage_dist:
		current_state = State.CHASE
		return

	if is_dummy and dummy_always_block:
		if not actor.is_blocking() and not actor.is_staggered and not actor.is_dashing:
			actor.cmd_block_start()
		return

	# Counter-kick against turtling player holding block.
	# Кубик — один раз на эпизод блока цели (и снова каждые KICK_REROLL с, если она так и стоит), а не каждый кадр.
	var is_player_blocking: bool = false
	if target.has_method("is_blocking"):
		is_player_blocking = target.is_blocking()
	elif "defense_component" in target and is_instance_valid(target.defense_component):
		is_player_blocking = target.defense_component.is_blocking()
	if not is_player_blocking:
		_kick_reroll_left = 0.0
	elif _kick_reroll_left > 0.0:
		_kick_reroll_left -= delta
	if not is_dummy and can_kick and actor.school_allows_kick() and kick_cooldown_timer <= 0.0 and dist <= kick_trigger_dist \
			and is_player_blocking and _kick_reroll_left <= 0.0 and not actor.is_attacking and not actor.is_kicking:
		_kick_reroll_left = KICK_REROLL
		var kick_roll: float = randf()
		var kick_p: float = _p(AIParams.KICK_CHANCE, kick_chance_on_blocking_player)
		if kick_roll > kick_p:
			_why("цель в блоке на %.1f м — пинать не стал (бросок %.2f > шанс %.2f), снова решит через %.1f с" % [
				dist, kick_roll, kick_p, KICK_REROLL])
		else:
			if actor.is_blocking():
				actor.cmd_block_release()
			var kick_cd: float = _roll_scaled(AIParams.KICK_COOLDOWN, kick_cooldown_min, kick_cooldown_max)
			_why("ПИНОК: цель в блоке на %.1f м ≤ %.1f (бросок %.2f ≤ шанс %.2f), следующий не раньше %.1f с" % [
				dist, kick_trigger_dist, kick_roll, kick_p, kick_cd])
			actor.cmd_kick()
			kick_cooldown_timer = kick_cd
			return

	# Dodge / block reaction check
	if _check_dodge_reaction(dist):
		return

	# Healing: drink a flask when low on HP (retreat first if the target is too close)
	if _process_heal(dist, delta):
		return

	# Attack decision
	if attack_cooldown_timer <= 0.0 and not _holding_attack() and (is_dummy or _ready_to_initiate(delta)):
		if is_dummy:
			if dummy_can_attack and not actor.is_attacking:
				actor.cmd_attack()
				_start_attack_cooldown()
			return
		else:
			if dist <= _planned_strike_reach():
				if not actor.is_attacking:
					_execute_planned_attack(_initiate_reason())
					_start_attack_cooldown()
					combat_action_timer = randf_range(0.8, 1.8)
				return
			elif dist <= _approach_start_dist():
				if explain: _why("идёт на удар: дист %.1f > досягаемость %.1f (%s) — %s" % [
					dist, _planned_strike_reach(), _tech_name(_planned_technique) if _planned_technique != &"" else
					("лёгкая" if _use_light_attack() else "тяжёлая"), _initiate_reason()])
				current_state = State.ATTACK_APPROACH
				approach_time_elapsed = 0.0
				return

	if is_dummy:
		actor.cmd_combat_move(0.0, 0.0)
		return

	# Tactical distance management (полоса дистанции масштабируется характером)
	var band_min: float = _band(ideal_combat_dist_min)
	var band_max: float = _band(ideal_combat_dist_max)
	if _posture_cautious:
		band_min = (band_min + band_max) * 0.5 # осторожность: держится в дальней половине полосы
	if dist < band_min:
		actor.cmd_combat_move(0.0, -1.0)
	elif dist > band_max:
		actor.cmd_combat_move(0.0, 0.0 if _held_by_deep_water(to_target.normalized(), delta) else 1.0)
	else:
		combat_action_timer -= delta
		if combat_action_timer <= 0.0:
			_pick_new_orbit_action()
		actor.cmd_combat_move(current_orbit_movement.x, current_orbit_movement.y)


func _pick_new_orbit_action() -> void:
	# Drop block if stamina gets dangerously low
	if actor.is_blocking() and not (is_dummy and dummy_always_block):
		if actor.stamina_component and actor.stamina_component.current_stamina < _block_drop_stamina_threshold():
			actor.cmd_block_release()
			_why("опускает блок: стамина %.0f < %.0f" % [actor.stamina_component.current_stamina, _block_drop_stamina_threshold()])

	var roll := randf()
	if roll < 0.4:
		current_orbit_movement = Vector2(1.0, 0.0) # Strafe right
		combat_action_timer = randf_range(1.2, 2.2)
	elif roll < 0.8:
		current_orbit_movement = Vector2(-1.0, 0.0) # Strafe left
		combat_action_timer = randf_range(1.2, 2.2)
	else:
		current_orbit_movement = Vector2.ZERO # Combat pause
		combat_action_timer = randf_range(0.6, 1.2)

	# Tactical blocking while maneuvering in combat
	if not is_dummy and can_block and randf() <= _p(AIParams.TACTICAL_BLOCK_CHANCE, tactical_block_chance) and not actor.is_blocking():
		var hold: float = randf_range(block_duration_min, block_duration_max)
		_why("тактический блок на %.1f с при манёвре (шанс %.2f)" % [hold, _p(AIParams.TACTICAL_BLOCK_CHANCE, tactical_block_chance)])
		actor.cmd_block_start()
		block_hold_timer = hold


## Ниже этого уровня стамины ИИ опускает блок. 20/35 от ЭФФЕКТИВНОЙ цены блока:
## на базовых статах = 20 (как раньше), у бронированного порог падает вместе с ценой блока.
func _block_drop_stamina_threshold() -> float:
	return actor.stat(StatKeys.BLOCK_STAMINA_COST) * (20.0 / 35.0)


func _process_attack_approach(delta: float) -> void:
	if not is_instance_valid(target):
		current_state = State.IDLE
		return

	actor.cmd_set_target(target)

	var to_target := (target.global_position - actor.global_position)
	to_target.y = 0.0
	var dist := to_target.length()

	if _check_dodge_reaction(dist):
		return

	if dist > combat_disengage_dist:
		current_state = State.CHASE
		return

	# Передумал атаковать: надо лечиться (COMBAT сам отступит и выпьет)
	if _wants_heal():
		_why("передумал бить: надо лечиться")
		current_state = State.COMBAT
		return

	approach_time_elapsed += delta

	if dist <= _planned_strike_reach() and not _holding_attack():
		_execute_planned_attack("дошёл за %.1f с" % approach_time_elapsed)
		current_state = State.COMBAT
		_start_attack_cooldown()
		combat_action_timer = randf_range(0.8, 1.8)
		return

	var held: bool = _held_by_deep_water(to_target.normalized(), delta)
	if held or approach_time_elapsed >= attack_approach_timeout:
		_why("не дотянулся за %.1f с (%s, дист %.1f) — отменил удар" % [approach_time_elapsed,
			"дальше глубокая вода" if held else "цель отходит", dist])
		current_state = State.COMBAT
		attack_cooldown_timer = randf_range(1.0, 2.0)
		_plan_next_attack()
		combat_action_timer = randf_range(0.8, 1.5)
		return

	actor.cmd_combat_move(0.0, 1.0, attack_approach_speed)


func _check_dodge_reaction(dist: float) -> bool:
	if is_dummy or actor.is_dashing or is_dodge_pending or is_defense_pending:
		return false
	if not is_instance_valid(target) or not ("is_attacking" in target):
		return false

	var target_attacking: bool = target.is_attacking
	if not target_attacking:
		_has_reacted_to_attack = false
		_ideal_this_swing = false
		_watching_whiff = false
		_unblockable_backstep = false
		_feint_guard = false
		return false

	# Отходит шагом от неблокируемого удара (рывка нет) — до конца его активной фазы.
	if _unblockable_backstep:
		if _target_swing_dangerous():
			actor.cmd_combat_move(0.0, -1.0)
			return true
		_unblockable_backstep = false

	# Серия: уже стоим в блоке до её конца — на следующие удары Серии не дёргаемся.
	# Но новая угроза (выпад, Напролом, обычный удар после Серии) — это новый замах: реагируем заново.
	if _series_guard and actor.is_blocking():
		if _target_in_series():
			if not _has_reacted_to_attack:
				_has_reacted_to_attack = true
				_series_guard_swing()
			return true
		_series_guard = false
		_has_reacted_to_attack = false
		_why("Серия кончилась, а цель бьёт снова — снимает «блок до конца Серии», реагирует заново")

	# Решил, что удар не достанет: стоит и смотрит (не шагает под клинок) до конца активной фазы.
	if _watching_whiff:
		if not _target_swing_dangerous():
			_watching_whiff = false # цель в откате — дальше обычная логика (окно для удара)
			return false
		# Перепроверка только в замахе: в активной фазе выпад уже сократил дистанцию, а досягаемость — от старта.
		if _target_in_windup() and _swing_reaches(dist):
			_watching_whiff = false
			_has_reacted_to_attack = false
			_why("замах всё-таки достаёт (дист %.1f м) — реагирует" % dist)
		else:
			actor.cmd_combat_move(0.0, 0.0)
			return true

	if _has_reacted_to_attack:
		return false

	# Target is attacking: check threat range
	if dist > dodge_trigger_distance:
		return false

	# Замах уже отработал (попал по нам или прошёл активную фазу) — например, ИИ увидел его только
	# после выхода из hit-react. Защищаться не от чего: уклон/блок были бы впустую (2026-12-09).
	if _target_swing_spent():
		_has_reacted_to_attack = true
		return false

	_has_reacted_to_attack = true
	# Удар не долетит: профи видит это (шанс — умение) и не тратит парирование/уклон впустую.
	if not _swing_reaches(dist):
		var reach_roll: float = randf()
		if reach_roll < _skill():
			_watching_whiff = true
			_why("видит замах на %.1f м: не достанет (досягаемость %.1f) — не дёргается, стоит (бросок %.2f < умение %.2f)" % [
				dist, _target_reach(), reach_roll, _skill()])
			actor.cmd_combat_move(0.0, 0.0)
			return true
		_why("замах на %.1f м не достанет (досягаемость %.1f), но не прочитал дистанцию (бросок %.2f ≥ умение %.2f)" % [
			dist, _target_reach(), reach_roll, _skill()])
	_current_threat = _classify_threat()
	var skill_roll: float = randf() if _current_threat != Threat.NORMAL else -1.0
	_ideal_this_swing = skill_roll >= 0.0 and skill_roll < _skill()
	var delay := _roll_reaction_delay()
	var action: int = _ideal_action(_current_threat, delay) if _ideal_this_swing else _habit_action()
	# Цель часто финтит: на тяжёлый замах рискнуть блоком (честная тяжёлая — без наказания и −стамина,
	# зато Финт не поймает на парировании/рывке). Шанс — доля Финтов × умение, отдельно от броска выше.
	if _current_threat == Threat.HEAVY and can_block and action != 2:
		var fchance: float = minf(FEINT_READ_CAP, opponent.feint_rate() * _skill() * FEINT_READ_GAIN)
		if fchance > 0.0:
			var froll: float = randf()
			if froll < fchance:
				_why("читает Финты %.2f — рискнул блоком против Финта вместо «%s» (бросок %.2f < шанс %.2f)" % [
					opponent.feint_rate(), ACTION_NAMES[action], froll, fchance])
				action = 2
				_feint_guard = true
	defense_reaction.emit(_current_threat, _ideal_this_swing, action)
	var dodge_off: float = 0.0
	if action == 3:
		delay = maxf(delay, _parry_start_delay())
	elif action == 1 or action == 4:
		# Уклон под удар: удар должен прийти в середину неуязвимости. Новичок уходит так же часто,
		# но ошибается по времени (рано — дэш впустую, поздно — удар приходит до неуязвимости).
		var to_impact: float = _time_to_impact()
		if to_impact >= 0.0:
			var jitter: float = lerpf(DODGE_JITTER_NOVICE, DODGE_JITTER_EXPERT, _skill())
			dodge_off = randf_range(-jitter, jitter)
			delay = maxf(delay, to_impact - DODGE_LEAD + dodge_off)
	if explain:
		var how: String
		if skill_roll < 0.0:
			how = "неизвестный удар → по привычке"
		elif _ideal_this_swing:
			how = "ИДЕАЛЬНЫЙ ответ (бросок %.2f < умение %.2f)" % [skill_roll, _skill()]
		else:
			how = "ошибся → по привычке (бросок %.2f ≥ умение %.2f; шансы уклон %.2f, блок %.2f, из них парир %.2f)" % [
				skill_roll, _skill(), _p(AIParams.DODGE_CHANCE, dodge_chance), _p(AIParams.BLOCK_CHANCE, block_chance),
				_p(AIParams.PARRY_CHANCE, parry_chance)]
		var timing: String = ""
		if (action == 1 or action == 4) and absf(dodge_off) > 0.005:
			timing = " (%s на %.2f с)" % ["раньше" if dodge_off < 0.0 else "позже", absf(dodge_off)]
		_why("видит замах: %s%s на %.1f м — %s → %s%s%s" % [THREAT_NAMES[_current_threat],
			" (клинок заряжен)" if _target_charged() else "", dist, how, ACTION_NAMES[action],
			(" через %.2f с" % delay) if action != 0 else "", timing])
	if action == 0:
		return false
	if action == 2 and _current_threat == Threat.SERIES and _ideal_this_swing:
		_series_guard = true
		_plan_series_parry(_series_step())
	pending_defense_action = action
	if delay <= 0.001:
		_execute_pending_defense()
	else:
		is_defense_pending = true
		pending_defense_timer = delay
	return true


## Что за удар летит: по флагам оружия текущего замаха и по приёму цели.
func _classify_threat() -> Threat:
	if target.has_method("get_current_attack_profile"):
		var w: WeaponData = target.get_current_attack_profile()
		if w != null and w.unblockable:
			return Threat.UNBLOCKABLE
		if w != null and w.hyper_armor:
			return Threat.HYPER_ARMOR
		if w != null and w.unparryable:
			return Threat.UNPARRYABLE
	if _target_in_series():
		return Threat.SERIES
	if "attack_component" in target and target.has_method("get_current_attack_profile"):
		var atk: MeleeAttackComponent = target.attack_component
		var profile: WeaponData = target.get_current_attack_profile()
		if is_instance_valid(atk) and profile != null:
			return Threat.LIGHT if profile == atk.light_weapon_data else Threat.HEAVY
	return Threat.NORMAL


## Цель исполняет многоударный приём (Серия) или ждёт следующего удара цепочки.
func _target_in_series() -> bool:
	if not ("technique_component" in target):
		return false
	var tc: TechniqueComponent = target.technique_component
	if not is_instance_valid(tc):
		return false
	if tc.chain_pending():
		return true
	var cur: TechniqueData = tc.current()
	return cur != null and cur.attacks.size() > 1


## Шаг текущего удара Серии у цели (0, 1, 2); −1 — не знаем.
func _series_step() -> int:
	if not ("technique_component" in target) or not is_instance_valid(target.technique_component):
		return -1
	return target.technique_component.current_step()


## Ритм Серии предсказуем: профи решает парировать один из следующих ударов (2-й или 3-й), шанс = умение.
## Новичок просто стоит в блоке до конца.
func _plan_series_parry(cur_step: int) -> void:
	_series_parry_step = -1
	if not _can_parry_now() or cur_step < 0 or cur_step >= 2:
		return
	var roll: float = randf()
	if roll >= _skill():
		_why("Серия: стоит в блоке до конца (бросок %.2f ≥ умение %.2f — ритм не ловит)" % [roll, _skill()])
		return
	_series_parry_step = randi_range(cur_step + 1, 2)
	_why("Серия: ловит ритм — спарирует удар %d/3 (бросок %.2f < умение %.2f)" % [_series_parry_step + 1, roll, _skill()])


## Цена блока одного удара цели для себя (как в DefenseComponent: броня режет её пропорционально).
func _block_cost_of(w: WeaponData) -> float:
	var cost: float = actor.stat(StatKeys.BLOCK_STAMINA_COST)
	var base_cost: float = actor.stats.block_impact_stamina_cost if actor.stats != null else 0.0
	if w != null and w.block_stamina_damage >= 0.0 and base_cost > 0.0:
		cost *= w.block_stamina_damage / base_cost
	return cost


## Новый удар Серии, а ИИ уже держит блок: не хватит стамины — уйти дэшем назад (заметить — умение),
## иначе парировать запланированный удар по ритму.
func _series_guard_swing() -> void:
	var step: int = _series_step()
	if step == 0:
		_plan_series_parry(0) # цель начала Серию заново
	elif _series_parry_step >= 0 and step > _series_parry_step:
		# Запланированный удар проскочил незамеченным (начался, пока блок ещё поднимался) — план на этот удар.
		_why("Серия: удар %d/3 проскочил мимо плана — парирует этот, %d/3" % [_series_parry_step + 1, step + 1])
		_series_parry_step = step
	# Удар не долетит: парирование ушло бы в пустоту (штраф 0.4 с), дэш — зря. Стоит в блоке, план парирования — на следующий.
	var dist: float = _flat_dist_to_target()
	if not _swing_reaches(dist):
		var reach_roll: float = randf()
		if reach_roll < _skill():
			if step >= 0 and step == _series_parry_step:
				_series_parry_step = step + 1 if step < 2 else -1
			_why("Серия: удар %d/3 на %.1f м не достанет (досягаемость %.1f) — не тратит парирование/дэш (бросок %.2f < умение %.2f)" % [
				step + 1, dist, _target_reach(), reach_roll, _skill()])
			return
	var w: WeaponData = target.get_current_attack_profile() if target.has_method("get_current_attack_profile") else null
	var cost: float = _block_cost_of(w)
	var st: float = actor.stamina_component.current_stamina if is_instance_valid(actor.stamina_component) else INF
	# Уходить, пока дэш ещё по карману: стамины меньше чем на 2 удара в блок или на дэш после ещё одного удара.
	var dash_cost: float = actor.stat(StatKeys.DASH_STAMINA_COST)
	var low: float = maxf(cost * SERIES_LOW_STAMINA_HITS, dash_cost + cost)
	if st < low:
		var roll: float = randf()
		if roll < _skill() and _can_dash_now():
			_why("Серия: стамины %.0f < %.0f (удар в блок %.0f, дэш %.0f) — заметил (бросок %.2f < умение %.2f), уходит дэшем назад" % [
				st, low, cost, dash_cost, roll, _skill()])
			var to_impact: float = _time_to_impact()
			var jitter: float = lerpf(DODGE_JITTER_NOVICE, DODGE_JITTER_EXPERT, _skill())
			var delay: float = maxf(0.0, to_impact - DODGE_LEAD + randf_range(-jitter, jitter)) if to_impact >= 0.0 else 0.0
			_schedule_defense(5, delay)
			return
		if roll < _skill() and step >= 0 and _can_parry_now():
			# Дэша нет, а блок скоро сломают: парирование бесплатно и даёт стамину — лучший ответ.
			_why("Серия: стамины %.0f < %.0f (удар в блок %.0f, дэш %.0f), дэш недоступен — парирует удар %d/3 вместо блока" % [
				st, low, cost, dash_cost, step + 1])
			_series_parry_step = step
		else:
			_why("Серия: стамины %.0f < %.0f (удар в блок %.0f, дэш %.0f) — не заметил (бросок %.2f ≥ умение %.2f), стоит в блоке" % [
				st, low, cost, dash_cost, roll, _skill()])
	if step >= 0 and step == _series_parry_step:
		# 2-й удар не поймал (не долетел, окно мимо) — Серия идёт дальше: ловит 3-й с тем же шансом умения.
		_series_parry_step = 2 if step == 1 and randf() < _skill() else -1
		# Прошлое парирование ушло в пустоту (удар не долетел) — окно откроется только после штрафа.
		var delay_p: float = maxf(_parry_start_delay(), _parry_busy_left() + 0.02)
		_why("Серия: удар %d/3 на %.1f м — парирует по ритму через %.2f с" % [step + 1, _flat_dist_to_target(), delay_p])
		_schedule_defense(3, delay_p)


## Досягаемость текущего удара цели (WeaponData.reach; INF — не знаем, считаем, что достанет).
func _target_reach() -> float:
	if not is_instance_valid(target) or not target.has_method("get_current_attack_profile"):
		return INF
	var w: WeaponData = target.get_current_attack_profile()
	return w.reach if w != null else INF


## Долетит ли текущий удар цели: дистанция минус докат цели по инерции (в замахе она тормозит с decel)
## против досягаемости удара с запасом REACH_MARGIN. Своё движение не учитывается: решив «не достанет», ИИ стоит.
func _swing_reaches(dist: float) -> bool:
	var reach: float = _target_reach()
	if reach == INF:
		return true
	var slide: float = 0.0
	if target is CharacterBody3D and "stats" in target and target.stats != null and target.stats.decel > 0.0:
		var to_me: Vector3 = actor.global_position - target.global_position
		to_me.y = 0.0
		var v: Vector3 = (target as CharacterBody3D).velocity
		v.y = 0.0
		if to_me.length() > 0.01:
			slide = maxf(0.0, v.dot(to_me.normalized())) / target.stats.decel
	return dist - slide <= reach + REACH_MARGIN


## Замах цели ещё опасен: идёт замах или активная фаза (не откат).
func _target_swing_dangerous() -> bool:
	if not is_instance_valid(target) or not ("attack_component" in target):
		return false
	var atk: MeleeAttackComponent = target.attack_component
	if not is_instance_valid(atk) or not atk.is_attacking or not is_instance_valid(atk.weapon_data):
		return false
	return atk.attack_time_elapsed < atk.weapon_data.active_end_time


## Текущий замах цели больше не опасен: уже попал по ИИ или вышел из активной фазы.
func _target_swing_spent() -> bool:
	if not is_instance_valid(target) or not ("attack_component" in target):
		return false
	var atk: MeleeAttackComponent = target.attack_component
	if not is_instance_valid(atk) or not atk.is_attacking:
		return false
	if not _target_swing_dangerous():
		return true
	# hit_targets очищается при включении хитбокса: в замахе там ещё цели прошлого удара.
	return not _target_in_windup() and is_instance_valid(atk.weapon_hitbox) \
		and actor in atk.weapon_hitbox.hit_targets


func _target_in_windup() -> bool:
	if not is_instance_valid(target) or not ("attack_component" in target):
		return false
	var atk: MeleeAttackComponent = target.attack_component
	return is_instance_valid(atk) and atk.is_attacking and is_instance_valid(atk.weapon_data) \
		and atk.attack_time_elapsed < atk.weapon_data.windup_time


## Пинок цели. Опасен только блоку: ломает любой блок (стамина 0, оглушение 1.5 с), а по открытому — лишь 10 урона.
## Профи (шанс — умение) видит замах пинка и опускает блок: дэш назад под контакт, дэша нет — шаг назад без блока.
## Новичок так и стоит в блоке. Решение одно на пинок; пока цель пинает после решения уйти — блок не поднимает.
## Возвращает true, пока ИИ уходит от пинка (остальная логика кадра пропускается).
func _process_kick_reaction() -> bool:
	if is_dummy or not is_instance_valid(target) or not ("is_kicking" in target) or not target.is_kicking:
		_kick_seen = false
		_kick_evading = false
		return false
	if _kick_evading:
		if not is_defense_pending:
			actor.cmd_combat_move(0.0, -1.0)
		return true
	if _kick_seen:
		return false
	var kc: KickComponent = target.kick_component if "kick_component" in target else null
	if not is_instance_valid(kc) or kc.kick_time_elapsed >= kc.windup_time:
		return false # нога уже летит — поздно что-то менять
	var guarding: bool = actor.is_blocking() or (is_defense_pending and (pending_defense_action == 2 or pending_defense_action == 3))
	if not guarding:
		return false # без блока пинок не страшен — не дёргается
	_kick_seen = true
	var dist: float = _flat_dist_to_target()
	# Дальность пинка: kick_reach + 0.35 (как в KickComponent._check_kick_hit) + шаг выпада в активной фазе.
	var kick_dist: float = kc.kick_reach + KICK_HIT_EXTRA + kc.lunge_speed * (kc.active_end_time - kc.windup_time)
	if dist > kick_dist + REACH_MARGIN:
		_why("пинок цели на %.1f м не достанет (дальность %.1f) — стоит в блоке" % [dist, kick_dist])
		return false
	var roll: float = randf()
	if roll >= _skill():
		_why("ПИНОК цели в блок на %.1f м — не прочитал (бросок %.2f ≥ умение %.2f), стоит в блоке" % [dist, roll, _skill()])
		kick_read.emit(false)
		return false
	_kick_evading = true
	kick_read.emit(true)
	_series_guard = false
	block_hold_timer = 0.0
	if is_defense_pending and (pending_defense_action == 2 or pending_defense_action == 3):
		is_defense_pending = false
	if actor.is_blocking():
		actor.cmd_block_release()
	if actor.is_blocking():
		_why("ПИНОК цели в блок на %.1f м — прочитал, но опустить блок не может (штраф парирования)" % dist)
		return true
	var to_contact: float = kc.windup_time - kc.kick_time_elapsed
	if _can_dash_now():
		var delay: float = maxf(0.0, to_contact - DODGE_LEAD)
		_why("ПИНОК цели в блок на %.1f м — прочитал (бросок %.2f < умение %.2f): опускает блок, дэш назад через %.2f с" % [
			dist, roll, _skill(), delay])
		pending_defense_action = 5
		if delay <= 0.001:
			_execute_pending_defense()
		else:
			is_defense_pending = true
			pending_defense_timer = delay
	else:
		_why("ПИНОК цели в блок на %.1f м — прочитал (бросок %.2f < умение %.2f): дэша нет, опускает блок и отходит" % [
			dist, roll, _skill()])
		actor.cmd_combat_move(0.0, -1.0)
	return true


## Сколько ещё нельзя открыть новое окно парирования: идёт окно (а за ним штраф) или сам штраф.
func _parry_busy_left() -> float:
	var dc: DefenseComponent = actor.defense_component
	if not is_instance_valid(dc):
		return 0.0
	match dc.block_state:
		DefenseComponent.BlockState.ACTIVE_PARRY:
			return dc.parry_timer + dc.parry_penalty_duration
		DefenseComponent.BlockState.PARRY_PENALTY:
			return dc.penalty_timer
	return 0.0


func _schedule_defense(action: int, delay: float) -> void:
	defense_reaction.emit(Threat.SERIES, true, action)
	pending_defense_action = action
	if delay <= 0.001:
		_execute_pending_defense()
	else:
		is_defense_pending = true
		pending_defense_timer = delay


func _can_dash_now() -> bool:
	return can_dodge and is_instance_valid(actor.dash_component) and actor.dash_component.can_dash()


## Может ли парировать: блок разрешён настройкой и школа разрешает парирование (4.7: Натиск и Уловки — нет);
## в осторожности (своя шкала слома высока, 5.3) не парирует: промах окна — +35 к своей шкале.
func _can_parry_now() -> bool:
	return can_block and actor.school_allows_parry() and not _posture_cautious


## Удар цели в замахе нельзя спарировать (Напролом, Колющий выпад — 4.7): в окне парирования он лишь блокируется.
func _target_swing_unparryable() -> bool:
	if not is_instance_valid(target) or not target.has_method("get_current_attack_profile"):
		return false
	var w: WeaponData = target.get_current_attack_profile()
	return w != null and w.unparryable


## Школа велит защищаться сначала рывком (SchoolData.dash_first_defense: Натиск, блок дорогой).
func _dash_first() -> bool:
	var sc: SchoolData = actor.current_school
	return sc != null and sc.dash_first_defense


## Идеальный ответ по таблице 4.1 (0 = ничего: правильнее не делать ничего, чем сделать неверно).
## delay — через сколько секунд ответ начнётся (задержка реакции): нужен для расчёта времени удара на опережение.
func _ideal_action(threat: Threat, delay: float = 0.0) -> int:
	match threat:
		Threat.UNBLOCKABLE:
			# Только уйти, вбок: выпад прямой и длинный. Дэша нет — сбить, разменяться или отойти шагом.
			return 4 if _can_dash_now() else _unblockable_answer_no_dash(delay)
		Threat.HYPER_ARMOR:
			# 4.7: Напролом нельзя спарировать — уклон, без рывка блок (_parry_or_dodge видит unparryable).
			return _parry_or_dodge()
		Threat.UNPARRYABLE:
			# Колющий выпад (4.7): блокируемый, но не парируемый. Уйти вбок (прямой и длинный), без рывка — блок,
			# блока нет — сбить, разменяться или отойти шагом.
			if _can_dash_now():
				return 4
			return 2 if can_block else _unblockable_answer_no_dash(delay)
		Threat.HEAVY:
			# Длинный замах легко поймать: парирование (с наказанием) или уклон.
			return _parry_or_dodge()
		Threat.LIGHT:
			# Заряженный клинок поджигает и сквозь блок (горение — магический урон): не принимать
			# удар вовсе — парирование (бесплатно) или уклон, если на него хватает стамины.
			if _target_charged():
				return _parry_or_dodge()
			# Школа с плохим блоком (Натиск: утечка урона, цена ×1.5) — уклон вбок, рывка нет — блок
			# (решение владельца 2026-12-13: лёгкие в блок отдавали Стойке треть её урона).
			if _dash_first() and _can_dash_now():
				return 4
			# Блок лёгкого стоит 15 стамины, уклон 25 и откат: обычному блоку это выгоднее.
			if can_block:
				return 2
			return 1 if _can_dash_now() else 0
		Threat.SERIES:
			# Серия заряженным клинком: каждый блок поджигает заново — сбить её парированием или уйти.
			if _target_charged():
				return _parry_or_dodge()
			if _dash_first() and _can_dash_now():
				return 1
			return 2 if can_block else 0
	return _habit_action()


## Цель застыла в паузе Финта (замах заморожен, ждёт выбора). Пауза без брони: профи бьёт лёгкой в замах,
## если достаёт (по стоящей цели) и хватает стамины. Пауза держит лёгкие (feint_hold_light_armor, 2026-12-13):
## профи не бьёт (лёгкая лишь разменяет здоровье на удар Финта), ошибка умения — бьёт.
## Решение одно на паузу. true — кадр занят ударом.
func _process_feint_pause() -> bool:
	var t := target as CombatCharacter3D
	if is_dummy or t == null or not t.is_attacking:
		_feint_pause_seen = false
		return false
	if _feint_pause_seen or not is_instance_valid(t.technique_component) or t.technique_component.feint_hold_time() < 0.0:
		return false
	_feint_pause_seen = true
	var atk: MeleeAttackComponent = actor.attack_component
	if not can_light_attack or not is_instance_valid(atk) or not is_instance_valid(atk.light_weapon_data):
		return false
	var w: WeaponData = atk.light_weapon_data
	var dist: float = _flat_dist_to_target()
	var reach: float = _prep_reach(w)
	var paid: bool = is_instance_valid(actor.stamina_component) and actor.stamina_component.can_afford(w.stamina_cost)
	var roll: float = randf()
	var tdata: TechniqueData = t.technique_component.current()
	var armored: bool = tdata != null and tdata.feint_hold_light_armor
	if armored and roll < _skill():
		# Пауза держит лёгкие (2026-12-13): лёгкая лишь разменяет здоровье на удар Финта — ждать его.
		_why("цель в паузе Финта — не бьёт: пауза держит лёгкие, ждёт удара (бросок %.2f < умение %.2f)" % [roll, _skill()])
		return false
	if not armored and roll >= _skill():
		_why("цель в паузе Финта — не заметил (бросок %.2f ≥ умение %.2f)" % [roll, _skill()])
		return false
	if dist > reach or not paid:
		_why("цель в паузе Финта — не бьёт: %s (дист %.1f / досягаемость лёгкой %.1f)" % [
			"нет стамины" if not paid else "не достаёт", dist, reach])
		return false
	if actor.is_blocking():
		actor.cmd_block_release()
	if actor.is_blocking():
		_why("цель в паузе Финта — бить нечем: блок не опустить (штраф парирования)")
		return false
	is_defense_pending = false
	is_dodge_pending = false
	_series_guard = false
	_feint_guard = false
	block_hold_timer = 0.0
	if actor.cmd_attack_light():
		if armored:
			_why("цель в паузе Финта — БЬЁТ лёгкой в замах, дист %.1f — ОШИБКА: пауза держит лёгкие, будет размен (бросок %.2f ≥ умение %.2f)" % [dist, roll, _skill()])
		else:
			_why("цель в паузе Финта — БЬЁТ лёгкой в замах, дист %.1f (бросок %.2f < умение %.2f)" % [dist, roll, _skill()])
		_start_attack_cooldown()
		return true
	return false


## Неблокируемый удар (выпад), а рывка нет (откат, стамина). Порядок (решение владельца 2026-12-13):
## 1) сбить лёгкой в его замахе — есть стамина на лёгкую, цель в досягаемости и удар приходит раньше контакта;
## 2) Напролом в размен — приём готов, достаёт цель после её шага выпадом, начнётся до контакта (защита от
##    прерывания с первого кадра) и здоровья хватит пережить выпад с запасом UNBLOCKABLE_TRADE_HP;
## 3) иначе шаг назад (из досягаемости или хотя бы позже контакт).
func _unblockable_answer_no_dash(delay: float) -> int:
	var t := target as CombatCharacter3D
	if t == null or not is_instance_valid(t.attack_component) or not t.attack_component.is_attacking:
		return 8
	var tatk: MeleeAttackComponent = t.attack_component
	var lw: WeaponData = tatk.weapon_data
	var to_impact: float = _time_to_impact()
	if lw == null or to_impact < 0.0:
		return 8
	var dist: float = _flat_dist_to_target()
	var speed: float = maxf(actor.stat(StatKeys.ATTACK_SPEED), 0.1)
	var atk: MeleeAttackComponent = actor.attack_component
	var stam: StaminaComponent = actor.stamina_component
	# 1) Сбить лёгкой: цель стоит в замахе, удар должен прийти раньше контакта выпада.
	if can_light_attack and is_instance_valid(atk) and is_instance_valid(atk.light_weapon_data):
		var w: WeaponData = atk.light_weapon_data
		var reach: float = _prep_reach(w)
		var hit_at: float = delay + _impact_weapon_time_at(w, minf(dist, reach)) / maxf(speed * w.speed_scale, 0.1)
		var paid: bool = is_instance_valid(stam) and stam.can_afford(w.stamina_cost)
		if paid and dist <= reach and hit_at + UNBLOCKABLE_STRIKE_MARGIN <= to_impact:
			_why("без рывка: собьёт выпад лёгкой — удар через %.2f с, контакт выпада через %.2f с, дист %.1f" % [
				hit_at, to_impact, dist])
			return 6
		_why("без рывка: лёгкой не сбить (%s; удар через %.2f с, контакт выпада через %.2f с, дист %.1f / досягаемость %.1f)" % [
			"нет стамины" if not paid else ("далеко" if dist > reach else "не успевает"), hit_at, to_impact, dist, reach])
	# 2) Напролом в размен: принять выпад и ударить, пока цель в его откате.
	var crush: TechniqueData = _crush_ready()
	if crush != null:
		var cw: WeaponData = crush.attacks[0]
		var lunge_step: float = lw.lunge_speed * (lw.active_end_time - lw.windup_time)
		var dist_after: float = maxf(0.0, dist - lunge_step)
		var crush_reach: float = _prep_reach(cw)
		var crush_hit: float = delay + _impact_weapon_time_at(cw, minf(dist_after, crush_reach)) / maxf(speed * cw.speed_scale, 0.1)
		var target_free: float = (lw.total_duration - tatk.attack_time_elapsed) / maxf(tatk.attack_speed_scale, 0.1)
		var lunge_dmg: float = tatk.damage_for(lw) * actor.damage_multiplier(lw.damage_type)
		var hp_ok: bool = actor.current_health >= lunge_dmg * UNBLOCKABLE_TRADE_HP
		var ok: bool = hp_ok and delay < to_impact and dist_after <= crush_reach and crush_hit <= target_free
		_why("без рывка: размен Напроломом %s (здоровье %.0f, выпад ≈%.0f; дист после выпада %.1f / досягаемость %.1f; удар через %.2f с, цель свободна через %.2f с)" % [
			"ДА" if ok else "нет", actor.current_health, lunge_dmg, dist_after, crush_reach, crush_hit, target_free])
		if ok:
			return 7
	return 8


## Напролом готов к размену (экипирован, не на откате, хватает стамины и запала; блок можно снять). null — нет.
func _crush_ready() -> TechniqueData:
	var tc: TechniqueComponent = actor.technique_component
	if not is_instance_valid(tc) or not tc.equipped.has(CRUSH_ID) or tc.cooldown_left(CRUSH_ID) > 0.0:
		return null
	var d: TechniqueData = tc.equipped[CRUSH_ID]
	if d.attacks.is_empty():
		return null
	if d.stamina_cost > 0.0 and not (is_instance_valid(actor.stamina_component) and actor.stamina_component.can_afford(d.stamina_cost)):
		return null
	if d.focus_cost > 0.0 and not (is_instance_valid(actor.focus_component) and actor.focus_component.can_afford(d.focus_cost)):
		return null
	return d


## У цели заряжен клинок (Заряд клинка): её удары поджигают даже через блок.
func _target_charged() -> bool:
	if not is_instance_valid(target) or not ("status_component" in target):
		return false
	var st: StatusComponent = target.status_component
	return is_instance_valid(st) and st.has_charge()


## Парирование или уклон (доля — parry_over_dodge, база 50/50); что-то одно, если второе недоступно (0 — ничего).
## Школа без парирования или удар не парируется: уклон, а без дэша — блок (лучше, чем принять удар открытым).
func _parry_or_dodge() -> int:
	var can_parry: bool = _can_parry_now() and not _target_swing_unparryable()
	var can_evade: bool = _can_dash_now()
	# Осторожность: доля парирования уходит в блок (Напролом не парируется и так — рывок, без рывка блок).
	if _posture_cautious and can_block and actor.school_allows_parry() and not _target_swing_unparryable():
		if can_evade and randf() >= _p(AIParams.PARRY_OVER_DODGE, parry_over_dodge):
			return 1
		return 2
	if can_parry and can_evade:
		return 3 if randf() < _p(AIParams.PARRY_OVER_DODGE, parry_over_dodge) else 1
	if can_parry:
		return 3
	if can_evade:
		return 1
	return 2 if can_block else 0


## Привычная реакция по шансам (старая логика): на обычный удар — норма, на особую угрозу — ошибка.
func _habit_action() -> int:
	var eff_dodge_chance: float = _p(AIParams.DODGE_CHANCE, dodge_chance)
	var wants_dodge: bool = can_dodge and (randf() <= eff_dodge_chance)
	var effective_cooldown := 0.0 if eff_dodge_chance >= 0.99 else dodge_cooldown_timer
	var can_dash_now: bool = is_instance_valid(actor.dash_component) and actor.dash_component.can_dash()
	if wants_dodge and effective_cooldown <= 0.0 and can_dash_now:
		return 1
	# Вода не даёт рывка (7.5): кто хотел уклониться — закрывается блоком или парирует.
	var no_dash_in_water: bool = wants_dodge and not actor.wading.dash_allowed()
	if can_block and (no_dash_in_water or randf() <= _p(AIParams.BLOCK_CHANCE, block_chance)):
		return 3 if randf() <= _p(AIParams.PARRY_CHANCE, parry_chance) and _can_parry_now() else 2
	return 0


## Не начинать свою атаку: профи не бьёт в замах Напролома (его не перебить, только обменяться).
## Любого бойца: уже решил защищаться (реакция ждёт задержки) или держит блок до конца Серии —
## своя атака сорвала бы эту защиту и подставила под удар.
func _holding_attack() -> bool:
	if is_defense_pending or is_dodge_pending:
		return true
	if _series_guard and actor.is_blocking():
		return true
	# Стоит в блоке, а удар цели ещё летит: бросить блок ради своей атаки = подставиться под него.
	if actor.is_blocking() and _target_swing_dangerous():
		return true
	return _ideal_this_swing and _current_threat == Threat.HYPER_ARMOR \
		and is_instance_valid(target) and target.is_attacking


## Когда (во времени оружия) клинок цели реально коснётся: хитбокс открывается в windup_time,
## но клинок ещё проходит дугу и шагает выпадом — чем дальше цель, тем позже контакт.
## Кривая — поля WeaponData (impact_frac_*), подобраны замером (ошибка ≤0.02 с).
func _impact_weapon_time(w: WeaponData) -> float:
	return _impact_weapon_time_at(w, _flat_dist_to_target())


## То же для заданной дистанции.
func _impact_weapon_time_at(w: WeaponData, d: float) -> float:
	var frac: float = clampf(w.impact_frac_near + w.impact_frac_per_m * (d - w.impact_near_dist), w.impact_frac_min, w.impact_frac_max)
	return w.windup_time + (w.active_end_time - w.windup_time) * frac


## Сколько секунд до контакта клинка цели (−1 — не знаем: цель не бьёт или нет оружия).
func _time_to_impact() -> float:
	if not is_instance_valid(target) or not ("attack_component" in target):
		return -1.0
	var atk: MeleeAttackComponent = target.attack_component
	if not is_instance_valid(atk) or not atk.is_attacking or not is_instance_valid(atk.weapon_data):
		return -1.0
	return maxf(0.0, (_impact_weapon_time(atk.weapon_data) - atk.attack_time_elapsed) / maxf(atk.attack_speed_scale, 0.1))


## Через сколько секунд открывать окно парирования, чтобы удар цели пришёлся в его начало-середину.
## Учитывает ЭФФЕКТИВНЫЙ замах цели (windup / attack.speed) и ЭФФЕКТИВНОЕ окно самого ИИ (броня расширяет).
func _parry_start_delay() -> float:
	if not is_instance_valid(target) or not ("attack_component" in target):
		return 0.0
	var atk: MeleeAttackComponent = target.attack_component
	if not is_instance_valid(atk) or not is_instance_valid(atk.weapon_data):
		return 0.0
	# attack_time_elapsed идёт во «времени оружия» (уже умножено на attack_speed_scale)
	var scale: float = maxf(atk.attack_speed_scale, 0.1)
	var remaining: float = (_impact_weapon_time(atk.weapon_data) - atk.attack_time_elapsed) / scale
	var window: float = actor.stat(StatKeys.PARRY_WINDOW)
	var jitter: float = lerpf(PARRY_JITTER_NOVICE, PARRY_JITTER_EXPERT, _skill())
	return maxf(0.0, remaining - window * PARRY_LEAD_FRACTION + randf_range(-jitter, jitter))


func _execute_pending_defense() -> void:
	if not is_instance_valid(actor) or not actor.is_alive():
		return
	if actor.is_staggered or actor.is_dashing or actor.is_attacking or actor.is_kicking:
		_why("реакция (%s) сорвалась: %s" % [ACTION_NAMES[pending_defense_action], _busy_text()])
		return
	if pending_defense_action == 1 or pending_defense_action == 4 or pending_defense_action == 5:
		# Из блока дэш запрещён: опустить щит перед уклоном (штраф промаха парирования не снять — честная цена).
		if actor.is_blocking():
			actor.cmd_block_release()
			block_hold_timer = 0.0
		if not _can_dash_now() or actor.is_blocking():
			if not actor.wading.dash_allowed() and not actor.is_blocking() and not _kick_evading \
					and (can_block or _current_threat == Threat.UNBLOCKABLE):
				pending_defense_action = 8 if _current_threat == Threat.UNBLOCKABLE else 2
				_why("уклон не вышел: зашёл в воду глубже колена — вместо него %s" % ACTION_NAMES[pending_defense_action])
			else:
				_why("уклон не вышел: дэш недоступен (откат/стамина/штраф парирования/вода)")

	match pending_defense_action:
		1:
			_execute_random_dodge()
		4:
			_execute_side_dodge()
		5:
			_series_guard = false
			if actor.cmd_dash(DashComponent.DashDirection.BACKWARD):
				var cd_scale5: float = actor.stat(StatKeys.DASH_COOLDOWN) / maxf(actor.stat_block.get_base(StatKeys.DASH_COOLDOWN), 0.001)
				dodge_cooldown_timer = randf_range(dodge_cooldown_min, dodge_cooldown_max) * cd_scale5
		2:
			# Passive block (hold guard)
			actor.cmd_block_start()
			block_hold_timer = randf_range(block_duration_min, block_duration_max)
		3:
			# Block + active parry window (школа без парирования — просто блок, страховка от ошибки выбора).
			actor.cmd_block_start()
			if _can_parry_now():
				actor.cmd_parry()
			block_hold_timer = randf_range(block_duration_min, block_duration_max)
		6, 7:
			# Сбить неблокируемый удар лёгкой / размен Напроломом: из блока удар = парирование — сначала опустить.
			if actor.is_blocking():
				actor.cmd_block_release()
				block_hold_timer = 0.0
			# Штраф парирования не даёт опустить блок: удар из блока ушёл бы в парирование — стоим.
			var started: bool = false
			if not actor.is_blocking():
				started = actor.cmd_attack_light() if pending_defense_action == 6 else actor.cmd_technique(CRUSH_ID)
			if started:
				if pending_defense_action == 7:
					technique_chosen.emit(CRUSH_ID, true)
				_start_attack_cooldown()
			else:
				_why("ответ (%s) не вышел: %s" % [ACTION_NAMES[pending_defense_action], _busy_text()])
		8:
			if actor.is_blocking():
				actor.cmd_block_release()
				block_hold_timer = 0.0
			_unblockable_backstep = true
			actor.cmd_combat_move(0.0, -1.0)


func _execute_random_dodge() -> void:
	var roll := randf()
	var back: float = _p(AIParams.DODGE_BACK_BIAS, dodge_back_bias)
	var sc: SchoolData = actor.current_school
	if sc != null and sc.dash_back_share >= 0.0:
		back = sc.dash_back_share  # школа задаёт направление рывков (Натиск — вбок, 4.7)
	var dir := DashComponent.DashDirection.BACKWARD
	if roll < back:
		dir = DashComponent.DashDirection.BACKWARD
	elif roll < back + (1.0 - back) * 0.5:
		dir = DashComponent.DashDirection.LEFT
	else:
		dir = DashComponent.DashDirection.RIGHT

	# Кулдаун уклонов запускаем только если дэш реально начался (cmd_dash мог отказать: блок, stagger и т.п.).
	if actor.cmd_dash(dir):
		# Паузу между уклонами масштабируем так же, как кулдаун дэша билда (ловкий враг уклоняется чаще).
		var cd_scale: float = actor.stat(StatKeys.DASH_COOLDOWN) / maxf(actor.stat_block.get_base(StatKeys.DASH_COOLDOWN), 0.001)
		dodge_cooldown_timer = randf_range(dodge_cooldown_min, dodge_cooldown_max) * cd_scale


## Своё удачное парирование цели: с шансом профессионализма планируем удар по оглушённой цели.
## Новичок иногда упускает момент (остаётся в блоке).
# --- Модель противника (4.3) ---

## Прочитанная привычка цели 0–1: доля в её действиях × профессионализм (новичок привычек почти не видит).
func _read(habit: OpponentModel.Habit) -> float:
	return opponent.tendency(habit) * _skill()


## Отладочная строка: что ИИ прочитал о привычках цели (подпись над врагом, оверлей bot_duel).
func reads_text() -> String:
	var H := OpponentModel.Habit
	return "читает (умение %.2f): блок %.2f  парир %.2f  финты %.2f\nдэш назад %.2f  вбок %.2f  лёгк %.2f  тяж %.2f" % [
		_skill(), _read(H.BLOCK), _read(H.PARRY), opponent.feint_rate() * _skill(), _read(H.DODGE_BACK), _read(H.DODGE_SIDE),
		_read(H.LIGHT), _read(H.HEAVY)]


## Прочитанная тяга к дэшам (назад и вбок).
func _dodge_read() -> float:
	return minf(1.0, _read(OpponentModel.Habit.DODGE_BACK) + _read(OpponentModel.Habit.DODGE_SIDE))


## Свои парируемые тяжёлые замахи для памяти «парирует ли цель тяжёлые» (Финт тоже: он выглядит как тяжёлая).
var _own_heavy_counted: bool = false
func _track_own_heavy() -> void:
	if not actor.is_attacking:
		if _own_heavy_counted:
			opponent.close_own_swing()
		_own_heavy_counted = false
		return
	if _own_heavy_counted:
		return
	var atk: MeleeAttackComponent = actor.attack_component
	var profile: WeaponData = actor.get_current_attack_profile()
	if profile == null or not is_instance_valid(atk) or profile == atk.light_weapon_data:
		return
	if profile.unparryable or profile.unblockable:
		return
	var td: TechniqueData = actor.technique_component.current() if is_instance_valid(actor.technique_component) else null
	if td != null and td.attacks.size() > 1:
		return
	_own_heavy_counted = true
	opponent.note_own_heavy()


## Цели не хватает стамины на дэш: уклониться она сейчас не может.
func _target_winded() -> bool:
	var t := target as CombatCharacter3D
	if t == null or not is_instance_valid(t.dash_component) or not is_instance_valid(t.stamina_component):
		return false
	return t.stamina_component.current_stamina < t.stat(StatKeys.DASH_STAMINA_COST)


## Каждый тик (даже когда сам занят): память привычек, начало дэша цели, цель выдохлась.
func _observe_target(delta: float) -> void:
	var t := target as CombatCharacter3D
	opponent.watch(t)
	opponent.tick(delta)
	_track_own_heavy()
	if _dash_punish_delay > 0.0:
		_dash_punish_delay -= delta
	if _dash_punish_left > 0.0:
		_dash_punish_left -= delta
	# Замах цели кончился — следующий будет новым, даже если ИИ сам был занят (пил, бил) и паузы не видел:
	# иначе «уже ответил» переживал паузу, и новый замах оставался без реакции (2026-12-09).
	if t != null and not t.is_attacking:
		_has_reacted_to_attack = false
		_ideal_this_swing = false
		_watching_whiff = false
	if is_dummy:
		return
	var dashing: bool = t != null and t.is_dashing
	if dashing and not _target_was_dashing:
		_on_target_dash()
	_target_was_dashing = dashing
	# Цель выдохлась (стамины меньше цены дэша): с шансом профессионализма — бить, не дожидаясь перезарядки.
	var winded: bool = _target_winded()
	if winded and not _target_was_winded:
		var roll: float = randf()
		if roll < _skill():
			attack_cooldown_timer = minf(attack_cooldown_timer, 0.0)
			_why("цель выдохлась (стамины меньше цены дэша) — заметил (бросок %.2f < умение %.2f): атака без перезарядки" % [roll, _skill()])
		else:
			_why("цель выдохлась — не заметил (бросок %.2f ≥ умение %.2f)" % [roll, _skill()])
	_target_was_winded = winded
	_observe_posture(t, delta)
	# Цель начала готовиться (питьё, Заряд клинка): прикинуть, успеет ли удар.
	if _prep_delay > 0.0:
		_prep_delay -= delta
	var prep: Dictionary = _target_prep()
	var kind: StringName = prep.get("kind", &"")
	if kind != &"" and _prep_kind == &"":
		_on_target_prep(prep)
	_prep_elapsed = 0.0 if kind == &"" else _prep_elapsed + delta
	_prep_kind = kind


## Цель начала дэш: чем привычнее ей дэш (и чем внимательнее ИИ), тем вероятнее погоня за ударом в откат.
func _on_target_dash() -> void:
	# Сам ещё в своём ударе (цель ушла от него дэшем): освободится к концу окна — откат цели уже пройдёт.
	var own_left: float = _own_attack_left()
	if own_left > DASH_PUNISH_WINDOW - DASH_PUNISH_MIN_TIME:
		_why("цель дэшнула — не гонится: сам в ударе ещё %.2f с, откат цели пройдёт" % own_left)
		return
	var chance: float = clampf(_dodge_read() * DASH_PUNISH_GAIN, 0.0, 1.0)
	if chance <= 0.0:
		_why("цель дэшнула — привычку дэшить ещё не прочитал, не гонится")
		return
	var roll: float = randf()
	if roll >= chance:
		_why("цель дэшнула — не гонится (читает дэши %.2f → шанс %.2f, бросок %.2f)" % [_dodge_read(), chance, roll])
		return
	_why("цель дэшнула — ГОНИТСЯ за ударом в откат (читает дэши %.2f → шанс %.2f, бросок %.2f)" % [_dodge_read(), chance, roll])
	_dash_punish_delay = _roll_reaction_delay()
	_dash_punish_left = DASH_PUNISH_WINDOW


## Сколько секунд ещё идёт собственный удар (0 — не бьёт).
func _own_attack_left() -> float:
	var atk: MeleeAttackComponent = actor.attack_component
	if not is_instance_valid(atk) or not atk.is_attacking or not is_instance_valid(atk.weapon_data):
		return 0.0
	return maxf(0.0, (atk.weapon_data.total_duration - atk.attack_time_elapsed) / maxf(atk.attack_speed_scale, 0.1))


## Удар в откат дэша: догнать, дождаться конца неуязвимости, ударить коротким (лёгкая) или Колющим выпадом,
## если он есть и цель дальше лёгкой. true — кадр занят погоней.
func _process_dash_punish() -> bool:
	if _dash_punish_left <= 0.0 or _dash_punish_delay > 0.0:
		return false
	var t := target as CombatCharacter3D
	if t == null or not t.is_alive() or t.is_staggered:
		_dash_punish_left = 0.0
		return false
	is_defense_pending = false
	is_dodge_pending = false
	if actor.is_blocking():
		actor.cmd_block_release()
	block_hold_timer = 0.0
	actor.cmd_set_target(t)
	var dist: float = _flat_dist_to_target()
	var lunge: StringName = &"piercing_lunge"
	var tc: TechniqueComponent = actor.technique_component
	var use_lunge: bool = not _posture_cautious and is_instance_valid(tc) and tc.equipped.has(lunge) and tc.can_use(lunge) \
			and dist > light_strike_reach
	var light: bool = can_light_attack and _has_light_weapon()
	var reach: float = technique_chooser.reach_of(lunge, strike_effective_reach) if use_lunge \
			else (light_strike_reach if light else strike_effective_reach)
	if dist > reach:
		actor.cmd_combat_move(0.0, 1.0, DASH_PUNISH_SPEED)
		return true
	if is_instance_valid(t.dash_component) and t.dash_component.is_in_iframe():
		actor.cmd_combat_move(0.0, 0.0)
		return true
	var started: bool
	if use_lunge:
		started = actor.cmd_technique(lunge)
	else:
		started = actor.cmd_attack_light() if light else actor.cmd_attack()
	if started:
		_why("удар в откат дэша: %s, дист %.1f" % [_tech_name(lunge) if use_lunge else ("лёгкая" if light else "тяжёлая"), dist])
		_dash_punish_left = 0.0
		current_state = State.COMBAT
		_start_attack_cooldown()
		dash_punish_started.emit(lunge if use_lunge else &"")
	return true


## Подготовка цели: {kind, effect — с до эффекта (хил/заряд), end — с до конца}; пусто — цель не готовится.
func _target_prep() -> Dictionary:
	var t := target as CombatCharacter3D
	if t == null or not t.is_alive():
		return {}
	if t.is_healing and is_instance_valid(t.heal_component):
		var hc: HealComponent = t.heal_component
		return {"kind": &"heal", "effect": hc.heal_apply_time - hc.heal_time_elapsed,
			"end": hc.total_duration - hc.heal_time_elapsed}
	if t.is_using_technique and is_instance_valid(t.technique_component):
		var d: TechniqueData = t.technique_component.current()
		if d != null and d.kind == TechniqueData.Kind.BUFF:
			return {"kind": d.id, "effect": d.effect_time - _prep_elapsed, "end": d.duration - _prep_elapsed}
	return {}


## Скорость погони и потеря на разгон там, где стоит сам: в воде медленнее (7.5), на суше — DASH_PUNISH_SPEED.
func _rush_speed() -> float:
	return actor.wading.burst_speed(DASH_PUNISH_SPEED, actor.stat(StatKeys.MOVE_COMBAT_WALK))


func _rush_lag() -> float:
	return PREP_ACCEL_LAG / actor.wading.accel_factor()


## Чем бить в подготовку: варианты (лёгкая, тяжёлая, Колющий выпад, если готов) со временем до контакта
## (путь бегом до дальности + замах). Берёт самый сильный удар, что успевает до `deadline`, иначе — самый быстрый.
func _prep_strike_plan(deadline: float) -> Dictionary:
	var dist: float = _flat_dist_to_target()
	var speed: float = maxf(actor.stat(StatKeys.ATTACK_SPEED), 0.1)
	var options: Array[Dictionary] = []
	var atk: MeleeAttackComponent = actor.attack_component
	if is_instance_valid(atk):
		if can_light_attack and is_instance_valid(atk.light_weapon_data):
			options.append({"kind": &"light", "w": atk.light_weapon_data})
		if is_instance_valid(atk.heavy_weapon_data) and not (_posture_cautious and not options.is_empty()):
			options.append({"kind": &"heavy", "w": atk.heavy_weapon_data})
	var lunge: StringName = &"piercing_lunge"
	var tc: TechniqueComponent = actor.technique_component
	if not _posture_cautious and is_instance_valid(tc) and tc.equipped.has(lunge) and tc.can_use(lunge):
		var d: TechniqueData = tc.equipped[lunge]
		if not d.attacks.is_empty():
			options.append({"kind": &"lunge", "w": d.attacks[0]})
	var best: Dictionary = {}
	var fastest: Dictionary = {}
	for o: Dictionary in options:
		var w: WeaponData = o["w"]
		var reach: float = _prep_reach(w)
		var travel: float = maxf(0.0, dist - reach)
		var run_time: float = travel / _rush_speed() + (_rush_lag() if travel > 0.0 else 0.0)
		o["time"] = run_time + _impact_weapon_time_at(w, minf(dist, reach)) / speed
		o["dmg"] = actor.attack_component.damage_for(w) if is_instance_valid(actor.attack_component) else w.damage
		if fastest.is_empty() or (o["time"] as float) < (fastest["time"] as float):
			fastest = o
		if (o["time"] as float) + PREP_MARGIN <= deadline and (best.is_empty() or (o["dmg"] as float) > (best["dmg"] as float)):
			best = o
	var pick: Dictionary = best if not best.is_empty() else fastest
	if pick.is_empty():
		return {"kind": &"heavy", "time": INF, "dist": dist}
	return {"kind": pick["kind"], "time": pick["time"], "dist": dist}


## Цель начала пить или заряжать клинок. Профи прикидывает, успеет ли удар до эффекта (или хотя бы до конца
## подготовки — по открытой цели): успевает — идёт бить без перезарядки, нет — только подходит.
## Новичок либо не замечает, либо рвётся, не прикинув время.
func _on_target_prep(prep: Dictionary) -> void:
	var kind: StringName = prep["kind"]
	var what: String = "пьёт флягу" if kind == &"heal" else "готовит %s" % _tech_name(kind)
	if _wants_heal():
		_why("цель %s — сам хочет пить, окно возьмёт под своё питьё" % what)
		return
	var delay: float = _roll_reaction_delay()
	var effect: float = prep["effect"]
	var end: float = prep["end"]
	var plan: Dictionary = _prep_strike_plan(effect - delay)
	var eta: float = delay + (plan["time"] as float)
	var breaks: bool = eta + PREP_MARGIN <= effect
	var fits: bool = eta + PREP_MARGIN <= end
	var how: String = "%s, дист %.1f м, удар через %.2f с, до эффекта %.2f с, до конца %.2f с" % [
		_prep_strike_name(plan["kind"]), plan["dist"], eta, effect, end]
	var roll: float = randf()
	var plan_id: StringName
	if roll < _skill():
		if fits:
			plan_id = &"strike"
			_why("цель %s — ИДЁТ БИТЬ, %s (%s; бросок %.2f < умение %.2f)" % [
				what, "сорвёт" if breaks else "сорвать не успеет, но достанет открытую", how, roll, _skill()])
		else:
			plan_id = &"close"
			_why("цель %s — не успевает (%s), подходит ближе (бросок %.2f < умение %.2f)" % [what, how, roll, _skill()])
	elif randf() < 0.5:
		plan_id = &"rush"
		_why("цель %s — рвётся, не прикинув время (%s; бросок %.2f ≥ умение %.2f)" % [what, how, roll, _skill()])
	else:
		plan_id = &"none"
		_why("цель %s — не заметил (бросок %.2f ≥ умение %.2f)" % [what, roll, _skill()])
	prep_read.emit(kind, plan_id)
	if plan_id == &"none":
		return
	_prep_mode = &"close" if plan_id == &"close" else &"strike"
	_prep_delay = delay
	_prep_strike = plan["kind"]


## Оружие удара в подготовку по виду.
func _prep_weapon(kind: StringName) -> WeaponData:
	if kind == &"lunge":
		var tc: TechniqueComponent = actor.technique_component
		if is_instance_valid(tc) and tc.equipped.has(&"piercing_lunge"):
			var d: TechniqueData = tc.equipped[&"piercing_lunge"]
			return d.attacks[0] if not d.attacks.is_empty() else null
		return null
	var atk: MeleeAttackComponent = actor.attack_component
	if not is_instance_valid(atk):
		return null
	return atk.light_weapon_data if kind == &"light" else atk.heavy_weapon_data


## С какой дистанции удар достаёт стоящую (пьющую, заряжающую) цель: замер WeaponData.reach с запасом.
func _prep_reach(w: WeaponData) -> float:
	return maxf(w.reach - PREP_REACH_SAFETY, light_strike_reach)


func _prep_strike_name(kind: StringName) -> String:
	match kind:
		&"lunge":
			return _tech_name(&"piercing_lunge")
		&"heavy":
			return "тяжёлая"
	return "лёгкая"


## Ведёт удар в подготовку цели: рывок бегом и удар (лёгкая / тяжёлая / Выпад), либо просто подход.
## Кончается, когда цель вышла из подготовки. true — кадр занят.
func _process_prep_punish() -> bool:
	if _prep_mode == &"" or _prep_delay > 0.0:
		return false
	var t := target as CombatCharacter3D
	if t == null or _target_prep().is_empty():
		_prep_mode = &""
		return false
	is_defense_pending = false
	is_dodge_pending = false
	_series_guard = false
	if actor.is_blocking():
		actor.cmd_block_release()
	block_hold_timer = 0.0
	actor.cmd_set_target(t)
	var dist: float = _flat_dist_to_target()
	if _prep_mode == &"close":
		actor.cmd_combat_move(0.0, 1.0 if dist > ideal_combat_dist_min else 0.0, attack_approach_speed)
		return true
	var kind: StringName = _prep_strike
	if kind == &"lunge" and not (is_instance_valid(actor.technique_component)
			and actor.technique_component.can_use(&"piercing_lunge")):
		kind = &"light" if can_light_attack and _has_light_weapon() else &"heavy"
	if kind == &"light" and not (can_light_attack and _has_light_weapon()):
		kind = &"heavy"
	var w: WeaponData = _prep_weapon(kind)
	var reach: float = _prep_reach(w) if w != null else strike_effective_reach
	if dist > reach:
		actor.cmd_combat_move(0.0, 1.0, DASH_PUNISH_SPEED)
		return true
	var started: bool
	match kind:
		&"lunge":
			started = actor.cmd_technique(&"piercing_lunge")
		&"heavy":
			started = actor.cmd_attack()
		_:
			started = actor.cmd_attack_light()
	if started:
		_why("удар в подготовку цели: %s, дист %.1f" % [_prep_strike_name(kind), dist])
		_prep_mode = &""
		current_state = State.COMBAT
		_start_attack_cooldown()
	return true


## Шкала слома своя и цели (каждый тик): вход в осторожность / давление по броску, выход при ≤40%,
## цель сломлена — решение о добивании.
func _observe_posture(t: CombatCharacter3D, delta: float) -> void:
	if _finish_delay > 0.0:
		_finish_delay -= delta
	# Своя шкала: осторожность.
	var pc: PostureComponent = actor.posture_component
	if is_instance_valid(pc):
		var r: float = pc.ratio()
		if pc.is_broken or r <= POSTURE_EXIT:
			if _posture_cautious:
				_why("своя шкала слома %d%% — осторожность снята" % roundi(r * 100.0 if not pc.is_broken else 100.0))
			_posture_cautious = false
			_caution_rolled = false
		elif r > POSTURE_ENTER and not _caution_rolled:
			_caution_rolled = true
			var chance: float = clampf(_skill() * _p(AIParams.POSTURE_CAUTION, posture_caution), 0.0, 1.0)
			var roll: float = randf()
			_posture_cautious = roll < chance
			_why("своя шкала слома %d%% — %s (бросок %.2f %s шанс %.2f = умение %.2f × осторожность %.2f)" % [
				roundi(r * 100.0), "ОСТОРОЖНИЧАЕТ: не парирует, только лёгкая в окно, держит дистанцию" if _posture_cautious
				else "не заметил", roll, "<" if _posture_cautious else "≥", chance, _skill(),
				_p(AIParams.POSTURE_CAUTION, posture_caution)])
	# Шкала цели: давление и добивание.
	var tpc: PostureComponent = t.posture_component if t != null and t.is_alive() else null
	var broken: bool = is_instance_valid(tpc) and tpc.is_broken
	if not is_instance_valid(tpc) or broken or tpc.ratio() <= POSTURE_EXIT:
		if _pressing:
			_why("давление снято: %s" % ("цель сломлена" if broken else "шкала слома цели упала"))
		_pressing = false
		_press_rolled = false
	elif tpc.ratio() > POSTURE_ENTER and not _press_rolled:
		_press_rolled = true
		var roll_p: float = randf()
		_pressing = roll_p < _skill()
		_why("шкала слома цели %d%% — %s (бросок %.2f %s умение %.2f)" % [
			roundi(tpc.ratio() * 100.0), "ДАВИТ: бьёт без ожидания окна, тяжёлой / Напроломом" if _pressing else "не заметил",
			roll_p, "<" if _pressing else "≥", _skill()])
	if broken and not _target_was_broken:
		_on_target_broken(t)
	_target_was_broken = broken


## Сколько ещё сам занят (свой удар, оглушение) — раньше к цели не побежать.
func _own_busy_left() -> float:
	var left: float = _own_attack_left()
	if actor.is_staggered:
		left = maxf(left, actor.stagger_timer)
	return left


## Цель сломлена. Профи (бросок умения) прикидывает время: реакция (или конец своего удара) + бег до дальности
## добивания; успевает до конца слома — бросает всё и бежит добивать. Не заметил — живёт по обычному плану.
func _on_target_broken(t: CombatCharacter3D) -> void:
	var roll: float = randf()
	if roll >= _skill():
		_why("цель СЛОМЛЕНА — не заметил (бросок %.2f ≥ умение %.2f)" % [roll, _skill()])
		return
	var delay: float = _roll_reaction_delay()
	var start: float = maxf(delay, _own_busy_left())
	var dist: float = _flat_dist_to_target()
	var reach: float = actor.finisher_component.finisher_range if is_instance_valid(actor.finisher_component) else 2.0
	var travel: float = maxf(0.0, dist - reach)
	var eta: float = start + travel / _rush_speed() + (_rush_lag() if travel > 0.0 else 0.0)
	var left: float = t.posture_component.broken_timer
	if eta + PREP_MARGIN > left:
		_why("цель СЛОМЛЕНА — не успеет добить: дист %.1f м, добежит через %.2f с, слом кончится через %.2f с (бросок %.2f < умение %.2f)" % [
			dist, eta, left, roll, _skill()])
		return
	_why("цель СЛОМЛЕНА — БЕЖИТ ДОБИВАТЬ: дист %.1f м, добежит через %.2f с, слом ещё %.2f с (бросок %.2f < умение %.2f)" % [
		dist, eta, left, roll, _skill()])
	_finish_mode = true
	_finish_delay = delay
	_punish_left = 0.0
	_dash_punish_left = 0.0
	_prep_mode = &""


## Ведёт добивание: опустить блок, бежать до дальности и добить. Кончается добиванием или концом слома.
## true — кадр занят.
func _process_finish() -> bool:
	if not _finish_mode or _finish_delay > 0.0:
		return false
	var t := target as CombatCharacter3D
	if t == null or not t.is_alive() or not t.is_posture_broken() or t.is_being_finished():
		_finish_mode = false
		if t != null and t.is_alive() and not t.is_being_finished():
			_why("не добежал: цель вышла из слома")
		return false
	is_defense_pending = false
	is_dodge_pending = false
	_series_guard = false
	_feint_guard = false
	_chain_technique = &""
	if actor.is_blocking():
		actor.cmd_block_release()
	block_hold_timer = 0.0
	actor.cmd_set_target(t)
	var dist: float = _flat_dist_to_target()
	if actor.cmd_finisher():
		_why("ДОБИВАНИЕ, дист %.1f" % dist)
		_finish_mode = false
		current_state = State.COMBAT
		_start_attack_cooldown()
		return true
	var fc: FinisherComponent = actor.finisher_component
	var reach: float = fc.finisher_range if is_instance_valid(fc) else 2.0
	var lateral: float = 0.0
	var to_actor: Vector3 = actor.global_position - t.global_position
	to_actor.y = 0.0
	var front: Vector3 = t.get_facing_direction()
	if is_instance_valid(fc) and dist <= reach and to_actor.length_squared() > 0.0001 \
			and front.dot(to_actor.normalized()) < fc.front_dot:
		# Жертва стоит спиной (добивание — только спереди): обойти её сбоку к передней стороне.
		lateral = 1.0 if actor.get_right_basis().dot(front) >= 0.0 else -1.0
	actor.cmd_combat_move(lateral, 1.0 if dist > reach else 0.0, DASH_PUNISH_SPEED)
	return true


func _on_actor_hit_received(info: DamageInfo, result: Dictionary) -> void:
	if is_dummy or info == null or info.attacker != target:
		return
	if result.get("was_blocked", false) and not result.get("was_parried", false):
		_consider_block_counter()
		return
	if not result.get("was_parried", false):
		return
	_counter_after_block = false
	var roll: float = randf()
	if roll >= _skill():
		_why("спарировал — упустил момент наказать (бросок %.2f ≥ умение %.2f)" % [roll, _skill()])
		return
	_why("спарировал — НАКАЖЕТ оглушённую цель (бросок %.2f < умение %.2f)" % [roll, _skill()])
	_punish_delay = randf_range(PUNISH_DELAY_MIN, PUNISH_DELAY_MAX)
	_punish_left = maxf(0.0, actor.stat(StatKeys.PARRY_STAGGER) - PUNISH_STUN_MARGIN) + _punish_delay


## Принял удар в блок: если цели ещё долго до конца отката (тяжёлый удар, Напролом), с шансом профессионализма
## бьёт в ответ, пока она не может защититься. Лёгкие удары и Серию не наказать: откат короче нашего удара.
func _consider_block_counter() -> void:
	var t := target as CombatCharacter3D
	if t == null or not is_instance_valid(t.attack_component) or not t.attack_component.is_attacking:
		return
	if _target_in_series() or _punish_left > 0.0:
		return
	var atk: MeleeAttackComponent = t.attack_component
	var left: float = (atk.weapon_data.total_duration - atk.attack_time_elapsed) / maxf(atk.attack_speed_scale, 0.1)
	if left < BLOCK_COUNTER_MIN_RECOVERY:
		return
	var roll: float = randf()
	if roll >= _skill():
		_why("принял удар в блок — не ответил, хотя цели ещё %.2f с отката (бросок %.2f ≥ умение %.2f)" % [left, roll, _skill()])
		return
	_why("принял удар в блок — ОТВЕТИТ, цели ещё %.2f с отката (бросок %.2f < умение %.2f)" % [left, roll, _skill()])
	_counter_after_block = true
	_punish_delay = randf_range(PUNISH_DELAY_MIN, PUNISH_DELAY_MAX)
	_punish_left = minf(left, PUNISH_WINDOW) + _punish_delay


## Цель ещё открыта для наказания: оглушена (после парирования) или не вышла из своего удара (после блока).
func _punish_target_open() -> bool:
	if not is_instance_valid(target):
		return false
	if "is_staggered" in target and target.is_staggered:
		return true
	return _counter_after_block and "is_attacking" in target and target.is_attacking


## Ведёт наказание: пауза → снять блок → подойти на дальность → удар. true — кадр занят наказанием.
func _process_punish(delta: float) -> bool:
	if _punish_left <= 0.0:
		return false
	_punish_left -= delta
	if not _punish_target_open() or _punish_left <= 0.0:
		_punish_left = 0.0
		_counter_after_block = false
		return false
	is_defense_pending = false
	is_dodge_pending = false
	_series_guard = false
	if _punish_delay > 0.0:
		_punish_delay -= delta
		return true
	if actor.is_blocking():
		actor.cmd_block_release()
	block_hold_timer = 0.0
	actor.cmd_set_target(target)
	var to_target := target.global_position - actor.global_position
	to_target.y = 0.0
	# Контрудар школы вместо обычного удара: окно после парирования, своя дальность.
	var followup: TechniqueData = null if _counter_after_block else _parry_followup()
	var light: bool = can_light_attack and _has_light_weapon()
	var reach: float = followup.reach if followup != null else _punish_reach(light)
	# Оглушённая цель не шагает и не уклоняется: досягаемость по стоящей (замер), а не осторожные 1.3 м
	# с подходом, за который кончается оглушение. Толчок от парирования ещё несёт её — учитываем докат (2026-12-09).
	if to_target.length() + _target_slide_away() > reach:
		actor.cmd_combat_move(0.0, 1.0, attack_approach_speed)
		return true
	var started: bool
	if followup != null:
		started = actor.technique_component.request_followup()
		if started:
			technique_chosen.emit(followup.id, true)
	else:
		started = actor.cmd_attack_light() if light else actor.cmd_attack()
	if started:
		_why("%s: %s" % ["ответ после блока" if _counter_after_block else "наказание после парирования",
			_tech_name(followup.id) if followup != null else ("лёгкая" if light else "тяжёлая")])
		_punish_left = 0.0
		_counter_after_block = false
		current_state = State.COMBAT
		_start_attack_cooldown()
		punish_started.emit()
	return true


## Дальность удара по открытой (оглушённой или занятой своим ударом) цели: замер `WeaponData.reach` с запасом.
func _punish_reach(light: bool) -> float:
	var atk: MeleeAttackComponent = actor.attack_component
	var base: float = light_strike_reach if light else strike_effective_reach
	if not is_instance_valid(atk):
		return base
	var w: WeaponData = atk.light_weapon_data if light else atk.heavy_weapon_data
	return maxf(base, _prep_reach(w)) if w != null else base


## Сколько цель ещё проскользит от ИИ по инерции (толчок, шаг назад): скорость от нас / торможение.
func _target_slide_away() -> float:
	if not (target is CharacterBody3D) or not ("stats" in target) or target.stats == null or target.stats.decel <= 0.0:
		return 0.0
	var away: Vector3 = target.global_position - actor.global_position
	away.y = 0.0
	if away.length() < 0.01:
		return 0.0
	var v: Vector3 = (target as CharacterBody3D).velocity
	v.y = 0.0
	return maxf(0.0, v.dot(away.normalized())) / target.stats.decel


## Уклон вбок (против прямого неблокируемого выпада), сторона случайна.
func _execute_side_dodge() -> void:
	var dir := DashComponent.DashDirection.LEFT if randf() < 0.5 else DashComponent.DashDirection.RIGHT
	if actor.cmd_dash(dir):
		var cd_scale: float = actor.stat(StatKeys.DASH_COOLDOWN) / maxf(actor.stat_block.get_base(StatKeys.DASH_COOLDOWN), 0.001)
		dodge_cooldown_timer = randf_range(dodge_cooldown_min, dodge_cooldown_max) * cd_scale


# --- Detection Area Signals ---

func _is_target_body(body: Node3D) -> bool:
	for group in target_groups:
		if body.is_in_group(group):
			return true
	return false


func _on_detection_area_body_entered(body: Node3D) -> void:
	if body == actor:
		return
	if _is_target_body(body):
		# Уже есть живая цель — не переключаемся, иначе target контроллера разойдётся с локом актора.
		if is_instance_valid(target) and target != body:
			return
		target = body
		if current_state == State.IDLE:
			current_state = State.CHASE


## После потери цели берёт другую живую подходящую цель, которая уже стоит в DetectionArea.
func _reacquire_target() -> void:
	var area := actor.get_node_or_null("DetectionArea") as Area3D
	if not is_instance_valid(area):
		return
	for body in area.get_overlapping_bodies():
		if body == actor or not _is_target_body(body):
			continue
		if body.has_method("is_alive") and not body.is_alive():
			continue
		target = body
		current_state = State.CHASE
		return


func _on_detection_area_body_exited(body: Node3D) -> void:
	if body == target:
		var dist := actor.global_position.distance_to(target.global_position)
		if dist >= lose_player_dist:
			target = null
			actor.cmd_clear_target()
			current_state = State.IDLE
