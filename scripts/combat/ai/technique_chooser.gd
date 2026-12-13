class_name AITechniqueChooser
extends RefCounted
## Выбор приёма школы для ИИ (этап 4.2): простая оценка полезности.
## Правило приёма = функция «насколько уместен сейчас» (0 — неуместен, 1 — идеален) + досягаемость + риск.
## Контроллер собирает срез ситуации (Situation) и спрашивает лучший приём. Правила конкретных приёмов
## регистрируются в _register_rules() (шаги 3–5); приём без правила ИИ сам не выбирает (только по ошибке).


## Срез ситуации для правил. Заполняет контроллер, правила только читают.
class Situation:
	extends RefCounted
	var dist: float = 0.0                 ## м до цели по горизонтали
	var target_blocking: bool = false     ## цель в блоке (любом)
	var target_attacking: bool = false    ## цель в атаке (любая фаза)
	var target_open: bool = false         ## восстановление удара/пинка, оглушение, питьё
	var target_staggered: bool = false
	var target_stamina: float = 1.0       ## доля стамины цели 0–1
	var own_stamina: float = 0.0          ## абсолютная стамина
	var own_hp: float = 1.0               ## доля HP 0–1
	var risk_taking: float = 0.5          ## тяга к риску (стиль) 0–1
	var self_blocking: bool = false       ## сам в обычном блоке
	var after_parry: bool = false         ## открыто окно ответа после своего парирования
	var target_in_series: bool = false    ## цель ведёт многоударный приём (Серия)
	var target_windup: bool = false       ## цель в замахе (до активной фазы)
	var target_unstoppable: bool = false  ## удар цели не прервать: hyper armor или неблокируемый
	var target_parrying: bool = false     ## цель в окне парирования или в штрафе за промах
	var target_dashing: bool = false
	var own_charged: bool = false         ## на клинке уже есть Заряд
	# Привычки цели (4.3, OpponentModel): доля в её действиях × профессионализм — то, что ИИ успел заметить.
	var foe_blocks: float = 0.0
	var foe_dodges_back: float = 0.0
	var foe_parries: float = 0.0
	var foe_parries_heavy: float = 0.0    ## доля своих тяжёлых замахов, которые цель парирует (× умение)
	# Может ли цель уйти рывком от удара, который начнётся сейчас (× профессионализм: новичок этого не замечает).
	var target_cornered: float = 0.0      ## рывок ей не доступен: откат, нет стамины, оглушена, пьёт, в своём ударе
	var target_escape_ready: float = 0.0  ## рывок готов и она свободна (из блока тоже уйдёт)


## Правило приёма.
class Rule:
	extends RefCounted
	var score: Callable                   ## func(data: TechniqueData, s: Situation) -> float
	var reach: float = -1.0               ## с какой дистанции бить, м; < 0 — как обычный тяжёлый удар
	var risk: float = 0.0                 ## 0 — надёжный, 1 — рискованный (risk_taking усиливает/гасит)


var rules: Dictionary = {}                ## StringName id -> Rule


func _init() -> void:
	_register_rules()


func add_rule(id: StringName, score: Callable, reach: float = -1.0, risk: float = 0.0) -> void:
	var r := Rule.new()
	r.score = score
	r.reach = reach
	r.risk = clampf(risk, 0.0, 1.0)
	rules[id] = r


func reach_of(id: StringName, default_reach: float) -> float:
	var r: Rule = rules.get(id)
	return r.reach if r != null and r.reach >= 0.0 else default_reach


## Полезность приёма с учётом риска: risk_taking 0.5 — нейтрально, 1 — рискованное ×(1+risk), 0 — ×(1−risk).
func utility(data: TechniqueData, s: Situation) -> float:
	var r: Rule = rules.get(data.id)
	if r == null or not r.score.is_valid():
		return 0.0
	var base: float = maxf(0.0, r.score.call(data, s))
	return base * (1.0 + r.risk * (2.0 * s.risk_taking - 1.0))


## Ошибка оценки: к полезности каждого варианта добавляется случайная поправка ±MISREAD × (1 − умение).
## Ветеран видит ситуацию как есть; средний путает близкие по уместности варианты; новичок иногда
## берёт и неуместное, но уместное у него всё равно выигрывает чаще. Ошибки «соседние», а не любые.
const MISREAD: float = 0.6
## Порог «действовать сейчас» для решений по ходу боя (Отбив, обрыв Серии, продолжение Финта).
const ACT_THRESHOLD: float = 0.25


