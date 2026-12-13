extends SceneTree
## Этап 4.3: модель противника (OpponentModel) — привычки цели с затуханием.
## Запуск: godot --headless --fixed-fps 60 -s res://scripts/tools/test_opponent_model.gd

var player: Player


func _init() -> void:
	_run_tests()


func _wait_physics(frames: int) -> void:
	for i in frames:
		await physics_frame


func _freeze_controller(actor: CombatCharacter3D) -> void:
	for child in actor.get_children():
		if child is PlayerController:
			child.set_process(false)
			child.set_physics_process(false)
			child.set_process_input(false)
			child.set_process_unhandled_input(false)


func _near(a: float, b: float, eps: float = 0.01) -> bool:
	return absf(a - b) <= eps


func _run_tests() -> void:
	var scene: Node = (load("res://scenes/tests/combat_fixture.tscn") as PackedScene).instantiate()
	root.add_child(scene)
	await process_frame
	await process_frame
	player = scene.get_node("Player") as Player
	_freeze_controller(player)
	var H := OpponentModel.Habit

	# TEST 1: пустая модель — тенденций нет.
	var m := OpponentModel.new()
	m.watch(player)
	for h in OpponentModel.HABIT_COUNT:
		assert(m.tendency(h) == 0.0, "empty model has no tendencies")
	print("TEST 1 OK: empty model")

	# TEST 2: события action_started раскладываются по привычкам, дэш — по направлению.
	player.action_started.emit(&"attack_light", null)
	player.action_started.emit(&"attack_heavy", null)
	player.action_started.emit(&"parry", null)
	player.action_started.emit(&"block", null)
	player.action_started.emit(&"dash", DashComponent.DashDirection.BACKWARD)
	player.action_started.emit(&"dash", DashComponent.DashDirection.LEFT)
	player.action_started.emit(&"dash", DashComponent.DashDirection.RIGHT)
	player.action_started.emit(&"dash", DashComponent.DashDirection.FORWARD)   # не привычка
	player.action_started.emit(&"kick", null)                                   # не привычка
	assert(m.counts[H.LIGHT] == 1.0 and m.counts[H.HEAVY] == 1.0 and m.counts[H.PARRY] == 1.0, "attacks/parry counted")
	assert(m.counts[H.BLOCK] == 1.0 and m.counts[H.DODGE_BACK] == 1.0 and m.counts[H.DODGE_SIDE] == 2.0, "block/dashes counted")
	assert(_near(m.total(), 7.0), "forward dash and kick ignored")
	# Доля со сглаживанием: 2 / (7 + 2).
	assert(_near(m.tendency(H.DODGE_SIDE), 2.0 / 9.0), "tendency = share with prior")
	print("TEST 2 OK: events -> habits (%s)" % m.describe())

	# TEST 2b: приёмы — тоже удары: Серия → лёгкие, Напролом/Выпад/Финт → тяжёлые, Отбив/Заряд не считаются.
	m.reset()
	for tid: String in ["series", "crush", "piercing_lunge", "feint", "pushback", "blade_charge", "riposte"]:
		player.action_started.emit(&"technique", load("res://resources/techniques/%s.tres" % tid))
	assert(m.counts[H.LIGHT] == 1.0, "series -> light habit")
	assert(m.counts[H.HEAVY] == 3.0, "crush/lunge/feint -> heavy habit, got %f" % m.counts[H.HEAVY])
	assert(_near(m.total(), 4.0), "pushback/blade charge/riposte are not swings")
	m.reset()
	print("TEST 2b OK: techniques count as swings")

	# TEST 3: затухание — через DECAY_TIME вес падает в e раз, через 30 с почти ноль.
	m.reset()
	m.note(H.HEAVY, 1.0)
	m.tick(OpponentModel.DECAY_TIME)
	assert(_near(m.counts[H.HEAVY], exp(-1.0)), "decays by e per DECAY_TIME")
	m.tick(20.0)
	assert(m.counts[H.HEAVY] < 0.05, "old events forgotten")
	print("TEST 3 OK: decay")

	# TEST 4: свежая привычка перебивает старую.
	m.reset()
	for i in 6:
		m.note(H.PARRY)
	m.tick(15.0)
	for i in 3:
		m.note(H.DODGE_BACK)
	assert(m.tendency(H.DODGE_BACK) > m.tendency(H.PARRY), "recent habit outweighs old one")
	print("TEST 4 OK: recency (back %.2f > parry %.2f)" % [m.tendency(H.DODGE_BACK), m.tendency(H.PARRY)])

	# TEST 5: вживую — удержание блока копится, вечный блок даёт высокую тенденцию.
	m.reset()
	player.restore_full()
	assert(player.cmd_block_start(), "block started")
	for i in 5 * 60:
		await physics_frame
		m.tick(1.0 / 60.0)
	player.cmd_block_release()
	var blk: float = m.tendency(H.BLOCK)
	assert(blk > 0.6, "constant block -> high block tendency (%.2f)" % blk)
	print("TEST 5 OK: held block 5 s -> block %.2f" % blk)

	# TEST 6: вживую — настоящий дэш назад через cmd_dash.
	m.reset()
	await _wait_physics(40)
	assert(player.cmd_dash(DashComponent.DashDirection.BACKWARD), "dash started")
	assert(m.counts[H.DODGE_BACK] == 1.0, "real dash back noted")
	print("TEST 6 OK: real dash")

	# TEST 7: смена цели — отписка от старой и сброс памяти.
	m.watch(null)
	assert(m.total() == 0.0, "reset on new target")
	player.action_started.emit(&"block", null)
	assert(m.total() == 0.0, "old target unsubscribed")
	print("TEST 7 OK: retarget")

	await _test_reading(scene)

	await _test_always_block(scene)

	print("ALL OPPONENT MODEL TESTS PASSED 100%!")
	quit(0)


