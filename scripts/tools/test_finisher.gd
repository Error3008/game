extends SceneTree
## Этап 5, шаг 3: добивание (FinisherComponent). Условия (слом, дальность, спереди), запуск атакой,
## неуязвимость обоих, урон 40% макс. HP мимо брони, убийство при HP ≤ 40%, конец — жертва свободна.

const DT: float = 1.0 / 60.0

var player: Player
var dummy: Enemy
var actions: Array[StringName] = []
var finisher_hits: int = 0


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


func _reset(dist: float = 1.5) -> void:
	for a: CombatCharacter3D in [player, dummy]:
		a.finisher_component.cancel()
		a.restore_full()
		a.defense_component.end_block()
		a.defense_component.block_state = DefenseComponent.BlockState.NONE
		a.dash_component.is_dashing = false
		a.is_staggered = false
		a.stagger_timer = 0.0
		a.velocity = Vector3.ZERO
	player.global_position = Vector3.ZERO
	dummy.global_position = Vector3(0.0, 0.0, -dist)
	player.pawn.rotation.y = PI
	dummy.pawn.rotation.y = 0.0
	player.cmd_set_target(dummy)
	actions.clear()
	finisher_hits = 0


func _break_dummy() -> void:
	dummy.posture_component.add(dummy.posture_component.get_max(), player)
	assert(dummy.is_posture_broken(), "dummy broken")


## Ведёт добивание игрока до конца (компонент тикается вручную: бойцы заморожены).
func _run_finisher() -> void:
	var guard: int = 0
	while player.is_finishing and guard < 600:
		player.finisher_component.update(DT)
		guard += 1


