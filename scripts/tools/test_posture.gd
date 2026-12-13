extends SceneTree
## Этап 5.1: шкала слома (PostureComponent). Заполнение по каждому источнику, затухание,
## вход в «сломлен» и выход, сброс.

var player: Player
var dummy: Enemy
var broken_count: int = 0
var recovered_count: int = 0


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
		a.defense_component.block_state = DefenseComponent.BlockState.NONE
		a.dash_component.is_dashing = false
		a.is_staggered = false
		a.stagger_timer = 0.0
		a.velocity = Vector3.ZERO
	player.technique_component.reset()
	player.global_position = Vector3.ZERO
	dummy.global_position = Vector3(0.0, 0.0, -1.5)
	player.pawn.rotation.y = PI
	dummy.pawn.rotation.y = 0.0
	player.cmd_set_target(dummy)


func _posture(a: CombatCharacter3D) -> float:
	return a.posture_component.current_posture


## Удар игрока по манекену с параметрами оружия.
func _hit_dummy(w: WeaponData) -> Dictionary:
	var info := DamageInfo.make(w.damage, Vector3(0, 0, -1), player, &"heavy", w.block_stamina_damage)
	info.break_damage = w.break_damage
	info.break_block_share = w.break_block_share
	info.block_break_damage = w.block_break_damage
	info.penalty_stagger = w.penalty_stagger
	info.unparryable = w.unparryable
	return dummy.take_hit(info)


