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
enum Threat { NORMAL, UNBLOCKABLE, HYPER_ARMOR, SERIES, HEAVY, LIGHT }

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

## Контакт клинка — чуть позже открытия хитбокса (окно хитбокса начинается в windup_time).
const PARRY_IMPACT_OFFSET: float = 0.05
## Доля окна парирования, которая приходится ДО момента удара (остаток — после).
const PARRY_LEAD_FRACTION: float = 0.6
## Множитель времени реакции у новобранца (профессионализм 0) и ветерана (1), между ними — линейно.
const REACTION_MULT_NOVICE: float = 1.3
const REACTION_MULT_EXPERT: float = 0.8
## Разброс (±с) начала окна парирования у новобранца и ветерана.
const PARRY_JITTER_NOVICE: float = 0.08
const PARRY_JITTER_EXPERT: float = 0.02
## Сколько ещё держать блок после последнего удара Серии (с).
const SERIES_GUARD_TAIL: float = 0.3
## Пауза перед наказанием после парирования (с): осознать успех и снять блок.
const PUNISH_DELAY_MIN: float = 0.08
const PUNISH_DELAY_MAX: float = 0.15
## Сколько после парирования ещё пытаться наказать (оглушение от парирования 0.8 с).
const PUNISH_WINDOW: float = 0.7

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
## Наказание после своего парирования: пауза до удара и остаток окна (≤0 — нет наказания).
var _punish_delay: float = 0.0
var _punish_left: float = 0.0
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
const DODGER_LIGHT_BIAS: float = 0.6    ## против любителя дэшей доля лёгких тянется к 1 на это × чтение
const DODGER_CLOSE_IN: float = 0.25     ## против дэшей назад полоса дистанции короче на это × чтение


func _ready() -> void:
	actor = get_parent() as CombatCharacter3D
	if not is_instance_valid(actor):
		push_error("[EnemyAIController] Parent node must be a CombatCharacter3D!")
		return

	attack_cooldown_timer = randf_range(1.5, 3.5)
	_plan_next_attack()
	_setup_detection_area()
	actor.hit_received.connect(_on_actor_hit_received)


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


## Бросает кубик: лёгкая или тяжёлая атака в следующий раз.
func _plan_next_attack() -> void:
	var light_p: float = _p(AIParams.LIGHT_ATTACK_CHANCE, light_attack_chance)
	var dodges: float = _dodge_read()
	if dodges > 0.0:
		# Против любителя дэшей — короткий замах (под него труднее уклониться, промах дешевле).
		light_p = lerpf(light_p, 1.0, dodges * DODGER_LIGHT_BIAS)
	_planned_light = can_light_attack and randf() <= light_p
	# Без характера initiative = 1: кубик не бросаем, чтобы не сдвигать поток случайных чисел.
	var ini: float = _p(AIParams.INITIATIVE, initiative)
	_wait_for_opening = ini < 1.0 and randf() >= ini
	_patience_left = initiative_patience
	_planned_technique = &""
	_technique_rolled = false


## Можно ли начинать атаку сейчас: инициативный — всегда, терпеливый — в окно цели или когда кончилось терпение.
func _ready_to_initiate(delta: float) -> bool:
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
	_plan_next_attack()


## Лёгкая ли будет ближайшая атака: по плану или вынужденно, если на тяжёлую не хватает стамины.
func _use_light_attack() -> bool:
	if not can_light_attack or not _has_light_weapon():
		return false
	if _planned_light:
		return true
	var atk: MeleeAttackComponent = actor.attack_component
	if actor.stamina_component and is_instance_valid(atk) and is_instance_valid(atk.heavy_weapon_data):
		return not actor.stamina_component.can_afford(atk.heavy_weapon_data.stamina_cost)
	return false


func _has_light_weapon() -> bool:
	return is_instance_valid(actor.attack_component) and is_instance_valid(actor.attack_component.light_weapon_data)


func _planned_strike_reach() -> float:
	_roll_technique(_flat_dist_to_target())
	if _planned_technique != &"":
		return technique_chooser.reach_of(_planned_technique, strike_effective_reach)
	return light_strike_reach if _use_light_attack() else strike_effective_reach


