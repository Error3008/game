class_name FightRecorder
extends Node
## Запись боя двух актёров в текстовый лог (logs/fights/ГГГГ-ММ-ДД_ЧЧ-ММ-СС.log), чтобы потом прочитать бой
## целиком: кто что сделал, чем кончился каждый удар и ПОЧЕМУ ИИ так решил (сигнал decision контроллера).
## Не привязан к площадке: start(a, b) с любыми CombatCharacter3D (дуэль, bot_duel, мир).
## Время — игровое (с замедлениями CombatFeedback). F9 — отметка «здесь странно» в логе.
## Строки: «время  КТО  действие/исход», мысли ИИ — «ИИ ▸ ...», срезы состояния — «──».

const LOG_DIR: String = "res://logs/fights"
## Как часто писать срез состояния (дистанция, HP, стамина, что ИИ прочитал), с.
@export var snapshot_interval: float = 3.0
## Если бойцы разошлись дальше (игрок ушёл порталом), запись заканчивается.
@export var abandon_distance: float = 30.0
## Клавиша отметки.
@export var mark_key: Key = KEY_F9

var recording: bool = false
var path: String = ""
var _file: FileAccess = null
var _t: float = 0.0
var _snapshot_left: float = 0.0
var _actors: Array = []              ## [CombatCharacter3D, CombatCharacter3D]; бот может быть удалён
var _labels: Dictionary = {}        ## actor -> "ТЫ"/"ВРАГ"
var _ai: Dictionary = {}            ## actor -> EnemyAIController (если есть)
var _stats: Dictionary = {}         ## actor -> Dictionary счётчиков
var _swing_hit: Dictionary = {}     ## actor -> попал ли текущий взмах (для «мимо»)
var _swing_reached_recovery: Dictionary = {}
var _state: Dictionary = {}         ## actor -> что делал на прошлом тике (для строки удара)
var _stamina: Dictionary = {}       ## actor -> стамина на прошлом тике (сколько снял удар в блок)
var _blocking: Dictionary = {}
var _marks: int = 0
var _conns: Array = []              ## [Signal, Callable] для отписки


## Начать запись боя a против b. Подписи — как называть бойцов в логе.
func start(a: CombatCharacter3D, b: CombatCharacter3D, label_a: String = "ТЫ", label_b: String = "ВРАГ", where: String = "") -> void:
	if recording:
		stop("новый бой")
	if not is_instance_valid(a) or not is_instance_valid(b):
		return
	var dir_abs: String = ProjectSettings.globalize_path(LOG_DIR)
	DirAccess.make_dir_recursive_absolute(dir_abs)
	var stamp: String = Time.get_datetime_string_from_system().replace("T", "_").replace(":", "-")
	path = dir_abs.path_join(stamp + ".log")
	var n: int = 2
	while FileAccess.file_exists(path):   # два боя в одну секунду — не затирать первый
		path = dir_abs.path_join("%s_%d.log" % [stamp, n])
		n += 1
	_file = FileAccess.open(path, FileAccess.WRITE)
	if _file == null:
		push_error("FightRecorder: не открыть %s (%s)" % [path, error_string(FileAccess.get_open_error())])
		return
	recording = true
	_t = 0.0
	_snapshot_left = 0.0
	_marks = 0
	_actors = [a, b]
	_labels = {a: label_a, b: label_b}
	_ai.clear()
	for c: CombatCharacter3D in _actors:
		_stats[c] = {}
		_swing_hit[c] = false
		_swing_reached_recovery[c] = false
		_state[c] = _state_of(c)
		_stamina[c] = _stamina_of(c)
		_blocking[c] = c.is_blocking()
		_connect(c.action_started, _on_action.bind(c))
		_connect(c.hit_received, _on_hit.bind(c))
		_connect(c.hit_dealt, _on_dealt.bind(c))
		_connect(c.staggered, _on_staggered.bind(c))
		_connect(c.attack_phase_changed, _on_phase.bind(c))
		_connect(c.character_died, _on_died.bind(c))
		if is_instance_valid(c.status_component):
			_connect(c.status_component.burn_ticked, _on_burn.bind(c))
		if is_instance_valid(c.posture_component):
			_connect(c.posture_component.posture_broken, _on_posture_broken.bind(c))
		var ai := c.get_node_or_null("EnemyAIController") as EnemyAIController
		if ai != null:
			_ai[c] = ai
			ai.explain = true
			_connect(ai.decision, _on_decision.bind(c))
	_raw("=== Бой%s: %s ===" % [(" (" + where + ")") if where != "" else "", Time.get_datetime_string_from_system(false, true)])
	for c: CombatCharacter3D in _actors:
		_raw("  %s: %s" % [_labels[c], _describe(c)])
	_raw("  Строки: время  КТО  событие. «ИИ ▸» — решение ИИ и его причина. «──» — срез состояния. F9 — отметка.")
	_raw("")
	_snapshot()
	print("[FightRecorder] запись боя: ", path)


