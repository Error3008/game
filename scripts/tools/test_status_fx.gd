extends SceneTree
## FX Заряда клинка и горения: OverlayStack, StatusFX (свечение клинка/тела, затухание,
## возврат прежнего оверлея), телеграф подготовки, след меча, искры заряженного удара.

var player: Player
var dummy: Enemy


func _init() -> void:
	_run_tests()


func _freeze(actor: CombatCharacter3D) -> void:
	actor.set_process(false)
	actor.set_physics_process(false)
	for child in actor.get_children():
		if child is PlayerController or child is EnemyAIController:
			child.set_process(false)
			child.set_physics_process(false)


func _sword_meshes(actor: CombatCharacter3D) -> Array[MeshInstance3D]:
	var out: Array[MeshInstance3D] = []
	var sword: Node = actor.find_child("greatsword", true, false)
	for n: Node in [sword] + sword.find_children("*", "MeshInstance3D", true, false):
		if n is MeshInstance3D:
			out.append(n as MeshInstance3D)
	return out


func _run_tests() -> void:
	print("--- STARTING STATUS FX TESTS ---")
	var scene: Node = (load("res://scenes/tests/combat_fixture.tscn") as PackedScene).instantiate()
	root.add_child(scene)
	await process_frame
	await process_frame
	player = scene.get_node("Player") as Player
	dummy = scene.get_node("ObstacleRooms/Room2_LeftWall/Dummy_LeftWall") as Enemy
	_freeze(player)
	_freeze(dummy)
	player.global_position = Vector3.ZERO
	player.pawn.rotation.y = PI
	dummy.global_position = Vector3(0.0, 0.0, -1.5)
	dummy.pawn.rotation.y = 0.0
	var tech := load("res://resources/techniques/blade_charge.tres") as TechniqueData

	print("\n[TEST 1] OverlayStack: priority, restore previous overlay")
	var m := MeshInstance3D.new()
	root.add_child(m)
	var base := StandardMaterial3D.new()
	var a := StandardMaterial3D.new()
	var b := StandardMaterial3D.new()
	m.material_overlay = base
	OverlayStack.push(m, &"low", a, 5)
	assert(m.material_overlay == a, "low on top")
	OverlayStack.push(m, &"high", b, 20)
	assert(m.material_overlay == b, "high on top")
	OverlayStack.remove(m, &"high")
	assert(m.material_overlay == a, "back to low")
	OverlayStack.remove(m, &"low")
	assert(m.material_overlay == base, "previous overlay restored")
	assert(not m.has_meta(OverlayStack.META_STACK), "meta cleaned")
	m.queue_free()
	print(">> TEST 1 PASSED")

	print("\n[TEST 2] palette and telegraph kinds")
	var fire: Color = TelegraphPalette.get_default().color_for(&"blade_charge")
	assert(fire.r > 0.9 and fire.g > 0.2 and fire.g < 0.5 and fire.b < 0.2, "orange-red")
	assert(TelegraphComponent.KINDS_BY_TELEGRAPH[&"blade_charge"].has(TelegraphComponent.GLOW_BLADE), "glow")
	assert(TelegraphComponent.KINDS_BY_TELEGRAPH[&"blade_charge"].has(TelegraphComponent.RING_GATHER), "ring")
	print(">> TEST 2 PASSED")

	print("\n[TEST 3] preparation telegraph: ramps up, cleared on cancel")
	var tg: TelegraphComponent = player.get_node("TelegraphComponent") as TelegraphComponent
	tg.enabled = true
	player.restore_full()
	player.focus_component.configure(100.0)
	player.technique_component.equip(tech)
	player.cmd_set_target(dummy)
	assert(player.cmd_technique(&"blade_charge"), "charge starts")
	assert(tg.is_showing(&"glow_blade") and tg.is_showing(&"ring_gather"), "glow + ring")
	var start: int = tg._effects[&"glow_blade"]["start"]
	tg.tick(start + 50)
	var early: Color = tg._glow_mat.albedo_color
	tg.tick(start + 1150)
	var late: Color = tg._glow_mat.albedo_color
	assert(late.g > early.g * 2.0 and late.a > early.a, "dark red -> orange: %s -> %s" % [early, late])
	player.take_hit(DamageInfo.make(5.0, Vector3.ZERO, dummy, &"heavy"))
	assert(not tg.is_showing(&"glow_blade") and not tg.is_showing(&"ring_gather"), "cleared on interruption")
	for sm: MeshInstance3D in _sword_meshes(player):
		assert(sm.material_overlay == null, "no overlay left")
	tg.enabled = false
	print(">> TEST 3 PASSED")

	print("\n[TEST 4] blade glow while charged, flash, fade ~0.3 s")
	player.restore_full()
	var sfx := StatusFX.new()
	sfx.name = "StatusFX_Test"
	player.add_child(sfx)
	sfx.enabled = true
	player.status_component.grant_charge(tech)
	sfx._process(0.016)
	assert(sfx.is_charge_glowing(), "glowing")
	var sword: Array[MeshInstance3D] = _sword_meshes(player)
	assert(sword[0].material_overlay == sfx._charge_mat, "overlay on sword")
	var idle_a: float = sfx._charge_mat.albedo_color.a
	player.status_component.on_charged_hit(dummy, {})
	sfx._process(0.016)
	assert(sfx._charge_mat.albedo_color.a > idle_a + 0.2, "flash on charged hit")
	player.status_component.clear_charge()
	sfx._process(0.2)
	assert(sfx.is_charge_glowing(), "still fading")
	sfx._process(0.2)
	assert(not sfx.is_charge_glowing() and sword[0].material_overlay == null, "faded and removed")
	print(">> TEST 4 PASSED")

	print("\n[TEST 5] trail color while charged")
	var trail: SwordTrail = player.get_node("SwordTrail") as SwordTrail
	player.status_component.grant_charge(tech)
	player.attack_phase_changed.emit(&"active")
	assert(trail._color == fire, "charged trail is fire-colored")
	player.attack_phase_changed.emit(&"idle")
	player.status_component.clear_charge()
	player.attack_phase_changed.emit(&"active")
	assert(trail._color != fire, "plain trail")
	player.attack_phase_changed.emit(&"idle")
	sfx._process(0.5)
	print(">> TEST 5 PASSED")

	print("\n[TEST 6] burn glow on body restores previous overlay")
	dummy.restore_full()
	var dfx := StatusFX.new()
	dfx.name = "StatusFX_Test"
	dummy.add_child(dfx)
	dfx.enabled = true
	var body: MeshInstance3D = dfx._body_meshes[0]
	var prev := StandardMaterial3D.new()
	body.material_overlay = prev
	dummy.status_component.ignite(4.0, 1.0, 0.5, player)
	dfx._process(0.2)
	assert(dfx.is_burn_glowing() and body.material_overlay == dfx._burn_mat, "burning overlay")
	dummy.status_component.burn_ticked.emit(2.0)
	assert(dfx._burn_flash > 0.9, "tick flash")
	dummy.status_component.extinguish()
	dfx._process(0.2)
	assert(dfx.is_burn_glowing(), "fading")
	dfx._process(0.2)
	assert(not dfx.is_burn_glowing() and body.material_overlay == prev, "previous overlay back")
	body.material_overlay = null
	print(">> TEST 6 PASSED")

	print("\n[TEST 7] charged hit spawns fire sparks at contact")
	var fx: CombatFX = root.find_children("*", "CombatFX", true, false)[0] as CombatFX
	fx.enabled = true
	player.restore_full()
	dummy.restore_full()
	player.status_component.grant_charge(tech)
	var nxt: int = fx._next[CombatFX.Kind.CHARGED_HIT]
	var info: DamageInfo = DamageInfo.make(10.0, Vector3.ZERO, player, &"heavy")
	info.contact_point = Vector3(3, 4, 5)
	info.has_contact_point = true
	dummy.take_hit(info)
	var used: GPUParticles3D = fx._pools[CombatFX.Kind.CHARGED_HIT][nxt]
	assert(used.global_position.is_equal_approx(Vector3(3, 4, 5)), "charged sparks at contact")
	assert(fx._next[CombatFX.Kind.CHARGED_HIT] != nxt, "charged kind used")
	var hit_next: int = fx._next[CombatFX.Kind.HIT]
	player.status_component.clear_charge()
	dummy.take_hit(DamageInfo.make(5.0, Vector3.ZERO, player, &"heavy"))
	assert(fx._next[CombatFX.Kind.CHARGED_HIT] == (nxt + 1) % fx.pool_size, "plain hit: no fire sparks")
	assert(fx._next[CombatFX.Kind.HIT] != hit_next, "plain hit sparks")
	assert(fx._charged_victims.is_empty(), "no stale marks")
	fx.enabled = false
	print(">> TEST 7 PASSED")

	print("\nALL STATUS FX TESTS PASSED 100%!")
	quit()