func _spawn(scene_root: Node, school_id: StringName, skill: float) -> Enemy:
	var e := (load("res://scenes/enemy.tscn") as PackedScene).instantiate() as Enemy
	if school_id != &"":
		e.school = load("res://resources/schools/%s.tres" % school_id) as SchoolData
	scene_root.add_child(e)
	await process_frame
	var ai := e.ai_controller
	ai.professionalism = skill
	ai.can_kick = false
	ai.can_heal_self = false
	ai.can_dodge = false
	ai.can_block = false
	ai.tactical_block_chance = 0.0
	ai.target = player
	ai.current_state = EnemyAIController.State.COMBAT
	ai.attack_cooldown_timer = 60.0
	return e


## Привычка цели «дэшит назад» в памяти бота (count событий).
func _seed(ai: EnemyAIController, habit: OpponentModel.Habit, count: float) -> void:
	ai.opponent.watch(player)
	ai.opponent.note(habit, count)


func _test_reading(scene: Node) -> void:
	var H := OpponentModel.Habit
	# Враги стенда не должны вмешиваться (пинок по блоку, удары по игроку).
	for n: Node in get_nodes_in_group(&"enemy"):
		n.queue_free()
	await process_frame
	var chooser := AITechniqueChooser.new()
	var lunge: TechniqueData = load("res://resources/techniques/piercing_lunge.tres")
	var feint: TechniqueData = load("res://resources/techniques/feint.tres")

	# TEST 8: правила выпада и Финта растут с прочитанной привычкой.
	var s := AITechniqueChooser.Situation.new()
	s.dist = 2.0
	s.own_stamina = 100.0
	var lunge0: float = chooser.utility(lunge, s)
	var feint0: float = chooser.utility(feint, s)
	s.foe_dodges_back = 0.6
	var lunge_back: float = chooser.utility(lunge, s)
	s.foe_dodges_back = 0.0
	s.foe_blocks = 0.6
	var lunge_blk: float = chooser.utility(lunge, s)
	var feint_blk: float = chooser.utility(feint, s)
	s.foe_blocks = 0.0
	s.foe_parries = 0.6
	var feint_par: float = chooser.utility(feint, s)
	assert(lunge_back > lunge0 and _near(lunge_blk, lunge0), "lunge rises vs dodge-back habit, not vs block (4.7: blockable)")
	assert(feint_par > feint0 and feint_blk > feint0 and feint_par > feint_blk, "feint rises vs parry > block habit")
	print("TEST 8 OK: rules read habits (lunge %.2f -> back %.2f / blk %.2f; feint %.2f -> par %.2f / blk %.2f)" % [
		lunge0, lunge_back, lunge_blk, feint0, feint_par, feint_blk])

	# TEST 8b (4.6 шаг 9): выпад уместнее, когда цели некуда уйти рывком, и реже, когда рывок готов.
	s.foe_parries = 0.0
	var lunge_cor: float = 0.0
	var lunge_esc: float = 0.0
	s.target_cornered = 0.75
	lunge_cor = chooser.utility(lunge, s)
	s.target_cornered = 0.0
	s.target_escape_ready = 0.75
	lunge_esc = chooser.utility(lunge, s)
	s.target_escape_ready = 0.0
	assert(lunge_cor > lunge0 and lunge_esc < lunge0, "lunge: cornered %.2f > base %.2f > escape ready %.2f" % [lunge_cor, lunge0, lunge_esc])
	print("TEST 8b OK: lunge cornered %.2f / base %.2f / escape ready %.2f" % [lunge_cor, lunge0, lunge_esc])

	# TEST 8c: память «парирует мои тяжёлые»: парирование засчитывается только во время своего замаха, раз на замах.
	var pm := OpponentModel.new()
	pm.watch(player)
	pm.note_own_heavy()
	player.action_started.emit(&"parry", null)
	player.action_started.emit(&"parry", null)   # второй раз за тот же замах — не считается
	pm.close_own_swing()
	pm.note_own_heavy()
	pm.close_own_swing()
	player.action_started.emit(&"parry", null)   # после замаха — не к нему
	assert(_near(pm.heavy_faced, 2.0) and _near(pm.heavy_parried, 1.0), "parried 1 of 2 swings")
	assert(_near(pm.parry_vs_heavy(), 1.0 / 4.0), "share with prior")
	for i in 4:
		pm.note_own_heavy()
		player.action_started.emit(&"parry", null)
		pm.close_own_swing()
	var ph: float = pm.parry_vs_heavy()
	s.foe_parries_heavy = ph * 0.75
	var feint_ph: float = chooser.utility(feint, s)
	s.foe_parries_heavy = 0.0
	assert(feint_ph > feint0 + 0.25, "feint rises vs heavy parrier (%.2f -> %.2f)" % [feint0, feint_ph])
	pm.watch(null)
	print("TEST 8c OK: parry vs heavy %.2f, feint %.2f -> %.2f" % [ph, feint0, feint_ph])

	# TEST 8d: доля Финтов среди замахов, похожих на тяжёлый; лёгкие и другие приёмы не в счёт.
	var fm := OpponentModel.new()
	fm.watch(player)
	var feint_td := load("res://resources/techniques/feint.tres") as TechniqueData
	var crush_td := load("res://resources/techniques/crush.tres") as TechniqueData
	player.action_started.emit(&"technique", feint_td)
	assert(_near(fm.feint_rate(), 1.0 / 3.0), "1 feint of 1 -> 0.33 (got %.2f)" % fm.feint_rate())
	player.action_started.emit(&"attack_heavy", null)
	player.action_started.emit(&"technique", feint_td)
	assert(_near(fm.feint_rate(), 2.0 / 5.0), "2 feints of 3 -> 0.40")
	player.action_started.emit(&"attack_light", null)
	player.action_started.emit(&"technique", crush_td)
	assert(_near(fm.feint_rate(), 2.0 / 5.0), "light and Crush do not count")
	fm.tick(10.0)
	assert(_near(fm.feints, 2.0 * exp(-1.0)), "feints decay like other habits")
	fm.watch(null)
	print("TEST 8d OK: feint rate 1/1 -> 0.33, 2/3 -> 0.40")

	# TEST 9: чтение = привычка × профессионализм; ветеран видит больше новичка.
	var vet := await _spawn(scene, &"", 1.0)
	var nov := await _spawn(scene, &"", 0.1)
	vet.global_position = Vector3(0.0, 0.0, -2.5)
	nov.global_position = Vector3(5.0, 0.0, -2.5)
	_seed(vet.ai_controller, H.DODGE_BACK, 8.0)
	_seed(nov.ai_controller, H.DODGE_BACK, 8.0)
	var r_vet: float = vet.ai_controller._read(H.DODGE_BACK)
	var r_nov: float = nov.ai_controller._read(H.DODGE_BACK)
	assert(r_vet > 0.7 and r_nov < 0.1, "read scales with skill (%.2f / %.2f)" % [r_vet, r_nov])
	# Полоса дистанции короче против дэшей назад (п. 4).
	var band_vet: float = vet.ai_controller._band(vet.ai_controller.ideal_combat_dist_max)
	assert(band_vet < vet.ai_controller.ideal_combat_dist_max * 0.85, "closes in vs back-dasher (%.2f)" % band_vet)
	print("TEST 9 OK: read vet %.2f / novice %.2f, band %.2f m" % [r_vet, r_nov, band_vet])

	# TEST 10: против любителя дэшей — чаще лёгкие (п. 3).
	var light_vet: int = 0
	var light_base: int = 0
	var fresh := await _spawn(scene, &"", 1.0)
	fresh.global_position = Vector3(-5.0, 0.0, -2.5)
	for i in 400:
		vet.ai_controller._plan_next_attack()
		fresh.ai_controller._plan_next_attack()
		light_vet += int(vet.ai_controller._planned_light)
		light_base += int(fresh.ai_controller._planned_light)
	assert(light_vet > light_base + 80, "more light attacks vs dodger (%d vs %d of 400)" % [light_vet, light_base])
	print("TEST 10 OK: light %d vs %d of 400" % [light_vet, light_base])

	# TEST 10b: против любителя парирований — тоже чаще лёгкие (ROADMAP 4.6 шаг 6); новичок почти как обычно.
	var par_vet := await _spawn(scene, &"", 1.0)
	var par_nov := await _spawn(scene, &"", 0.1)
	par_vet.global_position = Vector3(-5.0, 0.0, 2.5)
	par_nov.global_position = Vector3(5.0, 0.0, 2.5)
	_seed(par_vet.ai_controller, H.PARRY, 8.0)
	_seed(par_nov.ai_controller, H.PARRY, 8.0)
	var lp_vet: int = 0
	var lp_nov: int = 0
	var lp_base: int = 0
	for i in 400:
		par_vet.ai_controller._plan_next_attack()
		par_nov.ai_controller._plan_next_attack()
		fresh.ai_controller._plan_next_attack()
		lp_vet += int(par_vet.ai_controller._planned_light)
		lp_nov += int(par_nov.ai_controller._planned_light)
		lp_base += int(fresh.ai_controller._planned_light)
	assert(lp_vet > lp_base + 80, "more light attacks vs parrier (%d vs %d of 400)" % [lp_vet, lp_base])
	assert(absi(lp_nov - lp_base) < 50, "novice barely reads parries (%d vs %d of 400)" % [lp_nov, lp_base])
	print("TEST 10b OK: light vs parrier vet %d / novice %d / base %d of 400" % [lp_vet, lp_nov, lp_base])
	for e: Enemy in [nov, fresh, par_vet, par_nov]:
		e.queue_free()

	# TEST 11: вживую — цель дэшит назад, ветеран догоняет и бьёт в откат (п. 1).
	var punished: Array[StringName] = []
	var ai := vet.ai_controller
	ai.dash_punish_started.connect(func(id: StringName) -> void: punished.append(id))
	var hits: Array[DamageInfo] = []
	player.hit_received.connect(func(info: DamageInfo, _r: Dictionary) -> void: hits.append(info))
	player.restore_full()
	player.global_position = Vector3.ZERO
	vet.global_position = Vector3(0.0, 0.0, -1.8)
	player.cmd_set_target(vet)
	await _wait_physics(40)
	assert(player.cmd_dash(DashComponent.DashDirection.BACKWARD), "player dashed back")
	await _wait_physics(80)
	assert(punished.size() == 1 and punished[0] == &"", "veteran chased the dash: %s" % [punished])
	assert(hits.size() >= 1 and hits[0].source == &"light", "light hit landed in dash recovery")
	print("TEST 11 OK: dash punished by light strike (hp %.0f)" % player.current_health)

	# TEST 12: Уловки — догоняет Колющим выпадом, если цель дальше лёгкой.
	vet.queue_free()
	var trick := await _spawn(scene, &"tricks", 1.0)
	_seed(trick.ai_controller, H.DODGE_BACK, 8.0)
	punished.clear()
	trick.ai_controller.dash_punish_started.connect(func(id: StringName) -> void: punished.append(id))
	player.restore_full()
	player.global_position = Vector3.ZERO
	trick.global_position = Vector3(0.0, 0.0, -1.8)
	player.cmd_set_target(trick)
	await _wait_physics(40)
	assert(player.cmd_dash(DashComponent.DashDirection.BACKWARD), "player dashed back")
	await _wait_physics(80)
	assert(punished == [&"piercing_lunge"], "tricks chase with lunge: %s" % [punished])
	print("TEST 12 OK: dash punished by piercing lunge")

	# TEST 13: новичок почти никогда не гонится (тот же опыт дэшей, но привычку не видит).
	var nov2 := await _spawn(scene, &"", 0.1)
	_seed(nov2.ai_controller, H.DODGE_BACK, 8.0)
	var chased: int = 0
	for i in 200:
		nov2.ai_controller._dash_punish_left = 0.0
		nov2.ai_controller._on_target_dash()
		chased += int(nov2.ai_controller._dash_punish_left > 0.0)
	var vet_ai := trick.ai_controller
	var chased_vet: int = 0
	for i in 200:
		vet_ai._dash_punish_left = 0.0
		vet_ai._on_target_dash()
		chased_vet += int(vet_ai._dash_punish_left > 0.0)
	vet_ai._dash_punish_left = 0.0
	assert(chased < 60 and chased_vet > 150, "chase chance by skill (novice %d, vet %d of 200)" % [chased, chased_vet])
	print("TEST 13 OK: chase novice %d / vet %d of 200" % [chased, chased_vet])
	nov2.queue_free()

	# TEST 14: цель выдохлась (стамины меньше цены дэша) — ветеран бьёт, не дожидаясь перезарядки (п. 2).
	vet_ai.attack_cooldown_timer = 60.0
	vet_ai._target_was_winded = false
	player.stamina_component.current_stamina = 5.0
	await _wait_physics(2)
	assert(vet_ai.attack_cooldown_timer <= 0.0, "winded target -> cooldown cut")
	print("TEST 14 OK: winded target opens attack")
	trick.queue_free()
	player.restore_full()