static func misread(skill: float) -> float:
	return randf_range(-MISREAD, MISREAD) * (1.0 - clampf(skill, 0.0, 1.0))


## Выбор с ошибкой оценки: обычный удар тоже вариант (полезность 0 + ошибка). &"" — обычный удар.
## При умении 1 совпадает с best().
## last_scores — разбор последнего выбора для записи боя: [id, полезность, ошибка] (&"" — обычный удар).
var last_scores: Array = []


func pick(candidates: Array[TechniqueData], s: Situation, skill: float) -> StringName:
	var best_id: StringName = &""
	var plain_noise: float = misread(skill)
	var best_u: float = plain_noise
	last_scores = [[&"", 0.0, plain_noise]]
	for data: TechniqueData in candidates:
		var base: float = utility(data, s)
		var noise: float = misread(skill)
		last_scores.append([data.id, base, noise])
		var u: float = base + noise
		if u > best_u:
			best_u = u
			best_id = data.id
	return best_id


## Насколько уместно оборвать цепочку (Серию): цель подняла свежий блок — 0.5, иначе 0.
## Оценка умеренная, чтобы новичок с ошибкой оценки иногда добивал в блок (а иногда бросал без повода).
static func chain_stop_score(s: Situation) -> float:
	return 0.5 if fresh_guard(s) else 0.0


## Лучший уместный приём из кандидатов без ошибки; &"" — уместных нет (правильнее обычная атака).
func best(candidates: Array[TechniqueData], s: Situation) -> StringName:
	var best_id: StringName = &""
	var best_u: float = 0.0
	for data: TechniqueData in candidates:
		var u: float = utility(data, s)
		if u > best_u:
			best_u = u
			best_id = data.id
	return best_id


## Близко и прижат: сам в блоке, цель вплотную, своей стамины мало.
const PINNED_DIST: float = 1.2
const PINNED_STAMINA: float = 40.0
## Натиск.
const CRUSH_RISK: float = 0.5         ## Напролом читается и парируется — рискованный
const CRUSH_STAMINA: float = 30.0     ## меньше — удар выйдет «уставшим», не берём
const SERIES_REACH: float = 1.3       ## как обычная лёгкая
const SERIES_RISK: float = 0.2
const SERIES_STAMINA: float = 20.0    ## хотя бы на два удара
const FRESH_GUARD: float = 0.5        ## доля стамины цели, выше которой её блок «свежий»
## Уловки.
const LUNGE_REACH: float = 2.3
const LUNGE_RISK: float = 0.3         ## уходит дэшем, долгий откат
const FEINT_RISK: float = 0.3
const CHARGE_REACH: float = 4.0       ## заряжается с места, подходить не нужно
const CHARGE_RISK: float = 0.4        ## подготовка уязвима
const CHARGE_SAFE_DIST: float = 2.5   ## ближе — подготовку перебьют
## Привычки цели (4.3): прибавка к оценке за прочитанную привычку.
const LUNGE_VS_BACK: float = 0.6      ## дэш назад: выпад бьёт дальше обычного удара
const LUNGE_VS_BLOCK: float = 0.4     ## вечный блок: неблокируемое
const FEINT_VS_PARRY: float = 0.6     ## любитель парировать ловится на паузе Финта
const FEINT_VS_BLOCK: float = 0.3
const FEINT_VS_PARRY_HEAVY: float = 0.8  ## парирует именно тяжёлые замахи — пауза Финта ловит её прямо
const LUNGE_CORNERED: float = 0.5     ## цели некуда уйти: неблокируемый выпад дойдёт
const LUNGE_ESCAPE: float = 0.3       ## рывок у цели готов: выпад, скорее всего, уйдёт мимо


func _register_rules() -> void:
	# --- Стойка ---
	add_rule(&"riposte", _riposte)
	add_rule(&"pushback", _pushback)
	# --- Натиск ---
	add_rule(&"crush", _crush, -1.0, CRUSH_RISK)
	add_rule(&"series", _series, SERIES_REACH, SERIES_RISK)
	# --- Уловки ---
	add_rule(&"piercing_lunge", _lunge, LUNGE_REACH, LUNGE_RISK)
	add_rule(&"feint", _feint, -1.0, FEINT_RISK)
	add_rule(&"blade_charge", _blade_charge, CHARGE_REACH, CHARGE_RISK)


