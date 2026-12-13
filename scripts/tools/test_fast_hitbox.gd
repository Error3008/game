extends SceneTree
## Минимальное окно хитбокса (ROADMAP 4.6, шаг 8): ускоренный удар не проскакивает цель.
## Живая физика: удар Финта ловкача (скорость удара ×1.22, удар ×2 → активное окно ≈0.07 с)
## раньше мазал по стоящей цели с 1.4 м и дальше. Теперь хитбокс открыт не меньше min_hitbox_time.
## Запуск: godot --headless --fixed-fps 60 -s res://scripts/tools/test_fast_hitbox.gd

const DT: float = 1.0 / 60.0

var player: Player
var dummy: Enemy


func _init() -> void:
	_go.call_deferred()


func _wait(sec: float) -> void:
	for i in int(sec * 60.0):
		await physics_frame


func _place(d: float) -> void:
	player.restore_full()
	dummy.restore_full()
	player.technique_component.reset()
	player.focus_component.configure(100.0)
	player.global_position = Vector3(0, 0.05, 0)
	dummy.global_position = Vector3(0, 0.05, -d)
	player.velocity = Vector3.ZERO
	dummy.velocity = Vector3.ZERO
	player.cmd_set_target(dummy)
	for k in 30:
		player.cmd_face_point(dummy.global_position, DT, 10.0)


func _go() -> void:
	var scene: Node = (load("res://scenes/tests/combat_fixture.tscn") as PackedScene).instantiate()
	root.add_child(scene)
	await process_frame
	await process_frame
	player = scene.get_node("Player") as Player
	dummy = scene.get_node("ObstacleRooms/Room2_LeftWall/Dummy_LeftWall") as Enemy
	for c in player.get_children():
		if c is PlayerController:
			c.set_process(false)
			c.set_physics_process(false)
			c.set_process_input(false)
			c.set_process_unhandled_input(false)
	for n in ["DynamicEnemy", "Enemy_Bully", "Enemy_Turtle"]:
		var e: Node = scene.get_node_or_null(n)
		if e != null:
			e.queue_free()
	TechniqueLoadout.give(player, TechniqueLoadout.load_all())
	player.stat_block.add_modifier(StatModifier.make(StatKeys.ATTACK_SPEED, StatModifier.Op.MULT, 1.22), &"test")
	await _wait(0.5)
	var atk: MeleeAttackComponent = player.attack_component

	print("\n>> TEST 1: удар Финта ловкача попадает с 1.4 / 1.8 / 2.2 м")
	for d: float in [1.4, 1.8, 2.2]:
		_place(d)
		await _wait(0.3)
		var hp: float = dummy.current_health
		assert(player.cmd_technique(&"feint"), "feint started")
		player.technique_component.feint_input(&"attack")
		await _wait(2.0)
		var dmg: float = hp - dummy.current_health
		print("   d=%.1f урон %.1f" % [d, dmg])
		assert(dmg > 0.0, "feint strike hits from %.1f m" % d)
	print(">> TEST 1 PASSED")

	print("\n>> TEST 2: хитбокс открыт не меньше min_hitbox_time, откат не раньше")
	_place(3.5) # мимо: смотрим только на окно
	await _wait(0.3)
	assert(player.cmd_technique(&"feint"), "feint started")
	player.technique_component.feint_input(&"attack")
	var open_t: float = 0.0
	var recovery_while_open: bool = false
	for i in 180:
		await physics_frame
		if atk.weapon_hitbox.is_active:
			open_t += DT
			if atk.is_in_recovery():
				recovery_while_open = true
		elif open_t > 0.0:
			break
	print("   окно %.3f с (минимум %.2f)" % [open_t, atk.min_hitbox_time])
	assert(open_t >= atk.min_hitbox_time - 0.001, "hitbox held for min time")
	assert(open_t <= atk.min_hitbox_time + 3.0 * DT, "hitbox not held much longer")
	assert(not recovery_while_open, "no dodge-cancel window while hitbox open")
	print(">> TEST 2 PASSED")

	print("\n>> TEST 3: обычная тяжёлая — окно оружия длиннее минимума, не меняется")
	player.stat_block.remove_source(&"test")
	_place(3.5)
	await _wait(0.3)
	assert(player.cmd_attack(), "heavy started")
	open_t = 0.0
	for i in 180:
		await physics_frame
		if atk.weapon_hitbox.is_active:
			open_t += DT
		elif open_t > 0.0:
			break
	var w: WeaponData = player.attack_component.heavy_weapon_data
	var expect: float = w.active_end_time - w.windup_time
	print("   окно %.3f с (окно оружия %.3f)" % [open_t, expect])
	assert(absf(open_t - expect) <= 2.0 * DT, "heavy window unchanged")
	print(">> TEST 3 PASSED")

	print("\n--- ALL FAST HITBOX TESTS PASSED ---")
	quit()