func _run_tests() -> void:
	print("--- STARTING POSTURE TESTS ---")
	var scene: Node = (load("res://scenes/tests/combat_fixture.tscn") as PackedScene).instantiate()
	root.add_child(scene)
	await process_frame
	await process_frame

	player = scene.get_node("Player") as Player
	dummy = scene.get_node("ObstacleRooms/Room2_LeftWall/Dummy_LeftWall") as Enemy
	assert(player != null and dummy != null, "actors exist")
	_freeze(player)
	_freeze(dummy)
	dummy.posture_component.posture_broken.connect(func(_s: Node3D) -> void: broken_count += 1)
	dummy.posture_component.posture_recovered.connect(func() -> void: recovered_count += 1)

	var heavy := load("res://resources/weapons/greatsword.tres") as WeaponData
	var light := load("res://resources/weapons/greatsword_light.tres") as WeaponData
	var crush := load("res://resources/weapons/crush.tres") as WeaponData
	var series := load("res://resources/weapons/series_1.tres") as WeaponData
	var feint_strike := load("res://resources/weapons/feint_strike.tres") as WeaponData
	var enemy_heavy := load("res://resources/weapons/enemy_sword.tres") as WeaponData
	var lunge := load("res://resources/weapons/piercing_lunge.tres") as WeaponData

	print("\n[TEST 1] stat and weapon numbers")
	_reset()
	assert(_near(dummy.stat(StatKeys.POSTURE_MAX), 100.0), "posture.max = 100")
	assert(_near(heavy.break_damage, 20.0) and _near(enemy_heavy.break_damage, 20.0), "heavy 20")
	assert(_near(lunge.break_damage, 20.0), "Piercing Lunge 20")
	assert(_near(crush.break_damage, 30.0) and _near(crush.break_block_share, 0.5), "Crush 30, half in block")
	assert(_near(light.break_damage, 5.0) and _near(series.break_damage, 5.0) and _near(feint_strike.break_damage, 5.0), "lights 5")
	assert(_near(_posture(dummy), 0.0) and not dummy.is_posture_broken(), "starts empty")

	print("\n[TEST 2] clean hits: heavy 20, Crush 30, light 5")
	_reset()
	_hit_dummy(heavy)
	assert(_near(_posture(dummy), 20.0), "heavy +20, got %.1f" % _posture(dummy))
	dummy.is_staggered = false
	_hit_dummy(light)
	assert(_near(_posture(dummy), 25.0), "light +5, got %.1f" % _posture(dummy))
	dummy.is_staggered = false
	_hit_dummy(crush)
	assert(_near(_posture(dummy), 55.0), "Crush +30")

	print("\n[TEST 3] block fills the defender: light 5, heavy 10, Crush 15 (half of 30)")
	_reset()
	assert(dummy.cmd_block_start() and dummy.is_blocking(), "dummy blocks")
	var r: Dictionary = _hit_dummy(heavy)
	assert(r["was_blocked"] and _near(_posture(dummy), 10.0), "blocked heavy +10, got %.1f" % _posture(dummy))
	r = _hit_dummy(crush)
	assert(r["was_blocked"] and _near(_posture(dummy), 25.0), "blocked Crush +15, got %.1f" % _posture(dummy))
	r = _hit_dummy(load("res://resources/weapons/greatsword_light.tres") as WeaponData)
	assert(r["was_blocked"] and _near(_posture(dummy), 30.0), "blocked light +5, got %.1f" % _posture(dummy))

	print("\n[TEST 4] parried attacker +35")
	_reset()
	assert(player.cmd_block_start() and player.cmd_parry(), "player parry window")
	r = player.take_hit(DamageInfo.make(20.0, Vector3(0, 0, 3), dummy, &"light", 15.0))
	assert(r["was_parried"], "parried")
	assert(_near(_posture(dummy), 35.0), "attacker +35")
	assert(_near(_posture(player), 0.0), "parrier +0")

	print("\n[TEST 5] Riposte 20 x 1.5 = 30 on top of the parry")
	_reset()
	var tech := load("res://resources/techniques/riposte.tres") as TechniqueData
	player.technique_component.equip(tech)
	player.cmd_block_start()
	assert(player.cmd_parry(), "parry window")
	r = player.take_hit(DamageInfo.make(20.0, Vector3(0, 0, 3), dummy, &"light", 15.0))
	assert(r["was_parried"], "parried")
	player.technique_component.update(0.2)
	assert(player.cmd_technique(&"riposte"), "riposte starts")
	player.technique_component.update(0.3)
	assert(_near(_posture(dummy), 65.0), "35 + 30 = 65, got %.1f" % _posture(dummy))

	print("\n[TEST 6] caught Feint +40 and its stagger")
	_reset()
	dummy.defense_component.block_state = DefenseComponent.BlockState.PARRY_PENALTY
	dummy.defense_component.penalty_timer = 0.4
	r = _hit_dummy(feint_strike)
	assert(r["trapped"], "trapped")
	assert(_near(_posture(dummy), 45.0), "strike 5 + trap 40, got %.1f" % _posture(dummy))
	assert(dummy.is_staggered and not dummy.is_posture_broken(), "plain stagger, not broken")

	print("\n[TEST 7] burn tick +2.5 (5 per second)")
	_reset()
	dummy.status_component.ignite(4.0, 2.0, 0.5, player)
	dummy.status_component.update(0.5)
	assert(_near(_posture(dummy), 2.5), "one tick +2.5")
	dummy.status_component.update(1.5)
	assert(_near(_posture(dummy), 10.0), "four ticks over 2 s +10, got %.1f" % _posture(dummy))

	print("\n[TEST 8] no decay by default; decay mechanism still works when enabled")
	_reset()
	dummy.posture_component.add(50.0, player)
	dummy.posture_component.update(60.0)
	assert(_near(_posture(dummy), 50.0), "no decay by default, got %.1f" % _posture(dummy))
	_reset()
	dummy.posture_component.decay_rate = 2.0
	dummy.posture_component.add(50.0, player)
	dummy.posture_component.update(5.9)
	assert(_near(_posture(dummy), 50.0), "no decay before 6 s")
	dummy.posture_component.update(1.1)
	assert(_near(_posture(dummy), 48.0), "2 after 1 s of decay, got %.1f" % _posture(dummy))
	dummy.posture_component.add(5.0, player)
	dummy.posture_component.update(5.0)
	assert(_near(_posture(dummy), 53.0), "new hit restarts the pause")
	dummy.posture_component.update(60.0)
	assert(_near(_posture(dummy), 0.0), "decays to 0, not below")
	dummy.posture_component.decay_rate = 0.0

	print("\n[TEST 9] full bar -> broken 2.5 s, then 0")
	_reset()
	broken_count = 0
	recovered_count = 0
	dummy.posture_component.add(90.0, player)
	assert(not dummy.is_posture_broken(), "90 is not broken")
	_hit_dummy(heavy)
	assert(dummy.is_posture_broken() and broken_count == 1, "heavy fills to 100 -> broken")
	assert(dummy.is_staggered and _near(dummy.stagger_timer, 2.5), "staggered 2.5 s")
	dummy.posture_component.add(30.0, player)
	assert(broken_count == 1, "no gain while broken")
	dummy.posture_component.update(1.0)
	dummy.stagger(0.5, player)
	assert(_near(dummy.stagger_timer, 1.5), "shorter stagger does not cut the break short, got %.2f" % dummy.stagger_timer)
	assert(_near(_posture(dummy), 100.0), "no decay while broken")
	dummy.posture_component.update(1.5)
	assert(not dummy.is_posture_broken() and recovered_count == 1, "recovered after 2.5 s")
	assert(_near(_posture(dummy), 0.0), "bar is 0 after the break")

	print("\n[TEST 10] parry can break the attacker")
	_reset()
	dummy.posture_component.add(70.0, player)
	player.cmd_block_start()
	assert(player.cmd_parry(), "parry window")
	r = player.take_hit(DamageInfo.make(20.0, Vector3(0, 0, 3), dummy, &"light", 15.0))
	assert(r["was_parried"] and dummy.is_posture_broken(), "70 + 35 -> broken")
	assert(_near(dummy.stagger_timer, 2.5), "broken stagger overrides parry stagger")

	print("\n[TEST 11] guard break by stamina: only the blocked-hit share, no break")
	_reset()
	dummy.cmd_block_start()
	dummy.stamina_component.current_stamina = 5.0
	r = _hit_dummy(heavy)
	assert(r["was_guard_broken"], "guard broken")
	assert(_near(_posture(dummy), 10.0) and not dummy.is_posture_broken(), "only the blocked-hit +10, not broken, got %.1f" % _posture(dummy))

	print("\n[TEST 12] reset on restore_full and on death")
	_reset()
	dummy.posture_component.add(100.0, player)
	assert(dummy.is_posture_broken(), "broken")
	dummy.restore_full()
	assert(not dummy.is_posture_broken() and _near(_posture(dummy), 0.0), "restore_full clears")
	dummy.posture_component.add(60.0, player)
	dummy.health_component.take_damage(1000.0, player)
	assert(not dummy.is_alive() and _near(_posture(dummy), 0.0), "death clears")

	print("\n--- ALL POSTURE TESTS PASSED ---")
	quit()
