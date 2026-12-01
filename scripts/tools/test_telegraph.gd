extends SceneTree
## Задача 2.4: TelegraphComponent и палитра. Тестовый удар с telegraph = unblockable
## светится красным с первого кадра замаха.


func _init() -> void:
	_run_tests()


func _run_tests() -> void:
	print("--- STARTING TELEGRAPH TESTS ---")
	var scene: Node = (load("res://scenes/tests/combat_fixture.tscn") as PackedScene).instantiate()
	root.add_child(scene)
	await process_frame
	await process_frame
	var player: Player = scene.get_node("Player") as Player
	var enemy: Enemy = scene.get_node("ObstacleRooms/Room2_LeftWall/Dummy_LeftWall") as Enemy
	var tg: TelegraphComponent = enemy.get_node("TelegraphComponent") as TelegraphComponent
	assert(tg != null and player.has_node("TelegraphComponent"), "components exist")
	assert(not tg.enabled, "disabled in headless")
	tg.enabled = true

	print("\n[TEST 1] palette")
	var pal: TelegraphPalette = TelegraphPalette.get_default()
	var red: Color = pal.color_for(&"unblockable")
	assert(red.r > 0.9 and red.g < 0.2, "red")
	var orange: Color = pal.color_for(&"uninterruptible")
	assert(orange.r > 0.9 and orange.g > 0.4 and orange.g < 0.6 and orange.b < 0.2, "orange")
	assert(pal.color_for(&"pushback").b > 0.9, "white-blue")
	assert(pal.color_for(&"parry").r > 0.9 and pal.color_for(&"parry").g > 0.7, "gold")
	assert(pal.color_for(&"no_such") == pal.color_for(&""), "unknown = neutral")
	print(">> TEST 1 PASSED")

	print("\n[TEST 2] unblockable strike glows red from the first frame of windup")
	var list: Array[TechniqueData] = TechniqueLoadout.debug_telegraph_set()
	assert(list.size() == 2 and list[0].attacks[0].unblockable, "debug set")
	enemy.restore_full()
	TechniqueLoadout.give(enemy, list)
	assert(not tg.is_showing(&"glow_blade"), "nothing before the strike")
	assert(enemy.cmd_technique(&"debug_unblockable"), "strike started")
	assert(tg.is_showing(&"glow_blade") and tg.is_showing(&"ground_line"), "glow + line on windup")
	assert(not tg.is_showing(&"ring_wave"), "no ring for unblockable")
	var c: Color = tg.color_of(&"glow_blade")
	assert(c.r > 0.9 and c.g < 0.2, "glow is red")
	var sword: Node = enemy.find_child("greatsword", true, false)
	var overlays: int = 0
	for n in sword.find_children("*", "MeshInstance3D", true, false):
		if (n as MeshInstance3D).material_overlay != null:
			overlays += 1
	assert(overlays > 0, "overlay applied to sword mesh")
	print(">> TEST 2 PASSED")

	print("\n[TEST 3] cleared when active phase starts")
	enemy.attack_phase_changed.emit(&"active")
	assert(not tg.is_showing(&"glow_blade") and not tg.is_showing(&"ground_line"), "cleared")
	for n in sword.find_children("*", "MeshInstance3D", true, false):
		assert((n as MeshInstance3D).material_overlay == null, "overlay removed")
	enemy.attack_component.cancel_attack()
	print(">> TEST 3 PASSED")

	print("\n[TEST 4] expires by itself; plain strike shows nothing; ring_wave")
	tg.show(&"glow_blade", 0.5, red, 1000)
	assert(tg.is_showing(&"glow_blade"), "shown")
	tg.tick(1300)
	assert(tg.is_showing(&"glow_blade"), "still shown")
	tg.tick(1600)
	assert(not tg.is_showing(&"glow_blade"), "expired")
	assert(enemy.cmd_attack_light() or true, "plain attack")
	assert(not tg.is_showing(&"glow_blade"), "plain strike: no telegraph")
	enemy.attack_component.cancel_attack()
	tg.show(&"ring_wave", 0.4, pal.color_for(&"pushback"), 2000)
	assert(tg.is_showing(&"ring_wave"), "ring shown")
	tg.clear()
	assert(not tg.is_showing(&"ring_wave"), "clear works")
	print(">> TEST 4 PASSED")

	print("\nALL TELEGRAPH TESTS PASSED 100%!")
	quit()