func _execute_planned_attack() -> bool:
	if _planned_technique != &"":
		var id := _planned_technique
		_planned_technique = &""
		if actor.cmd_technique(id):
			var data: TechniqueData = actor.technique_component.equipped.get(id)
			_chain_technique = id if data != null and data.attacks.size() > 1 else &""
			_chain_misread = AITechniqueChooser.misread(_skill())
			if data != null and data.kind == TechniqueData.Kind.FEINT:
				_feint_bluff = false
				_feint_misread = {}
				for c: StringName in FEINT_CHOICES:
					_feint_misread[c] = AITechniqueChooser.misread(_skill())
			return true
		# Приём стал недоступен (откат, запал) — обычный удар.
	if _use_light_attack():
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
	return s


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
		if randf() >= _p(AIParams.TECHNIQUE_CHANCE, technique_chance):
			_block_action_plan = 3
		else:
			_block_action_plan = 1
			_block_misread = AITechniqueChooser.misread(_skill())
	if _block_action_plan == 3:
		return false
	var s := _situation(_flat_dist_to_target())
	if s.dist > data.reach:
		return false
	var u: float = technique_chooser.utility(data, s)
	if u + _block_misread <= AITechniqueChooser.ACT_THRESHOLD:
		return false
	if actor.cmd_technique(data.id):
		technique_chosen.emit(data.id, u > AITechniqueChooser.ACT_THRESHOLD)
		_block_action_plan = 3
		return true
	return false


## Один раз за цикл атаки решает, будет ли вместо обычного удара приём школы.
## С шансом technique_chance (стиль) берётся за приём; какой — по правилам с ошибкой оценки, которая
## растёт с падением профессионализма (ветеран — лучший, средний путает близкие, новичок ошибается чаще).
## Без школы кубик не бросается (поток случайных чисел старых тестов не меняется).
func _roll_technique(dist: float) -> void:
	if _technique_rolled:
		return
	_technique_rolled = true
	_planned_technique = &""
	_planned_ideal = false
	var candidates := _technique_candidates()
	if candidates.is_empty():
		return
	if randf() >= _p(AIParams.TECHNIQUE_CHANCE, technique_chance):
		return
	var s := _situation(dist)
	_planned_technique = technique_chooser.pick(candidates, s, _skill())
	_planned_ideal = _planned_technique == technique_chooser.best(candidates, s)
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
	var stop: float = AITechniqueChooser.chain_stop_score(_situation(_flat_dist_to_target()))
	if stop + _chain_misread > AITechniqueChooser.ACT_THRESHOLD:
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
	if choice == FEINT_BLUFF:
		_feint_bluff = true  # молчим — пауза кончится блефом
	elif choice != &"":
		tc.feint_input(choice)


## Уместность вариантов Финта сейчас (без ошибки): 1 — правильный, остальные 0; пусто — ждём реакции цели.
func _feint_scores(tc: TechniqueComponent) -> Dictionary:
	if not (target is CombatCharacter3D):
		return {}
	var s := _situation(_flat_dist_to_target())
	if s.target_attacking and not s.target_open:
		return {FeintHandler.CHOICE_BLOCK: 1.0}
	if s.target_parrying or s.target_dashing:
		return {FeintHandler.CHOICE_ATTACK: 1.0}
	var data: TechniqueData = tc.current()
	var hold: float = tc.feint_hold_time()
	if data == null or hold < 0.0 or hold < data.feint_hold_min:
		return {}
	return {FEINT_BLUFF: 1.0} if s.target_blocking else {FeintHandler.CHOICE_ATTACK: 1.0}


## Хочет ли ИИ сейчас лечиться: HP ниже порога, есть заряд, нет паузы после неудачного отступления.
func _wants_heal() -> bool:
	if is_dummy or not can_heal_self or _heal_retry_timer > 0.0:
		return false
	var hc: HealComponent = actor.heal_component
	if not is_instance_valid(hc) or not hc.can_heal():
		return false
	if actor.max_health <= 0.0:
		return false
	return actor.current_health / actor.max_health < _p(AIParams.HEAL_HP_THRESHOLD, heal_hp_threshold)