## Закончить запись: итог по счётчикам, закрыть файл.
func stop(reason: String) -> void:
	if not recording:
		return
	recording = false
	_snapshot()
	_raw("")
	_raw("=== Конец: %s, %.1f с ===" % [reason, _t])
	for c: Variant in _actors:
		if is_instance_valid(c):
			_raw("  %s: %s" % [_labels[c], _summary(c as CombatCharacter3D)])
			if _ai.has(c) and is_instance_valid(_ai[c]):
				_raw("  %s в конце %s" % [_labels[c], (_ai[c] as EnemyAIController).reads_text().replace("\n", ";")])
	if _marks > 0:
		_raw("  отметок F9: %d (ищи «>>> ОТМЕТКА»)" % _marks)
	for pair: Array in _conns:
		var sig: Signal = pair[0]
		if not sig.is_null() and sig.is_connected(pair[1]):
			sig.disconnect(pair[1])
	_conns.clear()
	for c: Variant in _ai:
		if is_instance_valid(_ai[c]):
			(_ai[c] as EnemyAIController).explain = false
	_ai.clear()
	_file.close()
	_file = null
	print("[FightRecorder] бой записан (%s): %s" % [reason, path])


## Отметка игрока: «здесь ИИ повёл себя странно».
func mark(note: String = "") -> void:
	if not recording:
		return
	_marks += 1
	_line("", ">>> ОТМЕТКА #%d %s" % [_marks, note])
	_snapshot()
	print("[FightRecorder] отметка #%d" % _marks)


func _unhandled_input(event: InputEvent) -> void:
	var key := event as InputEventKey
	if recording and key != null and key.pressed and not key.echo and key.physical_keycode == mark_key:
		mark()


func _notification(what: int) -> void:
	if what == NOTIFICATION_WM_CLOSE_REQUEST:
		stop("игра закрыта")


func _exit_tree() -> void:
	stop("сцена закрыта")


func _physics_process(delta: float) -> void:
	if not recording:
		return
	for c: Variant in _actors:
		if not is_instance_valid(c):
			stop("боец исчез (пересоздан)")
			return
	_t += delta
	for c: CombatCharacter3D in _actors:
		var blocking: bool = c.is_blocking()
		if _blocking[c] and not blocking and c.is_alive():
			_line(_labels[c], "опустил блок")
		_blocking[c] = blocking
		_state[c] = _state_of(c)
		_stamina[c] = _stamina_of(c)
	if _dist() > abandon_distance:
		stop("бойцы разошлись (ушёл с площадки)")
		return
	_snapshot_left -= delta
	if _snapshot_left <= 0.0:
		_snapshot()
	if _file != null and Engine.get_physics_frames() % 60 == 0:
		_file.flush()


# --- События ---

func _on_action(action: StringName, data: Variant, c: CombatCharacter3D) -> void:
	var text: String = ""
	match action:
		&"attack_light", &"attack_heavy":
			var light: bool = action == &"attack_light"
			_count(c, "лёгких" if light else "тяжёлых")
			text = "ЛЁГКАЯ атака" if light else "ТЯЖЁЛАЯ атака"
			if c.attack_component.is_exhausted_attack:
				text += " (без стамины — замедленная)"
			_swing_hit[c] = false
			_swing_reached_recovery[c] = false
		&"technique":
			var td := data as TechniqueData
			var tname: String = td.display_name if td != null else "?"
			var step: int = c.technique_component.current_step() if is_instance_valid(c.technique_component) else 0
			if td != null and td.attacks.size() > 1:
				# Многоударный приём: каждый удар — своя строка «удар N/M», приём считаем один раз.
				if step <= 0:
					_count(c, "приём " + tname)
				text = "ПРИЁМ «%s», удар %d/%d" % [tname, step + 1, td.attacks.size()]
			else:
				_count(c, "приём " + tname)
				text = "ПРИЁМ «%s»" % tname
			_swing_hit[c] = false
			_swing_reached_recovery[c] = false
		&"block":
			_count(c, "блоков")
			text = "поднял блок"
		&"parry":
			_count(c, "попыток парирования")
			text = "ПАРИРУЕТ (окно %.2f с)" % c.stat(StatKeys.PARRY_WINDOW)
		&"dash":
			_count(c, "дэшей")
			text = "ДЭШ %s" % ["вперёд", "назад", "влево", "вправо"][int(data)]
		&"kick":
			_count(c, "пинков")
			text = "ПИНОК"
		&"heal":
			_count(c, "фляг")
			text = "пьёт флягу"
		&"finisher":
			_count(c, "добиваний")
			text = "ДОБИВАНИЕ"
		_:
			text = String(action)
	_line(_labels[c], "%s  (ст %.0f)" % [text, _stamina_of(c)])


