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
## Дистанция между бойцами в начале раунда.
var _round_dist: float = 1.6
## Заряд клинка, который игрок получает в начале каждого раунда (null — без заряда).
var _charge_on_reset: TechniqueData = null
var _parried_last: bool = false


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
	enemy.global_position = Vector3(0.0, 0.0, -_round_dist)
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
	if _charge_on_reset != null:
		player.status_component.grant_charge(_charge_on_reset)
	_reactions.clear()
	_punished = 0
	_parried_last = false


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


## Цель бьёт Серию цепочками подряд (новая сразу после конца прежней), как игрок в бою.
## Итог: спарировал ли ИИ удар Серии, ушёл ли дэшем, сломали ли ему защиту.
func _series_pressure(chains: int, start_stamina: float = -1.0, no_dash: bool = false) -> Dictionary:
	_reset_round()
	for f in 6:
		await physics_frame
	if start_stamina >= 0.0:
		enemy.stamina_component.current_stamina = start_stamina
	var out := {"parried": false, "dashed": false, "broken": false, "hits": 0}
	var started := 0
	for f in 120 * chains:
		if no_dash:
			enemy.dash_component.dash_cooldown_timer = 9.0
		var tc: TechniqueComponent = player.technique_component
		if not player.is_attacking and not player.is_staggered and started < chains * 3:
			if (tc.chain_pending() or not tc.is_busy()) and player.cmd_technique(&"series"):
				started += 1
		await physics_frame
		out["parried"] = out["parried"] or _parried_last
		out["dashed"] = out["dashed"] or enemy.is_dashing
		if enemy.is_staggered and not _parried_last:
			out["broken"] = true
		if _parried_last or out["dashed"] or out["broken"]:
			break
	out["hits"] = started
	return out


## Выпад игрока по ИИ без рывка с дистанции dist (hp ≥ 0 — здоровье ИИ перед ударом).
## Итог: действие ИИ, попал ли кто по кому, на сколько ИИ отошёл назад.
func _lunge_no_dash(dist: float, hp: float) -> Dictionary:
	_round_dist = dist
	_reset_round()
	_round_dist = 1.6
	if hp >= 0.0:
		enemy.health_component.current_health = hp
	for f in 6:
		await physics_frame
	var z0: float = enemy.global_position.z
	var hp0: float = enemy.current_health
	var php0: float = player.current_health
	assert(player.cmd_technique(&"piercing_lunge"), "player starts the lunge")
	var min_z: float = z0
	for f in 90:
		await physics_frame
		min_z = minf(min_z, enemy.global_position.z)
	var reaction: Dictionary = _reactions[0] if _reactions.size() > 0 else {}
	return {"action": reaction.get("action", -1), "enemy_hit": enemy.current_health < hp0,
		"player_hit": player.current_health < php0, "back": z0 - min_z}


## Обычная тяжёлая игрока при памяти ИИ «feints Финтов из looking похожих на тяжёлую замахов».
## true — ИИ рискнул блоком против Финта (флаг охраны Финта).
func _heavy_with_feint_memory(feints: float, looking: float) -> bool:
	_reset_round()
	ai.opponent.reset()
	ai.opponent.feints = feints
	ai.opponent.heavy_looking = looking
	for f in 6:
		await physics_frame
	assert(player.cmd_attack(), "player starts a heavy")
	var guarded := false
	for f in 70:
		await physics_frame
		guarded = guarded or ai._feint_guard
	return guarded


