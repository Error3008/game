extends SceneTree
## ROADMAP 4.7 шаг 1: каркас разрешений школы (can_parry / can_kick).
## Без школы можно всё; запрет парирования и пинка работает в cmd_*, у игрока (ввод) и у ИИ;
## Отбив (пинок в блоке, приём Стойки) запрет пинка не задевает.

var player: Player
var enemy: Enemy
var ai: EnemyAIController
var pc: PlayerController


func _init() -> void:
	_run_tests()


func _freeze(actor: CombatCharacter3D) -> void:
	actor.set_process(false)
	actor.set_physics_process(false)
	for child in actor.get_children():
		if child is PlayerController or child is EnemyAIController:
			child.set_process(false)
			child.set_physics_process(false)


func _reset() -> void:
	for a: CombatCharacter3D in [player, enemy]:
		a.restore_full()
		a.defense_component.end_block()
		a.dash_component.is_dashing = false
		a.is_staggered = false
		a.stagger_timer = 0.0
		a.velocity = Vector3.ZERO
		if a.is_kicking:
			a.kick_component.cancel_kick()
		if a.is_attacking:
			a.attack_component.cancel_attack()
		a.technique_component.reset()
	player.global_position = Vector3.ZERO
	enemy.global_position = Vector3(0.0, 0.0, -1.5)
	player.pawn.rotation.y = PI
	enemy.pawn.rotation.y = 0.0
	player.cmd_set_target(enemy)


## Копия школы с выключенными флагами (ресурсы школ на шаге 1 не меняются).
func _school(path: String, parry: bool, kick: bool) -> SchoolData:
	var s := (load(path) as SchoolData).duplicate() as SchoolData
	s.can_parry = parry
	s.can_kick = kick
	return s


func _press(action: StringName) -> void:
	var ev := InputEventAction.new()
	ev.action = action
	ev.pressed = true
	pc._unhandled_input(ev)


