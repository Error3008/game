extends SceneTree
## Задача 3.6: Финт (feint): ресурс, цены, замах как у тяжёлой, окно решения (атака/блок/блеф), прерывание, штраф за раннюю реакцию.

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
	player.attack_component.cancel_attack()
	player.technique_component.reset()
	player.focus_component.configure(100.0)
	dummy.global_position = Vector3(0.0, 0.0, -1.5)
	player.cmd_set_target(dummy)


## Прокручивает физический тик: атака и приём игрока, защита манекена.
func _run(total: float) -> void:
	var left: float = total
	while left > 0.0001:
		var dt: float = minf(left, 1.0 / 60.0)
		left -= dt
		player.attack_component.process_attack(dt)
		player.technique_component.update(dt)
		dummy.defense_component.process_defense(dt)
		player.defense_component.process_defense(dt)


func _run_tests() -> void:
	print("--- STARTING FEINT TESTS ---")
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
	var tech := load("res://resources/techniques/feint.tres") as TechniqueData
	assert(tech != null and tech.id == &"feint" and tech.kind == TechniqueData.Kind.FEINT, "loads, FEINT")
	assert(tech.school == &"tricks" and tech.trigger == TechniqueData.TRIGGER_SLOT, "school, slot")
	assert(_near(tech.focus_cost, 20.0) and _near(tech.cooldown, 3.0), "focus 20, cooldown 3")
	assert(tech.attacks.size() == 1 and _near(tech.attacks[0].stamina_cost, 10.0), "swing costs 10 stamina")
	var heavy: WeaponData = player.attack_component.heavy_weapon_data
	assert(tech.attacks[0].action_anim_name == heavy.action_anim_name and _near(tech.attacks[0].windup_time, heavy.windup_time), "same clip and windup as heavy")
	assert(tech.attacks[0].telegraph == heavy.telegraph, "same telegraph as heavy")
	assert(tech.feint_time < tech.attacks[0].windup_time and tech.feint_hold_min <= tech.feint_hold_max, "hold starts inside the windup, min <= max")
	player.technique_component.equip(tech)
	print(">> TEST 1 PASSED")

	print("\n[TEST 2] start: costs, looks like an attack")
	_reset()
	var st: float = player.stamina_component.current_stamina
	var fc: float = player.focus_component.current_focus
	assert(player.cmd_technique(&"feint"), "starts")
	assert(_near(st - player.stamina_component.current_stamina, 10.0) and _near(fc - player.focus_component.current_focus, 20.0), "stamina 10, focus 20")
	assert(player.is_attacking and player.attack_component.phase == &"windup", "enemy sees a windup")
	assert(player.technique_component.feint_active() and not player.is_using_technique, "feint active, actor not frozen by the technique")
	assert(player.technique_component.cooldown_left(&"feint") > 2.9, "cooldown 3 s")
	print(">> TEST 2 PASSED")

	print("\n[TEST 3] no input: bluff, no damage")
	# Тайминги от ресурса: владелец правит их в инспекторе.
	var ft: float = tech.feint_time
	var rewind: float = ft / tech.feint_rewind_speed
	_run(ft - 0.1)
	assert(player.is_attacking and player.technique_component.feint_active(), "still in the windup before the window")
	_run(0.2)
	assert(player.is_attacking and player.technique_component.feint_active(), "holding at the top of the swing, still an attack, still choosing")
	assert(_near(player.attack_component.attack_time_elapsed, tech.feint_time, 0.03) and _near(player.attack_component.attack_speed_scale, 0.0), "swing frozen at feint_time")
	_run(tech.feint_hold_max - 0.05)
	assert(not player.is_attacking and player.technique_component.current() != null, "hold ran out: windup cancelled")
	assert(player.is_using_technique and not player.technique_component.feint_active(), "rewinding: actor stands, no more choice")
	assert(player.animation_tree.get("parameters/ActionTimeScale/scale") < 0.0, "clip plays backwards")
	_run(rewind + 0.05)
	assert(player.technique_component.current() == null and not player.is_using_technique, "rewind over")
	assert(not player.is_blocking(), "no block after a bluff")
	assert(not player.attack_component.weapon_hitbox.is_active, "hitbox never opened")
	assert(dummy.health_component.current_health == dummy.health_component.max_health, "no damage")
	assert(not player.technique_component.feint_active(), "feint over")
	print(">> TEST 3 PASSED")

	print("\n[TEST 4] attack: early press waits for the window, then the same swing speeds up")
	_reset()
	assert(player.cmd_technique(&"feint"), "starts")
	assert(player.technique_component.feint_input(&"attack"), "input accepted before the window")
	_run(ft - 0.1)
	assert(player.is_attacking and player.attack_component.weapon_data.weapon_name == "Feint", "feint swing continues before 0.3 s")
	st = player.stamina_component.current_stamina
	var base_speed: float = player.attack_component.attack_speed_scale
	_run(0.2)
	assert(player.is_attacking and player.attack_component.weapon_data.weapon_name == "Feint" and _near(player.attack_component.attack_speed_scale, 0.0), "early press: swing holds, strike waits for hold_min")
	_run(tech.feint_hold_min)
	assert(player.is_attacking and player.attack_component.weapon_data == tech.feint_strike, "same swing, strike profile")
	assert(_near(player.attack_component.attack_speed_scale, base_speed * 2.0), "speed x2")
	assert(_near(player.animation_tree.get("parameters/ActionTimeScale/scale"), base_speed * 2.0), "clip sped up, not restarted")
	assert(_near(st - player.stamina_component.current_stamina, 10.0), "strike costs 10 stamina")
	assert(tech.feint_strike.damage_base == WeaponData.DamageBase.OWNER_LIGHT and _near(tech.feint_strike.damage_scale, 1.0), "strike = owner's light")
	assert(_near(player.attack_component.damage_for(tech.feint_strike), 14.0) and _near(dummy.attack_component.damage_for(tech.feint_strike), 8.0), "player 14, enemy 8")
	assert(_near(tech.feint_strike.damage, 14.0) and _near(tech.feint_strike.block_stamina_damage, 15.0), "light-like numbers")
	assert(not player.technique_component.feint_active(), "no more choice")
	_run(0.12)
	assert(player.attack_component.attack_time_elapsed >= player.attack_component.weapon_data.windup_time, "strike passes the windup right after the hold")
	for i in 6:
		_run(0.1)
	assert(not player.is_attacking and player.technique_component.current() == null, "feint finished with the strike")
	_reset()
	player.stamina_component.current_stamina = 5.0
	assert(player.cmd_technique(&"feint"), "starts on low stamina (exhausted swing)")
	player.technique_component.feint_input(&"attack")
	_run(ft * 2.0 + tech.feint_hold_min + rewind + 0.1)  # уставший замах x0.5, удар не по карману
	assert(not player.is_attacking, "no stamina for the strike: bluff instead")
	print(">> TEST 4 PASSED")

	print("\n[TEST 5] block: cancel and raise the guard")
	_reset()
	assert(player.cmd_technique(&"feint"), "starts")
	_run(ft + 0.1)
	assert(player.technique_component.feint_input(&"block"), "block input accepted during the hold")
	_run(0.02)
	assert(not player.is_attacking and player.is_blocking(), "guard up, swing cancelled")
	assert(player.technique_component.current() == null, "feint finished")
	print(">> TEST 5 PASSED")

	print("\n[TEST 6] input after the window or without a feint is ignored")
	_reset()
	assert(not player.technique_component.feint_input(&"attack"), "no feint, no input")
	assert(player.cmd_technique(&"feint"), "starts")
	_run(ft + tech.feint_hold_max + rewind + 0.1)
	assert(not player.technique_component.feint_input(&"attack"), "window closed")
	assert(not player.technique_component.feint_input(&"jump"), "unknown choice")
	print(">> TEST 6 PASSED")

	print("\n[TEST 7] hit interrupts, cooldown, not from block, focus")
	_reset()
	assert(player.cmd_technique(&"feint"), "starts")
	_run(0.1)
	player.take_hit(DamageInfo.make(10.0, Vector3.ZERO, dummy, &"heavy"))
	assert(not player.is_attacking and player.technique_component.current() == null, "hit-react cancels the feint")
	_run(0.5)
	assert(not player.cmd_technique(&"feint"), "cooldown")
	_reset()
	player.cmd_block_start()
	assert(not player.cmd_technique(&"feint"), "not from block")
	_reset()
	player.focus_component.configure(10.0)
	assert(not player.cmd_technique(&"feint"), "not enough focus")
	print(">> TEST 7 PASSED")

	print("\n[TEST 8] early parry on a bluff gets PARRY_PENALTY")
	_reset()
	assert(player.cmd_technique(&"feint"), "starts")
	dummy.cmd_block_start()
	assert(dummy.cmd_parry(), "dummy parries early")
	var seen_penalty := false
	for i in int((ft + tech.feint_hold_max + rewind) / 0.1) + 2:
		_run(0.1)
		seen_penalty = seen_penalty or dummy.defense_component.block_state == DefenseComponent.BlockState.PARRY_PENALTY
	assert(seen_penalty, "dummy in PARRY_PENALTY after the miss")
	assert(not player.is_attacking, "bluff ended")
	print(">> TEST 8 PASSED")

	print("\n[TEST 8b] trap: Feint strike on a target in PARRY_PENALTY staggers 1.0 s instead of hit-react")
	assert(_near(tech.feint_strike.penalty_stagger, 1.0), "feint strike: penalty_stagger 1.0")
	assert(_near((load("res://resources/weapons/enemy_sword_light.tres") as WeaponData).penalty_stagger, 0.0), "plain light: no trap")
	# в штрафе: удар Финта оглушает
	_reset()
	dummy.cmd_block_start()
	assert(dummy.cmd_parry(), "dummy parries")
	_run(0.2)
	assert(dummy.defense_component.block_state == DefenseComponent.BlockState.PARRY_PENALTY, "dummy in penalty")
	var trap := DamageInfo.make(14.0, Vector3.ZERO, player, &"light")
	trap.penalty_stagger = 1.0
	var tr: Dictionary = dummy.take_hit(trap)
	assert(tr["trapped"] and dummy.is_staggered and _near(dummy.stagger_timer, 1.0, 0.05), "trapped: stagger 1.0 s")
	# в штрафе, но обычный удар — вздрагивание
	_reset()
	dummy.cmd_block_start()
	dummy.cmd_parry()
	_run(0.2)
	tr = dummy.take_hit(DamageInfo.make(14.0, Vector3.ZERO, player, &"light"))
	assert(not tr["trapped"] and tr["reacted"] and dummy.stagger_timer < 0.5, "plain hit in penalty: hit-react only (0.35 s)")
	# без штрафа удар Финта — вздрагивание
	_reset()
	trap = DamageInfo.make(14.0, Vector3.ZERO, player, &"light")
	trap.penalty_stagger = 1.0
	tr = dummy.take_hit(trap)
	assert(not tr["trapped"] and tr["reacted"] and dummy.stagger_timer < 0.5, "no penalty: hit-react only (0.35 s)")
	print(">> TEST 8b PASSED")

	print("\n[TEST 9] lab drill PARRY mode: parries a real heavy, fooled by bluff and by the sped-up strike")
	var drill := TechniqueDrill.new()
	drill.setup(dummy, [] as Array[TechniqueData])
	drill.set_mode(TechniqueDrill.Mode.PARRY)
	assert(dummy.get("dummy_always_block") == true, "dummy holds the guard")
	var defense := dummy.defense_component
	# a) обычная тяжёлая: в момент контакта манекен в окне парирования
	_reset()
	drill.set_mode(TechniqueDrill.Mode.PARRY)
	dummy.cmd_set_target(player)
	dummy.cmd_block_start()
	assert(player.cmd_attack(), "heavy starts")
	var impact: float = player.attack_component.weapon_data.windup_time + drill.parry_impact_offset
	var parried_at_impact := false
	var dt := 1.0 / 60.0
	var t := 0.0
	while t < impact + 0.2:
		drill._process_parry(dt)
		_run(dt)
		t += dt
		if absf(player.attack_component.attack_time_elapsed - impact) < dt:
			parried_at_impact = defense.block_state == DefenseComponent.BlockState.ACTIVE_PARRY
	assert(parried_at_impact, "real heavy: parry window covers the contact")
	# b) блеф: окно открылось в пустоту -> штраф
	_reset()
	drill.set_mode(TechniqueDrill.Mode.PARRY)
	dummy.cmd_set_target(player)
	dummy.cmd_block_start()
	assert(player.cmd_technique(&"feint"), "feint starts")
	var penalty := false
	for i in 60:
		drill._process_parry(dt)
		_run(dt)
		penalty = penalty or defense.block_state == DefenseComponent.BlockState.PARRY_PENALTY
	assert(penalty, "bluff: dummy gets PARRY_PENALTY")
	# c) финт + сразу атака: замах ждёт, удар попадает уже в штраф манекена
	_reset()
	drill.set_mode(TechniqueDrill.Mode.PARRY)
	dummy.cmd_set_target(player)
	dummy.cmd_block_start()
	assert(player.cmd_technique(&"feint"), "feint starts")
	player.technique_component.feint_input(&"attack")
	var state_at_contact := -1
	var saw_parry := false
	for i in 120:
		drill._process_parry(dt)
		_run(dt)
		saw_parry = saw_parry or defense.block_state == DefenseComponent.BlockState.ACTIVE_PARRY
		if state_at_contact < 0 and player.attack_component.phase == &"active":
			state_at_contact = defense.block_state
	assert(saw_parry, "dummy committed to the parry")
	assert(state_at_contact == DefenseComponent.BlockState.PARRY_PENALTY, "strike lands in the dummy's penalty")
	drill.set_mode(TechniqueDrill.Mode.TECHNIQUES)
	assert(dummy.get("dummy_always_block") == false, "guard mode off")
	print(">> TEST 9 PASSED")

	print("\n[TEST 10] lab drill COUNTER mode: punishes the feint pause, block choice covers it")
	# a) обычная тяжёлая без паузы: манекен не контратакует
	_reset()
	drill.set_mode(TechniqueDrill.Mode.COUNTER)
	assert(dummy.get("dummy_always_block") == true, "counter mode: dummy in guard")
	dummy.cmd_set_target(player)
	dummy.cmd_block_start()
	assert(player.cmd_attack(), "heavy starts")
	var countered := false
	for i in 60:
		drill._process_counter(dt)
		_run(dt)
		countered = countered or dummy.is_attacking
	assert(not countered, "no counter on a plain heavy")
	# b) финт с блоком: манекен бьёт в паузу, игрок к его удару уже в блоке
	for choose_block: bool in [true, false]:
		_reset()
		drill.set_mode(TechniqueDrill.Mode.COUNTER)
		dummy.cmd_set_target(player)
		dummy.cmd_block_start()
		assert(player.cmd_technique(&"feint"), "feint starts")
		if choose_block:
			player.technique_component.feint_input(&"block")  # раннее нажатие запоминается
		var started := false
		var blocking_at_strike := false
		for i in 90:
			drill._process_counter(dt)
			_run(dt)
			dummy.attack_component.process_attack(dt)
			if not started and dummy.is_attacking:
				started = true
				assert(player.attack_component.is_attacking or player.is_blocking(), "counter starts during the feint, not after it")
			if started and dummy.attack_component.phase == &"active":
				blocking_at_strike = player.is_blocking()
				break
		assert(started, "dummy counters the feint pause")
		assert(blocking_at_strike == choose_block, "block choice: guard up before the counter lands; no choice: open")
	drill.set_mode(TechniqueDrill.Mode.TECHNIQUES)
	drill.free()
	print(">> TEST 10 PASSED")

	print("\n[TEST 11] pause armor: a light hit wounds but does not interrupt the paused swing, heavy does")
	assert(tech.feint_hold_light_armor, "feint: pause armored against light hits")
	var series_w := load("res://resources/weapons/series_1.tres") as WeaponData
	for kind: String in ["light", "series", "heavy", "before_pause"]:
		_reset()
		dummy.attack_component.cancel_attack()
		assert(player.cmd_technique(&"feint"), "feint starts")
		if kind != "before_pause":
			_run(ft + 0.05)
			assert(player.technique_component.feint_hold_time() >= 0.0, "%s: swing paused" % kind)
		else:
			_run(0.1)
		var src: StringName = &"light" if kind == "light" else &"heavy"
		if kind == "series":
			assert(dummy.attack_component.start_attack(false, series_w), "series swing for the attacker profile")
		var hp0: float = player.health_component.current_health
		var r: Dictionary = player.take_hit(DamageInfo.make(10.0, Vector3.ZERO, dummy, src))
		dummy.attack_component.cancel_attack()
		assert(player.health_component.current_health < hp0, "%s: damage goes through" % kind)
		var kept: bool = kind == "light" or kind == "series"
		assert(r["reacted"] != kept, "%s: hit-react only without armor" % kind)
		assert(player.is_attacking == kept and (player.technique_component.current() != null) == kept,
			"%s: feint %s" % [kind, "keeps going" if kept else "interrupted"])
		if kept:
			assert(player.technique_component.feint_input(&"attack"), "%s: strike still available" % kind)
			var struck := false
			for i in 60:
				_run(1.0 / 60.0)
				struck = struck or player.attack_component.phase == &"active"
			assert(struck, "%s: the Feint strike lands after the trade" % kind)
	print(">> TEST 11 PASSED")

	print("\n--- ALL FEINT TESTS PASSED ---")
	quit()
