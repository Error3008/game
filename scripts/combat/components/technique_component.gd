class_name TechniqueComponent
extends Node
## Экипированные приёмы, откаты и исполнение. Каждый Kind обслуживает свой TechniqueHandler.
## Вызывается только через CombatCharacter3D.cmd_technique().

signal technique_started(data: TechniqueData)
## cancelled = true, если приём прервали (hit-react, stagger, смерть).
signal technique_finished(data: TechniqueData, cancelled: bool)

var actor: CombatCharacter3D = null
## id -> TechniqueData
var equipped: Dictionary = {}
## id -> оставшийся откат, с
var cooldowns: Dictionary = {}
## Слоты самостоятельных приёмов (клавиши 1–4): id или пустой StringName.
const SLOT_COUNT: int = 4
var slots: Array[StringName] = [&"", &"", &"", &""]
var _handler: TechniqueHandler = null
## Цепочка ударов (Серия): следующий удар можно начать тапом, пока не вышло окно.
var _chain_id: StringName = &""
var _chain_step: int = 0
var _chain_left: float = 0.0
## Окно ответа после удачного парирования (Контрудар): оставшиеся секунды.
var _followup_left: float = 0.0
## Секунды с момента парирования; нажатие, запомненное до followup_delay.
var _followup_since: float = 0.0
var _followup_queued: bool = false


func setup(parent_actor: CombatCharacter3D) -> void:
	actor = parent_actor


func equip(data: TechniqueData) -> void:
	if data != null and data.id != &"":
		equipped[data.id] = data


func unequip(id: StringName) -> void:
	equipped.erase(id)
	for i in SLOT_COUNT:
		if slots[i] == id:
			slots[i] = &""


## Привязывает экипированный приём к слоту (0..3); пустой id очищает слот.
func bind_slot(index: int, id: StringName) -> bool:
	if index < 0 or index >= SLOT_COUNT or (id != &"" and not equipped.has(id)):
		return false
	slots[index] = id
	return true


func use_slot(index: int) -> bool:
	if index < 0 or index >= SLOT_COUNT or slots[index] == &"":
		return false
	return actor.cmd_technique(slots[index])


## Экипированный приём с данным триггером (контекстный вызов) или null.
func find_by_trigger(trigger: StringName) -> TechniqueData:
	for data: TechniqueData in equipped.values():
		if data.trigger == trigger:
			return data
	return null


## Удачное парирование: открывает окно Контрудара, если он экипирован.
func open_followup() -> void:
	var data: TechniqueData = find_by_trigger(TechniqueData.TRIGGER_AFTER_PARRY)
	if data != null:
		_followup_left = data.followup_window
		_followup_since = 0.0
		_followup_queued = false


func followup_open() -> bool:
	return _followup_left > 0.0


## Запрос Контрудара (кнопка атаки в окне). Стартует сразу или, если клип парирования
## ещё доигрывает удар, когда пройдёт followup_delay. false — окна нет (вызывающий парирует).
func request_followup() -> bool:
	if not followup_open():
		return false
	var data: TechniqueData = find_by_trigger(TechniqueData.TRIGGER_AFTER_PARRY)
	if data == null:
		return false
	if _followup_since >= data.followup_delay and actor.cmd_technique(data.id):
		return true
	_followup_queued = true
	return true


## Ждёт ли цепочка следующего удара.
func chain_pending() -> bool:
	return _chain_id != &""


func chain_step() -> int:
	return _chain_step if _chain_id != &"" else 0


## Номер удара текущего многоударного приёма (0 — первый); −1 — приёма нет.
func current_step() -> int:
	return _handler.step if _handler != null else -1


func is_equipped(id: StringName) -> bool:
	return equipped.has(id)


func cooldown_left(id: StringName) -> float:
	return cooldowns.get(id, 0.0)


## Идёт ли приём, который держит актора на месте (приём-удар сюда не входит).
func is_busy() -> bool:
	return _handler != null and _handler.owns_actor()


func current() -> TechniqueData:
	return _handler.data if _handler != null else null


func can_use(id: StringName) -> bool:
	var data: TechniqueData = equipped.get(id)
	if data == null or not is_instance_valid(actor) or not actor.is_alive():
		return false
	if _handler != null or cooldown_left(id) > 0.0:
		return false
	if actor.is_staggered or actor.is_dashing or actor.is_attacking or actor.is_kicking \
			or actor.is_healing:
		return false
	# Действие из блока (Отбив) возможно только в обычном блоке; остальные приёмы — только вне блока.
	if data.kind == TechniqueData.Kind.BLOCK_ACTION:
		if not (is_instance_valid(actor.defense_component) and actor.defense_component.is_passive_blocking()):
			return false
	elif data.kind == TechniqueData.Kind.PARRY_FOLLOWUP:
		if _followup_left <= 0.0 or _followup_since < data.followup_delay:
			return false
	elif actor.is_blocking():
		return false
	if data.stamina_cost > 0.0 and not (is_instance_valid(actor.stamina_component) and actor.stamina_component.can_afford(data.stamina_cost)):
		return false
	if data.focus_cost > 0.0 and not (is_instance_valid(actor.focus_component) and actor.focus_component.can_afford(data.focus_cost)):
		return false
	return true