## Лечение: питьё на безопасной дистанции, иначе отступление. true = кадр занят лечением.
func _process_heal(dist: float, delta: float) -> bool:
	if not _wants_heal():
		_heal_retreat_elapsed = 0.0
		return false
	if actor.is_blocking():
		actor.cmd_block_release()
	if dist >= _p(AIParams.HEAL_SAFE_DISTANCE, heal_safe_distance):
		_heal_retreat_elapsed = 0.0
		return actor.cmd_heal()
	_heal_retreat_elapsed += delta
	if _heal_retreat_elapsed > heal_retreat_timeout:
		# Оторваться не вышло: деремся дальше, повторим попытку позже.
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
			or actor.is_using_technique:
		is_dodge_pending = false
		is_defense_pending = false
		return

	if _process_chain():
		return

	if _heal_retry_timer > 0.0:
		_heal_retry_timer -= delta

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

	# Серия: держим блок, пока цель продолжает цепочку
	# (пока блок ещё ждёт задержки реакции, флаг не сбрасываем)
	if _series_guard and not is_defense_pending:
		if actor.is_blocking() and is_instance_valid(target) and (_target_in_series() or target.is_attacking):
			block_hold_timer = maxf(block_hold_timer, SERIES_GUARD_TAIL)
		else:
			_series_guard = false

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
	actor.cmd_move(dir, true)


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

	# Counter-kick against turtling player holding block
	if not is_dummy and can_kick and kick_cooldown_timer <= 0.0 and dist <= kick_trigger_dist:
		var is_player_blocking: bool = false
		if target.has_method("is_blocking"):
			is_player_blocking = target.is_blocking()
		elif "defense_component" in target and is_instance_valid(target.defense_component):
			is_player_blocking = target.defense_component.is_blocking()

		if is_player_blocking and not actor.is_attacking and not actor.is_kicking:
			if randf() <= _p(AIParams.KICK_CHANCE, kick_chance_on_blocking_player):
				if actor.is_blocking():
					actor.cmd_block_release()
				actor.cmd_kick()
				kick_cooldown_timer = _roll_scaled(AIParams.KICK_COOLDOWN, kick_cooldown_min, kick_cooldown_max)
				return

	# Dodge / block reaction check
	if _check_dodge_reaction(dist):
		return

	# Healing: drink a flask when low on HP (retreat first if the target is too close)
	if _process_heal(dist, delta):
		return

	# Attack decision
	attack_cooldown_timer -= delta
	if attack_cooldown_timer <= 0.0 and not _holding_attack() and (is_dummy or _ready_to_initiate(delta)):
		if is_dummy:
			if dummy_can_attack and not actor.is_attacking:
				actor.cmd_attack()
				_start_attack_cooldown()
			return
		else:
			if dist <= _planned_strike_reach():
				if not actor.is_attacking:
					_execute_planned_attack()
					_start_attack_cooldown()
					combat_action_timer = randf_range(0.8, 1.8)
				return
			elif dist <= _approach_start_dist():
				current_state = State.ATTACK_APPROACH
				approach_time_elapsed = 0.0
				return

	if is_dummy:
		actor.cmd_combat_move(0.0, 0.0)
		return

	# Tactical distance management (полоса дистанции масштабируется характером)
	if dist < _band(ideal_combat_dist_min):
		actor.cmd_combat_move(0.0, -1.0)
	elif dist > _band(ideal_combat_dist_max):
		actor.cmd_combat_move(0.0, 1.0)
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
		actor.cmd_block_start()
		block_hold_timer = randf_range(block_duration_min, block_duration_max)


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
		current_state = State.COMBAT
		return

	approach_time_elapsed += delta

	if dist <= _planned_strike_reach() and not _holding_attack():
		_execute_planned_attack()
		current_state = State.COMBAT
		_start_attack_cooldown()
		combat_action_timer = randf_range(0.8, 1.8)
		return

	if approach_time_elapsed >= attack_approach_timeout:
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
		return false

	# Серия: уже стоим в блоке до её конца — на следующие удары не дёргаемся
	if _series_guard and actor.is_blocking():
		_has_reacted_to_attack = true
		return true

	if _has_reacted_to_attack:
		return false

	# Target is attacking: check threat range
	if dist > dodge_trigger_distance:
		return false

	_has_reacted_to_attack = true
	_current_threat = _classify_threat()
	_ideal_this_swing = _current_threat != Threat.NORMAL and randf() < _skill()
	var delay := _roll_reaction_delay()
	var action: int = _ideal_action(_current_threat) if _ideal_this_swing else _habit_action()
	defense_reaction.emit(_current_threat, _ideal_this_swing, action)
	if action == 0:
		return false
	if action == 3:
		delay = maxf(delay, _parry_start_delay())
	if action == 2 and _current_threat == Threat.SERIES and _ideal_this_swing:
		_series_guard = true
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