func _on_hit(info: DamageInfo, result: Dictionary, victim: CombatCharacter3D) -> void:
	var attacker := info.attacker as CombatCharacter3D
	var who: String = _labels.get(attacker, String(info.attacker.name) if is_instance_valid(info.attacker) else "?")
	var what: String = _hit_name(info, attacker)
	var dmg: float = result.get("final_damage", 0.0)
	var outcome: String
	if result.get("immune", false):
		outcome = "НЕУЯЗВИМ (добивание)"
		_count(victim, "ударов по неуязвимому")
	elif info.source == FinisherComponent.SOURCE:
		outcome = "ДОБИТ −%.1f HP" % dmg
		_count(victim, "добит раз")
	elif result.get("dodged", false):
		outcome = "УВЕРНУЛСЯ (неуязвимость дэша)"
		_count(victim, "увернулся от ударов")
	elif result.get("was_parried", false):
		outcome = "СПАРИРОВАЛ"
		_count(victim, "успешных парирований")
	elif result.get("was_guard_broken", false):
		outcome = "СЛОМ ЗАЩИТЫ, −%.0f HP" % dmg
		_count(victim, "сломанных блоков")
	elif result.get("was_blocked", false):
		outcome = "в блок: −%.1f HP, −%.0f ст" % [dmg, maxf(0.0, _stamina[victim] - _stamina_of(victim))]
		_count(victim, "ударов в блок")
	elif dmg > 0.0:
		outcome = "ПОПАЛ −%.1f HP%s" % [dmg, " (сбит с действия)" if result.get("reacted", false) else ""]
		_count(victim, "пропущено ударов")
		if is_instance_valid(attacker) and _stats.has(attacker):
			_count(attacker, "попаданий")
	else:
		outcome = "без урона"
	if dmg > 0.0:
		_add(victim, "урона получено", dmg)
		if is_instance_valid(attacker) and _stats.has(attacker):
			_add(attacker, "урона нанесено", dmg)
	_line(_labels[victim], "← %s от %s: %s | был: %s | HP %.0f ст %.0f" % [
		what, who, outcome, _state[victim], victim.current_health, _stamina_of(victim)])


func _on_dealt(_target: Node3D, info: DamageInfo, _result: Dictionary, c: CombatCharacter3D) -> void:
	if info.source == &"heavy" or info.source == &"light":
		_swing_hit[c] = true


func _on_phase(phase: StringName, c: CombatCharacter3D) -> void:
	if phase == MeleeAttackComponent.PHASE_RECOVERY:
		_swing_reached_recovery[c] = true
		if not _swing_hit[c]:
			_line(_labels[c], "удар мимо")
			_count(c, "промахов")
	elif phase == MeleeAttackComponent.PHASE_WINDUP:
		_swing_hit[c] = false
		_swing_reached_recovery[c] = false
	elif phase == MeleeAttackComponent.PHASE_IDLE and not _swing_reached_recovery[c] and c.is_alive():
		_swing_reached_recovery[c] = true
		var tc: TechniqueComponent = c.technique_component
		var cur: TechniqueData = tc.current() if is_instance_valid(tc) else null
		if cur != null and cur.kind == TechniqueData.Kind.FEINT and not c.is_staggered:
			_count(c, "отмен финта")
			_line(_labels[c], "ФИНТ: замах отменён — обман, удара не будет")
		else:
			_line(_labels[c], "удар прерван (не дошёл до конца)")


