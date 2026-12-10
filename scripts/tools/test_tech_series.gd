extends SceneTree
## Задача 3.3: Серия (series): три удара цепочкой, цена и урон, окно продолжения, обрыв парированием.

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


func _finish_swing() -> void:
	player.attack_component.process_attack(5.0)
	player.technique_component.update(0.0)


func _run_tests() -> void:
	print("--- STARTING SERIES TESTS ---")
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
	var tc: TechniqueComponent = player.technique_component

	print("\n[TEST 1] resources")
	var tech := load("res://resources/techniques/series.tres") as TechniqueData
	assert(tech != null and tech.id == &"series" and tech.trigger == TechniqueData.TRIGGER_LIGHT_CHAIN and tech.attacks.size() == 3, "technique, 3 strikes")
	var scale: Array[float] = [0.85, 0.85, 1.15]
	var dmg: Array[float] = [11.9, 11.9, 16.1]
	var enemy_dmg: Array[float] = [6.8, 6.8, 9.2]
	var spd: Array[float] = [1.0, 1.1, 1.2]
	var clips: Array[StringName] = [CombatCharacter3D.ACTION_LIGHT, CombatCharacter3D.ACTION_LIGHT_SLASH_2, CombatCharacter3D.ACTION_LIGHT_FINISHER]
	for i in 3:
		var w: WeaponData = tech.attacks[i]
		assert(w.damage_base == WeaponData.DamageBase.OWNER_LIGHT and _near(w.damage_scale, scale[i]), "strike %d: share of owner's light" % i)
		assert(_near(player.attack_component.damage_for(w), dmg[i]) and _near(dummy.attack_component.damage_for(w), enemy_dmg[i]), "strike %d damage player/enemy" % i)
		assert(_near(w.speed_scale, spd[i]) and _near(w.stamina_cost, 10.0), "strike %d numbers" % i)
		assert(_near(w.block_stamina_damage, 20.0), "strike %d costs 20 stamina in block (4.6 step 6)" % i)
		assert(w.action_anim_name == clips[i] and w.windup_time < w.active_end_time and w.active_end_time < w.total_duration, "strike %d clip/timings" % i)
	print(">> TEST 1 PASSED")

	print("\n[TEST 2] chain of three: step, speed, stamina, then ends")
	_reset()
	TechniqueLoadout.give(player, [tech])
	assert(tc.find_by_trigger(TechniqueData.TRIGGER_LIGHT_CHAIN) == tech, "found by trigger")
	for i in 3:
		var s0: float = player.stamina_component.current_stamina
		assert(player.cmd_technique(&"series"), "strike %d starts" % i)
		assert(player.get_current_attack_profile() == tech.attacks[i], "strike %d weapon" % i)
		assert(_near(player.attack_component.attack_speed_scale, spd[i] * player.stat(StatKeys.ATTACK_SPEED)), "strike %d speed" % i)
		assert(_near(s0 - player.stamina_component.current_stamina, 10.0), "strike %d stamina" % i)
		_finish_swing()
		assert(not player.is_attacking, "strike %d over" % i)
		assert(tc.chain_pending() == (i < 2), "chain pending after strike %d: %s" % [i, tc.chain_pending()])
	assert(player.cmd_technique(&"series") and player.get_current_attack_profile() == tech.attacks[0], "after the third a new series begins at 1")
	print(">> TEST 2 PASSED")

	print("\n[TEST 3] chain window expires")
	_reset()
	assert(player.cmd_technique(&"series"), "start")
	_finish_swing()
	assert(tc.chain_pending() and tc.chain_step() == 1, "waiting for strike 2")
	tc.update(tech.chain_window + 0.05)
	assert(not tc.chain_pending(), "window expired")
	assert(player.cmd_technique(&"series") and player.get_current_attack_profile() == tech.attacks[0], "restart from the first")
	print(">> TEST 3 PASSED")

	print("\n[TEST 4] parry / hit breaks the chain")
	_reset()
	assert(player.cmd_technique(&"series"), "start")
	dummy.cmd_block_start()
	assert(dummy.defense_component.trigger_parry(), "parry window open")
	var hb: Hitbox = player.attack_component.weapon_hitbox
	hb.apply_weapon(tech.attacks[0])
	var r: Dictionary = dummy.take_hit(hb._build_damage_info(Vector3(0, 0, -1)))
	assert(r["was_parried"] and player.is_staggered and not player.is_attacking, "first strike parried, attacker staggered")
	assert(not tc.chain_pending(), "chain broken")
	_reset()
	assert(player.cmd_technique(&"series"), "start")
	_finish_swing()
	assert(tc.chain_pending(), "pending")
	player.stagger(0.5, dummy)
	assert(not tc.chain_pending(), "stagger in the window drops the chain")
	print(">> TEST 4 PASSED")

	print("\n[TEST 5] controller: tap starts the series, buffered tap continues")
	_reset()
	var ctrl: PlayerController = null
	for c in player.get_children():
		if c is PlayerController:
			ctrl = c
	assert(ctrl != null, "controller exists")
	player.cmd_set_target(dummy)
	ctrl._try_attack(true)
	assert(player.is_attacking and player.get_current_attack_profile() == tech.attacks[0], "tap starts strike 1")
	ctrl._try_attack(true)
	assert(ctrl._buffer.has(&"attack_light", ctrl._now()), "tap during the swing is buffered")
	_finish_swing()
	ctrl._consume_buffered()
	assert(player.is_attacking and player.get_current_attack_profile() == tech.attacks[1], "buffered tap starts strike 2")
	print(">> TEST 5 PASSED")

	print("\n--- ALL SERIES TESTS PASSED ---")
	quit()
