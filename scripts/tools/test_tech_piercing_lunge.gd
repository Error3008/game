extends SceneTree
## Задача 3.2: Колющий выпад (piercing_lunge): ресурсы, неблокируемость/непарируемость, цена, откат, i-frames.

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


## Удар выпада так, как его соберёт хитбокс из WeaponData.
func _lunge_info(weapon: WeaponData) -> DamageInfo:
	var hb: Hitbox = player.attack_component.weapon_hitbox
	hb.apply_weapon(weapon)
	hb.damage = player.attack_component.damage_for(weapon)
	return hb._build_damage_info(Vector3(0, 0, -1))


func _run_tests() -> void:
	print("--- STARTING PIERCING LUNGE TESTS ---")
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

	# ---------- TEST 1: ресурсы ----------
	print("\n[TEST 1] resources")
	var tech := load("res://resources/techniques/piercing_lunge.tres") as TechniqueData
	assert(tech != null and tech.id == &"piercing_lunge" and tech.school == &"tricks", "technique loads")
	assert(tech.kind == TechniqueData.Kind.ATTACK_VARIANT and tech.trigger == TechniqueData.TRIGGER_SLOT, "attack variant in a slot")
	assert(_near(tech.focus_cost, 30.0) and _near(tech.cooldown, 8.0) and tech.telegraph == &"unparryable", "cost, cooldown, telegraph")
	var w: WeaponData = tech.attacks[0]
	assert(w.damage_base == WeaponData.DamageBase.OWNER_HEAVY and _near(w.damage_scale, 0.7), "damage = 0.7 x owner's heavy")
	assert(_near(player.attack_component.damage_for(w), 24.5) and _near(dummy.attack_component.damage_for(w), 14.0), "player 24.5, enemy 14")
	assert(not w.unblockable and w.unparryable and w.telegraph == &"unparryable", "weapon flags: blockable, unparryable (4.7), orange like Crush")
	assert(w.action_anim_name == CombatCharacter3D.ACTION_THRUST, "clip name is the ActionSelect contract")
	assert(_near(w.windup_time, 0.458, 0.001) and _near(w.active_end_time, 0.625, 0.001) and _near(w.total_duration, 1.125, 0.001), "timings from clip")
	assert(player.animation_tree != null and "parameters/ActionSelect/current_state" in player.animation_tree, "tree has ActionSelect")
	print(">> TEST 1 PASSED")

	# ---------- TEST 2: сквозь вечный блок и парирование ----------
	print("\n[TEST 2] block holds it, parry does not (4.7)")
	_reset()
	dummy.cmd_block_start()
	var pdmg: float = 24.5 * dummy.damage_multiplier(DamageInfo.DamageType.PHYSICAL)
	var stam: float = dummy.stamina_component.current_stamina
	var r1: Dictionary = dummy.take_hit(_lunge_info(w))
	assert(r1["was_blocked"] and not r1["was_parried"] and _near(r1["final_damage"], pdmg * 0.15), "block holds it")
	assert(dummy.stamina_component.current_stamina < stam, "block stamina spent")
	_reset()
	dummy.cmd_block_start()
	assert(dummy.defense_component.trigger_parry(), "parry window open")
	var r2: Dictionary = dummy.take_hit(_lunge_info(w))
	assert(not r2["was_parried"] and r2["was_blocked"] and _near(r2["final_damage"], pdmg * 0.15), "parry window = plain block")
	assert(not player.is_staggered, "attacker not staggered")
	print(">> TEST 2 PASSED")

	# ---------- TEST 3: i-frames дэша ----------
	print("\n[TEST 3] dash i-frames still dodge it")
	_reset()
	dummy.dash_component.is_dashing = true
	dummy.dash_component.dash_time_elapsed = 0.1
	dummy.dash_component._active_iframe_end = 0.3
	var hp: float = dummy.health_component.current_health
	var r3: Dictionary = dummy.take_hit(_lunge_info(w))
	assert(r3["dodged"] and _near(dummy.health_component.current_health, hp), "dodged during i-frames")
	print(">> TEST 3 PASSED")

	# ---------- TEST 4: запуск, цена, откат ----------
	print("\n[TEST 4] start, cost, cooldown, phase")
	_reset()
	TechniqueLoadout.give(player, [tech])
	assert(_near(player.focus_component.max_focus, 100.0), "debug loadout gives focus")
	assert(player.technique_component.slots[0] == &"piercing_lunge", "bound to slot 1")
	var phases: Array[StringName] = []
	player.attack_phase_changed.connect(func(p: StringName) -> void: phases.append(p))
	var s0: float = player.stamina_component.current_stamina
	assert(player.technique_component.use_slot(0), "started from slot")
	assert(_near(player.focus_component.current_focus, 70.0), "focus paid 30")
	assert(_near(s0 - player.stamina_component.current_stamina, 20.0), "stamina paid 20")
	assert(player.is_attacking and phases == [&"windup"], "windup begins")
	assert(player.attack_component.weapon_data == w, "uses lunge weapon")
	assert(_near(player.technique_component.cooldown_left(&"piercing_lunge"), 8.0, 0.1), "cooldown 8 s")
	player.attack_component.cancel_attack()
	player.technique_component.update(0.1)
	assert(not player.technique_component.use_slot(0), "blocked by cooldown")
	print(">> TEST 4 PASSED")

	print("\n--- ALL PIERCING LUNGE TESTS PASSED ---")
	quit()