## Контрудар: всегда, когда открыто окно после своего парирования.
func _riposte(_d: TechniqueData, s: Situation) -> float:
	return 1.0 if s.after_parry else 0.0


## Отбив (из блока, дальность data.reach): рвёт Серию; сбивает обычный замах; отталкивает, когда прижали.
## Удар, который не прервать (Напролом, неблокируемый), Отбив не берёт.
func _pushback(d: TechniqueData, s: Situation) -> float:
	if not s.self_blocking or s.dist > d.reach or s.target_unstoppable:
		return 0.0
	if s.target_in_series:
		return 1.0
	if s.target_windup:
		return 0.6
	if s.dist < PINNED_DIST and s.own_stamina < PINNED_STAMINA:
		return 0.5
	return 0.0


## Свежий блок цели: стамины больше половины — ломать рано, удары уйдут в блок или в парирование.
static func fresh_guard(s: Situation) -> bool:
	return s.target_blocking and s.target_stamina > FRESH_GUARD


## Напролом (тяжёлый, не прерывается): размен ударами. Лучше всего в замах цели (его удар не собьёт),
## годится как основной тяжёлый; в свежий блок — нет. Рискованный (парирование сбивает) — risk_taking решает.
func _crush(_d: TechniqueData, s: Situation) -> float:
	if s.own_stamina < CRUSH_STAMINA or fresh_guard(s):
		return 0.0
	if s.target_attacking and not s.target_open:
		return 0.8
	if s.target_blocking:
		return 0.2
	return 0.5


## Серия (три лёгких): добивает открытую цель (восстановление, оглушение, питьё) и выжимает
## уставший блок до слома; в свежий блок — нет (обрежут парированием или Отбивом).
func _series(_d: TechniqueData, s: Situation) -> float:
	if s.own_stamina < SERIES_STAMINA or fresh_guard(s):
		return 0.0
	if s.target_open or s.target_staggered:
		return 1.0
	if s.target_blocking or s.target_stamina <= FRESH_GUARD:
		return 0.8
	return 0.35


## Колющий выпад (неблокируемый): главный ответ на постоянный блок; иначе просто сильный удар издали.
## Привычки: дэшит назад или вечно блокирует — выпад чаще.
## Уйти от него можно только рывком: цель без рывка (откат, стамина, оглушение, свой удар) — выпад уместнее,
## рывок готов — реже (замечает профессионал, новичок бьёт как раньше; вечного блокировщика штраф почти не трогает).
func _lunge(_d: TechniqueData, s: Situation) -> float:
	# Привычка блокировать гасит штраф: кто встречает удары блоком, от выпада скорее не уйдёт.
	var escape: float = LUNGE_CORNERED * s.target_cornered \
			- LUNGE_ESCAPE * s.target_escape_ready * (1.0 - minf(1.0, s.foe_blocks))
	if s.target_blocking:
		return clampf(1.0 + escape, 0.0, 1.0)
	var habit: float = LUNGE_VS_BACK * s.foe_dodges_back + LUNGE_VS_BLOCK * s.foe_blocks
	if s.target_open or s.target_staggered:
		return clampf(0.5 + habit + escape, 0.0, 1.0)
	return clampf(0.3 + habit + escape, 0.0, 1.0)


## Финт: против защитника, который ждёт удар (в блоке, будет парировать или уходить); в нейтрали — изредка.
## Против уставшего блока лучше давить (Серия), а не обманывать. Привычка парировать или блокировать — чаще.
func _feint(_d: TechniqueData, s: Situation) -> float:
	if s.target_open or s.target_staggered:
		return 0.0
	var parry: float = maxf(FEINT_VS_PARRY * s.foe_parries, FEINT_VS_PARRY_HEAVY * s.foe_parries_heavy)
	var habit: float = parry + FEINT_VS_BLOCK * s.foe_blocks
	if fresh_guard(s):
		return minf(1.0, 0.7 + habit)
	return minf(1.0, 0.25 + habit)


## Заряд клинка: на дистанции, пока цель не давит; второй раз поверх заряда — нет.
func _blade_charge(_d: TechniqueData, s: Situation) -> float:
	if s.own_charged:
		return 0.0
	if s.dist < CHARGE_SAFE_DIST:
		return 0.6 if s.target_staggered else 0.0
	if s.target_attacking and not s.target_open:
		return 0.0
	return 0.5
