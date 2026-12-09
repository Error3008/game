extends SceneTree
## Тренировочная сцена test_player.tscn: старт с двумя порталами, площадка «Приёмы» (тренажёр)
## и площадка «Дуэль» (бот настраивается в инспекторе и пересоздаётся с этими настройками).


func _init() -> void:
	_run()


func _wait_physics(frames: int) -> void:
	for i in frames:
		await physics_frame


func _run() -> void:
	print("--- STARTING TRAINING SCENE TESTS ---")
	var packed := load("res://scenes/test_player.tscn") as PackedScene
	var scene: Node = packed.instantiate()
	# Как будто владелец поменял бота в инспекторе: снимок должен это сохранить.
	var duel_bot: Enemy = scene.get_node("DuelArena/Enemy") as Enemy
	duel_bot.archetype = null # владелец может держать архетип в сцене; TEST 2–3 проверяют ручные поля
	duel_bot.professionalism = 0.3
	duel_bot.personality = load("res://resources/ai/personality_bully.tres") as AIPersonality
	root.add_child(scene)
	await process_frame
	await process_frame

	var player: Player = scene.get_node("Player") as Player
	var start_techniques: ArenaPortal = scene.get_node("Start/Portal_Techniques") as ArenaPortal
	var start_duel: ArenaPortal = scene.get_node("Start/Portal_Duel") as ArenaPortal
	var tech_cell: DuelCell = scene.get_node("TechniquesArena") as DuelCell
	var duel_cell: DuelCell = scene.get_node("DuelArena") as DuelCell
	duel_cell.record_fights = false # тест не пишет бои в logs/fights/ (там логи владельца)

	# ---------- TEST 1 ----------
	print("\n[TEST 1] Scene layout: portals wired in the inspector, bots are scene nodes")
	assert(player != null and start_techniques != null and start_duel != null, "player and start portals exist")
	assert(tech_cell != null and duel_cell != null, "both arenas exist")
	assert(start_techniques.destination == tech_cell.get_node("Arrival"), "techniques portal -> TechniquesArena/Arrival")
	assert(start_techniques.target_cell == tech_cell, "techniques portal refreshes its arena")
	assert(start_duel.destination == duel_cell.get_node("Arrival"), "duel portal -> DuelArena/Arrival")
	assert(start_duel.target_cell == duel_cell, "duel portal refreshes its arena")
	assert(duel_cell.enemy == duel_bot, "duel arena owns the bot from the scene")
	assert(tech_cell.enemy.is_dummy, "techniques bot is a dummy")
	assert(is_instance_valid(tech_cell.drill), "technique drill runs from the start")
	for cell: DuelCell in [tech_cell, duel_cell]:
		assert(player.global_position.distance_to(cell.enemy.global_position) > 30.0, "%s bot is far from the start" % cell.name)
	print(">> TEST 1 PASSED")

	# ---------- TEST 2 ----------
	print("\n[TEST 2] Walking into the duel portal: teleport, fresh bot with inspector settings, techniques")
	player.global_position = start_duel.global_position + Vector3.UP * 0.1
	await _wait_physics(90)
	var arrival: Marker3D = duel_cell.get_node("Arrival") as Marker3D
	assert(player.global_position.distance_to(arrival.global_position) < 1.5, "player arrived to the duel arena")
	var bot: Enemy = duel_cell.enemy
	assert(bot != duel_bot and is_instance_valid(bot), "bot was recreated")
	assert(not is_instance_valid(duel_bot) or duel_bot.is_queued_for_deletion(), "old bot removed")
	assert(is_equal_approx(bot.professionalism, 0.3), "professionalism carried over (%f)" % bot.professionalism)
	assert(is_equal_approx(bot.ai_controller.professionalism, 0.3), "and reached the AI controller")
	assert(bot.ai_controller.personality == duel_bot_personality(), "personality carried over")
	assert(bot.stats == load("res://resources/stats/enemy_balanced.tres"), "stats carried over")
	assert(not bot.is_dummy, "duel bot is a fighter")
	assert(player.technique_component.is_equipped(&"piercing_lunge"), "player got techniques")
	assert(player.technique_component.is_equipped(&"crush"), "player got contextual techniques")
	print(">> TEST 2 PASSED")

	# ---------- TEST 3 ----------
	print("\n[TEST 3] Dead bot comes back on the next visit")
	bot.take_damage(10000.0, Vector3.ZERO, player)
	assert(not bot.is_alive(), "bot is dead")
	duel_cell.respawn()
	var bot2: Enemy = duel_cell.enemy
	assert(bot2.position.is_equal_approx(Vector3(0.0, 0.05, -5.0)), "bot spawns on its scene place (%s)" % bot2.position)
	await process_frame
	assert(bot2 != bot and bot2.is_alive(), "fresh living bot")
	assert(is_equal_approx(bot2.professionalism, 0.3), "settings survive repeated respawns")
	print(">> TEST 3 PASSED")

	# ---------- TEST 4 ----------
	print("\n[TEST 4] Techniques arena: dummy + drill recreated; back portal -> start")
	start_techniques._player = player
	start_techniques._teleport()
	await process_frame
	assert(player.global_position.distance_to(tech_cell.get_node("Arrival").global_position) < 0.5, "player in techniques arena")
	assert(tech_cell.enemy.is_dummy and is_instance_valid(tech_cell.drill), "dummy with drill after respawn")
	assert(tech_cell.drill.actor == tech_cell.enemy, "drill drives the new dummy")
	var back: ArenaPortal = tech_cell.get_node("Portal_Back") as ArenaPortal
	back._player = player
	back._teleport()
	assert(player.global_position.distance_to(scene.get_node("Start/ReturnPoint").global_position) < 0.5, "back to start")
	print(">> TEST 4 PASSED")

	# ---------- TEST 5 ----------
	print("\n[TEST 5] Drill: Pushback from block on a timer, Riposte after parrying the player's swing")
	player.get_node("PlayerController").process_mode = Node.PROCESS_MODE_DISABLED
	start_techniques._player = player
	start_techniques._teleport()
	await process_frame
	var drill: TechniqueDrill = tech_cell.drill
	var dummy: Enemy = tech_cell.enemy
	var used: Array[StringName] = []
	dummy.action_started.connect(func(action: StringName, data: Variant) -> void:
		if action == &"technique":
			used.append((data as TechniqueData).id))
	# Игрок вплотную перед манекеном.
	var front: Vector3 = dummy.global_position + dummy.get_facing_direction() * 1.4
	player.global_position = front
	player.cmd_set_target(dummy)
	await _wait_physics(5)

	_select(drill, &"pushback")
	await _wait_physics(int(60 * (drill.interval + 1.5)))
	assert(used.has(&"pushback"), "dummy pushes from block (got %s)" % [used])
	print("  pushback used: ", used.count(&"pushback"))

	_select(drill, &"riposte")
	used.clear()
	player.restore_full()
	await _wait_physics(40)
	assert(dummy.is_blocking(), "dummy waits in block for the riposte")
	player.global_position = dummy.global_position + dummy.get_facing_direction() * 1.4
	for i in 10:
		player.cmd_face_point(dummy.global_position, 0.1)
	await _wait_physics(2)
	assert(player.cmd_attack(), "player swings")
	await _wait_physics(90)
	assert(used.has(&"riposte"), "dummy parries and answers with Riposte (got %s)" % [used])
	print(">> TEST 5 PASSED")

	# ---------- TEST 6 ----------
	print("\n[TEST 6] Archetype on the duel bot: one field sets build, school, personality, skill; survives respawn")
	var arch := load("res://resources/enemies/tricks_bully.tres") as EnemyArchetype
	assert(arch != null and arch.school != null and arch.personality != null, "archetype resource loads")
	var src: Enemy = duel_cell.enemy
	src.archetype = arch
	src.archetype_variation = false
	src.professionalism = 0.3 # ручное поле игнорируется при архетипе
	duel_cell._remember(src) # как будто архетип выбран в инспекторе
	duel_cell.respawn()
	await process_frame
	var ab: Enemy = duel_cell.enemy
	assert(ab.archetype == arch, "archetype carried over by respawn")
	assert(ab.stats == load("res://resources/stats/enemy_agile.tres"), "build from archetype (agile)")
	assert(ab.school == arch.school, "school from archetype")
	assert(ab.technique_component.is_equipped(&"piercing_lunge"), "school techniques equipped")
	assert(ab.ai_controller.personality == arch.personality, "personality from archetype (shared, no variation)")
	assert(is_equal_approx(ab.ai_controller.professionalism, 0.75), "skill from archetype (%f)" % ab.ai_controller.professionalism)
	# Разброс: копия черт и профессионализм в пределах ±0.1, разные спавны различаются
	src = ab
	src.archetype_variation = true
	duel_cell._remember(src)
	var skills: Array[float] = []
	for i in 6:
		duel_cell.respawn()
		await process_frame
		var v: Enemy = duel_cell.enemy
		var p: AIPersonality = v.ai_controller.personality
		assert(p != arch.personality and p.display_name == arch.personality.display_name, "varied personality is a copy")
		var base_w: float = arch.personality.total_weight()
		assert(absf(p.total_weight() - base_w) <= base_w * Enemy.ARCHETYPE_TRAIT_SPREAD + 0.001, "trait weights within spread")
		var s: float = v.ai_controller.professionalism
		assert(absf(s - arch.professionalism) <= Enemy.ARCHETYPE_SKILL_SPREAD + 0.001, "skill within ±0.1 (%f)" % s)
		skills.append(s)
	assert(skills.max() - skills.min() > 0.001, "respawns differ in skill")
	print("   skills over 6 spawns: %s" % str(skills))
	print(">> TEST 6 PASSED")

	print("\nALL TEST LAB TESTS PASSED 100%!")
	quit()


func _select(drill: TechniqueDrill, id: StringName) -> void:
	for i in drill.techniques.size():
		if drill.techniques[i].id == id:
			drill.select(i - drill.index)
			return
	assert(false, "technique %s in drill list" % id)


func duel_bot_personality() -> AIPersonality:
	return load("res://resources/ai/personality_bully.tres") as AIPersonality
