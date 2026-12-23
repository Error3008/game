extends SceneTree
## Запись боя (FightRecorder): лог в logs/fights/*.log с действиями, исходами ударов, решениями ИИ
## с причинами, срезами состояния, отметкой F9 и итогом; конец записи — уход с площадки или смерть.
## Запуск: godot --headless --fixed-fps 60 -s res://scripts/tools/test_fight_log.gd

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


func _spawn(scene_root: Node) -> Enemy:
	var e := (load("res://scenes/enemy.tscn") as PackedScene).instantiate() as Enemy
	e.school = load("res://resources/schools/tricks.tres") as SchoolData
	scene_root.add_child(e)
	await process_frame
	e.ai_controller.professionalism = 0.8
	e.ai_controller.target = player
	e.ai_controller.current_state = EnemyAIController.State.COMBAT
	e.ai_controller.attack_cooldown_timer = 0.5
	return e


## Удар игрока в упор по замершему врагу, до живого боя. В самом бою ИИ может увернуться от всех ударов,
## и исхода удара в записи не было бы.
func _sure_hit(enemy: Enemy) -> void:
	enemy.ai_controller.is_dummy = true
	enemy.global_position = Vector3(0.0, 0.0, -1.4)
	player.cmd_face_point(enemy.global_position, 1.0)
	await _wait_physics(5)
	var hp := enemy.health_component.current_health
	assert(player.cmd_attack(), "sure hit starts")
	await _wait_physics(80)
	assert(enemy.health_component.current_health < hp, "sure hit lands")
	player.restore_full()
	enemy.restore_full()
	player.global_position = Vector3.ZERO
	enemy.global_position = Vector3(0.0, 0.0, -2.2)
	enemy.ai_controller.is_dummy = false
	enemy.ai_controller.current_state = EnemyAIController.State.COMBAT
	enemy.ai_controller.attack_cooldown_timer = 0.5


func _read(path: String) -> String:
	var f := FileAccess.open(path, FileAccess.READ)
	assert(f != null, "log file exists: %s" % path)
	return f.get_as_text()


