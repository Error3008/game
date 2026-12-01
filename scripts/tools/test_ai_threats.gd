extends SceneTree
## Этап 4.1: ИИ отвечает на новые угрозы с учётом профессионализма.
## Игрок (контроллер выключен) бьёт приёмами, враг (живой EnemyAIController) реагирует.
## Статистика на фиксированном сиде: профи ошибается реже новичка, но ошибки есть у обоих.

var player: Player
var enemy: Enemy
var ai: EnemyAIController

# Итог текущего раунда
var _reactions: Array[Dictionary] = []
var _punished: int = 0
## Враг готов атаковать сразу (перезарядка 0) — для проверки «не бьёт в замах Напролома».
var _attack_ready: bool = false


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
	ai.dodge_chance = 0.5
	ai.block_chance = 0.5
	ai.parry_chance = 0.25
	ai.can_dodge = true
	ai.can_block = true
	ai.tactical_block_chance = 0.0
	ai.can_kick = false
	ai.can_heal_self = false
	ai.attack_cooldown_min = 60.0
	ai.attack_cooldown_max = 60.0


## Чистый старт раунда: оба на месте, лицом друг к другу, без откатов и отложенных реакций.
func _reset_round() -> void:
	for a: CombatCharacter3D in [player, enemy]:
		a.restore_full()
		a.dash_component.dash_cooldown_timer = 0.0
	player.global_position = Vector3.ZERO
	enemy.global_position = Vector3(0.0, 0.0, -1.6)
	player.cmd_set_target(enemy)
	player.cmd_face_point(enemy.global_position, 1.0)
	ai.target = player
	ai.current_state = EnemyAIController.State.COMBAT
	ai.attack_cooldown_timer = 60.0
	ai.dodge_cooldown_timer = 0.0
	ai.is_defense_pending = false
	ai.is_dodge_pending = false
	ai.block_hold_timer = 0.0
	ai._series_guard = false
	ai._punish_left = 0.0
	ai._has_reacted_to_attack = false
	enemy.cmd_set_target(player)
	_reactions.clear()
	_punished = 0


func _on_reaction(threat: int, ideal: bool, action: int) -> void:
	_reactions.append({"threat": threat, "ideal": ideal, "action": action})


## Один замах игрока приёмом `id` (обычная тяжёлая при id == &"", лёгкая при &"light").
## Возвращает: реакция (первая), блокировал ли враг, уклонялся ли, начал ли свою атаку.
func _swing(id: StringName, frames: int = 70) -> Dictionary:
	_reset_round()
	for f in 6:
		await physics_frame
	var started: bool
	if id == &"":
		started = player.cmd_attack()
	elif id == &"light":
		started = player.cmd_attack_light()
	else:
		started = player.cmd_technique(id)
	assert(started, "player starts '%s'" % id)
	if _attack_ready:
		ai.attack_cooldown_timer = 0.0
	var out := {"blocked": false, "dashed": false, "enemy_attacked": false}
	for f in frames:
		await physics_frame
		if enemy.is_blocking():
			out["blocked"] = true
		if enemy.is_dashing:
			out["dashed"] = true
		if enemy.is_attacking and player.is_attacking:
			out["enemy_attacked"] = true
	out["reaction"] = _reactions[0] if _reactions.size() > 0 else {}
	return out


## Статистика по N замахам: доля блоков (реальных, по состоянию актора) и ошибок (не идеальный ответ).
func _stats(id: StringName, prof: float, n: int) -> Dictionary:
	_setup_ai(prof)
	var blocks := 0
	var mistakes := 0
	var reacted := 0
	for i in n:
		var r: Dictionary = await _swing(id)
		if r["blocked"]:
			blocks += 1
		var reaction: Dictionary = r["reaction"]
		if reaction.is_empty():
			continue
		reacted += 1
		if not reaction["ideal"]:
			mistakes += 1
	return {"blocks": blocks, "mistakes": mistakes, "reacted": reacted}


