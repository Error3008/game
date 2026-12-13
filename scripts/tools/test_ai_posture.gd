extends SceneTree
## Этап 5.3: ИИ и шкала слома. Добивание сломленной цели (бросок умения + расчёт времени), осторожность
## при своей шкале >70% (не парирует, только лёгкая и только в окно, гистерезис до 40%), давление при
## шкале цели >70% (без ожидания окна, тяжёлая вместо лёгкой), запись в лог боя.
## Игрок с выключенным контроллером, враг — живой EnemyAIController. Запуск с --fixed-fps 60.

var player: Player
var enemy: Enemy
var ai: EnemyAIController
var decisions: PackedStringArray = []
var reactions: Array[int] = []
var enemy_actions: Array[StringName] = []


func _init() -> void:
	_run_tests()


func _freeze_controller(actor: CombatCharacter3D) -> void:
	for child in actor.get_children():
		if child is PlayerController:
			child.set_process(false)
			child.set_physics_process(false)
			child.set_process_input(false)
			child.set_process_unhandled_input(false)


func _setup_ai(prof: float) -> void:
	ai.personality = null
	ai.professionalism = prof
	ai.can_dodge = true
	ai.can_block = true
	ai.tactical_block_chance = 0.0
	ai.can_kick = false
	ai.can_heal_self = false
	ai.attack_cooldown_min = 60.0
	ai.attack_cooldown_max = 60.0


func _reset(dist: float) -> void:
	for a: CombatCharacter3D in [player, enemy]:
		a.finisher_component.cancel()
		a.restore_full()
		a.dash_component.dash_cooldown_timer = 0.0
	player.global_position = Vector3.ZERO
	enemy.global_position = Vector3(0.0, 0.0, -dist)
	player.cmd_set_target(enemy)
	player.pawn.rotation.y = PI   # лицом к врагу (он на −Z)
	enemy.pawn.rotation.y = 0.0
	ai.target = player
	ai.current_state = EnemyAIController.State.COMBAT
	ai.attack_cooldown_timer = 60.0
	ai.is_defense_pending = false
	ai.is_dodge_pending = false
	ai.block_hold_timer = 0.0
	ai._punish_left = 0.0
	ai._finish_mode = false
	ai._has_reacted_to_attack = false
	enemy.cmd_set_target(player)
	decisions.clear()
	reactions.clear()
	enemy_actions.clear()


func _has_decision(part: String) -> bool:
	for d: String in decisions:
		if d.contains(part):
			return true
	return false


## Ломает игрока и ждёт до 3 с. Возвращает: добил ли враг, урон игроку.
func _break_player_and_wait(dist: float) -> Dictionary:
	_reset(dist)
	for f in 4:
		await physics_frame
	var hp0: float = player.current_health
	player.posture_component.add(player.posture_component.get_max(), enemy)
	assert(player.is_posture_broken(), "player broken")
	var finished: bool = false
	for f in 180:
		await physics_frame
		if enemy.is_finishing:
			finished = true
	return {"finished": finished, "dmg": hp0 - player.current_health}


func _set_posture(a: CombatCharacter3D, value: float) -> void:
	a.posture_component.current_posture = value
	a.posture_component.decay_timer = 10.0


