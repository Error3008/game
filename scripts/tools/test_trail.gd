extends SceneTree
## Задача 2.3: SwordTrail — след меча по активной фазе удара.


func _init() -> void:
	_run_tests()


func _run_tests() -> void:
	print("--- STARTING TRAIL TESTS ---")
	var scene: Node = (load("res://scenes/tests/combat_fixture.tscn") as PackedScene).instantiate()
	root.add_child(scene)
	await process_frame
	await process_frame
	var player: Player = scene.get_node("Player") as Player
	var trail: SwordTrail = player.get_node("SwordTrail") as SwordTrail
	assert(trail != null, "player has trail")
	assert(not trail.enabled, "disabled in headless")
	var enemy: Enemy = scene.get_node("ObstacleRooms/Room2_LeftWall/Dummy_LeftWall") as Enemy
	assert(enemy.has_node("SwordTrail"), "enemy has trail")
	trail.enabled = true
	var hb: Hitbox = player.attack_component.weapon_hitbox
	assert(is_instance_valid(hb), "weapon hitbox exists")

	print("\n[TEST 1] colors by telegraph")
	assert(trail.color_for(&"") != trail.color_for(&"unblockable"), "different colors")
	assert(trail.color_for(&"unblockable").r > 0.9 and trail.color_for(&"unblockable").g < 0.2, "red")
	assert(trail.color_for(&"no_such") == trail.color_for(&""), "unknown = pale")
	print(">> TEST 1 PASSED")

	print("\n[TEST 2] records only during active phase")
	trail.tick(1000)
	assert(trail.point_count() == 0 and not trail.is_recording(), "idle: nothing")
	player.attack_phase_changed.emit(&"windup")
	trail.tick(1010)
	assert(trail.point_count() == 0, "windup: nothing")
	player.attack_phase_changed.emit(&"active")
	assert(trail.is_recording(), "recording")
	for i in range(5):
		hb.position += Vector3(0.1, 0.0, 0.0)
		trail.tick(1100 + i * 16)
	assert(trail.point_count() == 5, "5 points: %d" % trail.point_count())
	var mesh: ImmediateMesh = (trail.get_node("TrailMesh") as MeshInstance3D).mesh as ImmediateMesh
	assert(mesh.get_surface_count() == 1, "mesh built")
	print(">> TEST 2 PASSED")

	print("\n[TEST 3] fades after the active phase, no flicker")
	player.attack_phase_changed.emit(&"recovery")
	assert(not trail.is_recording(), "stopped")
	trail.tick(1200)
	assert(trail.point_count() == 5, "still fading")
	trail.tick(1200 + 1000)  # реальное время ушло вперёд (в т.ч. при замедлении)
	assert(trail.point_count() == 0, "gone")
	assert(mesh.get_surface_count() == 0, "mesh cleared")
	print(">> TEST 3 PASSED")

	print("\n[TEST 4] new swing starts with clean ribbon, point cap")
	player.attack_phase_changed.emit(&"active")
	for i in range(100):
		trail.tick(5000 + i)
	assert(trail.point_count() <= trail.max_points, "capped: %d" % trail.point_count())
	player.attack_phase_changed.emit(&"idle")
	player.attack_phase_changed.emit(&"active")
	assert(trail.point_count() == 0, "cleared on new swing")
	print(">> TEST 4 PASSED")

	print("\nALL TRAIL TESTS PASSED 100%!")
	quit()