func _can_dash_now() -> bool:
	return can_dodge and is_instance_valid(actor.dash_component) and actor.dash_component.can_dash()


## Идеальный ответ по таблице 4.1 (0 = ничего: правильнее не делать ничего, чем сделать неверно).
func _ideal_action(threat: Threat) -> int:
	match threat:
		Threat.UNBLOCKABLE:
			# Только уйти, вбок: выпад прямой и длинный. Дэша нет — блок всё равно бесполезен.
			return 4 if _can_dash_now() else 0
		Threat.HYPER_ARMOR:
			# Парирование сбивает Напролом, уклон уводит; простой блок — нет.
			return _parry_or_dodge()
		Threat.HEAVY:
			# Длинный замах легко поймать: парирование (с наказанием) или уклон.
			return _parry_or_dodge()
		Threat.LIGHT:
			# Блок лёгкого стоит 15 стамины, уклон 25 и откат: блок выгоднее.
			if can_block:
				return 2
			return 1 if _can_dash_now() else 0
		Threat.SERIES:
			return 2 if can_block else 0
	return _habit_action()


## Парирование или уклон (доля — parry_over_dodge, база 50/50); что-то одно, если второе недоступно (0 — ничего).
func _parry_or_dodge() -> int:
	var can_parry: bool = can_block
	var can_evade: bool = _can_dash_now()
	if can_parry and can_evade:
		return 3 if randf() < _p(AIParams.PARRY_OVER_DODGE, parry_over_dodge) else 1
	if can_parry:
		return 3
	return 1 if can_evade else 0


## Привычная реакция по шансам (старая логика): на обычный удар — норма, на особую угрозу — ошибка.
func _habit_action() -> int:
	var eff_dodge_chance: float = _p(AIParams.DODGE_CHANCE, dodge_chance)
	var wants_dodge: bool = can_dodge and (randf() <= eff_dodge_chance)
	var effective_cooldown := 0.0 if eff_dodge_chance >= 0.99 else dodge_cooldown_timer
	var can_dash_now: bool = is_instance_valid(actor.dash_component) and actor.dash_component.can_dash()
	if wants_dodge and effective_cooldown <= 0.0 and can_dash_now:
		return 1
	if can_block and (randf() <= _p(AIParams.BLOCK_CHANCE, block_chance)):
		return 3 if randf() <= _p(AIParams.PARRY_CHANCE, parry_chance) else 2
	return 0


## Не начинать свою атаку: профи не бьёт в замах Напролома (его не перебить, только обменяться).
func _holding_attack() -> bool:
	return _ideal_this_swing and _current_threat == Threat.HYPER_ARMOR \
		and is_instance_valid(target) and target.is_attacking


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
	var impact_weapon_time: float = atk.weapon_data.windup_time + PARRY_IMPACT_OFFSET
	var remaining: float = (impact_weapon_time - atk.attack_time_elapsed) / scale
	var window: float = actor.stat(StatKeys.PARRY_WINDOW)
	var jitter: float = lerpf(PARRY_JITTER_NOVICE, PARRY_JITTER_EXPERT, _skill())
	return maxf(0.0, remaining - window * PARRY_LEAD_FRACTION + randf_range(-jitter, jitter))


