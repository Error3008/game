extends SceneTree
## Задача 2.5: CameraShake — тряска камеры по травме, без вмешательства в логику камеры.


func _init() -> void:
	_run_tests()


func _run_tests() -> void:
	print("--- STARTING CAMERA SHAKE TESTS ---")
	var scene: Node = (load("res://scenes/tests/combat_fixture.tscn") as PackedScene).instantiate()
	root.add_child(scene)
	await process_frame
	await process_frame
	var player: Player = scene.get_node("Player") as Player
	var dummy: Enemy = scene.get_node("ObstacleRooms/Room2_LeftWall/Dummy_LeftWall") as Enemy
	var shake: CameraShake = player.get_node("CameraShake") as CameraShake
	assert(shake != null, "player creates shake")
	assert(not shake.enabled, "disabled in headless")
	var cam: Camera3D = player.spring_arm_pivot.get_node("Camera3D") as Camera3D
	shake.enabled = true
	shake._camera = cam
	# время в тесте своё: иначе первый tick(1000) отсчитался бы от настоящих часов движка, и при быстром
	# запуске (раньше ~375 мс) вся травма успевала затухнуть
	shake.set_process(false)
	shake._last_msec = -1

	print("\n[TEST 1] trauma clamps, shakes, decays, camera resets")
	shake.add_trauma(0.8)
	shake.add_trauma(0.8)
	assert(shake.trauma() == 1.0, "clamped to 1")
	shake.tick(1000)
	shake.tick(1016)
	assert(absf(cam.h_offset) > 0.0 or absf(cam.v_offset) > 0.0, "camera offset")
	assert(absf(cam.h_offset) <= shake.max_offset and absf(cam.v_offset) <= shake.max_offset, "offset bounded")
	shake.tick(1016 + 2000)
	assert(shake.trauma() == 0.0, "decayed")
	assert(cam.h_offset == 0.0 and cam.v_offset == 0.0 and cam.rotation.z == 0.0, "camera restored")
	print(">> TEST 1 PASSED")

	print("\n[TEST 2] trauma by event")
	var info := DamageInfo.new()
	info.attacker = dummy
	assert(shake.trauma_for(info, {"final_damage": 10.0}, player) == shake.hit_taken, "hit taken")
	assert(shake.trauma_for(info, {"final_damage": 10.0}, dummy) == shake.hit_dealt, "hit dealt")
	assert(shake.trauma_for(info, {"was_blocked": true}, player) == shake.blocked, "blocked")
	assert(shake.trauma_for(info, {"was_parried": true}, player) == shake.parry, "parry")
	assert(shake.trauma_for(info, {"was_guard_broken": true}, player) == shake.guard_break, "guard break")
	assert(shake.trauma_for(info, {"final_damage": 0.0}, player) == 0.0, "no damage = no shake")
	print(">> TEST 2 PASSED")

	print("\n[TEST 3] hit signal feeds trauma, player_only filter")
	player.hit_received.emit(info, {"final_damage": 10.0})
	assert(shake.trauma() == shake.hit_taken, "player hit shakes")
	shake.tick(9000)
	shake.tick(20000)
	assert(shake.trauma() == 0.0, "cleared")
	var bystander := DamageInfo.new()
	bystander.attacker = dummy
	dummy.hit_received.emit(bystander, {"final_damage": 5.0})
	assert(shake.trauma() == 0.0, "dummy hit by non-player: ignored")
	print(">> TEST 3 PASSED")

	print("\nALL CAMERA SHAKE TESTS PASSED 100%!")
	quit()
