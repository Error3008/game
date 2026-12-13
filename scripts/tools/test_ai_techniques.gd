extends SceneTree
## Этап 4.2: школа у врага и выбор приёма ИИ.
## Запуск: godot --headless --fixed-fps 60 -s res://scripts/tools/test_ai_techniques.gd

const SCHOOLS: Dictionary = {
	&"onslaught": [&"crush", &"series"],
	&"stance": [&"pushback", &"riposte"],
	&"tricks": [&"piercing_lunge", &"feint", &"blade_charge"],
}


var player: Player
var _chosen: Array[Array] = []
var _started: Array[StringName] = []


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


func _on_chosen(id: StringName, ideal: bool) -> void:
	_chosen.append([id, ideal])


func _on_started(data: TechniqueData) -> void:
	_started.append(data.id)


## Бот со школой в бою против неподвижного игрока; без пинка/лечения/тактического блока.
func _fighter(scene_root: Node, school_id: StringName, dist: float) -> Enemy:
	var e := _spawn(scene_root, load("res://resources/schools/%s.tres" % school_id) as SchoolData)
	await process_frame
	var ai := e.ai_controller
	ai.can_kick = false
	ai.can_heal_self = false
	ai.tactical_block_chance = 0.0
	ai.can_dodge = false
	ai.can_block = false
	ai.technique_chosen.connect(_on_chosen)
	e.technique_component.technique_started.connect(_on_started)
	player.restore_full()
	player.global_position = Vector3.ZERO
	e.global_position = Vector3(0.0, 0.0, -dist)
	ai.target = player
	ai.current_state = EnemyAIController.State.COMBAT
	ai.attack_cooldown_timer = 60.0
	return e


## Один цикл атаки «на бумаге»: новый план и бросок приёма на дистанции dist.
func _roll(ai: EnemyAIController, dist: float) -> StringName:
	ai._plan_next_attack()
	ai._roll_technique(dist)
	return ai._planned_technique


func _one(_d: TechniqueData, _s: AITechniqueChooser.Situation) -> float:
	return 1.0


func _const(value: float) -> Callable:
	return func(_d: TechniqueData, _s: AITechniqueChooser.Situation) -> float: return value


## Срез ситуации для правил: цель на dist, своя стамина полная.
func _sit(dist: float, risk: float = 0.5) -> AITechniqueChooser.Situation:
	var s := AITechniqueChooser.Situation.new()
	s.dist = dist
	s.own_stamina = 100.0
	s.risk_taking = risk
	return s


## Ждёт, пока Финт бота повиснет в паузе (до max_frames кадров). true — повис.
func _wait_feint_hold(e: Enemy, max_frames: int = 90) -> bool:
	for i in max_frames:
		await physics_frame
		if e.technique_component.feint_hold_time() >= 0.0:
			return true
	return false


## Бот Уловок начинает Финт «по плану» (ideal — ветеран).
func _start_feint(e: Enemy, ideal: bool) -> void:
	var ai := e.ai_controller
	ai._technique_rolled = true
	ai._planned_technique = &"feint"
	ai.professionalism = 1.0 if ideal else 0.0
	assert(ai._execute_planned_attack(), "feint started")


func _spawn(scene_root: Node, school: SchoolData) -> Enemy:
	var e := (load("res://scenes/enemy.tscn") as PackedScene).instantiate() as Enemy
	e.school = school
	scene_root.add_child(e)
	return e