func _run_tests() -> void:
	print("--- STARTING SCHOOL KIT TESTS ---")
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
	assert(player != null and enemy != null, "actors exist")
	ai = enemy.ai_controller
	for c in player.get_children():
		if c is PlayerController:
			pc = c
	assert(ai != null and pc != null, "controllers exist")
	_freeze(player)
	_freeze(enemy)

	print("\n[TEST 1] defaults: no school and every school resource allow parry and kick")
	player.apply_school(null)
	assert(player.current_school == null and player.school_allows_parry() and player.school_allows_kick(), "no school = everything")
	for path in ["res://resources/schools/onslaught.tres", "res://resources/schools/stance.tres", "res://resources/schools/tricks.tres"]:
		var s := load(path) as SchoolData
		assert(s.can_parry and s.can_kick, "%s: flags untouched on step 1" % path)
	player.apply_school(load("res://resources/schools/stance.tres") as SchoolData)
	assert(player.current_school != null and player.school_allows_parry() and player.school_allows_kick(), "stance remembered, allows both")
	print(">> TEST 1 PASSED")

	print("\n[TEST 2] no-parry school: cmd_parry and attack-in-block refused, block stays, no penalty")
	_reset()
	player.apply_school(_school("res://resources/schools/onslaught.tres", false, true))
	assert(not player.school_allows_parry() and player.school_allows_kick(), "flags read")
	assert(player.cmd_block_start() and player.is_blocking(), "block still allowed")
	assert(not player.cmd_parry(), "cmd_parry refused")
	assert(not player.cmd_attack() and not player.cmd_attack_light(), "attack in block does not turn into parry")
	assert(player.defense_component.block_state == DefenseComponent.BlockState.PASSIVE_BLOCK, "still passive block, no penalty")
	assert(not player.is_attacking, "no attack from block")
	_press(&"attack")
	assert(player.defense_component.block_state == DefenseComponent.BlockState.PASSIVE_BLOCK, "player input: attack in block does nothing")
	player.cmd_block_release()
	assert(player.cmd_attack_light() and player.is_attacking, "attacks outside block still work")
	print(">> TEST 2 PASSED")

	print("\n[TEST 3] no-kick school: kick refused (command and input), Pushback from block still works")
	_reset()
	var stance_nokick := _school("res://resources/schools/stance.tres", true, false)
	player.apply_school(stance_nokick)
	assert(player.school_allows_parry() and not player.school_allows_kick(), "flags read")
	assert(not player.cmd_kick() and not player.is_kicking, "cmd_kick refused")
	_press(&"kick")
	assert(not player.is_kicking, "player input: no kick")
	assert(player.technique_component.equipped.has(&"pushback"), "stance has Pushback")
	player.cmd_block_start()
	_press(&"kick")
	assert(player.technique_component.current() != null and player.technique_component.current().id == &"pushback",
			"kick in block = Pushback despite the kick ban")
	assert(not player.is_kicking, "no plain kick")
	print(">> TEST 3 PASSED")

	print("\n[TEST 4] parry allowed school: parry works; switching school back to null lifts bans")
	_reset()
	player.apply_school(_school("res://resources/schools/stance.tres", true, true))
	player.cmd_block_start()
	assert(player.cmd_parry(), "stance parries")
	_reset()
	player.apply_school(_school("res://resources/schools/tricks.tres", false, false))
	assert(not player.school_allows_parry() and not player.school_allows_kick(), "banned")
	player.apply_school(null)
	assert(player.school_allows_parry() and player.school_allows_kick(), "null school lifts bans")
	print(">> TEST 4 PASSED")

	print("\n[TEST 5] AI without parry: never picks parry; dodges, without a dash blocks")
	_reset()
	player.apply_school(null)
	enemy.apply_school(_school("res://resources/schools/onslaught.tres", false, true))
	ai.target = player
	ai.can_block = true
	ai.can_dodge = true
	var picks := {}
	for i in 60:
		var a: int = ai._parry_or_dodge()
		picks[a] = picks.get(a, 0) + 1
	assert(not picks.has(3) and picks.get(1, 0) == 60, "with dash: always dodge, got %s" % picks)
	ai.can_dodge = false
	assert(ai._parry_or_dodge() == 2, "no dash: block")
	ai.parry_chance = 1.0
	ai.block_chance = 1.0
	for i in 40:
		assert(ai._habit_action() != 3, "habit never parries")
	ai._plan_series_parry(0)
	assert(ai._series_parry_step == -1, "no rhythm parry planned in Series")
	# Ошибка выбора: исполнение действия 3 без парирования = простой блок.
	ai.pending_defense_action = 3
	ai._execute_pending_defense()
	assert(enemy.is_blocking() and enemy.defense_component.block_state == DefenseComponent.BlockState.PASSIVE_BLOCK,
			"action 3 executes as plain block")
	# Школа с парированием: _parry_or_dodge снова парирует.
	_reset()
	enemy.apply_school(_school("res://resources/schools/stance.tres", true, true))
	assert(ai._parry_or_dodge() == 3, "parry school, no dash: parry")
	ai.can_dodge = true
	print(">> TEST 5 PASSED")

	print("\n[TEST 6] AI without kick does not kick a blocking target; with kick does")
	for allow: bool in [false, true]:
		_reset()
		enemy.apply_school(_school("res://resources/schools/tricks.tres", true, allow))
		player.cmd_block_start()
		ai.target = player
		ai.kick_chance_on_blocking_player = 1.0
		ai.kick_cooldown_timer = 0.0
		ai._kick_reroll_left = 0.0
		ai._process_combat(1.0 / 60.0)
		assert(enemy.is_kicking == allow, "kick allowed=%s -> kicking=%s" % [allow, enemy.is_kicking])
	print(">> TEST 6 PASSED")

	print("\nALL SCHOOL KIT TESTS PASSED 100%!")
	quit()