func _run_tests() -> void:
	print("--- STARTING AI POSTURE TESTS ---")
	seed(5301)
	var scene: Node = (load("res://scenes/tests/combat_fixture.tscn") as PackedScene).instantiate()
	root.add_child(scene)
	await process_frame
	await process_frame
	for n in ["Enemy_Bully", "Enemy_Turtle", "ObstacleRooms"]:
		var x := scene.get_node_or_null(n)
		if x != null:
			x.queue_free()
	await process_frame

	player = scene.get_node("Player") as Player
	enemy = scene.get_node("DynamicEnemy") as Enemy
	assert(player != null and enemy != null, "Player and DynamicEnemy exist")
	_freeze_controller(player)
	ai = enemy.ai_controller
	ai.explain = true
	ai.decision.connect(func(t: String) -> void: decisions.append(t))
	ai.defense_reaction.connect(func(_th: int, _i: bool, action: int) -> void: reactions.append(action))
	enemy.action_started.connect(func(a: StringName, _d: Variant) -> void: enemy_actions.append(a))

	# ---------- TEST 1 ----------
	print("\n[TEST 1] Pro finishes a broken target from 4 m (runs in, 40% HP)")
	_setup_ai(1.0)
	var r: Dictionary = await _break_player_and_wait(4.0)
	print("  finished=%s dmg=%.1f" % [r["finished"], r["dmg"]])
	assert(r["finished"], "pro finishes")
	assert(absf(r["dmg"] - player.max_health * FinisherComponent.HP_SHARE) < 0.5, "finisher deals 40% max HP")
	assert(_has_decision("БЕЖИТ ДОБИВАТЬ") and _has_decision("ДОБИВАНИЕ"), "decision logged")
	assert(enemy_actions.has(&"finisher"), "finisher action emitted")
	print("TEST 1 OK")

	# ---------- TEST 2 ----------
	print("\n[TEST 2] Novice (skill 0) never notices the break")
	_setup_ai(0.0)
	r = await _break_player_and_wait(3.0)
	assert(not r["finished"] and r["dmg"] < 0.01, "novice does not finish")
	assert(_has_decision("не заметил"), "novice logs 'not noticed'")
	print("TEST 2 OK")

	# ---------- TEST 3 ----------
	print("\n[TEST 3] Pro does not run when it cannot make it before the break ends (13 m)")
	_setup_ai(1.0)
	_reset(13.0)
	for f in 4:
		await physics_frame
	player.posture_component.add(player.posture_component.get_max(), enemy)
	await physics_frame
	await physics_frame
	assert(not ai._finish_mode, "no finisher run from 13 m")
	assert(_has_decision("не успеет добить"), "too-far logged")
	for f in 180:
		await physics_frame
		assert(not enemy.is_finishing, "never finishes from 13 m")
	print("TEST 3 OK")

	# ---------- TEST 3b ----------
	print("\n[TEST 3b] Victim faces away: pro walks around to its front and finishes")
	_setup_ai(1.0)
	_reset(1.8)
	player.pawn.rotation.y = 0.0  # спиной к врагу
	for f in 4:
		await physics_frame
	player.posture_component.add(player.posture_component.get_max(), enemy)
	var around: bool = false
	for f in 160:
		await physics_frame
		if enemy.is_finishing:
			around = true
			break
	print("  finished from behind: %s" % around)
	assert(around, "pro gets to the front and finishes")
	print("TEST 3b OK")

	# ---------- TEST 4 ----------
	print("\n[TEST 4] Caution: own posture >70% → no parry, light only, only in a window; exits at ≤40%")
	_setup_ai(1.0)
	_reset(2.2)
	_set_posture(enemy, 75.0)
	await physics_frame
	assert(ai._posture_cautious, "pro becomes cautious at 75%")
	assert(not ai._can_parry_now(), "cautious cannot parry")
	for i in 60:
		assert(ai._parry_or_dodge() != 3, "cautious never picks parry")
	ai._planned_light = false
	assert(ai._use_light_attack(), "cautious attacks light only")
	ai._wait_for_opening = false
	assert(not ai._ready_to_initiate(0.016), "cautious does not initiate on an idle target")
	ai._patience_left = 0.0
	assert(not ai._ready_to_initiate(0.016), "cautious ignores run-out patience")
	_set_posture(enemy, 50.0)
	await physics_frame
	assert(ai._posture_cautious, "still cautious at 50% (hysteresis)")
	_set_posture(enemy, 40.0)
	await physics_frame
	assert(not ai._posture_cautious, "caution ends at 40%")
	assert(ai._can_parry_now(), "parry allowed again")
	print("TEST 4 OK")

	# ---------- TEST 5 ----------
	print("\n[TEST 5] Caution live: 8 heavy swings at a cautious pro — never parries")
	_setup_ai(1.0)
	var parries: int = 0
	var defended: int = 0
	for i in 8:
		_reset(1.6)
		for f in 6:
			await physics_frame
		_set_posture(enemy, 75.0)
		await physics_frame
		assert(ai._posture_cautious, "cautious at round start")
		assert(player.cmd_attack(), "player swings heavy")
		for f in 70:
			await physics_frame
			if enemy.defense_component.block_state == DefenseComponent.BlockState.ACTIVE_PARRY:
				parries += 1
		if reactions.size() > 0 and reactions[0] != 0:
			defended += 1
	print("  parry frames=%d, defended=%d/8" % [parries, defended])
	assert(parries == 0, "cautious pro never opens a parry window")
	assert(defended >= 6, "cautious pro still defends (block/dodge)")
	print("TEST 5 OK")

	# ---------- TEST 6 ----------
	print("\n[TEST 6] posture_caution multipliers via personalities; novice never cautious")
	var turtle: AIPersonality = load("res://resources/ai/personality_turtle.tres")
	var bully: AIPersonality = load("res://resources/ai/personality_bully.tres")
	var mt: float = turtle.multiplier_for(AIParams.POSTURE_CAUTION)
	var mb: float = bully.multiplier_for(AIParams.POSTURE_CAUTION)
	print("  turtle x%.2f, bully x%.2f" % [mt, mb])
	assert(absf(mt - (0.6 * 1.5 + 0.4 * 1.2)) < 0.01, "turtle multiplier")
	assert(absf(mb - (0.7 * 0.8 + 0.3 * 0.5)) < 0.01, "bully multiplier")
	_setup_ai(0.0)
	_reset(2.2)
	await physics_frame  # ИИ видит сброс шкалы (выход из осторожности прошлого теста)
	_set_posture(enemy, 75.0)
	await physics_frame
	assert(not ai._posture_cautious, "novice never cautious")
	print("TEST 6 OK")

	# ---------- TEST 7 ----------
	print("\n[TEST 7] Pressure: target posture >70% → no waiting, heavy instead of light; exits at ≤40%")
	_setup_ai(1.0)
	_reset(1.6)
	_set_posture(player, 75.0)
	await physics_frame
	assert(ai._pressing, "pro presses at 75% target posture")
	ai._wait_for_opening = true
	ai._patience_left = 99.0
	assert(ai._ready_to_initiate(0.016), "pressing initiates without a window")
	ai._planned_light = true
	assert(not ai._use_light_attack(), "pressing uses heavy even if light was planned")
	for i in 30:
		assert(ai._heavy_vs_parrier(true) != &"light", "pressing never swaps heavy for light")
	enemy_actions.clear()
	ai.attack_cooldown_timer = 0.0
	for f in 30:
		await physics_frame
		if not enemy_actions.is_empty():
			break
	print("  enemy actions: %s" % [enemy_actions])
	assert(enemy_actions.has(&"attack_heavy"), "pressing pro swings heavy")
	assert(_has_decision("давит"), "pressing reason logged")
	_set_posture(player, 40.0)
	await physics_frame
	assert(not ai._pressing, "pressure ends at 40%")
	_setup_ai(0.0)
	_reset(1.6)
	await physics_frame
	_set_posture(player, 75.0)
	await physics_frame
	assert(not ai._pressing, "novice never presses")
	print("TEST 7 OK")

	# ---------- TEST 8 ----------
	print("\n[TEST 8] Fight log: break, finisher run, finisher hit")
	_setup_ai(1.0)
	var rec := FightRecorder.new()
	root.add_child(rec)
	rec.start(player, enemy)
	var log_path: String = rec.path
	r = await _break_player_and_wait(3.0)
	assert(r["finished"], "finished while recording")
	rec.stop("тест")
	var text: String = FileAccess.get_file_as_string(log_path)
	for part: String in ["ШКАЛА СЛОМА ПОЛНА", "БЕЖИТ ДОБИВАТЬ", "ДОБИВАНИЕ", "ДОБИТ −"]:
		assert(text.contains(part), "log contains '%s'" % part)
	DirAccess.remove_absolute(log_path)
	rec.queue_free()
	print("TEST 8 OK")

	print("\n--- ALL AI POSTURE TESTS PASSED ---")
	quit()
