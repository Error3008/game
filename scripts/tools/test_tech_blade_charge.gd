extends SceneTree
## Задача 3.7: Заряд клинка (blade_charge): ресурс, цена, подготовка, заряд, бонус урона, горение.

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
	player.focus_component.configure(100.0)
	dummy.global_position = Vector3(0.0, 0.0, -1.5)
	player.cmd_set_target(dummy)


## Тикает приём игрока и статусы обоих.
func _run(dt: float) -> void:
	player.technique_component.update(dt)
	player.status_component.update(dt)
	dummy.status_component.update(dt)


func _hit(source: StringName = &"heavy", amount: float = 35.0) -> Dictionary:
	return dummy.take_hit(DamageInfo.make(amount, Vector3.ZERO, player, source))


func _charge() -> void:
	assert(player.cmd_technique(&"blade_charge"), "charge starts")
	_run(0.9)
	assert(player.status_component.has_charge(), "charge granted")


func _run_tests() -> void:
	print("--- STARTING BLADE CHARGE TESTS ---")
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
	player.pawn.rotation.y = PI
	dummy.pawn.rotation.y = 0.0

	print("\n[TEST 1] resources")
	var tech := load("res://resources/techniques/blade_charge.tres") as TechniqueData
	assert(tech != null and tech.id == &"blade_charge" and tech.kind == TechniqueData.Kind.BUFF, "loads, BUFF")
	assert(tech.school == &"tricks" and tech.trigger == TechniqueData.TRIGGER_SLOT, "school, slot")
	assert(_near(tech.stamina_cost, 10.0) and _near(tech.focus_cost, 25.0), "costs")
	assert(tech.buff_hits == 3 and _near(tech.buff_duration, 8.0) and _near(tech.damage_bonus, 0.0), "buff numbers: no damage bonus (4.7)")
	assert(_near(tech.burn_dps, 4.0) and _near(tech.burn_duration, 2.0) and _near(tech.burn_duration_blocked, 4.0), "burn numbers: 2 s open, 4 s through the block (4.7)")
	assert(tech.action_anim_name == CombatCharacter3D.ACTION_BLADE_CHARGE and tech.telegraph == &"blade_charge", "clip contract, telegraph")
	assert(_near(tech.duration, 1.25, 0.001) and tech.effect_time < tech.duration, "timings")
	player.technique_component.equip(tech)
	print(">> TEST 1 PASSED")

	print("\n[TEST 2] costs and preparation")
	_reset()
	var st: float = player.stamina_component.current_stamina
	var fc: float = player.focus_component.current_focus
	assert(player.cmd_technique(&"blade_charge") and player.is_using_technique, "starts")
	assert(_near(st - player.stamina_component.current_stamina, 10.0) and _near(fc - player.focus_component.current_focus, 25.0), "stamina 10, focus 25")
	_run(0.5)
	assert(not player.status_component.has_charge(), "no charge yet during preparation")
	_run(0.4)
	assert(player.status_component.has_charge() and player.status_component.charge_hits == 3, "charge after 0.875 s")
	_run(0.5)
	assert(player.technique_component.current() == null, "finished")
	_reset()
	player.focus_component.configure(10.0)
	assert(not player.cmd_technique(&"blade_charge"), "not enough focus")
	print(">> TEST 2 PASSED")

	print("\n[TEST 3] hit interrupts the preparation")
	_reset()
	assert(player.cmd_technique(&"blade_charge"), "starts")
	_run(0.4)
	player.take_hit(DamageInfo.make(10.0, Vector3.ZERO, dummy, &"heavy"))
	assert(player.technique_component.current() == null, "cancelled by hit-react")
	_run(0.9)
	assert(not player.status_component.has_charge(), "no charge after interruption")
	print(">> TEST 3 PASSED")

	print("\n[TEST 4] no damage bonus, 3 hits, burn 2 s on a clean hit")
	_reset()
	_charge()
	var hp: float = dummy.health_component.current_health
	var r := _hit(&"heavy", 20.0)
	assert(not r["was_blocked"], "clean hit")
	assert(_near(hp - dummy.health_component.current_health, 20.0), "plain 20, no bonus")
	assert(player.status_component.charge_hits == 2, "2 left")
	assert(dummy.status_component.is_burning() and _near(dummy.status_component.burn_left, 2.0), "burning 2 s")
	var hp2: float = dummy.health_component.current_health
	_run(1.0)
	assert(_near(hp2 - dummy.health_component.current_health, 4.0), "4 dmg per second")
	assert(not dummy.is_staggered or dummy.stagger_timer > 0.0, "sanity")
	_hit(&"light", 8.0)
	assert(player.status_component.charge_hits == 1 and _near(dummy.status_component.burn_left, 2.0), "burn refreshed, not stacked")
	assert(_near(dummy.status_component.burn_dps, 4.0), "dps not summed")
	_hit(&"heavy", 20.0)
	assert(not player.status_component.has_charge(), "charge spent after 3 hits")
	var hp3: float = dummy.health_component.current_health
	_hit(&"heavy", 20.0)
	assert(_near(hp3 - dummy.health_component.current_health, 20.0), "no bonus without charge")
	print(">> TEST 4 PASSED")

	print("\n[TEST 5] burn: no hit-react, ignores block, ends, magic multiplier")
	_reset()
	_charge()
	_hit()
	dummy.is_staggered = false
	dummy.stagger_timer = 0.0
	var h: float = dummy.health_component.current_health
	_run(0.5)
	assert(not dummy.is_staggered, "burn tick does not cause hit-react")
	assert(_near(h - dummy.health_component.current_health, 2.0), "tick 2")
	dummy.cmd_block_start()
	h = dummy.health_component.current_health
	_run(0.5)
	assert(_near(h - dummy.health_component.current_health, 2.0), "block does not reduce burn")
	dummy.defense_component.end_block()
	_run(3.5)
	assert(not dummy.status_component.is_burning(), "burn ended after 2 s")
	print(">> TEST 5 PASSED")

	print("\n[TEST 6] blocked hit: no bonus, long burn through the block; parry/dodge keep the charge")
	_reset()
	_charge()
	dummy.cmd_block_start()
	hp = dummy.health_component.current_health
	r = _hit()
	assert(r["was_blocked"], "blocked")
	assert(_near(hp - dummy.health_component.current_health, 35.0 * 0.15, 0.05), "blocked damage without bonus")
	assert(player.status_component.charge_hits == 2, "charge spent on block")
	assert(_near(dummy.status_component.burn_left, 4.0), "burn 4 s on block")
	_reset()
	_charge()
	player.status_component.on_charged_hit(dummy, {"dodged": true})
	player.status_component.on_charged_hit(dummy, {"was_parried": true})
	assert(player.status_component.charge_hits == 3 and not dummy.status_component.is_burning(), "dodge/parry keep the charge, no burn")
	print(">> TEST 6 PASSED")

	print("\n[TEST 7] sources: kick/burn/direct neither buffed nor spend charge; time expiry; death clears")
	_reset()
	_charge()
	hp = dummy.health_component.current_health
	_hit(&"kick", 10.0)
	_hit(&"direct", 10.0)
	assert(_near(hp - dummy.health_component.current_health, 20.0) and player.status_component.charge_hits == 3, "not buffed, charge kept")
	_run(8.0)
	assert(not player.status_component.has_charge(), "expires after 8 s")
	_charge()
	_hit(&"riposte", 30.0)
	assert(player.status_component.charge_hits == 2, "riposte counts as a strike")
	dummy.take_hit(DamageInfo.make(500.0, Vector3.ZERO, player, &"direct"))
	assert(not dummy.status_component.is_burning(), "death extinguishes")
	print(">> TEST 7 PASSED")

	print("\n--- ALL BLADE CHARGE TESTS PASSED ---")
	quit()
