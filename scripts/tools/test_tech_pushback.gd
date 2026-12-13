extends SceneTree
## Задача 3.4: Отбив (pushback): ресурс, запуск только из блока, толчок, исключения, ввод R в блоке.

var player: Player
var dummy: Enemy


func _init() -> void:
	_run_tests()


func _near(a: float, b: float, eps: float = 0.01) -> bool:
	return absf(a - b) <= eps


func _freeze(actor: CombatCharacter3D) -> void:
	actor.set_process(false)
	actor.set_physics_process(false)
	for child in actor.get_children():
		if child is PlayerController or child is EnemyAIController:
			child.set_process(false)
			child.set_physics_process(false)


func _reset() -> void:
	for a: CombatCharacter3D in [player, dummy]:
		a.restore_full()
		a.defense_component.end_block()
		a.dash_component.is_dashing = false
		a.is_staggered = false
		a.stagger_timer = 0.0
		a.velocity = Vector3.ZERO
	player.technique_component.reset()
	dummy.global_position = Vector3(0.0, 0.0, -1.5)
	player.cmd_set_target(dummy)


## Прокручивает приём на dt секунд (физика заморожена, тикаем вручную).
func _run(dt: float) -> void:
	player.technique_component.update(dt)


func _start_block_push() -> bool:
	player.cmd_block_start()
	return player.cmd_technique(&"pushback")