## Горение идёт мимо take_hit (тик статуса прямо в здоровье) — пишем отдельно.
func _on_burn(amount: float, c: CombatCharacter3D) -> void:
	if amount <= 0.0:
		return
	_add(c, "урона от горения", amount)
	_add(c, "урона получено", amount)
	var src: Node3D = c.status_component.burn_attacker
	if is_instance_valid(src) and _stats.has(src):
		_add(src as CombatCharacter3D, "урона нанесено", amount)
	_line(_labels[c], "горит: −%.1f HP | HP %.0f" % [amount, c.current_health])


func _on_posture_broken(source: Node3D, c: CombatCharacter3D) -> void:
	_count(c, "сломов шкалы")
	_line(_labels[c], "ШКАЛА СЛОМА ПОЛНА — СЛОМЛЕН на %.1f с%s" % [c.posture_component.broken_duration,
		(" (от %s)" % _labels.get(source, String(source.name))) if is_instance_valid(source) else ""])


func _on_staggered(duration: float, source: Node3D, c: CombatCharacter3D) -> void:
	_count(c, "оглушений")
	_line(_labels[c], "ОГЛУШЁН на %.1f с%s" % [duration, (" (от %s)" % _labels.get(source, String(source.name))) if is_instance_valid(source) else ""])


func _on_died(_attacker: Node3D, c: CombatCharacter3D) -> void:
	# Смерть приходит из урона раньше строки самого удара — закрываем после неё.
	_finish_death.call_deferred(String(_labels[c]))


func _finish_death(label: String) -> void:
	if not recording:
		return
	_line(label, "ПОГИБ")
	stop("%s погиб" % label)


func _on_decision(text: String, _c: CombatCharacter3D) -> void:
	_line("ИИ", "▸ " + text)


# --- Текст ---

func _line(who: String, text: String) -> void:
	_raw("%7.2f  %-4s  %s" % [_t, who, text])


func _raw(text: String) -> void:
	if _file != null:
		_file.store_line(text)


func _snapshot() -> void:
	_snapshot_left = snapshot_interval
	if _actors.size() < 2:
		return
	var parts: PackedStringArray = ["── дист %.1f" % _dist()]
	for c: Variant in _actors:
		if is_instance_valid(c):
			var s: String = "%s HP %.0f ст %.0f" % [_labels[c], c.current_health, _stamina_of(c)]
			if is_instance_valid(c.focus_component) and c.focus_component.max_focus > 0.0:
				s += " запал %.0f" % c.focus_component.current_focus
			if is_instance_valid(c.heal_component):
				s += " фляг %d" % c.heal_component.charges
			if is_instance_valid(c.posture_component):
				s += " слом %.0f" % c.posture_component.current_posture
			s += " [%s]" % _state_of(c)
			parts.append(s)
	_raw("%7.2f  %s" % [_t, " | ".join(parts)])
	for c: Variant in _actors:
		if is_instance_valid(c) and _ai.has(c) and is_instance_valid(_ai[c]):
			var ai: EnemyAIController = _ai[c]
			_raw("%7.2f  ── %s %s, режим %s, до атаки %.1f с" % [_t, _labels[c], ai.reads_text().replace("\n", ";"),
				EnemyAIController.STATE_NAMES[ai.current_state], maxf(0.0, ai.attack_cooldown_timer)])


func _dist() -> float:
	if _actors.size() < 2 or not is_instance_valid(_actors[0]) or not is_instance_valid(_actors[1]):
		return 0.0
	var d: Vector3 = (_actors[0] as Node3D).global_position - (_actors[1] as Node3D).global_position
	d.y = 0.0
	return d.length()


func _stamina_of(c: CombatCharacter3D) -> float:
	return c.stamina_component.current_stamina if is_instance_valid(c.stamina_component) else 0.0