func _run_tests() -> void:
	print("--- STARTING AI TECHNIQUES TESTS ---")
	seed(4200)
	var scene: Node = (load("res://scenes/tests/combat_fixture.tscn") as PackedScene).instantiate()
	root.add_child(scene)
	await process_frame
	await process_frame

	# ---------- TEST 1 ----------
	print("\n[TEST 1] School on an enemy: techniques equipped, focus given; no school = plain warrior")
	for sid: StringName in SCHOOLS:
		var school := load("res://resources/schools/%s.tres" % sid) as SchoolData
		assert(school != null and school.id == sid, "school resource %s loads" % sid)
		var e := _spawn(scene, school)
		await process_frame
		var tc: TechniqueComponent = e.technique_component
		var expected: Array = SCHOOLS[sid]
		assert(tc.equipped.size() == expected.size(), "%s: %d techniques (%s)" % [sid, expected.size(), tc.equipped.keys()])
		for id: StringName in expected:
			assert(tc.is_equipped(id), "%s: %s equipped" % [sid, id])
			var data: TechniqueData = tc.equipped[id]
			assert(data.school == sid, "%s belongs to %s" % [id, sid])
		assert(e.focus_component.max_focus == school.focus_max and e.focus_component.current_focus == school.focus_max,
				"%s: focus %s" % [sid, e.focus_component.max_focus])
		print("   %s: %s, focus %.0f, slots %s" % [sid, tc.equipped.keys(), e.focus_component.max_focus, tc.slots])
		e.queue_free()
	var plain := _spawn(scene, null)
	await process_frame
	assert(plain.technique_component.equipped.is_empty(), "no school: no techniques")
	assert(plain.focus_component.max_focus == 0.0, "no school: no focus")
	# Повторная выдача снимает прежний набор.
	plain.apply_school(load("res://resources/schools/stance.tres") as SchoolData)
	plain.apply_school(load("res://resources/schools/onslaught.tres") as SchoolData)
	assert(plain.technique_component.equipped.size() == 2 and plain.technique_component.is_equipped(&"crush")
			and not plain.technique_component.is_equipped(&"riposte"), "re-applying a school replaces the set")
	plain.apply_school(null)
	assert(plain.technique_component.equipped.is_empty() and plain.focus_component.max_focus == 0.0, "school removed")
	plain.queue_free()
	# Новые параметры стиля известны реестру и зажаты в 0–1.
	assert(AIParams.is_known(AIParams.TECHNIQUE_CHANCE) and AIParams.is_known(AIParams.RISK_TAKING), "new AIParams")
	assert(AIParams.clamp_value(AIParams.RISK_TAKING, 2.0) == 1.0, "risk_taking clamped")
	print(">> TEST 1 PASSED")

	# ---------- TEST 2 ----------
	print("\n[TEST 2] Technique choice: chance (style), right choice (professionalism), risk")
	player = scene.get_node("Player") as Player
	_freeze_controller(player)
	for n: Node in get_nodes_in_group(&"enemy"):
		n.queue_free()
	await process_frame
	var e2: Enemy = await _fighter(scene, &"tricks", 2.0)
	var ai: EnemyAIController = e2.ai_controller
	var ch := ai.technique_chooser
	# Правил нет: ветеран не берёт приём (правильнее обычный удар), новичок ошибается.
	ch.rules.clear()
	ai.technique_chance = 1.0
	ai.professionalism = 1.0
	for i in 20:
		assert(_roll(ai, 2.0) == &"", "no rules: veteran keeps a normal attack")
	ai.professionalism = 0.0
	var spread := {}
	var plain_picks := 0
	for i in 120:
		var id := _roll(ai, 2.0)
		if id == &"":
			plain_picks += 1
		else:
			spread[id] = spread.get(id, 0) + 1
	print("   novice misreads: %s, plain %d/120" % [spread, plain_picks])
	assert(spread.size() == 3 and plain_picks > 10 and plain_picks < 60, "all options equal (0): novice picks any of them")
	assert(_chosen.all(func(c: Array) -> bool: return not c[1]), "novice picks are mistakes")
	# Ошибки «соседние»: уместный 1.0, почти уместный 0.8, неуместный 0.
	ch.add_rule(&"piercing_lunge", _const(1.0), 2.3)
	ch.add_rule(&"feint", _const(0.8))
	ch.add_rule(&"blade_charge", _const(0.0))
	for skill: float in [1.0, 0.5, 0.0]:
		ai.professionalism = skill
		var tally := {&"piercing_lunge": 0, &"feint": 0, &"blade_charge": 0, &"": 0}
		for i in 400:
			var id := _roll(ai, 2.0)
			tally[id] += 1
		print("   skill %.1f: %s" % [skill, tally])
		if skill == 1.0:
			assert(tally[&"piercing_lunge"] == 400, "veteran: always the best")
		elif skill == 0.5:
			assert(tally[&"piercing_lunge"] > 220 and tally[&"feint"] > 20, "mid: mostly best, confuses the close one")
			assert(tally[&"blade_charge"] == 0 and tally[&""] == 0, "mid: never the unfit one")
		else:
			assert(tally[&"piercing_lunge"] > tally[&"feint"] and tally[&"feint"] > 60, "novice: best still wins, close one often")
			assert(tally[&"blade_charge"] < 25 and tally[&""] < 25, "novice: absurd picks are rare")
	ch.rules.clear()
	# Правило есть: ветеран берёт его, шанс 0 — никогда.
	ch.add_rule(&"piercing_lunge", _one, 2.3)
	ai.professionalism = 1.0
	for i in 20:
		assert(_roll(ai, 2.0) == &"piercing_lunge", "veteran picks the fitting technique")
	assert(is_equal_approx(ai._planned_strike_reach(), 2.3), "technique reach used for approach")
	ai.technique_chance = 0.0
	for i in 20:
		assert(_roll(ai, 2.0) == &"", "technique_chance 0: never")
	ai.technique_chance = 0.5
	var used := 0
	for i in 200:
		used += 1 if _roll(ai, 2.0) != &"" else 0
	print("   technique_chance 0.5: %d/200" % used)
	assert(used > 70 and used < 130, "technique_chance scales usage")
	# Риск: надёжный 0.6 против рискованного 0.5 (risk 1).
	ai.technique_chance = 1.0
	ch.add_rule(&"piercing_lunge", _const(0.6), 2.3, 0.0)
	ch.add_rule(&"feint", _const(0.5), -1.0, 1.0)
	ai.risk_taking = 0.0
	assert(_roll(ai, 2.0) == &"piercing_lunge", "careful: reliable technique")
	ai.risk_taking = 1.0
	assert(_roll(ai, 2.0) == &"feint", "daring: risky technique")
	ai.risk_taking = 0.5
	assert(_roll(ai, 2.0) == &"piercing_lunge", "neutral: plain score")
	# Личность масштабирует новые параметры.
	var p := AIPersonality.new()
	var effects: Array[TraitEffect] = [TraitEffect.make(AIParams.RISK_TAKING, 2.0)]
	p.traits[TraitProfile.make("t", effects)] = 1.0
	ai.personality = p
	assert(_roll(ai, 2.0) == &"feint", "personality risk_taking x2 -> risky")
	ai.personality = null
	ai.risk_taking = 0.5
	print(">> TEST 2 PASSED")

	# ---------- TEST 3 ----------
	print("\n[TEST 3] Live: chosen technique is executed in the fight; Series chain is driven to the end")
	ch.rules.clear()
	ch.add_rule(&"piercing_lunge", _one, 2.3)
	_started.clear()
	ai._plan_next_attack()
	ai.attack_cooldown_timer = 0.0
	await _wait_physics(30)
	print("   tricks bot started: %s" % [_started])
	assert(_started.size() >= 1 and _started[0] == &"piercing_lunge", "bot executes the chosen technique")
	e2.queue_free()
	var e3: Enemy = await _fighter(scene, &"onslaught", 1.5)
	e3.ai_controller.technique_chance = 1.0
	e3.ai_controller.professionalism = 1.0
	e3.ai_controller.technique_chooser.add_rule(&"series", _one, 1.3)
	_started.clear()
	e3.ai_controller._plan_next_attack()
	e3.ai_controller.attack_cooldown_timer = 0.0
	await _wait_physics(150)
	print("   onslaught bot started: %s" % [_started])
	assert(_started.count(&"series") == 3, "series: all three hits")
	# Без правила и при шансе 0 — обычный бой, приёмов нет.
	e3.ai_controller.technique_chance = 0.0
	_started.clear()
	e3.ai_controller._plan_next_attack()
	e3.ai_controller.attack_cooldown_timer = 0.0
	await _wait_physics(90)
	assert(_started.is_empty(), "chance 0: plain attacks only")
	e3.queue_free()
	print(">> TEST 3 PASSED")

	# ---------- TEST 4 ----------
	print("\n[TEST 4] Stance: after its own parry the bot answers with Riposte (not a plain attack)")
	var e4: Enemy = await _fighter(scene, &"stance", 1.6)
	var ai4 := e4.ai_controller
	ai4.professionalism = 1.0
	ai4.technique_chance = 1.0
	ai4.can_block = true
	ai4.parry_over_dodge = 1.0
	var punishes := [0]
	ai4.punish_started.connect(func() -> void: punishes[0] += 1)
	var parried := [0]
	e4.hit_received.connect(func(_i: DamageInfo, r: Dictionary) -> void:
		if r.get("was_parried", false): parried[0] += 1)
	var plain_hits := [0]
	e4.action_started.connect(func(action: StringName, _d: Variant) -> void:
		if action == &"attack_light" or action == &"attack_heavy": plain_hits[0] += 1)
	_started.clear()
	for i in 8:
		player.restore_full()
		e4.restore_full()
		player.global_position = Vector3.ZERO
		e4.global_position = Vector3(0.0, 0.0, -1.6)
		player.cmd_set_target(e4)
		player.cmd_face_point(e4.global_position, 1.0)
		ai4.attack_cooldown_timer = 60.0
		await physics_frame
		player.cmd_attack()
		await _wait_physics(110)
	var ripostes := _started.count(&"riposte")
	print("   parried %d, ripostes %d, punishes %d, plain attacks %d" % [parried[0], ripostes, punishes[0], plain_hits[0]])
	assert(parried[0] >= 5, "veteran parries heavy swings")
	assert(ripostes >= parried[0] - 1 and ripostes >= 4, "after a parry -> Riposte")
	assert(plain_hits[0] == 0, "no plain punish while Riposte is available")
	e4.queue_free()
	print(">> TEST 4 PASSED")

	# ---------- TEST 5 ----------
	print("\n[TEST 5] Stance: Pushback breaks the target's Series")
	var series_data := load("res://resources/techniques/series.tres") as TechniqueData
	var only_series: Array[TechniqueData] = [series_data]
	TechniqueLoadout.give(player, only_series)
	var e5: Enemy = await _fighter(scene, &"stance", 1.4)
	var ai5 := e5.ai_controller
	ai5.professionalism = 1.0
	ai5.technique_chance = 1.0
	ai5.can_block = true
	var player_series := [0]
	player.technique_component.technique_started.connect(func(d: TechniqueData) -> void:
		if d.id == &"series": player_series[0] += 1)
	var broken := 0
	for i in 5:
		player.restore_full()
		e5.restore_full()
		player.global_position = Vector3.ZERO
		e5.global_position = Vector3(0.0, 0.0, -1.4)
		player.cmd_set_target(e5)
		player.cmd_face_point(e5.global_position, 1.0)
		ai5.attack_cooldown_timer = 60.0
		_started.clear()
		player_series[0] = 0
		await physics_frame
		player.cmd_technique(&"series")
		var staggered := false
		for f in 150:
			await physics_frame
			if player.is_staggered:
				staggered = true
			if player.technique_component.chain_pending():
				player.cmd_technique(&"series")
		print("   round %d: player series hits %d, pushbacks %d, player staggered %s" % [i, player_series[0], _started.count(&"pushback"), staggered])
		if _started.count(&"pushback") >= 1 and staggered and player_series[0] < 3:
			broken += 1
	assert(broken >= 4, "veteran Stance breaks the Series with Pushback (%d/5)" % broken)
	e5.queue_free()
	print(">> TEST 5 PASSED")

	# ---------- TEST 6 ----------
	print("\n[TEST 6] Stance: Pushback when pinned (blocking, target close, low stamina); novice pushes at random")
	var e6: Enemy = await _fighter(scene, &"stance", 1.0)
	var ai6 := e6.ai_controller
	ai6.professionalism = 1.0
	ai6.technique_chance = 1.0
	ai6.can_block = true
	_started.clear()
	_chosen.clear()
	await physics_frame
	e6.cmd_block_start()
	ai6.block_hold_timer = 1.5
	await _wait_physics(20)
	assert(_started.is_empty(), "full stamina, target idle: veteran just holds the block")
	e6.cmd_block_release()
	await physics_frame
	e6.stamina_component.current_stamina = 25.0
	player.global_position = Vector3.ZERO
	e6.global_position = Vector3(0.0, 0.0, -1.0)
	e6.cmd_block_start()
	ai6.block_hold_timer = 1.5
	await _wait_physics(20)
	print("   pinned veteran: %s %s" % [_started, _chosen])
	assert(_started == [&"pushback"] and _chosen.back()[1], "pinned -> Pushback (ideal)")
	# Новичок: Отбив без повода (ошибка), прямо в начале блока.
	e6.restore_full()
	e6.cmd_block_release()
	await _wait_physics(40)
	ai6.professionalism = 0.0
	player.global_position = Vector3.ZERO
	e6.global_position = Vector3(0.0, 0.0, -1.5)
	_started.clear()
	_chosen.clear()
	for i in 24:
		e6.restore_full()
		e6.technique_component.cooldowns.clear()
		player.global_position = Vector3.ZERO
		e6.global_position = Vector3(0.0, 0.0, -1.5)
		e6.cmd_block_start()
		ai6.block_hold_timer = 1.5
		await _wait_physics(5)
		e6.cmd_block_release()
		await _wait_physics(45)
	print("   novice: pushed %d/24 times for no reason, %s" % [_started.size(), _chosen])
	assert(_started.size() >= 1 and _started.size() <= 14, "novice sometimes pushes for no reason (misread)")
	assert(_chosen.all(func(c: Array) -> bool: return not c[1]), "those pushes are mistakes")
	e6.queue_free()
	print(">> TEST 6 PASSED")

	# ---------- TEST 7 ----------
	print("\n[TEST 7] Onslaught rules: Crush for trading, Series on an open target or a tired guard, nothing into a fresh guard")
	var oc := AITechniqueChooser.new()
	var on_school := load("res://resources/schools/onslaught.tres") as SchoolData
	var on_cands: Array[TechniqueData] = []
	for d: TechniqueData in on_school.techniques:
		on_cands.append(d)
	var s7 := _sit(1.5)
	assert(oc.best(on_cands, s7) == &"crush", "neutral, bold enough: Crush as the main heavy")
	s7.target_attacking = true
	assert(oc.best(on_cands, s7) == &"crush", "target swings: Crush trades through it")
	s7 = _sit(1.5)
	s7.target_open = true
	assert(oc.best(on_cands, s7) == &"series", "target open: Series")
	s7 = _sit(1.5)
	s7.target_staggered = true
	assert(oc.best(on_cands, s7) == &"series", "target staggered: Series")
	s7 = _sit(1.5)
	s7.target_blocking = true
	s7.target_stamina = 0.3
	assert(oc.best(on_cands, s7) == &"series", "tired guard: Series squeezes it")
	s7.target_stamina = 0.9
	assert(oc.best(on_cands, s7) == &"", "fresh guard: no technique (kick/plain attack)")
	s7 = _sit(1.5)
	s7.own_stamina = 15.0
	assert(oc.best(on_cands, s7) == &"", "own stamina too low for either")
	s7.own_stamina = 25.0
	assert(oc.best(on_cands, s7) == &"series", "stamina for Series but not for Crush")
	# Риск: Напролом рискованный — осторожный в нейтрали берёт Серию, дерзкий Напролом.
	assert(oc.best(on_cands, _sit(1.5, 0.0)) == &"series", "cautious: Series over Crush")
	assert(oc.best(on_cands, _sit(1.5, 1.0)) == &"crush", "daring: Crush")
	assert(oc.reach_of(&"series", 1.85) == 1.3 and oc.reach_of(&"crush", 1.85) == 1.85, "reach: Series light, Crush heavy")
	# Рывок у цели готов: Напролом уйдёт мимо — в нейтрали ветеран берёт Серию; в замах цели Напролом остаётся.
	s7 = _sit(1.5)
	s7.target_escape_ready = 0.75
	assert(oc.best(on_cands, s7) == &"series", "target's dash ready: no Crush into a free target")
	s7.target_attacking = true
	assert(oc.best(on_cands, s7) == &"crush", "target swings: Crush still trades through it")
	print(">> TEST 7 PASSED")

	# ---------- TEST 8 ----------
	print("\n[TEST 8] Onslaught: veteran breaks off the Series when the target raises a fresh block; novice keeps going")
	var stopped: Array[StringName] = []
	for veteran: bool in [true, false]:
		var e8: Enemy = await _fighter(scene, &"onslaught", 1.2)
		var ai8 := e8.ai_controller
		ai8.chain_stopped.connect(func(id: StringName) -> void: stopped.append(id))
		_started.clear()
		stopped.clear()
		await physics_frame
		ai8._technique_rolled = true
		ai8._planned_technique = &"series"
		ai8.professionalism = 1.0 if veteran else 0.0
		assert(ai8._execute_planned_attack(), "series started")
		if not veteran:
			ai8._chain_misread = -0.5  # недооценил блок
		await _wait_physics(10)
		player.restore_full()
		player.cmd_block_start()
		await _wait_physics(120)
		print("   %s: hits %d, stopped %s" % ["veteran" if veteran else "novice", _started.count(&"series"), stopped])
		if veteran:
			assert(_started.count(&"series") == 1 and stopped == [&"series"], "veteran stops after the first hit")
		else:
			assert(_started.count(&"series") == 3 and stopped.is_empty(), "novice hammers all three into the block")
		player.cmd_block_release()
		e8.queue_free()
		await _wait_physics(5)
	# Статистика решения «оборвать» у новичка: при уставшем по краю блоке и вовсе без блока.
	var s8 := _sit(1.2)
	s8.target_blocking = true
	s8.target_stamina = 0.6
	var stops_fresh := 0
	var stops_none := 0
	for i in 1000:
		if AITechniqueChooser.chain_stop_score(s8) + AITechniqueChooser.misread(0.0) > AITechniqueChooser.ACT_THRESHOLD:
			stops_fresh += 1
		if AITechniqueChooser.chain_stop_score(_sit(1.2)) + AITechniqueChooser.misread(0.0) > AITechniqueChooser.ACT_THRESHOLD:
			stops_none += 1
	print("   novice stops: fresh guard %d/1000, no guard %d/1000" % [stops_fresh, stops_none])
	assert(stops_fresh > 600 and stops_fresh < 820 and stops_none > 180 and stops_none < 400, "novice misreads, mostly right")
	print(">> TEST 8 PASSED")

	# ---------- TEST 9 ----------
	print("\n[TEST 9] Tricks rules: no Lunge into a block (4.7: blockable), Feint against a waiting guard, Blade charge from range")
	var tr_school := load("res://resources/schools/tricks.tres") as SchoolData
	var tr: Array[TechniqueData] = []
	for d: TechniqueData in tr_school.techniques:
		tr.append(d)
	var no_lunge: Array[TechniqueData] = tr.filter(func(d: TechniqueData) -> bool: return d.id != &"piercing_lunge")
	var s9 := _sit(2.0)
	s9.target_blocking = true
	assert(oc.utility(tr_school.techniques[0], s9) == 0.0 and oc.best(tr, s9) == &"feint", "target blocks: Feint, no Lunge into the guard")
	s9.target_stamina = 0.2
	assert(oc.best(tr, s9) != &"piercing_lunge", "tired guard: still no Lunge")
	s9.target_stamina = 1.0
	assert(oc.best(no_lunge, s9) == &"feint", "Lunge on cooldown, fresh guard: Feint")
	s9 = _sit(3.5)
	assert(oc.best(tr, s9) == &"blade_charge", "far, calm: charge the blade first")
	s9.own_charged = true
	assert(oc.best(tr, s9) == &"piercing_lunge", "already charged: Lunge")
	s9 = _sit(1.5)
	assert(oc.best(tr, s9) != &"blade_charge", "close: no Blade charge (preparation gets interrupted)")
	s9 = _sit(3.5)
	s9.target_attacking = true
	assert(oc.utility(tr_school.techniques[2], s9) == 0.0, "target swinging: no Blade charge")
	assert(oc.reach_of(&"piercing_lunge", 1.85) == 2.3 and oc.reach_of(&"blade_charge", 1.85) == 4.0, "Tricks reach")
	print(">> TEST 9 PASSED")

	# ---------- TEST 10 ----------
	print("\n[TEST 10] Tricks veteran against a permanent block: no Lunge into the guard (4.7: blockable)")
	var e10: Enemy = await _fighter(scene, &"tricks", 2.0)
	var ai10 := e10.ai_controller
	ai10.professionalism = 1.0
	ai10.technique_chance = 1.0
	var hits10: Array[Dictionary] = []
	var on_hit10 := func(_info: DamageInfo, result: Dictionary) -> void: hits10.append(result)
	player.hit_received.connect(on_hit10)
	player.cmd_block_start()
	await _wait_physics(5)
	_started.clear()
	_chosen.clear()
	ai10._plan_next_attack()
	ai10.attack_cooldown_timer = 0.0
	await _wait_physics(90)
	print("   started %s chosen %s hits %s" % [_started, _chosen, hits10])
	assert(not _started.has(&"piercing_lunge"), "veteran does not lunge into a block")
	player.hit_received.disconnect(on_hit10)
	player.cmd_block_release()
	e10.queue_free()
	print(">> TEST 10 PASSED")

	# ---------- TEST 11 ----------
	print("\n[TEST 11] Feint continuation: strike the one who bit, trade a light into the hold, block a heavy, bluff a calm guard")
	var hits11: Array[Dictionary] = []
	var on_hit11 := func(_info: DamageInfo, result: Dictionary) -> void: hits11.append(result)
	player.hit_received.connect(on_hit11)
	# а) спокойный блок -> блеф: удара нет.
	var e11: Enemy = await _fighter(scene, &"tricks", 1.5)
	player.restore_full()
	player.cmd_block_start()
	await _wait_physics(3)
	hits11.clear()
	_start_feint(e11, true)
	assert(await _wait_feint_hold(e11), "feint reaches the hold")
	await _wait_physics(90)
	print("   calm guard: hits %s, blocking after %s" % [hits11, e11.is_blocking()])
	assert(hits11.is_empty() and not e11.is_attacking, "calm guard: bluff, no strike")
	player.cmd_block_release()
	e11.queue_free()
	await _wait_physics(5)
	# б) цель купилась и парирует -> удар в штраф парирования.
	e11 = await _fighter(scene, &"tricks", 1.5)
	player.restore_full()
	player.cmd_block_start()
	await _wait_physics(3)
	hits11.clear()
	_start_feint(e11, true)
	assert(await _wait_feint_hold(e11), "feint reaches the hold")
	player.cmd_parry()
	await _wait_physics(60)
	print("   bit on the feint: hits %s" % [hits11])
	assert(hits11.size() == 1 and not hits11[0].was_blocked and not hits11[0].was_parried and hits11[0].final_damage > 0.0,
			"parry too early: the feint strike lands")
	player.cmd_block_release()
	e11.queue_free()
	await _wait_physics(40)
	# в) цель бьёт лёгкой в паузу -> пауза держит лёгкую (2026-12-13): бот принимает удар и бьёт в ответ.
	e11 = await _fighter(scene, &"tricks", 1.5)
	player.restore_full()
	await _wait_physics(3)
	hits11.clear()
	var blocked11: Array[Dictionary] = []
	var on_e_hit := func(_info: DamageInfo, result: Dictionary) -> void: blocked11.append(result)
	e11.hit_received.connect(on_e_hit)
	_start_feint(e11, true)
	assert(await _wait_feint_hold(e11), "feint reaches the hold")
	player.cmd_attack_light()
	await _wait_physics(60)
	print("   light into the hold: bot hit results %s, player hit results %s" % [blocked11, hits11])
	assert(blocked11.size() == 1 and not blocked11[0].was_blocked and not blocked11[0].reacted,
			"light into the hold: the bot takes it without flinching")
	assert(hits11.size() == 1 and not hits11[0].was_blocked and hits11[0].final_damage > 0.0,
			"light into the hold: the feint strike answers (trade)")
	e11.queue_free()
	await _wait_physics(40)
	# в2) цель бьёт тяжёлой в паузу -> тяжёлую пауза не держит, бот закрывается блоком.
	e11 = await _fighter(scene, &"tricks", 1.5)
	player.restore_full()
	await _wait_physics(3)
	blocked11.clear()
	e11.hit_received.connect(on_e_hit)
	_start_feint(e11, true)
	assert(await _wait_feint_hold(e11), "feint reaches the hold")
	player.cmd_attack()
	await _wait_physics(60)
	print("   heavy into the hold: bot hit results %s" % [blocked11])
	assert(blocked11.size() == 1 and blocked11[0].was_blocked, "heavy into the hold: the bot blocks it")
	e11.queue_free()
	await _wait_physics(40)
	# г) новичок переоценил удар: бьёт вслепую в спокойный блок.
	e11 = await _fighter(scene, &"tricks", 1.5)
	player.restore_full()
	player.cmd_block_start()
	await _wait_physics(3)
	hits11.clear()
	_start_feint(e11, false)
	assert(e11.ai_controller._feint_misread.size() == 3, "novice: misread rolled per option")
	e11.ai_controller._feint_misread = {&"attack": 0.5, &"block": -0.5, &"bluff": -0.5}
	await _wait_physics(90)
	print("   novice blind strike: hits %s" % [hits11])
	assert(hits11.size() == 1 and hits11[0].was_blocked, "novice strikes into the calm guard")
	player.cmd_block_release()
	e11.queue_free()
	player.hit_received.disconnect(on_hit11)
	print(">> TEST 11 PASSED")

	# ---------- TEST 12 ----------
	print("\n[TEST 12] Daring trait raises risk_taking: risky techniques weigh more")
	var daring := load("res://resources/ai/trait_daring.tres") as TraitProfile
	var bully := load("res://resources/ai/personality_bully.tres") as AIPersonality
	var e12: Enemy = await _fighter(scene, &"onslaught", 2.0)
	var ai12: EnemyAIController = e12.ai_controller
	var crush: TechniqueData = e12.technique_component.equipped[&"crush"]
	var neutral_u: float = ai12.technique_chooser.utility(crush, ai12._situation(2.0))
	var only_daring := AIPersonality.new()
	only_daring.traits[daring] = 1.0
	ai12.personality = only_daring
	var s12 := ai12._situation(2.0)
	var daring_u: float = ai12.technique_chooser.utility(crush, s12)
	print("   risk_taking daring %.2f, bully %.2f; crush utility %.3f -> %.3f" % [s12.risk_taking,
			bully.resolve(AIParams.RISK_TAKING, ai12.risk_taking), neutral_u, daring_u])
	assert(is_equal_approx(s12.risk_taking, 0.8), "Daring: risk_taking 0.5 x1.6 = 0.8")
	assert(daring_u > neutral_u, "Daring values the risky Crush higher")
	assert(bully.resolve(AIParams.RISK_TAKING, 0.5) > 0.5, "Bully (part Daring) is riskier than neutral")
	e12.queue_free()
	print(">> TEST 12 PASSED")

	print("\nALL AI TECHNIQUES TESTS PASSED 100%!")
	quit()
