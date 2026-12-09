class_name TechniqueDrill
extends Node3D
## Тренажёр приёмов: актор-манекен в цикле исполняет выбранный приём, игрок отрабатывает ответ.
## Переключение приёма: «,» — предыдущий, «.» — следующий. Список приёмов — TechniqueLoadout.
## «/» — режим «Парирование»: манекен стоит в блоке и идеально парирует каждый удар цели,
## рассчитывая окно по замаху в момент его начала (как человек, который «прочитал» замах). Проверка Финта.
## Ещё раз «/» — режим «Контратака»: манекен стоит в блоке, а увидев замах цели, зависший в паузе
## (пауза Финта), снимает блок и бьёт лёгкой. Проверка выбора «блок» из Финта. Ещё раз «/» — к приёмам.
## Приёмы с условием старта: Отбив (из блока) — манекен держит блок и толкает по таймеру;
## Контрудар (после парирования) — манекен в блоке парирует удар цели и отвечает Контрударом.

@export var interval: float = 3.0
## Режим «Парирование»: окно открывается так, чтобы удар пришёлся на эту долю окна.
@export var parry_lead_fraction: float = 0.5
## Контакт клинка чуть позже начала активной фазы (время оружия), как у ИИ.
@export var parry_impact_offset: float = 0.05
## Режим «Контратака»: задержка от начала паузы замаха цели до удара манекена, с.
@export var counter_reaction: float = 0.1

enum Mode { TECHNIQUES, PARRY, COUNTER }
var mode: Mode = Mode.TECHNIQUES
## Замах цели уже прочитан (одна реакция на один удар).
var _read_swing: bool = false
## Секунды до нажатия парирования; < 0 — не запланировано.
var _parry_in: float = -1.0
## Секунды до контратаки; < 0 — не запланирована.
var _counter_in: float = -1.0

var actor: CombatCharacter3D = null
var techniques: Array[TechniqueData] = []
var index: int = 0
var _timer: float = 1.5
var _label: Label3D = null


func setup(drill_actor: CombatCharacter3D, list: Array[TechniqueData]) -> void:
	actor = drill_actor
	techniques = list
	TechniqueLoadout.give(actor, techniques)
	_label = Label3D.new()
	_label.font_size = 64
	_label.pixel_size = 0.01
	_label.outline_size = 12
	_label.billboard = BaseMaterial3D.BILLBOARD_ENABLED
	_label.no_depth_test = true
	add_child(_label)
	_label.position = drill_actor.position + Vector3(0.0, 3.0, 0.0)
	_update_label()


func current() -> TechniqueData:
	return techniques[index] if not techniques.is_empty() else null


func select(step: int) -> void:
	if techniques.is_empty():
		return
	index = posmod(index + step, techniques.size())
	_timer = 1.0
	_read_swing = false
	_parry_in = -1.0
	_sync_guard()
	_update_label()


func _unhandled_input(event: InputEvent) -> void:
	if event is InputEventKey and event.pressed and not event.echo:
		match (event as InputEventKey).physical_keycode:
			KEY_COMMA:
				select(-1)
			KEY_PERIOD:
				select(1)
			KEY_SLASH:
				set_mode(((mode + 1) % Mode.size()) as Mode)


func set_mode(new_mode: Mode) -> void:
	mode = new_mode
	_read_swing = false
	_parry_in = -1.0
	_counter_in = -1.0
	_timer = 1.0
	_sync_guard()
	_update_label()


## Нужен ли манекену постоянный блок: режимы Парирование/Контратака и приёмы, стартующие из блока/парирования.
func _needs_guard() -> bool:
	if mode != Mode.TECHNIQUES:
		return true
	var data := current()
	return data != null and data.kind in [TechniqueData.Kind.BLOCK_ACTION, TechniqueData.Kind.PARRY_FOLLOWUP]


func _sync_guard() -> void:
	if not is_instance_valid(actor):
		return
	var guard := _needs_guard()
	actor.set("dummy_always_block", guard)
	if not guard:
		actor.cmd_block_release()