## Что боец делает сейчас (одной фразой).
func _state_of(c: CombatCharacter3D) -> String:
	if not c.is_alive():
		return "мёртв"
	if c.is_finishing:
		return "добивает"
	if c.is_being_finished():
		return "его добивают"
	if c.is_posture_broken():
		return "сломлен"
	if c.is_staggered:
		return "оглушён"
	if c.is_dashing:
		var iframe: bool = is_instance_valid(c.dash_component) and c.dash_component.is_in_iframe()
		return "в дэше" + (" (неуязвим)" if iframe else " (уязвим)")
	var tc: TechniqueComponent = c.technique_component
	var tech: String = ""
	if is_instance_valid(tc) and tc.current() != null:
		tech = _tech_text(c)
	if c.is_attacking and is_instance_valid(c.attack_component):
		var atk: MeleeAttackComponent = c.attack_component
		var light: bool = atk.weapon_data == atk.light_weapon_data
		var ph: String = {&"windup": "замах", &"active": "удар", &"recovery": "восстановление"}.get(atk.phase, String(atk.phase))
		return "%s %s" % [tech if tech != "" else ("лёгкая" if light else "тяжёлая"), ph]
	if tech != "":
		return tech
	if c.is_kicking:
		return "пинок"
	if c.is_healing:
		return "пьёт"
	if is_instance_valid(c.defense_component):
		match c.defense_component.block_state:
			DefenseComponent.BlockState.PASSIVE_BLOCK:
				return "блок"
			DefenseComponent.BlockState.ACTIVE_PARRY:
				return "окно парирования"
			DefenseComponent.BlockState.PARRY_PENALTY:
				return "штраф за промах парирования"
	return "двигается" if Vector2(c.velocity.x, c.velocity.z).length() > 0.5 else "стоит"


func _hit_name(info: DamageInfo, attacker: CombatCharacter3D) -> String:
	var base: String = {&"heavy": "тяжёлая", &"light": "лёгкая", &"kick": "пинок", FinisherComponent.SOURCE: "добивание"}.get(info.source, String(info.source))
	if info.source != &"kick" and info.source != FinisherComponent.SOURCE and is_instance_valid(attacker) and is_instance_valid(attacker.technique_component) and attacker.technique_component.current() != null:
		base = _tech_text(attacker)
	if info.damage_type == DamageInfo.DamageType.MAGIC:
		base += ", магия"
	if info.unblockable:
		base += ", неблокируемый"
	return base


## Текущий приём бойца: «Серия» удар 2/3, «Напролом».
func _tech_text(c: CombatCharacter3D) -> String:
	var tc: TechniqueComponent = c.technique_component
	var cur: TechniqueData = tc.current()
	if cur.attacks.size() > 1:
		return "«%s» удар %d/%d" % [cur.display_name, tc.current_step() + 1, cur.attacks.size()]
	return "«%s»" % cur.display_name


func _describe(c: CombatCharacter3D) -> String:
	var parts: PackedStringArray = [String(c.name)]
	if "archetype" in c and c.get("archetype") != null:
		parts.append("архетип «%s»" % (c.get("archetype") as EnemyArchetype).display_name)
	var st: CharacterStats = c.stats
	if st != null:
		parts.append("статы %s (броня %d, ловкость %d)" % [st.resource_path.get_file().get_basename(), st.armor, st.agility])
	if "school" in c:
		var school: SchoolData = c.get("school")
		parts.append("школа " + (school.display_name if school != null else "нет"))
	if "personality" in c:
		var pers: AIPersonality = c.get("personality")
		parts.append("характер " + (pers.display_name if pers != null else "нет"))
	if _ai.has(c):
		parts.append("профессионализм %.2f" % (_ai[c] as EnemyAIController).professionalism)
	var tc: TechniqueComponent = c.technique_component
	if is_instance_valid(tc) and not tc.equipped.is_empty():
		var names: PackedStringArray = []
		for d: TechniqueData in tc.equipped.values():
			names.append(d.display_name)
		parts.append("приёмы: " + ", ".join(names))
	parts.append("HP %.0f" % c.max_health)
	return ", ".join(parts)


func _summary(c: CombatCharacter3D) -> String:
	var st: Dictionary = _stats.get(c, {})
	var parts: PackedStringArray = []
	var keys: Array = st.keys()
	keys.sort()
	for k: String in keys:
		var v: float = st[k]
		parts.append("%s %s" % [k, str(roundi(v)) if is_equal_approx(v, roundf(v)) else "%.1f" % v])
	return "HP %.0f%s" % [c.current_health, ("; " + ", ".join(parts)) if not parts.is_empty() else ""]


func _count(c: CombatCharacter3D, key: String) -> void:
	_add(c, key, 1.0)


func _add(c: CombatCharacter3D, key: String, v: float) -> void:
	if not _stats.has(c):
		return
	var d: Dictionary = _stats[c]
	d[key] = float(d.get(key, 0.0)) + v


func _connect(sig: Signal, cb: Callable) -> void:
	sig.connect(cb)
	_conns.append([sig, cb])