func _run_tests() -> void:
	var scene: Node = (load("res://scenes/tests/combat_fixture.tscn") as PackedScene).instantiate()
	root.add_child(scene)
	await process_frame
	await process_frame
	# Враги стенда не должны вмешиваться: DynamicEnemy в 14 м агрится, если бой сносит игрока к нему.
	for n in ["DynamicEnemy", "Enemy_Bully", "Enemy_Turtle", "ObstacleRooms"]:
		var x := scene.get_node_or_null(n)
		if x != null:
			x.queue_free()
	await process_frame
	player = scene.get_node("Player") as Player
	_freeze_controller(player)
	var files: Array[String] = []

	# TEST 1: бой ~10 с — в логе шапка, действия обеих сторон, исходы ударов, решения ИИ с причинами,
	# срезы состояния, отметка; уход с площадки заканчивает запись итогом.
	var enemy := await _spawn(scene)
	player.global_position = Vector3.ZERO
	enemy.global_position = Vector3(0.0, 0.0, -2.2)
	player.cmd_set_target(enemy)
	var rec := FightRecorder.new()
	scene.add_child(rec)
	rec.start(player, enemy, "ТЫ", "ВРАГ", "тест")
	assert(rec.recording and enemy.ai_controller.explain, "recording on, AI explains")
	files.append(rec.path)
	await _sure_hit(enemy)
	for i in 7:
		for f in 10:
			player.cmd_face_point(enemy.global_position, 0.1)
			await physics_frame
		player.cmd_attack()
		await _wait_physics(80)
	rec.mark("странно")
	await _wait_physics(30)
	player.global_position = Vector3(0.0, 0.0, 40.0)
	await _wait_physics(3)
	assert(not rec.recording, "stops when fighters part")
	assert(not enemy.ai_controller.explain, "AI stops explaining after stop")
	assert(not enemy.ai_controller.decision.is_connected(rec._on_decision), "decision disconnected")
	var text := _read(rec.path)
	for needle: String in ["=== Бой (тест)", "школа Уловки", "профессионализм 0.80", "ТЫ    ТЯЖЁЛАЯ атака",
			"ИИ    ▸", "видит замах", "перезарядка атаки", "── дист", "читает", "← ", ">>> ОТМЕТКА #1 странно",
			"=== Конец: бойцы разошлись", "отметок F9: 1"]:
		assert(text.contains(needle), "log contains «%s»" % needle)
	# ИИ бьёт: сам, в ответ после блока или наказывая после парирования — в зависимости от боя
	assert(text.contains("АТАКА") or text.contains("ответ после блока") or text.contains("наказание после парирования"), "AI attack logged")
	var lines: int = text.count("\n")
	print("TEST 1 OK: %d lines, %d AI decisions, %d hits -> %s" % [lines, text.count("ИИ    ▸"), text.count("← "), rec.path])

	# TEST 2: смерть бойца заканчивает запись («погиб» + итог), повторный старт пишет новый файл.
	player.restore_full()
	player.global_position = Vector3.ZERO
	enemy.global_position = Vector3(0.0, 0.0, -2.2)
	rec.start(player, enemy, "ТЫ", "ВРАГ", "тест 2")
	assert(rec.path != files[0], "new file per fight")
	files.append(rec.path)
	await _wait_physics(10)
	enemy.take_damage(1000.0, Vector3.ZERO, player)
	await _wait_physics(2)
	assert(not rec.recording, "stops on death")
	text = _read(rec.path)
	assert(text.contains("ВРАГ  ПОГИБ") and text.contains("=== Конец: ВРАГ погиб"), "death logged")
	assert(text.contains("ТЫ: HP") and text.contains("урона получено"), "summary written")
	print("TEST 2 OK: death ends the log")

	# TEST 3: без записи ИИ не шлёт решения (explain выключен по умолчанию).
	var quiet := await _spawn(scene)
	var got: Array[String] = []
	quiet.ai_controller.decision.connect(func(t: String) -> void: got.append(t))
	quiet.global_position = Vector3(3.0, 0.0, -2.0)
	await _wait_physics(120)
	assert(got.is_empty(), "no decisions without explain")
	print("TEST 3 OK: silent without recorder")
	quiet.queue_free()   # не мешать следующему тесту

	# TEST 4: приёмы в логе: «Серия» удар N/3 (и в строке попадания), отмена Финта — не «прерван», горение.
	TechniqueLoadout.give(player, TechniqueLoadout.load_all())
	var dummy := await _spawn(scene)
	dummy.ai_controller.is_dummy = true
	dummy.ai_controller.dummy_can_attack = false
	player.restore_full()
	player.global_position = Vector3.ZERO
	dummy.global_position = Vector3(0.0, 0.0, -1.4)
	player.cmd_set_target(dummy)
	player.cmd_face_point(dummy.global_position, 1.0)
	await _wait_physics(5)
	rec.start(player, dummy, "ТЫ", "ВРАГ", "тест 4")
	files.append(rec.path)
	var hits := 0
	for f in 200:
		if not player.is_attacking and player.cmd_technique(&"series"):
			hits += 1
		if hits >= 3 and not player.is_attacking:
			break
		await physics_frame
	await _wait_physics(40)
	assert(player.cmd_technique(&"feint"), "feint starts")
	await _wait_physics(150)   # без выбора — блеф, замах отменяется
	dummy.status_component.ignite(4.0, 1.0, 0.5, player)
	await _wait_physics(80)
	rec.stop("тест 4")
	text = _read(rec.path)
	for needle: String in ["ПРИЁМ «Серия», удар 1/3", "ПРИЁМ «Серия», удар 3/3", "← «Серия» удар 2/3 от ТЫ",
			"ФИНТ: замах отменён", "горит: −", "урона от горения"]:
		assert(text.contains(needle), "log contains «%s»" % needle)
	assert(not text.contains("тяжёлая) от ТЫ"), "technique hits are not labelled heavy")
	print("TEST 4 OK: techniques, feint cancel and burn in the log")

	for p: String in files if OS.get_environment("KEEP_FIGHT_LOGS") == "" else []:
		DirAccess.remove_absolute(p)
	print("ALL FIGHT LOG TESTS PASSED")
	quit(0)