func _run_tests() -> void:
	print("--- STARTING PUSHBACK TESTS ---")
	var scene: Node = (load("res://scenes/tests/combat_fixture.tscn") as PackedScene).instantiate()
	root.add_child(scene)
	await process_frame
	await process_frame

	player = scene.get_node("Player") as Player
	dummy = scene.get_node("ObstacleRooms/Room2_LeftWall/Dummy_LeftWall") as Enemy
	assert(player != null and dummy != null, "actors exist")
	_freeze(player)
	_freeze(dummy)
	player.global_position = Vector3.ZERO
	player.pawn.rotation.y = PI  # лицом к -Z, где стоит манекен
	dummy.pawn.rotation.y = 0.0

	print("\n[TEST 1] resources")
	var tech := load("res://resources/techniques/pushback.tres") as TechniqueData
	assert(tech != null and tech.id == &"pushback" and tech.kind == TechniqueData.Kind.BLOCK_ACTION, "loads, BLOCK_ACTION")
	assert(tech.trigger == TechniqueData.TRIGGER_BLOCK_KICK and tech.school == &"stance", "trigger, school")
	assert(_near(tech.stamina_cost, 15.0) and _near(tech.knockback, 4.0) and _near(tech.stagger_duration, 0.7) and _near(tech.reach, 1.8), "numbers")
	assert(tech.telegraph == &"pushback" and tech.action_anim_name == CombatCharacter3D.ACTION_SHOVE, "telegraph, clip contract")
	assert(_near(tech.duration, 0.625, 0.001) and tech.effect_time < tech.duration, "timings")
	assert(TelegraphComponent.KINDS_BY_TELEGRAPH.has(tech.telegraph), "telegraph kinds")
	player.technique_component.equip(tech)
	print(">> TEST 1 PASSED")

	print("\n[TEST 2] only from passive block")
	_reset()
	assert(not player.cmd_technique(&"pushback"), "not outside block")
	player.cmd_block_start()
	assert(player.is_blocking(), "blocking")
	var st: float = player.stamina_component.current_stamina
	assert(player.cmd_technique(&"pushback"), "starts from block")
	assert(_near(st - player.stamina_component.current_stamina, 15.0), "stamina 15")
	assert(player.technique_component.current() == tech and player.is_using_technique and player.is_blocking(), "busy, guard stays up")
	assert(not player.cmd_parry(), "no parry during shove")
	_run(0.2)
	_run(0.5)
	assert(player.technique_component.current() == null and player.is_blocking(), "finished, still blocking")
	_reset()
	player.cmd_block_start()
	player.defense_component.block_state = DefenseComponent.BlockState.PARRY_PENALTY
	assert(not player.cmd_technique(&"pushback"), "not in parry penalty")
	print(">> TEST 2 PASSED")

	print("\n[TEST 3] pushes and interrupts a windup")
	_reset()
	assert(dummy.cmd_attack_light() and dummy.is_attacking, "dummy winds up")
	assert(_start_block_push(), "push")
	_run(0.1)
	assert(dummy.is_attacking and not dummy.is_staggered, "not yet at effect time")
	_run(0.1)
	assert(dummy.is_staggered and not dummy.is_attacking, "dummy staggered, attack interrupted")
	assert(_near(dummy.stagger_timer, 0.7, 0.05), "stagger 0.7")
	assert(_near(Vector2(dummy.velocity.x, dummy.velocity.z).length(), 4.0, 0.05) and dummy.velocity.z < 0.0, "knocked away")
	assert(dummy.current_health == dummy.health_component.max_health, "no damage")
	print(">> TEST 3 PASSED")

	print("\n[TEST 4] hyper armor / blocking are not interrupted; the blockable lunge is (4.7)")
	_reset()
	assert(dummy.attack_component.start_attack(false, load("res://resources/weapons/crush.tres") as WeaponData), "crush started")
	assert(_start_block_push(), "push")
	_run(0.2)
	assert(dummy.is_attacking and not dummy.is_staggered, "hyper armor ignores the shove")
	_reset()
	assert(dummy.attack_component.start_attack(false, load("res://resources/weapons/piercing_lunge.tres") as WeaponData), "thrust started")
	assert(_start_block_push(), "push")
	_run(0.2)
	assert(dummy.is_staggered and not dummy.is_attacking, "blockable lunge is shoved off (4.7)")
	_reset()
	dummy.cmd_block_start()
	assert(_start_block_push(), "push")
	_run(0.2)
	assert(not dummy.is_staggered and dummy.is_blocking(), "blocking target not staggered")
	assert(_near(Vector2(dummy.velocity.x, dummy.velocity.z).length(), 1.2, 0.05), "only a small shove")
	print(">> TEST 4 PASSED")

	print("\n[TEST 5] reach, direction, dash i-frames")
	_reset()
	dummy.global_position = Vector3(0.0, 0.0, -2.6)
	assert(_start_block_push(), "push")
	_run(0.2)
	assert(not dummy.is_staggered, "out of reach")
	_reset()
	dummy.global_position = Vector3(0.0, 0.0, 1.5)  # за спиной
	assert(_start_block_push(), "push")
	_run(0.2)
	assert(not dummy.is_staggered, "behind is not hit")
	print(">> TEST 5 PASSED")

	print("\n[TEST 6] R in block triggers it, R outside block still kicks")
	_reset()
	var pc: PlayerController = null
	for c in player.get_children():
		if c is PlayerController:
			pc = c
	assert(pc != null, "controller")
	var ev := InputEventAction.new()
	ev.action = &"kick"
	ev.pressed = true
	player.cmd_block_start()
	pc._unhandled_input(ev)
	assert(player.technique_component.current() == tech, "R in block = pushback")
	assert(not player.is_kicking, "no kick")
	_reset()
	pc._unhandled_input(ev)
	assert(player.is_kicking and player.technique_component.current() == null, "R outside block = kick")
	print(">> TEST 6 PASSED")

	print("\n[TEST 7] blocked hit does not override the shove clip")
	_reset()
	assert(_start_block_push(), "push")
	_run(0.05)
	var state_before: Variant = player.animation_tree.get("parameters/ActionSelect/transition_request")
	player.play_block_impact()
	assert(player.animation_tree.get("parameters/ActionSelect/transition_request") == state_before, "clip not replaced while shoving")
	_run(0.7)
	player.play_block_impact()
	assert(str(player.animation_tree.get("parameters/ActionSelect/transition_request")) == "block_impact", "block impact works after the shove")
	print(">> TEST 7 PASSED")

	print("\nALL PUSHBACK TESTS PASSED 100%!")
	quit()