func _run_tests() -> void:
	print("--- STARTING AI THREAT TESTS ---")
	seed(4101)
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
	ai.defense_reaction.connect(_on_reaction)
	ai.punish_started.connect(func() -> void: _punished += 1)
	TechniqueLoadout.give(player, TechniqueLoadout.load_all())

	# ---------- TEST 1 ----------
	print("\n[TEST 1] Threat classification: lunge / crush / series / plain heavy / plain light")
	_setup_ai(1.0)
	var cases := {
		&"piercing_lunge": EnemyAIController.Threat.UNBLOCKABLE,
		&"crush": EnemyAIController.Threat.HYPER_ARMOR,
		&"series": EnemyAIController.Threat.SERIES,
		&"": EnemyAIController.Threat.HEAVY,
		&"light": EnemyAIController.Threat.LIGHT,
	}
	for id: StringName in cases:
		var r: Dictionary = await _swing(id)
		var reaction: Dictionary = r["reaction"]
		assert(not reaction.is_empty(), "enemy reacts to '%s'" % id)
		assert(reaction["threat"] == cases[id], "'%s' -> threat %d, got %d" % [id, cases[id], reaction["threat"]])
	print(">> TEST 1 PASSED")

	# ---------- TEST 2 ----------
	print("\n[TEST 2] Unblockable: professional blocks much less often than novice, both make mistakes")
	var n := 80
	var pro: Dictionary = await _stats(&"piercing_lunge", 0.9, n)
	var nov: Dictionary = await _stats(&"piercing_lunge", 0.2, n)
	print("  pro  (0.9): blocks %d/%d, mistakes %d/%d" % [pro["blocks"], n, pro["mistakes"], pro["reacted"]])
	print("  novice(0.2): blocks %d/%d, mistakes %d/%d" % [nov["blocks"], n, nov["mistakes"], nov["reacted"]])
	assert(pro["reacted"] >= n - 2 and nov["reacted"] >= n - 2, "enemy reacts to (almost) every lunge")
	assert(nov["blocks"] >= pro["blocks"] + 6, "novice blocks the unblockable noticeably more often")
	assert(pro["mistakes"] > 0, "professional is not perfect")
	assert(nov["mistakes"] > 0, "novice makes mistakes")
	assert(nov["mistakes"] > pro["mistakes"], "novice makes more mistakes")
	print(">> TEST 2 PASSED")

	# ---------- TEST 3 ----------
	print("\n[TEST 3] Unblockable, ideal: side dash; without a dash available - no block either")
	_setup_ai(1.0)
	var r3: Dictionary = await _swing(&"piercing_lunge")
	assert(r3["reaction"]["ideal"] and r3["reaction"]["action"] == 4, "ideal answer = side dodge")
	assert(r3["dashed"] and not r3["blocked"], "enemy dashes and does not block")
	ai.can_dodge = false
	var r3b: Dictionary = await _swing(&"piercing_lunge")
	assert(r3b["reaction"]["ideal"] and r3b["reaction"]["action"] == 0, "no dash -> ideal is to do nothing")
	assert(not r3b["blocked"], "no pointless block against the unblockable")
	print(">> TEST 3 PASSED")

	# ---------- TEST 4 ----------
	print("\n[TEST 4] Hyper armor: parry or dodge, never plain block; no counter-attack into the windup")
	_setup_ai(1.0)
	var seen_parry := false
	var seen_dodge := false
	_attack_ready = true
	for i in 12:
		var r4: Dictionary = await _swing(&"crush")
		var action: int = r4["reaction"]["action"]
		assert(action == 1 or action == 3, "crush -> dodge(1) or parry(3), got %d" % action)
		seen_parry = seen_parry or action == 3
		seen_dodge = seen_dodge or action == 1
		assert(not r4["enemy_attacked"], "professional does not swing into the crush windup")
	_attack_ready = false
	assert(seen_parry and seen_dodge, "both answers occur")
	print(">> TEST 4 PASSED")

	# ---------- TEST 5 ----------
	print("\n[TEST 5] Series: professional holds block through all hits, no dash mid-series")
	_setup_ai(1.0)
	ai.dodge_chance = 1.0
	_reset_round()
	for f in 6:
		await physics_frame
	assert(player.cmd_technique(&"series"), "series starts")
	var hits_started := 1
	var dashed := false
	var blocking_on_later_hits := 0
	var later_hit_frames := 0
	for f in 240:
		await physics_frame
		var tc: TechniqueComponent = player.technique_component
		if not player.is_attacking and tc.chain_pending() and hits_started < 3:
			if player.cmd_technique(&"series"):
				hits_started += 1
		if enemy.is_dashing:
			dashed = true
		if hits_started >= 2 and player.is_attacking:
			later_hit_frames += 1
			if enemy.is_blocking():
				blocking_on_later_hits += 1
		if hits_started >= 3 and not player.is_attacking:
			break
	assert(hits_started == 3, "all three series hits were thrown, got %d" % hits_started)
	assert(not dashed, "no dodge in the middle of the series")
	assert(later_hit_frames > 0 and blocking_on_later_hits == later_hit_frames, \
		"guard held during hits 2-3 (%d/%d frames)" % [blocking_on_later_hits, later_hit_frames])
	print(">> TEST 5 PASSED")

	# ---------- TEST 6 ----------
	print("\n[TEST 6] Punish after parry: professional hits the stunned target, novice never")
	for prof: float in [1.0, 0.0]:
		_setup_ai(prof)
		ai.dodge_chance = 0.0
		ai.block_chance = 1.0
		ai.parry_chance = 1.0
		var parried := 0
		var punished := 0
		var punish_hits := 0
		for i in 8:
			_reset_round()
			var hp_before: float = player.current_health
			for f in 6:
				await physics_frame
			assert(player.cmd_attack(), "player swings")
			var was_parried := false
			for f in 150:
				await physics_frame
				if player.is_staggered:
					was_parried = true
			if was_parried:
				parried += 1
			punished += _punished
			if player.current_health < hp_before:
				punish_hits += 1
		print("  prof %.1f: parried %d/8, punished %d, hits %d" % [prof, parried, punished, punish_hits])
		assert(parried > 0, "enemy parries sometimes")
		if prof >= 1.0:
			assert(punished == parried and punish_hits == parried, "every parry is punished with a hit")
		else:
			assert(punished == 0 and punish_hits == 0, "zero professionalism never punishes")
	print(">> TEST 6 PASSED")

	# ---------- TEST 7 ----------
	print("\n[TEST 7] Plain attacks: professional blocks light, parries/dodges heavy; novice errs")
	_setup_ai(1.0)
	for i in 8:
		var rl: Dictionary = await _swing(&"light")
		assert(rl["reaction"]["ideal"] and rl["reaction"]["action"] == 2, "light -> block, got %d" % rl["reaction"]["action"])
		assert(rl["blocked"] and not rl["dashed"], "professional blocks the light attack, no dash")
		var rh: Dictionary = await _swing(&"")
		var ah: int = rh["reaction"]["action"]
		assert(rh["reaction"]["ideal"] and (ah == 1 or ah == 3), "heavy -> dodge(1) or parry(3), got %d" % ah)
	var pro_l: Dictionary = await _stats(&"light", 0.9, 30)
	var nov_l: Dictionary = await _stats(&"light", 0.2, 30)
	print("  light: pro mistakes %d/%d, novice mistakes %d/%d" % [pro_l["mistakes"], pro_l["reacted"], nov_l["mistakes"], nov_l["reacted"]])
	assert(nov_l["mistakes"] > pro_l["mistakes"], "novice errs more on plain attacks too")
	print(">> TEST 7 PASSED")

	print("\nALL AI THREAT TESTS PASSED 100%!")
	quit()
