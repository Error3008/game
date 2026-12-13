extends SceneTree
## Задача 3.1: Напролом (crush): ресурсы, hyper armor, парирование сбивает, замена тяжёлой по триггеру heavy_hold.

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
	player.technique_component.cooldowns.clear()


func _run_tests() -> void:
	print("--- STARTING CRUSH TESTS ---")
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
	dummy.global_position = Vector3(0.0, 0.0, -1.5)

	print("\n[TEST 1] resources")
	var tech := load("res://resources/techniques/crush.tres") as TechniqueData
	assert(tech != null and tech.id == &"crush" and tech.trigger == TechniqueData.TRIGGER_HEAVY_HOLD, "technique loads, heavy_hold")
	assert(tech.kind == TechniqueData.Kind.ATTACK_VARIANT and _near(tech.focus_cost, 0.0) and _near(tech.cooldown, 0.0), "no focus, no cooldown")
	var w: WeaponData = tech.attacks[0]
	assert(w.damage_base == WeaponData.DamageBase.OWNER_HEAVY and _near(w.damage_scale, 1.15), "damage = 1.15 x owner's heavy")
	assert(_near(player.attack_component.damage_for(w), 40.25) and _near(dummy.attack_component.damage_for(w), 23.0), "player 40.25, enemy 23 (own sword)")
	assert(_near(w.stamina_cost, 30.0) and w.hyper_armor and not w.unblockable, "stamina, hyper armor")
	assert(_near(w.block_stamina_damage, 50.0), "costs 50 stamina in block (4.6 step 6)")
	assert(w.telegraph == &"uninterruptible" and w.action_anim_name == CombatCharacter3D.ACTION_CRUSH, "telegraph and clip contract")
	assert(_near(w.total_duration, 1.5417, 0.001) and w.windup_time < w.active_end_time, "timings")
	assert("parameters/ActionSelect/current_state" in player.animation_tree, "tree has ActionSelect")
	print(">> TEST 1 PASSED")

	print("\n[TEST 2] heavy_hold trigger replaces the plain heavy attack")
	_reset()
	TechniqueLoadout.give(player, [tech])
	assert(player.technique_component.find_by_trigger(TechniqueData.TRIGGER_HEAVY_HOLD) == tech, "found by trigger")
	var s0: float = player.stamina_component.current_stamina
	assert(player.cmd_technique(&"crush"), "crush starts")
	assert(player.get_current_attack_profile() == w, "uses crush weapon")
	assert(_near(s0 - player.stamina_component.current_stamina, 30.0), "stamina paid 30")
	assert(player.has_hyper_armor(), "armor from the first frame of windup")
	print(">> TEST 2 PASSED")

	print("\n[TEST 3] light hit does not interrupt")
	var hp0: float = player.health_component.current_health
	var res: Dictionary = player.take_hit(DamageInfo.make(8.0, Vector3(10, 0, 0), dummy))
	assert(not res["reacted"] and not player.is_staggered and player.is_attacking, "not interrupted")
	assert(player.health_component.current_health < hp0, "damage still applied")
	player.attack_component.attack_time_elapsed = w.active_end_time - 0.01
	assert(player.has_hyper_armor(), "armor lasts through the active phase")
	player.attack_component.attack_time_elapsed = w.active_end_time + 0.01
	assert(not player.has_hyper_armor(), "no armor in recovery")
	print(">> TEST 3 PASSED")

	print("\n[TEST 4] unparryable (4.7): the parry window only blocks it, 50 stamina, no stagger")
	_reset()
	assert(player.cmd_technique(&"crush") and player.has_hyper_armor(), "crush started")
	dummy.cmd_block_start()
	assert(dummy.defense_component.trigger_parry(), "parry window open")
	var hb: Hitbox = player.attack_component.weapon_hitbox
	hb.apply_weapon(w)
	var r: Dictionary = dummy.take_hit(hb._build_damage_info(Vector3(0, 0, -1)))
	assert(w.unparryable and not w.unblockable, "crush is unparryable but blockable")
	assert(not r["was_parried"] and r["was_blocked"], "parry window = plain block")
	assert(not player.is_staggered and player.is_attacking, "attacker keeps swinging")
	print(">> TEST 4 PASSED")

	print("\n--- ALL CRUSH TESTS PASSED ---")
	quit()