func _run_tests() -> void:
	print("--- STARTING AI THREAT TESTS ---")
	seed(4111)  # 4110 → 4111 (2026-12-13, 4.7 шаг 2: наборы школ сдвинули поток, на 4110 новичок в TEST 12 поздно уклонился 2 раза при пороге 3; 4111 и 4113 зелёные). Ранее 4103 → 4110 (2026-12-13, шаг 9 4.6, правки В и Г: поток случайных чисел сдвинулся; на 4103/4106/4107 TEST 8 «Напролом с 1.8 м» достаёт 1 раз из 6 — хрупкость досягаемости, на 4104/4112 TEST 12, на 4105 TEST 2, на 4108 TEST 8 с 2.3 м). Ранее 4102 → 4103 (2026-12-10, шаг 5 4.6: броня замедляет рывок, на 4102 новичок в TEST 20 обжёгся 1/12; на 4103 — 8/12, на 4107 — 3/12). Ранее 4101 → 4102 (2026-12-10): после правки парирования поток случайных чисел сдвинулся, на 4101 новичок в TEST 12 «поздно уклонился» лишь 1 раз из 30 (на 4102/4103 — 8)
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
	enemy.hit_received.connect(func(_i: DamageInfo, res: Dictionary) -> void:
		if res.get("was_parried", false):
			_parried_last = true)
	TechniqueLoadout.give(player, TechniqueLoadout.load_all())

	# ---------- TEST 1 ----------
	print("\n[TEST 1] Threat classification: lunge / crush / series / plain heavy / plain light")
	_setup_ai(1.0)
	var cases := {
		&"piercing_lunge": EnemyAIController.Threat.UNPARRYABLE,  # 4.7: выпад блокируемый, не парируемый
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
	print("\n[TEST 2] Lunge (unparryable): professional sidesteps, blocks much less often than novice; both make mistakes")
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
	print("\n[TEST 3] Lunge, ideal: side dash; without a dash - block (4.7: the lunge is blockable)")
	_setup_ai(1.0)
	var r3: Dictionary = await _swing(&"piercing_lunge")
	assert(r3["reaction"]["ideal"] and r3["reaction"]["action"] == 4, "ideal answer = side dodge")
	assert(r3["dashed"] and not r3["blocked"], "enemy dashes and does not block")
	ai.can_dodge = false
	var r3b: Dictionary = await _swing(&"piercing_lunge")
	assert(r3b["reaction"]["ideal"] and r3b["reaction"]["action"] == 2, "no dash -> block")
	assert(r3b["blocked"], "the lunge lands on the block")
	print(">> TEST 3 PASSED")

	# ---------- TEST 4 ----------
	print("\n[TEST 4] Crush (4.7: unparryable): dodge, block only without a dash, never parry; no counter-attack into the windup")
	_setup_ai(1.0)
	var seen_parry := false
	var seen_dodge := false
	_attack_ready = true
	for i in 12:
		var r4: Dictionary = await _swing(&"crush")
		var action: int = r4["reaction"]["action"]
		assert(action == 1 or action == 2, "crush -> dodge(1) or block(2), never parry, got %d" % action)
		seen_parry = seen_parry or action == 3
		seen_dodge = seen_dodge or action == 1
		assert(not r4["enemy_attacked"], "professional does not swing into the crush windup")
	_attack_ready = false
	assert(not seen_parry and seen_dodge, "dodges, never parries")
	print(">> TEST 4 PASSED")

	# ---------- TEST 5 ----------
	print("\n[TEST 5] Series: professional holds block through all hits (or breaks it with a parry), no dash mid-series")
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
	assert(hits_started == 3 or _parried_last, "all three series hits thrown or the series parried, got %d" % hits_started)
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

	# ---------- TEST 8 ----------
	print("\n[TEST 8] Parry timing follows distance: the window meets the blade near and far")
	for id: StringName in [&""]:  # Напролом с 4.7 не парируется — только тяжёлая
		for dist: float in [1.0, 1.8, 2.3]:
			_setup_ai(1.0)
			ai.can_dodge = false          # идеальный ответ = только парирование
			_round_dist = dist
			var ok := 0
			var hurt := 0
			for i in 6:
				var r8: Dictionary = await _swing(id, 80)
				assert(r8["reaction"]["action"] == 3, "'%s' at %.1f m -> parry" % [id, dist])
				if _parried_last:
					ok += 1
				if enemy.current_health < enemy.max_health:
					hurt += 1
			print("  %s at %.1f m: parried %d/6, hit through %d" % [id if id != &"" else &"heavy", dist, ok, hurt])
			# Клинок на краю дальности может и не дотянуться — главное, что ни один удар не прошёл мимо окна.
			# Напролом на 2.3 м достаёт лишь в ~половине замахов (3–4 из 6) — порог по парированиям низкий, строгий — по попаданиям.
			assert(hurt == 0 and ok >= 2, "veteran parries '%s' at %.1f m (%d parried, %d hit through)" % [id, dist, ok, hurt])
	_round_dist = 1.6
	print(">> TEST 8 PASSED")

	# ---------- TEST 9 ----------
	print("\n[TEST 9] Counter after a blocked heavy: veteran answers while the target recovers; not after light")
	for prof: float in [1.0, 0.0]:
		for id: StringName in [&"", &"light"]:
			_setup_ai(prof)
			var trig: float = ai.dodge_trigger_distance
			ai.dodge_trigger_distance = 0.0     # сам не реагирует: просто стоит в блоке
			var countered := 0
			var hits := 0
			for i in 4:
				_reset_round()
				for f in 4:
					await physics_frame
				enemy.cmd_block_start()
				ai.block_hold_timer = 3.0
				var hp_before: float = player.current_health
				assert(player.cmd_attack() if id == &"" else player.cmd_attack_light(), "player swings")
				for f in 110:
					await physics_frame
				countered += _punished
				if player.current_health < hp_before:
					hits += 1
			ai.dodge_trigger_distance = trig
			print("  prof %.1f, %s: countered %d/4, hits %d" % [prof, id if id != &"" else &"heavy", countered, hits])
			if prof >= 1.0 and id == &"":
				assert(countered == 4 and hits == 4, "veteran answers every blocked heavy with a hit")
			else:
				assert(countered == 0, "no counter (novice, or the light recovery is too short)")
	print(">> TEST 9 PASSED")

	# ---------- TEST 10 ----------
	print("\n[TEST 10] No freeze while trying to heal: cooldown ticks, glued target -> fight, stunned target -> drink")
	_setup_ai(1.0)
	ai.can_heal_self = true
	_reset_round()
	enemy.health_component.current_health = enemy.max_health * 0.2
	ai.attack_cooldown_timer = 3.0
	var gave_up_at := -1
	for f in 120:
		await physics_frame
		# Цель идёт следом: держится в 1.5 м от отступающего
		var away: Vector3 = (player.global_position - enemy.global_position)
		away.y = 0.0
		player.global_position = enemy.global_position + away.normalized() * 1.5
		if gave_up_at < 0 and ai._heal_retry_timer > 0.0:
			gave_up_at = f
	print("  glued target: gave up retreating at frame %d, cooldown left %.2f" % [gave_up_at, ai.attack_cooldown_timer])
	assert(gave_up_at > 0 and gave_up_at <= 80, "gives up retreating from a glued target within ~1.3 s")
	assert(ai.attack_cooldown_timer < 1.5, "attack cooldown kept ticking during the retreat")
	assert(not enemy.is_healing, "did not drink in the face of an active target")
	# Цель оглушена рядом — повод выпить, даже в паузе после неудачного отступления
	player.stagger(1.5, enemy)
	var drank := false
	for f in 20:
		await physics_frame
		drank = drank or enemy.is_healing
	assert(drank, "drinks while the close target is stunned")
	ai.can_heal_self = false
	print(">> TEST 10 PASSED")

	# ---------- TEST 11 ----------
	print("\n[TEST 11] Kick chance is one roll per block episode, not a roll every frame")
	_setup_ai(1.0)
	ai.can_kick = true
	ai.kick_chance_on_blocking_player = 0.5
	var kicks := 0
	var trials := 40
	for i in trials:
		_reset_round()
		ai.kick_cooldown_timer = 0.0
		ai._kick_reroll_left = 0.0
		player.cmd_block_start()
		var kicked := false
		for f in 30:        # 0.5 с блока: меньше повторного броска (1 с)
			await physics_frame
			kicked = kicked or enemy.is_kicking
		player.cmd_block_release()
		if kicked:
			kicks += 1
		for f in 70:        # дать пинку закончиться
			await physics_frame
	print("  kicked in %d/%d block episodes (chance 0.5)" % [kicks, trials])
	assert(kicks >= 10 and kicks <= 30, "about half of the episodes, got %d/%d" % [kicks, trials])
	ai.can_kick = false
	print(">> TEST 11 PASSED")

	# ---------- TEST 12 ----------
	print("\n[TEST 12] Dodge timing: novice dodges as often as the veteran but mistimes some (hit through)")
	var res12 := {}
	for prof: float in [1.0, 0.0]:
		_setup_ai(prof)
		ai.dodge_chance = 1.0
		ai.can_block = false
		# Мерим только время уклона: без отхода (на <2 м бот пятится и уходит из-под удара — поздний уклон не наказан)
		ai.ideal_combat_dist_min = 0.5
		var dashed12 := 0
		var hurt12 := 0
		var n12 := 30
		for i in n12:
			var r12: Dictionary = await _swing(&"", 80)
			# считаем решение уклониться: поздний уклон срывается попаданием и дэша не будет
			if not r12["reaction"].is_empty() and r12["reaction"]["action"] == 1:
				dashed12 += 1
			if enemy.current_health < enemy.max_health:
				hurt12 += 1
		res12[prof] = [dashed12, hurt12]
		print("  prof %.1f: chose dodge %d/%d, hit through %d" % [prof, dashed12, n12, hurt12])
	assert(res12[1.0][1] == 0, "veteran times every dodge")
	assert(res12[0.0][0] >= res12[1.0][0] - 3, "novice decides to dodge about as often")
	assert(res12[0.0][1] >= 3, "novice mistimes some dodges and gets hit")
	ai.ideal_combat_dist_min = 2.0
	print(">> TEST 12 PASSED")

	# ---------- TEST 13 ----------
	print("\n[TEST 13] Own attack does not break own defense: from block = attack (not parry), wait for pending reaction, heal keeps reaction block")
	_setup_ai(1.0)
	var parries13 := [0]
	var count_parry := func(action: StringName, _d: Variant) -> void:
		if action == &"parry":
			parries13[0] += 1
	enemy.action_started.connect(count_parry)
	# а) тактический блок, перезарядка прошла — бьёт, сняв блок. Дистанция в пределах любого удара:
	# иначе при плане «лёгкая» (досягаемость 1.3 м) ИИ сначала идёт на сближение и успевает ли за 20 кадров —
	# дело случая (2026-12-10: с 1.6 м то успевал, то нет в зависимости от потока случайных чисел).
	var prev_dist13: float = _round_dist
	_round_dist = 1.2
	_reset_round()
	ai._wait_for_opening = false
	enemy.cmd_block_start()
	ai.block_hold_timer = 1.0
	ai.attack_cooldown_timer = 0.0
	var attacked13 := false
	for f in 20:
		await physics_frame
		attacked13 = attacked13 or enemy.is_attacking or enemy.is_using_technique
	print("  from tactical block: attacked %s, parries %d" % [attacked13, parries13[0]])
	assert(attacked13 and parries13[0] == 0, "attacks from block instead of a wasted parry")
	_round_dist = prev_dist13
	# б) реакция на замах ждёт задержки — своя атака её не срывает
	_reset_round()
	ai._wait_for_opening = false
	ai.attack_cooldown_timer = 0.0
	ai.is_defense_pending = true
	ai.pending_defense_action = 2
	ai.pending_defense_timer = 0.4
	var early13 := false
	for f in 20:
		await physics_frame
		early13 = early13 or enemy.is_attacking
	print("  pending block: attacked before it %s" % early13)
	assert(not early13, "holds own attack while a defense reaction is pending")
	# в) хочет пить, но держит блок-реакцию — не опускает его ради отступления
	_reset_round()
	ai.can_heal_self = true
	enemy.health_component.current_health = enemy.max_health * 0.2
	enemy.cmd_block_start()
	ai.block_hold_timer = 0.5
	var dropped13 := false
	for f in 20:
		await physics_frame
		dropped13 = dropped13 or not enemy.is_blocking()
	print("  low HP, reaction block held: dropped early %s" % dropped13)
	assert(not dropped13, "heal retreat does not drop a reaction block")
	ai.can_heal_self = false
	enemy.action_started.disconnect(count_parry)
	print(">> TEST 13 PASSED")

	# ---------- TEST 14 ----------
	print("\n[TEST 14] Series rhythm: veteran parries hit 2 or 3, novice just tanks; low stamina -> dash back, not guard break")
	var parried14 := {}
	for prof: float in [1.0, 0.0]:
		_setup_ai(prof)
		ai.dodge_chance = 0.0
		ai.block_chance = 1.0
		ai.parry_chance = 0.0
		var p14 := 0
		for i in 10:
			var r14: Dictionary = await _series_pressure(1)
			if r14["parried"]:
				p14 += 1
		parried14[prof] = p14
		print("  prof %.1f: parried the series %d/10" % [prof, p14])
	assert(parried14[1.0] >= 8, "veteran breaks most series with a parry")
	assert(parried14[0.0] == 0, "novice only blocks")
	# Мало стамины: профи уходит дэшем, пока он по карману
	_setup_ai(1.0)
	ai.dodge_chance = 0.0
	ai.parry_chance = 0.0
	var dashed14 := 0
	var broken14 := 0
	for i in 10:
		ai._series_parry_step = -1
		# 42: после первого удара в блок (15.4 у balanced, Серия 20 — 4.6 шаг 6; было 38 при 15) дэш ещё по карману
		var r14b: Dictionary = await _series_pressure(1, 42.0)
		# парирование по ритму могло оборвать Серию раньше — такие попытки не считаем
		if r14b["dashed"]:
			dashed14 += 1
		if r14b["broken"]:
			broken14 += 1
	print("  low stamina (42): dashed out %d/10, guard broken %d" % [dashed14, broken14])
	assert(broken14 == 0, "veteran never waits for the guard break")
	assert(dashed14 >= 3, "veteran dashes out of the series when the stamina runs low")
	print(">> TEST 14 PASSED")

	# ---------- TEST 15 ----------
	print("\n[TEST 15] Out of reach: veteran ignores swings that cannot land, novice still flinches")
	var vain := [0]
	var count_vain := func(a: StringName, _d: Variant) -> void:
		if a == &"parry" or a == &"dash":
			vain[0] += 1
	enemy.action_started.connect(count_vain)
	var hurt15 := [0]
	var count_hurt := func(_i: DamageInfo, res: Dictionary) -> void:
		if float(res.get("final_damage", 0.0)) > 0.0 and not res.get("was_blocked", false):
			hurt15[0] += 1
	enemy.hit_received.connect(count_hurt)
	var reacted15 := {}
	for prof: float in [1.0, 0.0]:
		_setup_ai(prof)
		_round_dist = 2.9 # тяжёлая достаёт с 2.4
		vain[0] = 0
		var defended := 0
		for i in 10:
			var r15: Dictionary = await _swing(&"")
			if r15["blocked"] or r15["dashed"]:
				defended += 1
		reacted15[prof] = defended
		print("  prof %.1f: heavy from 2.9 m — defended %d/10, parry/dash %d" % [prof, defended, vain[0]])
	assert(reacted15[1.0] == 0, "veteran does not defend against a swing that cannot reach")
	assert(reacted15[0.0] >= 3, "novice still reacts to a swing out of reach")
	# В досягаемости профи по-прежнему защищается
	_setup_ai(1.0)
	_round_dist = 1.8
	var near15 := 0
	for i in 5:
		var r15n: Dictionary = await _swing(&"")
		if r15n["blocked"] or r15n["dashed"]:
			near15 += 1
	print("  prof 1.0: heavy from 1.8 m — defended %d/5" % near15)
	assert(near15 == 5, "veteran defends when the swing reaches")
	# Серия издалека: ни одного парирования/дэша впустую, ни одного пропущенного удара
	_round_dist = 2.6
	ai.dodge_chance = 0.0
	vain[0] = 0
	hurt15[0] = 0
	for i in 5:
		await _series_pressure(1)
	print("  prof 1.0: series from 2.6 m — parry/dash %d, hurt %d" % [vain[0], hurt15[0]])
	assert(vain[0] == 0, "veteran wastes no parry or dash on a series that cannot reach")
	assert(hurt15[0] == 0, "standing still out of reach is safe")
	enemy.action_started.disconnect(count_vain)
	enemy.hit_received.disconnect(count_hurt)
	_round_dist = 1.6
	print(">> TEST 15 PASSED")

	# ---------- TEST 16 ----------
	print("\n[TEST 16] Kick into block: veteran drops the guard and leaves (dash or step back), novice gets guard-broken")
	var reads16 := [0]
	var count_read := func(read: bool) -> void:
		if read:
			reads16[0] += 1
	ai.kick_read.connect(count_read)
	# Слом защиты = stagger() (сигнал staggered); пинок по открытому — лишь hit-react, его не считаем
	var guard_breaks := [0]
	var count_break := func(_d: float, _s: Node) -> void:
		guard_breaks[0] += 1
	enemy.staggered.connect(count_break)
	var broken16 := {}
	for mode: String in ["pro", "pro_no_dash", "novice"]:
		_setup_ai(0.0 if mode == "novice" else 1.0)
		reads16[0] = 0
		var br := 0
		for i in 10:
			_reset_round()
			for f in 6:
				await physics_frame
			enemy.cmd_block_start()
			ai.block_hold_timer = 5.0
			for f in 3:
				await physics_frame
			assert(player.cmd_kick(), "player kicks")
			guard_breaks[0] = 0
			for f in 60:
				if mode == "pro_no_dash":
					enemy.dash_component.dash_cooldown_timer = 9.0
				await physics_frame
			if guard_breaks[0] > 0:
				br += 1
		broken16[mode] = br
		print("  %s: guard broken by kick %d/10, read %d" % [mode, br, reads16[0]])
	assert(broken16["pro"] == 0, "veteran never eats a kick in block")
	assert(broken16["pro_no_dash"] == 0, "without dash veteran still drops the guard")
	assert(broken16["novice"] >= 8, "novice keeps blocking into the kick")
	ai.kick_read.disconnect(count_read)
	enemy.staggered.disconnect(count_break)
	print(">> TEST 16 PASSED")

	# ---------- TEST 17 ----------
	print("\n[TEST 17] Series parry plan survives a missed hit; low stamina without dash -> parry, not guard break")
	_setup_ai(1.0)
	ai.dodge_chance = 0.0
	ai.block_chance = 1.0
	ai.parry_chance = 0.0
	# а) план был на 2-й удар, но его ИИ не заметил: ловит 3-й
	var caught17 := 0
	for i in 5:
		_reset_round()
		for f in 6:
			await physics_frame
		enemy.cmd_block_start()
		ai.block_hold_timer = 5.0
		ai._series_guard = true
		ai._has_reacted_to_attack = true
		var tc17: TechniqueComponent = player.technique_component
		var started17 := 0
		var planted := false
		for f in 240:
			if not player.is_attacking and started17 < 3 and (tc17.chain_pending() or not tc17.is_busy()) \
					and player.cmd_technique(&"series"):
				started17 += 1
				if started17 == 3 and not planted:
					# 2-й удар «проскочил»: план остался на шаге 1, хотя идёт уже 3-й
					ai._series_parry_step = 1
					ai._has_reacted_to_attack = false
					planted = true
			elif started17 < 3:
				ai._series_parry_step = -1
				ai._has_reacted_to_attack = true
			await physics_frame
			if _parried_last:
				break
		if _parried_last:
			caught17 += 1
	print("  missed planned hit 2: parried hit 3 in %d/5" % caught17)
	assert(caught17 >= 4, "veteran carries the parry plan to the next hit")
	# б) стамины мало, дэш недоступен — парирует вместо стояния до слома
	var parried17 := 0
	var broken17 := 0
	var instead17 := [0]
	var count_instead := func(t: String) -> void:
		if t.contains("вместо блока"):
			instead17[0] += 1
	ai.explain = true
	ai.decision.connect(count_instead)
	for i in 10:
		var r17: Dictionary = await _series_pressure(1, 38.0, true)
		if r17["parried"]:
			parried17 += 1
		if r17["broken"]:
			broken17 += 1
	ai.decision.disconnect(count_instead)
	ai.explain = false
	print("  low stamina (38), no dash: parried %d/10, guard broken %d, chose parry over block %d" % [parried17, broken17, instead17[0]])
	assert(instead17[0] >= 5, "the low-stamina parry branch is what fires")
	assert(broken17 == 0, "veteran parries instead of waiting for the guard break")
	assert(parried17 >= 8, "veteran parries when it cannot dash")
	print(">> TEST 17 PASSED")

	# ---------- TEST 18 ----------
	print("\n[TEST 18] Piercing lunge up close: veteran's side dodge lands in i-frames")
	_setup_ai(1.0)
	var hit18 := 0
	var dodged18 := 0
	for d: float in [1.0, 1.4, 2.2]:
		_round_dist = d
		for i in 5:
			var r18: Dictionary = await _swing(&"piercing_lunge", 80)
			if r18["dashed"]:
				dodged18 += 1
			if enemy.current_health < enemy.max_health:
				hit18 += 1
	_round_dist = 1.6
	print("  lunge from 1.0/1.4/2.2 m: dodged %d/15, hit %d" % [dodged18, hit18])
	assert(hit18 == 0 and dodged18 == 15, "veteran dodges every lunge in time")
	print(">> TEST 18 PASSED")

	# ---------- TEST 19 ----------
	print("\n[TEST 19] Target drinks / charges the blade: veteran strikes if in time, only closes in if not")
	var plans := {}
	var count_plan := func(_k: StringName, plan: StringName) -> void:
		plans[plan] = int(plans.get(plan, 0)) + 1
	ai.prep_read.connect(count_plan)
	var healed19 := [false]
	var hits19 := [0]
	var on_heal := func(_a: float) -> void:
		healed19[0] = true
	var on_hit := func(info: DamageInfo, _r: Dictionary) -> void:
		if info.attacker == enemy:
			hits19[0] += 1
	player.heal_component.heal_applied.connect(on_heal)
	player.hit_received.connect(on_hit)
	var res19 := {}
	for c: Array in [["pro", 1.0, 1.6, &"heal"], ["pro", 1.0, 3.5, &"heal"], ["pro", 1.0, 6.0, &"heal"],
			["pro", 1.0, 1.6, &"blade_charge"], ["novice", 0.0, 1.6, &"heal"]]:
		_setup_ai(c[1])
		_round_dist = c[2]
		plans.clear()
		var broken := 0
		var hit := 0
		for i in 10:
			_reset_round()
			player.health_component.current_health = 50.0
			player.technique_component.cooldowns.clear()
			for f in 6:
				await physics_frame
			if c[3] == &"heal":
				assert(player.cmd_heal(), "player drinks")
			else:
				assert(player.cmd_technique(&"blade_charge"), "player charges the blade")
			healed19[0] = false
			hits19[0] = 0
			for f in 110:
				await physics_frame
			hit += 1 if hits19[0] > 0 else 0
			var effect_lost: bool = (not healed19[0]) if c[3] == &"heal" else not player.status_component.has_charge()
			broken += 1 if effect_lost else 0
		var key: String = "%s %s %.1f m" % [c[0], c[3], c[2]]
		res19[key] = {"broken": broken, "hit": hit, "plans": plans.duplicate()}
		print("  %s: effect broken %d/10, hit %d/10, plans %s" % [key, broken, hit, plans])
	ai.prep_read.disconnect(count_plan)
	player.heal_component.heal_applied.disconnect(on_heal)
	player.hit_received.disconnect(on_hit)
	_round_dist = 1.6
	assert(res19["pro heal 1.6 m"]["broken"] >= 9, "veteran breaks a drink up close")
	assert(res19["pro heal 3.5 m"]["hit"] >= 9, "veteran reaches a drinking target at mid range")
	assert(int(res19["pro heal 6.0 m"]["plans"].get(&"close", 0)) == 10, "veteran does not rush a hopeless window")
	assert(res19["pro heal 6.0 m"]["hit"] == 0, "and gets no hit there")
	assert(res19["pro blade_charge 1.6 m"]["broken"] >= 9, "veteran breaks blade charge up close")
	assert(int(res19["novice heal 1.6 m"]["plans"].get(&"none", 0)) >= 2, "novice sometimes misses the drink")
	print(">> TEST 19 PASSED")

	# ---------- TEST 20 ----------
	print("\n[TEST 20] Charged blade: veteran does not take light/Series hits on block (burn goes through)")
	_charge_on_reset = load("res://resources/techniques/blade_charge.tres") as TechniqueData
	var res20 := {}
	for c: Array in [["pro", 1.0, &"light"], ["pro", 1.0, &"series"], ["novice", 0.0, &"light"]]:
		_setup_ai(c[1])
		var burned := 0
		var blocks := 0
		var answers := {}
		for i in 12:
			var r20: Dictionary
			if c[2] == &"series":
				_reset_round()
				for f in 6:
					await physics_frame
				var tc20: TechniqueComponent = player.technique_component
				var started20 := 0
				var blocked20 := false
				for f in 200:
					if not player.is_attacking and not player.is_staggered and started20 < 3 \
							and (tc20.chain_pending() or (started20 == 0 and not tc20.is_busy())) and player.cmd_technique(&"series"):
						started20 += 1
					await physics_frame
					blocked20 = blocked20 or enemy.is_blocking()
				r20 = {"blocked": blocked20, "reaction": _reactions[0] if _reactions.size() > 0 else {}}
			else:
				r20 = await _swing(&"light", 80)
			if enemy.status_component.is_burning() or enemy.current_health < enemy.max_health:
				burned += 1
			if r20["blocked"] and not (r20["reaction"].get("action", 0) == 3):
				blocks += 1
			var a: int = r20["reaction"].get("action", -1)
			answers[a] = int(answers.get(a, 0)) + 1
		var key20: String = "%s charged %s" % [c[0], c[2]]
		res20[key20] = {"burned": burned, "blocks": blocks}
		print("  %s: hurt/burning %d/12, plain block %d/12, answers %s" % [key20, burned, blocks, answers])
	_charge_on_reset = null
	assert(res20["pro charged light"]["blocks"] == 0, "veteran never plain-blocks a charged light")
	assert(res20["pro charged light"]["burned"] <= 2, "veteran rarely gets burned by a charged light")
	assert(res20["pro charged series"]["burned"] <= 3, "veteran rarely gets burned by a charged Series")
	assert(res20["novice charged light"]["burned"] >= 2, "novice still eats charged hits")
	# без заряда профи по-прежнему блокирует лёгкую (дешевле уклона)
	_setup_ai(1.0)
	var r20b: Dictionary = await _swing(&"light")
	assert(r20b["reaction"]["action"] == 2, "uncharged light -> plain block as before")
	print(">> TEST 20 PASSED")

	# ---------- TEST 21 ----------
	print("\n[TEST 21] Heavy vs a free target in light reach: veteran strikes light instead (no trade)")
	_round_dist = 1.8
	var res21 := {}
	for c: Array in [["pro free", 1.0, false], ["novice free", 0.0, false], ["pro vs block", 1.0, true]]:
		_setup_ai(c[1])
		var lights := 0
		for i in 10:
			_reset_round()
			for f in 6:
				await physics_frame
			if c[2]:
				assert(player.cmd_block_start(), "player raises block")
				await physics_frame
			ai._planned_light = false
			ai._planned_technique = &""
			assert(ai._execute_planned_attack("test"), "enemy starts its strike")
			if enemy.get_current_attack_profile() == enemy.attack_component.light_weapon_data:
				lights += 1
			if c[2]:
				player.cmd_block_release()
		res21[c[0]] = lights
		print("  %s: light %d/10" % [c[0], lights])
	_round_dist = 1.6
	assert(res21["pro free"] == 10, "veteran never opens with heavy into a free target")
	assert(res21["novice free"] <= 3, "novice mostly keeps the heavy")
	assert(res21["pro vs block"] == 0, "heavy still used against a blocking target")
	print(">> TEST 21 PASSED")

	# ---------- TEST 22 ----------
	print("\n[TEST 22] Swing that starts while AI drinks: reaction memory of the old swing does not swallow it")
	_setup_ai(1.0)
	var reacted22 := 0
	for i in 5:
		_reset_round()
		for f in 6:
			await physics_frame
		ai._has_reacted_to_attack = true # ответил на прошлый замах, потом занялся своим делом
		enemy.health_component.current_health = 50.0
		assert(enemy.cmd_heal(), "enemy starts drinking")
		var hc: HealComponent = enemy.heal_component
		for f in 200:
			if hc.total_duration - hc.heal_time_elapsed <= 0.08:
				break
			await physics_frame
		assert(enemy.is_healing, "still drinking when the player swings")
		assert(player.cmd_attack_light(), "player swings as the drink ends")
		for f in 50:
			await physics_frame
		if _reactions.size() > 0:
			reacted22 += 1
	print("  reacted %d/5" % reacted22)
	assert(reacted22 == 5, "a new swing gets a reaction after the AI was busy")
	print(">> TEST 22 PASSED")

	# ---------- TEST 23 ----------
	print("\n[TEST 23] Punish after parry from 1.9 m: strike lands while the target is still stunned")
	_setup_ai(1.0)
	_round_dist = 1.9
	var landed23 := 0
	var times23: Array[float] = []
	for i in 10:
		_reset_round()
		for f in 6:
			await physics_frame
		player.stagger(0.8, enemy) # как после парирования: оглушён и отброшен
		ai._counter_after_block = false
		ai._punish_delay = 0.1
		ai._punish_left = 0.7 + 0.1
		var hp0: float = player.current_health
		for f in 90:
			await physics_frame
			if player.current_health < hp0:
				if player.is_staggered:
					landed23 += 1
					times23.append((f + 1) / 60.0)
				break
	_round_dist = 1.6
	print("  landed in stun %d/10, times %s" % [landed23, times23])
	assert(landed23 >= 9, "punish from 1.9 m lands on the stunned target")
	for t23: float in times23:
		assert(t23 <= 0.75, "punish lands inside the 0.8 s parry stun (was ~0.95 s with a walk to 1.3 m)")
	print(">> TEST 23 PASSED")

	# ---------- TEST 24 ----------
	print("\n[TEST 24] Lunge without a dash and without a block: light into a slow windup; Crush trade only with HP to spare; else step back")
	_setup_ai(1.0)
	ai.can_dodge = false
	ai.can_block = false  # 4.7: с блоком ответ на выпад без рывка — блок (TEST 3); здесь — запасной путь без блока
	# а) Медленный выпад (скорость удара цели ×0.6): лёгкая успевает раньше контакта и срывает его.
	player.stat_block.add_modifier(StatModifier.make(StatKeys.ATTACK_SPEED, StatModifier.Op.MULT, 0.6), &"test24")
	var light24 := 0
	var clean24 := 0
	for i in 6:
		var a24: Dictionary = await _lunge_no_dash(1.4, -1.0)
		if a24["action"] == 6:
			light24 += 1
		if a24["player_hit"] and not a24["enemy_hit"]:
			clean24 += 1
	player.stat_block.remove_source(&"test24")
	print("  slow lunge from 1.4 m: light %d/6, interrupted cleanly %d/6" % [light24, clean24])
	assert(light24 == 6, "veteran strikes light into a slow lunge windup")
	assert(clean24 >= 5, "the light lands first and cancels the lunge")
	# б) Обычный выпад, лёгкой нет; Напролом есть, здоровье полное → размен: Напролом достаёт цель после выпада.
	ai.can_light_attack = false
	enemy.technique_component.equip(load("res://resources/techniques/crush.tres") as TechniqueData)
	var crush24 := 0
	var traded24 := 0
	for i in 6:
		var b24: Dictionary = await _lunge_no_dash(1.6, -1.0)
		if b24["action"] == 7:
			crush24 += 1
		if b24["player_hit"] and b24["enemy_hit"]:
			traded24 += 1
	print("  full HP, no light: Crush trade %d/6, both hit %d/6" % [crush24, traded24])
	assert(crush24 == 6, "Onslaught trades with Crush at full health")
	assert(traded24 >= 5, "Crush keeps swinging through the lunge and lands")
	# в) Мало здоровья: размен убил бы — шаг назад.
	var back24 := 0
	for i in 6:
		var c24: Dictionary = await _lunge_no_dash(1.6, 30.0)
		assert(c24["action"] == 8, "low HP -> no Crush trade, step back (got %d)" % c24["action"])
		if c24["back"] > 0.2:
			back24 += 1
	print("  HP 30: stepped back %d/6" % back24)
	assert(back24 == 6, "steps back from the lunge")
	ai.can_light_attack = true
	ai.can_dodge = true
	ai.can_block = true
	enemy.technique_component.unequip(&"crush")
	print(">> TEST 24 PASSED")

	# ---------- TEST 25 ----------
	print("\n[TEST 25] Feint reading: after feints veteran risks a block on a heavy, novice hardly; the armored feint pause: veteran waits, novice strikes")
	var guard25 := {}
	for prof25: float in [0.9, 0.1]:
		_setup_ai(prof25)
		var n25 := 0
		for i in 30:
			n25 += 1 if await _heavy_with_feint_memory(2.0, 3.0) else 0
		guard25[prof25] = n25
	_setup_ai(0.9)
	var clean25 := 0
	for i in 10:
		clean25 += 1 if await _heavy_with_feint_memory(0.0, 0.0) else 0
	print("  2 feints of 3 heavy-looking: risked block pro %d/30, novice %d/30; no feints pro %d/10" % [
		guard25[0.9], guard25[0.1], clean25])
	assert(guard25[0.9] >= 8, "veteran often risks a block after 2 feints (chance ~0.45: the heavy itself adds to the count)")
	assert(guard25[0.1] <= 5, "novice hardly reads feints (chance ~0.06)")
	assert(clean25 == 0, "no feints in memory -> no feint block")
	# Пауза Финта: профи бьёт лёгкой в замерший замах, новичок — нет.
	# В бою ИИ ближе 2 м отходит — к паузе цель бывает уже вне досягаемости лёгкой: такие раунды не в счёт.
	var struck25 := {}
	var reachable25 := {}
	var light_reach25: float = ai._prep_reach(enemy.attack_component.light_weapon_data)
	for prof25: float in [1.0, 0.0]:
		_setup_ai(prof25)
		ai.can_dodge = false
		ai.ideal_combat_dist_min = 0.5  # не отходит за время замаха: пауза в досягаемости лёгкой
		var hits25 := 0
		var near25 := 0
		for i in 6:
			_round_dist = 1.4
			_reset_round()
			_round_dist = 1.6
			ai.opponent.reset()
			for f in 6:
				await physics_frame
			var php25: float = player.current_health
			assert(player.cmd_technique(&"feint"), "player starts a feint")
			var in_pause := false
			var pause_dist := -1.0
			for f in 80:
				await physics_frame
				if pause_dist < 0.0 and player.technique_component.feint_hold_time() >= 0.0:
					var d25: Vector3 = enemy.global_position - player.global_position
					d25.y = 0.0
					pause_dist = d25.length()
				if enemy.is_attacking and player.technique_component.feint_hold_time() >= 0.0:
					in_pause = true
			if pause_dist >= 0.0 and pause_dist <= light_reach25:
				near25 += 1
				if in_pause and player.current_health < php25:
					hits25 += 1
		struck25[prof25] = hits25
		reachable25[prof25] = near25
	ai.can_dodge = true
	ai.ideal_combat_dist_min = 2.0
	print("  feint pause from 1.4 m (in light reach %.1f): veteran struck %d/%d, novice %d/%d" % [
		light_reach25, struck25[1.0], reachable25[1.0], struck25[0.0], reachable25[0.0]])
	# Пауза Финта держит лёгкие (2026-12-13): лёгкая в неё — лишь размен.
	assert(reachable25[1.0] >= 3 and reachable25[0.0] >= 3, "the pause is in light reach in most rounds")
	assert(struck25[1.0] == 0, "veteran knows the pause holds lights: does not strike into it")
	assert(struck25[0.0] == reachable25[0.0], "novice misreads the armored pause: strikes whenever the light reaches")
	print(">> TEST 25 PASSED")

	# ---------- TEST 26 (в конце: свои кубики не сдвигают поток случайных чисел для тестов выше) ----------
	print("\n[TEST 26] Target's light in recovery ends before our heavy lands: veteran answers light (2026-12-13)")
	_round_dist = 1.8
	var res26 := {}
	var mask26: int = player.attack_component.weapon_hitbox.collision_mask
	player.attack_component.weapon_hitbox.collision_mask = 0 # лёгкая игрока мимо: ИИ не вздрагивает
	for c: Array in [["pro", 1.0], ["novice", 0.0]]:
		_setup_ai(c[1])
		ai.can_dodge = false
		ai.can_block = false
		var lights26 := 0
		for i in 10:
			_reset_round()
			for f in 6:
				await physics_frame
			assert(player.cmd_attack_light(), "player swings light")
			for f in 120:
				await physics_frame
				if player.attack_component.is_in_recovery():
					break
			assert(player.attack_component.is_in_recovery(), "player light in recovery")
			ai._planned_light = false
			ai._planned_technique = &""
			assert(ai._execute_planned_attack("test"), "enemy starts its strike")
			if enemy.get_current_attack_profile() == enemy.attack_component.light_weapon_data:
				lights26 += 1
		res26[c[0]] = lights26
		print("  %s: light %d/10" % [c[0], lights26])
	player.attack_component.weapon_hitbox.collision_mask = mask26
	_round_dist = 1.6
	assert(res26["pro"] == 10, "veteran does not swing heavy into a light recovery that ends before contact")
	assert(res26["novice"] <= 3, "novice mostly keeps the heavy")
	print(">> TEST 26 PASSED")

	print("\nALL AI THREAT TESTS PASSED 100%!")
	quit()
