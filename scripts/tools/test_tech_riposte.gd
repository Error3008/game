extends SceneTree
## Задача 3.5: Контрудар (riposte): ресурс, окно после парирования, удар, ввод, замедление.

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


## Удачное парирование игрока: блок, окно, удар манекена.
func _do_parry() -> void:
	player.cmd_block_start()
	assert(player.cmd_parry(), "parry window")
	var res: Dictionary = player.take_hit(DamageInfo.make(20.0, Vector3(0, 0, 3), dummy, &"light", 15.0))
	assert(res["was_parried"], "parried")


## Парирование и ожидание, пока доиграет удар клипа парирования.
func _parry_ready() -> void:
	_do_parry()
	_run(0.2)


func _run(dt: float) -> void:
	player.technique_component.update(dt)


func _run_tests() -> void:
	print("--- STARTING RIPOSTE TESTS ---")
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
	var tech := load("res://resources/techniques/riposte.tres") as TechniqueData
	assert(tech != null and tech.id == &"riposte" and tech.kind == TechniqueData.Kind.PARRY_FOLLOWUP, "loads, PARRY_FOLLOWUP")
	assert(tech.trigger == TechniqueData.TRIGGER_AFTER_PARRY and tech.school == &"stance", "trigger, school")
	assert(_near(tech.damage_scale, 0.85) and _near(tech.cooldown, 4.0), "0.85 x owner's heavy, cooldown 4 s")
	var probe := RiposteHandler.new()
	probe.data = tech
	probe.actor = player
	assert(_near(probe._damage(), 29.75), "player: 35 x 0.85")
	probe.actor = dummy
	assert(_near(probe._damage(), 17.0), "enemy: 20 x 0.85 (own sword)")
	assert(_near(tech.stamina_cost, 0.0) and _near(tech.followup_window, 1.0) and _near(tech.break_multiplier, 1.5), "numbers")
	assert(tech.action_anim_name == CombatCharacter3D.ACTION_RIPOSTE and tech.telegraph == &"riposte", "clip contract, telegraph")
	assert(TelegraphComponent.KINDS_BY_TELEGRAPH.has(tech.telegraph), "telegraph kinds")
	assert(_near(tech.effect_time, 0.25) and _near(tech.duration, 0.75, 0.001) and _near(tech.followup_delay, 0.2) and _near(tech.stagger_duration, 0.5), "timings")
	player.technique_component.equip(tech)
	print(">> TEST 1 PASSED")

	print("\n[TEST 2] window opens only after a parry")
	_reset()
	player.cmd_block_start()
	assert(not player.cmd_technique(&"riposte"), "no window without parry")
	_reset()
	_do_parry()
	assert(player.technique_component.followup_open(), "window open")
	assert(dummy.is_staggered, "attacker staggered by parry")
	_run(0.9)
	assert(player.technique_component.followup_open(), "still open at 0.9 s")
	_run(0.2)
	assert(not player.technique_component.followup_open() and not player.cmd_technique(&"riposte"), "closed after 1 s")
	print(">> TEST 2 PASSED")

	print("\n[TEST 3] strike: 29.75 damage after 0.25 s, no stamina, guard stays, re-stagger")
	_reset()
	_do_parry()
	assert(not player.cmd_technique(&"riposte"), "not before followup_delay")
	_run(0.2)
	var st: float = player.stamina_component.current_stamina
	var hp: float = dummy.health_component.current_health
	assert(player.cmd_technique(&"riposte"), "riposte starts")
	assert(_near(player.stamina_component.current_stamina, st), "no stamina cost")
	assert(player.is_using_technique and player.is_blocking(), "busy, guard up")
	assert(not player.cmd_parry(), "no parry during riposte")
	assert(not player.technique_component.followup_open(), "window consumed")
	_run(0.2)
	assert(_near(dummy.health_component.current_health, hp), "not yet")
	_run(0.1)
	assert(_near(hp - dummy.health_component.current_health, 29.75 * dummy.damage_multiplier(DamageInfo.DamageType.PHYSICAL)), "29.75 damage")
	assert(dummy.is_staggered and _near(dummy.stagger_timer, 0.5, 0.02), "target re-staggered 0.5 s")
	assert(_near(Vector2(dummy.velocity.x, dummy.velocity.z).length(), 4.0, 0.05) and dummy.velocity.z < 0.0, "knocked away 4.0")
	_run(0.5)
	assert(player.technique_component.current() == null and player.is_blocking(), "finished, still blocking")
	assert(not player.cmd_technique(&"riposte"), "no second riposte")
	assert(player.technique_component.cooldown_left(&"riposte") > 3.0, "cooldown running")
	player.cmd_block_release()
	_do_parry()
	_run(0.2)
	assert(not player.cmd_technique(&"riposte"), "next parry within 4 s: no riposte (cooldown)")
	print(">> TEST 3 PASSED")

	print("\n[TEST 4] window closes on dash/stagger; out of reach misses")
	_reset()
	_do_parry()
	player.is_staggered = true
	_run(0.01)
	assert(not player.technique_component.followup_open(), "stagger closes window")
	_reset()
	_parry_ready()
	dummy.global_position = Vector3(0.0, 0.0, -4.0)
	var hp2: float = dummy.health_component.current_health
	assert(player.cmd_technique(&"riposte"), "starts")
	_run(0.3)
	assert(_near(dummy.health_component.current_health, hp2), "out of reach: no damage")
	print(">> TEST 4 PASSED")

	print("\n[TEST 5] attack key in block -> riposte, otherwise parry")
	_reset()
	var pc: PlayerController = null
	for c in player.get_children():
		if c is PlayerController:
			pc = c
	assert(pc != null, "controller")
	var ev := InputEventAction.new()
	ev.action = &"attack"
	ev.pressed = true
	_do_parry()
	player.defense_component.block_state = DefenseComponent.BlockState.PASSIVE_BLOCK
	pc._unhandled_input(ev)
	assert(player.technique_component.current() == null, "early press is queued, parry clip not cut")
	assert(player.defense_component.block_state == DefenseComponent.BlockState.PASSIVE_BLOCK, "queued press is not a new parry")
	_run(0.1)
	assert(player.technique_component.current() == null, "still waiting")
	_run(0.11)
	assert(player.technique_component.current() == tech, "queued riposte starts after followup_delay")
	_reset()
	_parry_ready()
	player.defense_component.block_state = DefenseComponent.BlockState.PASSIVE_BLOCK
	pc._unhandled_input(ev)
	assert(player.technique_component.current() == tech, "press after delay -> riposte at once")
	_reset()
	player.cmd_block_start()
	pc._unhandled_input(ev)
	assert(player.technique_component.current() == null and player.defense_component.block_state == DefenseComponent.BlockState.ACTIVE_PARRY, "attack without window -> parry")
	print(">> TEST 5 PASSED")

	print("\n[TEST 6] one slow-motion arc: parry -> riposte windup -> hit punch")
	var fb := CombatFeedback.new()
	root.add_child(fb)
	fb.enabled = true
	var M := CombatFeedback.Moment
	assert(M.RIPOSTE > M.PARRY and M.RIPOSTE < M.KILL, "riposte stronger than parry, weaker than kill")
	assert(fb.begin(M.PARRY, 1000), "parry moment")
	fb.tick(1200)  # удержание парирования
	assert(_near(Engine.time_scale, 0.3, 0.01), "parry slow 0.3")
	fb._on_action_started(&"technique", tech, player)
	assert(fb._moment == M.RIPOSTE and _near(fb._target_scale, 0.5), "windup takes over the parry moment")
	assert(_near(fb._from_scale, 0.3, 0.01), "smooth: starts from the current scale")
	fb._on_action_started(&"technique", load("res://resources/techniques/pushback.tres"), player)
	assert(_near(fb._target_scale, 0.5), "other techniques ignored")
	fb._on_hit_received(DamageInfo.make(30.0, Vector3.ZERO, player, &"riposte"), {"was_blocked": false, "final_damage": 30.0}, dummy)
	assert(fb._moment == M.RIPOSTE and _near(fb._target_scale, 0.2) and _near(fb._t_hold, 0.12), "hit punch 0.2")
	assert(not fb.begin(M.PARRY), "parry cannot override riposte")
	fb.tick(Time.get_ticks_msec() + 5000)
	assert(not fb.is_active() and _near(Engine.time_scale, 1.0), "restored")
	# Контрудар после конца замедления парирования тоже идёт (кулдаун не мешает)
	fb._on_action_started(&"technique", tech, player)
	assert(fb._moment == M.RIPOSTE, "late riposte still slows")
	fb.tick(Time.get_ticks_msec() + 99999)
	assert(_near(Engine.time_scale, 1.0), "restored")
	# Тряска и искры
	var shake := CameraShake.new()
	var hit_res := {"final_damage": 30.0}
	assert(_near(shake.trauma_for(DamageInfo.make(30.0, Vector3.ZERO, player, &"riposte"), hit_res, dummy), shake.riposte), "riposte shake")
	assert(shake.riposte > shake.hit_dealt, "stronger than a plain hit")
	shake.free()
	print(">> TEST 6 PASSED")

	print("\n[TEST 7] swing phases for the sword trail")
	_reset()
	_do_parry()
	var phases: Array[StringName] = []
	var rec := func(p: StringName) -> void: phases.append(p)
	player.attack_phase_changed.connect(rec)
	_run(0.2)
	assert(player.cmd_technique(&"riposte"), "starts")
	_run(0.1)
	assert(phases.is_empty(), "no phase before swing")
	_run(0.1)
	assert(phases == [&"active"], "active during swing")
	_run(0.2)
	assert(phases == [&"active", &"recovery"], "recovery after swing")
	_reset()
	_parry_ready()
	phases.clear()
	assert(player.cmd_technique(&"riposte"), "starts again")
	_run(0.2)
	player.technique_component.cancel()
	assert(phases == [&"active", &"idle"], "cancel mid-swing ends the trail")
	player.attack_phase_changed.disconnect(rec)
	print(">> TEST 7 PASSED")

	print("\nALL RIPOSTE TESTS PASSED 100%!")
	quit()