## Сколько раз из n бросков бот выберет приём id на дистанции dist (план атаки «на бумаге»).
func _count_picks(ai: EnemyAIController, id: StringName, dist: float, n: int) -> int:
	var c: int = 0
	for i in n:
		ai._plan_next_attack()
		ai._roll_technique(dist)
		c += int(ai._planned_technique == id)
	return c


## Было (4.3): против вечного блока профи чаще выбирал неблокируемое. С 4.7 выпад блокируемый — проверяем, что память блока его не толкает.
## Выборка в момент, когда цель опустила блок (иначе выпад уместен всем и без памяти) и на 3 м,
## где без памяти лучше Заряд клинка: разницу даёт именно прочитанная привычка.
func _test_always_block(scene: Node) -> void:
	var vet := await _spawn(scene, &"tricks", 1.0)
	var nov := await _spawn(scene, &"tricks", 0.2)
	var fresh := await _spawn(scene, &"tricks", 1.0)
	vet.global_position = Vector3(0.0, 0.0, -3.0)
	nov.global_position = Vector3(3.0, 0.0, -3.0)
	fresh.global_position = Vector3(-3.0, 0.0, -3.0)
	player.restore_full()
	player.global_position = Vector3.ZERO
	await _wait_physics(5)
	# Цель стоит в блоке 6 с; боты наблюдают вживую (контроллер копит память сам).
	assert(player.cmd_block_start(), "player blocks")
	await _wait_physics(6 * 60)
	player.cmd_block_release()
	await _wait_physics(1)
	fresh.ai_controller.opponent.reset()
	var blk_vet: float = vet.ai_controller._read(OpponentModel.Habit.BLOCK)
	var blk_nov: float = nov.ai_controller._read(OpponentModel.Habit.BLOCK)
	assert(blk_vet > 0.5, "veteran read the block habit (%.2f)" % blk_vet)

	var n: int = 400
	# 4.7: выпад блокируемый — неблокируемого у Уловок больше нет. Против вечного блока у них пинок (решается
	# отдельно) и Финт (рост Финта от привычки блокировать проверяет TEST 8); здесь — память не толкает к выпаду.
	var l_vet: int = _count_picks(vet.ai_controller, &"piercing_lunge", 3.0, n)
	var l_nov: int = _count_picks(nov.ai_controller, &"piercing_lunge", 3.0, n)
	var l_fresh: int = _count_picks(fresh.ai_controller, &"piercing_lunge", 3.0, n)
	print("  lunge picks of %d: veteran %d (read %.2f), novice %d (read %.2f), veteran w/o memory %d" % [
		n, l_vet, blk_vet, l_nov, blk_nov, l_fresh])
	assert(l_vet <= l_fresh + n / 20, "block habit does not push the blockable Lunge")
	print("TEST 15 OK: always-block memory read (%.2f), no extra Lunge (%d vs no memory %d)" % [blk_vet, l_vet, l_fresh])
	# TEST 16: отладочная подпись над врагом показывает прочитанное.
	vet.show_ai_debug = true
	await _wait_physics(3)
	assert(is_instance_valid(vet._debug_label) and vet._debug_label.visible, "debug label shown")
	assert(vet._debug_label.text.begins_with("читает") and vet._debug_label.text == vet.ai_controller.reads_text(),
		"label text = reads_text")
	print("TEST 16 OK: debug label\n%s" % vet._debug_label.text)
	for e: Enemy in [vet, nov, fresh]:
		e.queue_free()