func _physics_process(delta: float) -> void:
	if mode == Mode.PARRY:
		_process_parry(delta)
		return
	if mode == Mode.COUNTER:
		_process_counter(delta)
		return
	var data := current()
	if data == null or not is_instance_valid(actor) or not actor.is_alive():
		return
	# Контрудар: только после своего удачного парирования — парируем удар цели и сразу отвечаем.
	if data.kind == TechniqueData.Kind.PARRY_FOLLOWUP:
		_process_parry(delta)
		if actor.technique_component.followup_open():
			actor.cmd_technique(data.id)
		return
	# Отбив стартует из блока: блок держит ИИ манекена (dummy_always_block), здесь только таймер.
	# Цепочка (Серия): пока открыто окно, манекен сразу «тапает» следующий удар.
	if data.attacks.size() > 1 and actor.technique_component.chain_pending():
		if actor.cmd_technique(data.id):
			_timer = interval
		return
	_timer -= delta
	if _timer <= 0.0:
		if actor.cmd_technique(data.id):
			_timer = interval
		else:
			_timer = 0.3 # занят или откат: повторить скоро


## Режим «Парирование»: на старте замаха цели планирует парирование под момент удара.
## Реакция одна на взмах и по таймингу начала замаха: Финт (блеф/ускорение) её обманывает.
func _process_parry(delta: float) -> void:
	if not is_instance_valid(actor) or not actor.is_alive():
		return
	var target: CombatCharacter3D = actor.current_target as CombatCharacter3D
	if not is_instance_valid(target) or not is_instance_valid(target.attack_component):
		return
	var atk: MeleeAttackComponent = target.attack_component
	if not atk.is_attacking:
		_read_swing = false
	elif not _read_swing and is_instance_valid(atk.weapon_data):
		_read_swing = true
		var speed: float = maxf(atk.attack_speed_scale, 0.1)
		var impact: float = (atk.weapon_data.windup_time + parry_impact_offset - atk.attack_time_elapsed) / speed
		_parry_in = maxf(0.0, impact - actor.stat(StatKeys.PARRY_WINDOW) * parry_lead_fraction)
	if _parry_in >= 0.0:
		_parry_in -= delta
		if _parry_in <= 0.0:
			_parry_in = -1.0
			actor.cmd_parry()


## Режим «Контратака»: замах цели завис (скорость атаки 0 — пауза Финта) -> снять блок и ударить лёгкой.
## Одна реакция на взмах; после удара манекен сам снова встаёт в блок (dummy_always_block).
func _process_counter(delta: float) -> void:
	if not is_instance_valid(actor) or not actor.is_alive():
		return
	var target: CombatCharacter3D = actor.current_target as CombatCharacter3D
	if not is_instance_valid(target) or not is_instance_valid(target.attack_component):
		return
	var atk: MeleeAttackComponent = target.attack_component
	if not atk.is_attacking:
		_read_swing = false
	elif not _read_swing and is_zero_approx(atk.attack_speed_scale):
		_read_swing = true
		_counter_in = counter_reaction
	if _counter_in >= 0.0:
		_counter_in -= delta
		if _counter_in <= 0.0:
			_counter_in = -1.0
			actor.cmd_block_release()
			actor.cmd_attack_light()


func _update_label() -> void:
	if mode == Mode.PARRY:
		_label.text = "Режим: ПАРИРОВАНИЕ (парирует каждый удар по замаху)\n[/] режим контратаки"
		return
	if mode == Mode.COUNTER:
		_label.text = "Режим: КОНТРАТАКА (бьёт в паузу финта, ставь блок)\n[/] вернуться к приёмам"
		return
	var data := current()
	var hint := ""
	if data != null and data.kind == TechniqueData.Kind.PARRY_FOLLOWUP:
		hint = "\nУдарь его: спарирует и ответит"
	elif data != null and data.kind == TechniqueData.Kind.BLOCK_ACTION:
		hint = "\nДержит блок, толкает каждые %.0f с" % interval
	_label.text = "Приём: нет (resources/techniques пуст)" if data == null \
			else "Приём %d/%d: %s\n[,] назад  [.] вперёд  [/] режим парирования" % [index + 1, techniques.size(), data.display_name if data.display_name != "" else String(data.id)] + hint