func _run_tests() -> void:
	print("--- STARTING FINISHER TESTS ---")
	var scene: Node = (load("res://scenes/tests/combat_fixture.tscn") as PackedScene).instantiate()
	root.add_child(scene)
	await process_frame
	await process_frame

	player = scene.get_node("Player") as Player
	dummy = scene.get_node("ObstacleRooms/Room2_LeftWall/Dummy_LeftWall") as Enemy
	assert(player != null and dummy != null, "actors exist")
	_freeze(player)
	_freeze(dummy)
	player.action_started.connect(func(a: StringName, _d: Variant) -> void: actions.append(a))
	dummy.hit_received.connect(func(info: DamageInfo, _r: Dictionary) -> void:
		if info.source == FinisherComponent.SOURCE:
			finisher_hits += 1)

	# TEST 1: числа и геометрия фикстуры
	print("\n[TEST 1] Constants and setup")
	_reset()
	assert(_near(FinisherComponent.HP_SHARE, 0.4), "40% of max HP (owner decision)")
	assert(_near(dummy.max_health, 100.0), "dummy neutral 100 HP")
	var to_player := (player.global_position - dummy.global_position).normalized()
	assert(dummy.get_facing_direction().dot(to_player) > 0.9, "dummy faces player in fixture")
	print(">> TEST 1 PASSED")

	# TEST 2: не сломлен — атака обычная
	print("\n[TEST 2] Not broken: plain attack")
	_reset()
	assert(not player.finisher_component.can_finish(dummy), "cannot finish unbroken")
	assert(not player.cmd_finisher(), "cmd_finisher refuses")
	assert(player.cmd_attack(), "normal heavy starts")
	assert(player.is_attacking and not player.is_finishing, "plain attack, no finisher")
	player.attack_component.cancel_attack()
	print(">> TEST 2 PASSED")

	# TEST 3: дальность и сторона
	print("\n[TEST 3] Range and front only")
	_reset(2.5)
	_break_dummy()
	assert(not player.finisher_component.can_finish(dummy), "too far (2.5 m)")
	_reset(1.9)
	_break_dummy()
	assert(player.finisher_component.can_finish(dummy), "1.9 m in front: ok")
	_reset()
	_break_dummy()
	dummy.pawn.rotation.y = PI  # отвернулся
	assert(not player.finisher_component.can_finish(dummy), "from behind: no finisher")
	print(">> TEST 3 PASSED")

	# TEST 4: атака по сломленному = добивание, оба неуязвимы
	print("\n[TEST 4] Attack on broken target starts finisher; both immune")
	_reset()
	_break_dummy()
	assert(player.cmd_attack_light(), "light attack -> finisher")
	assert(player.is_finishing and not player.is_attacking, "finisher, not an attack")
	assert(actions.has(&"finisher"), "action_started finisher")
	assert(dummy.is_being_finished() and dummy.is_staggered, "victim held")
	var hp0 := player.current_health
	var res: Dictionary = player.take_hit(DamageInfo.make(30.0, Vector3.ZERO, dummy, &"heavy"))
	assert(res["immune"] and _near(player.current_health, hp0), "attacker immune")
	res = dummy.take_hit(DamageInfo.make(30.0, Vector3.ZERO, player, &"heavy"))
	assert(res["immune"] and _near(dummy.current_health, 100.0), "victim immune to other hits")
	player.stagger(1.0, dummy)
	assert(not player.is_staggered and player.is_finishing, "attacker cannot be staggered")
	dummy.status_component.ignite(10.0, 2.0, 0.5, player)
	dummy.status_component.update(1.0)
	assert(_near(dummy.current_health, 100.0), "burn does not tick on victim")
	dummy.status_component.extinguish()
	assert(not player.cmd_dash(DashComponent.DashDirection.BACKWARD), "no dash during finisher")
	assert(not player.cmd_block_start(), "no block during finisher")
	print(">> TEST 4 PASSED")

	# TEST 5: удар на контакте 40 HP мимо брони, конец — жертва свободна, слом снят
	print("\n[TEST 5] Contact deals 40% max HP through armor; release")
	_reset()
	dummy.stat_block.add_modifier(StatModifier.make(StatKeys.DAMAGE_TAKEN_PHYSICAL, StatModifier.Op.PERCENT, -0.3), &"test")
	_break_dummy()
	assert(player.cmd_finisher(), "finisher starts")
	var fc := player.finisher_component
	while fc.elapsed + DT < fc.contact_time:
		fc.update(DT)
	assert(_near(dummy.current_health, 100.0), "no damage before contact")
	fc.update(DT)
	assert(finisher_hits == 1, "one finisher hit")
	assert(_near(dummy.current_health, 60.0), "40 damage, armor ignored (got %.2f)" % dummy.current_health)
	assert(dummy.is_being_finished(), "still held after contact")
	_run_finisher()
	assert(not player.is_finishing, "finisher ended")
	assert(not dummy.is_being_finished() and not dummy.is_staggered, "victim released")
	assert(not dummy.is_posture_broken() and _near(dummy.posture_component.current_posture, 0.0), "posture reset")
	assert(finisher_hits == 1, "exactly one hit")
	dummy.stat_block.remove_source(&"test")
	print(">> TEST 5 PASSED")

	# TEST 6: HP ≤ 40% — убивает; 41 — выживает с 1
	print("\n[TEST 6] Kills at HP <= 40%")
	_reset()
	dummy.health_component.current_health = 41.0
	_break_dummy()
	assert(player.cmd_finisher(), "finisher at 41 HP")
	_run_finisher()
	assert(dummy.is_alive() and _near(dummy.current_health, 1.0), "41 HP survives with 1")
	_reset()
	dummy.health_component.current_health = 40.0
	_break_dummy()
	assert(player.cmd_finisher(), "finisher at 40 HP")
	_run_finisher()
	assert(not dummy.is_alive(), "40 HP: killed")
	assert(not player.is_finishing, "attacker finished cleanly after kill")
	print(">> TEST 6 PASSED")

	# TEST 7: тряска — как от убийства, даже если цель выжила (камеру не трогаем)
	print("\n[TEST 7] Finisher shake = kill trauma")
	_reset()
	var shake := CameraShake.new()
	var finfo := DamageInfo.make(40.0, Vector3.ZERO, player, FinisherComponent.SOURCE)
	var fres := {"final_damage": 40.0}
	assert(_near(shake.trauma_for(finfo, fres, dummy), shake.kill), "finisher shake = kill")
	shake.free()
	print(">> TEST 7 PASSED")

	print("\n--- ALL FINISHER TESTS PASSED ---")
	quit()