func _execute_pending_defense() -> void:
	if not is_instance_valid(actor) or not actor.is_alive():
		return
	if actor.is_staggered or actor.is_dashing or actor.is_attacking or actor.is_kicking:
		return

	match pending_defense_action:
		1:
			_execute_random_dodge()
		4:
			_execute_side_dodge()
		2:
			# Passive block (hold guard)
			actor.cmd_block_start()
			block_hold_timer = randf_range(block_duration_min, block_duration_max)
		3:
			# Block + active parry window
			actor.cmd_block_start()
			actor.cmd_parry()
			block_hold_timer = randf_range(block_duration_min, block_duration_max)


func _execute_random_dodge() -> void:
	var roll := randf()
	var back: float = _p(AIParams.DODGE_BACK_BIAS, dodge_back_bias)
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
	return "читает (умение %.2f): блок %.2f  парир %.2f\nдэш назад %.2f  вбок %.2f  лёгк %.2f  тяж %.2f" % [
		_skill(), _read(H.BLOCK), _read(H.PARRY), _read(H.DODGE_BACK), _read(H.DODGE_SIDE),
		_read(H.LIGHT), _read(H.HEAVY)]


## Прочитанная тяга к дэшам (назад и вбок).
func _dodge_read() -> float:
	return minf(1.0, _read(OpponentModel.Habit.DODGE_BACK) + _read(OpponentModel.Habit.DODGE_SIDE))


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
	if _dash_punish_delay > 0.0:
		_dash_punish_delay -= delta
	if _dash_punish_left > 0.0:
		_dash_punish_left -= delta
	if is_dummy:
		return
	var dashing: bool = t != null and t.is_dashing
	if dashing and not _target_was_dashing:
		_on_target_dash()
	_target_was_dashing = dashing
	# Цель выдохлась (стамины меньше цены дэша): с шансом профессионализма — бить, не дожидаясь перезарядки.
	var winded: bool = _target_winded()
	if winded and not _target_was_winded and randf() < _skill():
		attack_cooldown_timer = minf(attack_cooldown_timer, 0.0)
	_target_was_winded = winded


## Цель начала дэш: чем привычнее ей дэш (и чем внимательнее ИИ), тем вероятнее погоня за ударом в откат.
func _on_target_dash() -> void:
	var chance: float = clampf(_dodge_read() * DASH_PUNISH_GAIN, 0.0, 1.0)
	if chance <= 0.0 or randf() >= chance:
		return
	_dash_punish_delay = _roll_reaction_delay()
	_dash_punish_left = DASH_PUNISH_WINDOW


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
	var use_lunge: bool = is_instance_valid(tc) and tc.equipped.has(lunge) and tc.can_use(lunge) \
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
		_dash_punish_left = 0.0
		current_state = State.COMBAT
		_start_attack_cooldown()
		dash_punish_started.emit(lunge if use_lunge else &"")
	return true


func _on_actor_hit_received(info: DamageInfo, result: Dictionary) -> void:
	if is_dummy or not result.get("was_parried", false):
		return
	if info == null or info.attacker != target:
		return
	if randf() >= _skill():
		return
	_punish_delay = randf_range(PUNISH_DELAY_MIN, PUNISH_DELAY_MAX)
	_punish_left = PUNISH_WINDOW + _punish_delay


## Ведёт наказание: пауза → снять блок → подойти на дальность → удар. true — кадр занят наказанием.
func _process_punish(delta: float) -> bool:
	if _punish_left <= 0.0:
		return false
	_punish_left -= delta
	var stunned: bool = is_instance_valid(target) and "is_staggered" in target and target.is_staggered
	if not stunned or _punish_left <= 0.0:
		_punish_left = 0.0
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
	var followup: TechniqueData = _parry_followup()
	var light: bool = can_light_attack and _has_light_weapon()
	var reach: float = followup.reach if followup != null else (light_strike_reach if light else strike_effective_reach)
	if to_target.length() > reach:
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
		_punish_left = 0.0
		current_state = State.COMBAT
		_start_attack_cooldown()
		punish_started.emit()
	return true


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