func start(id: StringName) -> bool:
	if not can_use(id):
		return false
	var data: TechniqueData = equipped[id]
	var handler := _make_handler(data.kind)
	handler.step = _chain_step if _chain_id == id else 0
	if not handler.begin(actor, data):
		return false
	if data.stamina_cost > 0.0:
		actor.stamina_component.consume(data.stamina_cost)
	if data.focus_cost > 0.0:
		actor.focus_component.consume(data.focus_cost)
	if data.cooldown > 0.0:
		cooldowns[id] = data.cooldown
	_clear_chain()
	_followup_left = 0.0
	_followup_queued = false
	_handler = handler
	technique_started.emit(data)
	return true


func cancel() -> void:
	_clear_chain()
	_followup_left = 0.0
	_followup_queued = false
	if _handler == null:
		return
	var h := _handler
	_handler = null
	h.cancel()
	technique_finished.emit(h.data, true)


## Откаты и текущий приём; тикается всегда, пока актор жив.
func update(delta: float) -> void:
	for id: StringName in cooldowns.keys():
		var left: float = cooldowns[id] - delta
		if left <= 0.0:
			cooldowns.erase(id)
		else:
			cooldowns[id] = left
	if _followup_left > 0.0:
		_followup_left = maxf(_followup_left - delta, 0.0)
		_followup_since += delta
		# Окно закрывает любое другое действие актора.
		if is_instance_valid(actor) and (actor.is_staggered or actor.is_dashing or actor.is_attacking or actor.is_kicking):
			_followup_left = 0.0
		if _followup_left <= 0.0:
			_followup_queued = false
		elif _followup_queued and _handler == null:
			var fd: TechniqueData = find_by_trigger(TechniqueData.TRIGGER_AFTER_PARRY)
			if fd != null and _followup_since >= fd.followup_delay:
				_followup_queued = false
				actor.cmd_technique(fd.id)
	if _chain_id != &"":
		_chain_left -= delta
		if _chain_left <= 0.0:
			_clear_chain()
	if _handler == null:
		return
	_handler.process(delta)
	if _handler.is_finished():
		var h := _handler
		_handler = null
		if h.step + 1 < h.data.attacks.size():
			_chain_id = h.data.id
			_chain_step = h.step + 1
			_chain_left = h.data.chain_window
		technique_finished.emit(h.data, false)
		_run_followup(h.followup)


## Действие, выбранное обработчиком при завершении (Финт: блок).
func _run_followup(action: StringName) -> void:
	if not is_instance_valid(actor) or not actor.is_alive():
		return
	if action == FeintHandler.CHOICE_BLOCK:
		actor.cmd_block_start()


## Идёт ли Финт, ждущий выбора (кнопки атаки/блока идут ему, а не обычным действиям).
func feint_active() -> bool:
	return _handler is FeintHandler and (_handler as FeintHandler).awaiting_choice()


## Сколько Финт уже висит в паузе-ожидании, с; −1 — финта нет или замах ещё не дошёл до паузы.
func feint_hold_time() -> float:
	return (_handler as FeintHandler).hold_time() if feint_active() else -1.0


## Пауза Финта держит этот удар без прерывания (лёгкий удар, флаг feint_hold_light_armor).
func feint_armors_against(info: DamageInfo) -> bool:
	return feint_active() and (_handler as FeintHandler).armors_against(info)


## Выбор после Финта: &"attack" или &"block". true — ввод принят приёмом.
func feint_input(choice: StringName) -> bool:
	return feint_active() and (_handler as FeintHandler).decide(choice)


func _clear_chain() -> void:
	_chain_id = &""
	_chain_step = 0
	_chain_left = 0.0


func reset() -> void:
	cancel()
	_clear_chain()
	cooldowns.clear()


func _make_handler(kind: TechniqueData.Kind) -> TechniqueHandler:
	match kind:
		TechniqueData.Kind.ATTACK_VARIANT:
			return AttackVariantHandler.new()
		TechniqueData.Kind.BLOCK_ACTION:
			return PushbackHandler.new()
		TechniqueData.Kind.PARRY_FOLLOWUP:
			return RiposteHandler.new()
		TechniqueData.Kind.BUFF:
			return BladeChargeHandler.new()
		TechniqueData.Kind.FEINT:
			return FeintHandler.new()
		_:
			# COMBO: свой обработчик появится вместе с приёмом.
			return TechniqueHandler.new()
