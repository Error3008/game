extends SceneTree
## Тест брода (7.5): python3 scripts/tools/run_headless.py --physics res://scripts/tools/test_wading.gd
## Ровный пол арены и подставная вода (узел группы water_surface с ровной гладью): скорости ходьбы, бега и боевого шага
## по глубинам, запрет рывка без траты стамины и без обрыва удара, те же правила у врага, выход из воды — как на суше.

const Wading := preload("res://scripts/combat/wading.gd")
const DeepWaterEdge := preload("res://scripts/world/deep_water_edge.gd")

class FakeWater extends Node:
	var level: float = NAN
	func water_level_at(pos: Vector3) -> float:
		return level if level > pos.y else NAN

var fails := 0
var steps: Array[Vector3] = []
var water := FakeWater.new()


func _init() -> void:
	_run()


func _check(ok: bool, msg: String) -> void:
	print((">> OK: " if ok else ">> ПРОВАЛ: ") + msg)
	if not ok:
		fails += 1


func _hold(actor: CombatCharacter3D, depth: float) -> void:
	water.level = actor.global_position.y + depth if depth > 0.0 else NAN
	for i in 60:
		await physics_frame


## Установившаяся скорость: 2 с хода (вперёд и назад, чтобы остаться на полу).
func _speed(actor: CombatCharacter3D, mode: int) -> float:
	var out := 0.0
	for leg in 2:
		var dir := Vector3.RIGHT if leg == 0 else Vector3.LEFT
		for i in 120:
			if mode == 2:
				actor.cmd_combat_move(1.0 if leg == 0 else -1.0, 0.0)
			else:
				actor.cmd_move(dir, mode == 1)
			await physics_frame
		out = Vector2(actor.velocity.x, actor.velocity.z).length()
	for i in 60:
		await physics_frame
	return out


## Анимация на ходу: доля брода в дереве по глубине, повтор клипа включён, опорная стопа не скользит (ходьба и боевой шаг).
func _check_steps(actor: CombatCharacter3D, d: float) -> void:
	var sk := actor.find_child("Skeleton3D", true, false) as Skeleton3D
	var feet: Array[int] = [sk.find_bone("Foot.L"), sk.find_bone("Foot.R")]
	var slip: Array[float] = []
	var dir := 1.0
	var prev: Array[Vector3] = [Vector3.ZERO, Vector3.ZERO]
	var from := 0
	for i in 330:
		if i == 150:
			dir = -1.0
		if i == 210:
			from = steps.size()
		actor.cmd_move(Vector3.RIGHT * dir, false)
		await physics_frame
		await process_frame
		var cur: Array[Vector3] = []
		for f in feet:
			cur.append(sk.global_transform * sk.get_bone_global_pose(f).origin)
		# после разворота и разгона: скорость нижней стопы над полом
		if i > 230:
			var low := 0 if cur[0].y < cur[1].y else 1
			slip.append(absf(cur[low].x - prev[low].x) * 60.0)
		prev = cur
	var t: float = actor.animation_tree.get(CombatCharacter3D.WADE_PARAM)
	_check(absf(t - actor.wading.share()) < 0.02, "%.2f м: доля брода в анимации %.2f" % [d, t])
	slip.sort()
	_check(slip[slip.size() / 2] < 0.15, "%.2f м: опорная стопа скользит %.2f м/с" % [d, slip[slip.size() / 2]])
	# 2 с ровного хода: два касания на цикл; темп ног — цикл смеси и множитель скорости клипа
	var cycle := lerpf(Wading.WALK_CYCLE_S, Wading.WADE_CYCLE_S, t) / float(actor.animation_tree.get("parameters/SpeedScale/scale"))
	var want := 2.0 * 2.0 / cycle if d > 0.0 else 0.0
	var n := steps.size() - from
	_check(absf(n - want) <= 1.0, "%.2f м: касаний за 2 с %d (ждали %.1f)" % [d, n, want])
	for i in range(from, steps.size()):
		if absf(steps[i].y - water.level) > 0.01:
			_check(false, "%.2f м: точка всплеска не на глади" % d)
	for i in 60:
		await physics_frame
	from = steps.size()
	for i in 120:
		await physics_frame
	_check(steps.size() == from, "%.2f м: стоит — касаний нет" % d)


## ИИ в воде: рывок не выбирает (блок, парирование, шаг), сорвавшийся рывок заменяет блоком, бегом по пояс не гонится.
func _check_ai(player: CombatCharacter3D, enemy: CombatCharacter3D) -> void:
	seed(11)
	var ai := enemy.get_node("EnemyAIController") as EnemyAIController
	ai.is_dummy = false
	ai.personality = null
	ai.professionalism = 0.75
	ai.dodge_chance = 1.0
	ai.block_chance = 0.0
	ai.tactical_block_chance = 0.0
	ai.can_heal_self = false
	enemy.restore_full()
	enemy.global_position = Vector3(0.0, player.global_position.y, 0.0)
	player.global_position = Vector3(0.0, player.global_position.y, 1.5)
	ai.target = player
	await _hold(enemy, 0.0)
	_check(ai._habit_action() == 1, "суша: привычный уклон остался уклоном")
	await _hold(enemy, 0.9)
	var bad := 0
	var parries := 0
	for i in 200:
		var a := ai._habit_action()
		bad += int(a != 2 and a != 3)
		parries += int(a == 3)
		for t: int in EnemyAIController.Threat.values():
			bad += int(ai._ideal_action(t) in [1, 4, 5])
	_check(bad == 0 and parries > 0 and parries < 200, "0,9 м: вместо уклона блок или парирование (парирований %d из 200)" % parries)
	_check(ai._target_cornered(player), "0,9 м: видит, что цель в воде рывком не уйдёт")
	ai._current_threat = EnemyAIController.Threat.HEAVY
	ai.pending_defense_action = 1
	ai._execute_pending_defense()
	_check(enemy.is_blocking() and not enemy.is_dashing, "0,9 м: сорвавшийся уклон — блок")
	enemy.cmd_block_release()
	for i in 60:
		await physics_frame
	for i in 90:
		enemy.cmd_combat_move(1.0 if i < 45 else -1.0, 0.0, EnemyAIController.DASH_PUNISH_SPEED)
		await physics_frame
	var v := Vector2(enemy.velocity.x, enemy.velocity.z).length()
	_check(v > 0.5 and v < 1.3, "0,9 м: погоня «бегом» — %.2f м/с" % v)

	# Живой бой: игрок бьёт, враг отвечает сам
	var acts := {}
	enemy.action_started.connect(func(id: StringName, _d: Variant) -> void: acts[id] = int(acts.get(id, 0)) + 1)
	ai.process_mode = Node.PROCESS_MODE_INHERIT
	ai.current_state = EnemyAIController.State.COMBAT
	for n in 14:
		player.restore_full()
		enemy.restore_full()
		player.global_position = enemy.global_position + Vector3(0.0, 0.0, 1.5)
		player.cmd_set_target(enemy)
		player.cmd_face_point(enemy.global_position, 1.0)
		ai.attack_cooldown_timer = 60.0
		if n % 2 == 0:
			player.cmd_attack()
		else:
			player.cmd_attack_light()
		for i in 110:
			await physics_frame
	print("действия врага в воде: ", acts)
	_check(not acts.has(&"dash") and int(acts.get(&"block", 0)) >= 7, "живой бой в воде: рывков 0, блоков %d" % int(acts.get(&"block", 0)))
	ai.process_mode = Node.PROCESS_MODE_DISABLED


## Край глубокой воды между врагом и целью: стоит, а не шагает в стену; цель вышла на его сторону — идёт к ней.
func _check_edge(player: CombatCharacter3D, enemy: CombatCharacter3D) -> void:
	var ai := enemy.get_node("EnemyAIController") as EnemyAIController
	var y := enemy.global_position.y
	var at := Vector3(0.0, y, 0.0)
	var h := 3.0
	var a := at + Vector3(-5.0, -1.0, 1.5)
	var b := at + Vector3(5.0, -1.0, 1.5)
	var up := Vector3.UP * (h + 1.0)
	var edge := DeepWaterEdge.make_body(PackedVector3Array([a, b, b + up, a, b + up, a + up]))
	root.add_child(edge)
	enemy.collision_mask |= DeepWaterEdge.LAYER
	for far: float in [8.0, 5.0]:   # погоня и боевая дистанция
		enemy.cmd_block_release()
		enemy.restore_full()
		enemy.global_position = at
		player.global_position = at + Vector3(0.0, 0.0, far)
		player.cmd_clear_target()
		water.level = y + 1.1
		ai.target = player
		ai.current_state = EnemyAIController.State.CHASE
		ai.attack_cooldown_timer = 0.0
		ai.process_mode = Node.PROCESS_MODE_INHERIT
		var pushing := 0
		for i in 720:
			await physics_frame
			if i > 400 and (ai._edge_dir == Vector3.ZERO or enemy.target_combat_movement != Vector2.ZERO):
				pushing += 1
		_check(enemy.global_position.z < at.z + 1.5, "край, цель в %.0f м: за край не прошёл" % far)
		_check(pushing == 0, "край, цель в %.0f м: стоит, в стену не шагает (кадров %d)" % [far, pushing])
		player.global_position = at + Vector3(-7.0, 0.0, 0.0)
		var from := enemy.global_position.distance_to(player.global_position)
		for i in 300:
			await physics_frame
		var to := enemy.global_position.distance_to(player.global_position)
		_check(to < from - 1.5, "край: цель на его стороне — пошёл к ней (%.1f → %.1f м)" % [from, to])
	ai.process_mode = Node.PROCESS_MODE_DISABLED
	edge.queue_free()


func _run() -> void:
	var scene: Node = (load("res://scenes/tests/combat_fixture.tscn") as PackedScene).instantiate()
	root.add_child(scene)
	await process_frame
	var player := scene.get_node("Player") as Player
	var enemy := scene.get_node("ObstacleRooms/Room2_LeftWall/Dummy_LeftWall") as Enemy
	player.get_node("PlayerController").process_mode = Node.PROCESS_MODE_DISABLED
	# чужие ИИ мешали бы замеру (бьют игрока)
	for e: Node in scene.find_children("*", "Enemy", true, false):
		for c: Node in e.get_children():
			if c is EnemyAIController:
				c.process_mode = Node.PROCESS_MODE_DISABLED
	for i in 60:
		await physics_frame
	_check(player.wading.depth_m == 0.0 and player.wading.speed_factor() == 1.0, "воды нет — глубина 0, скорость полная")

	player.wading.stepped.connect(func(p: Vector3, _v: float) -> void: steps.append(p))
	water.add_to_group(Wading.WATER_GROUP)
	root.add_child(water)
	var walk := player.stats.walk_speed * player.stat(StatKeys.MOVE_SPEED)
	var run := player.stats.run_speed * player.stat(StatKeys.MOVE_SPEED)
	var strafe := player.stats.combat_strafe_speed * player.stat(StatKeys.MOVE_SPEED)
	# глубина, доля ходьбы, бег в м/с
	for c: Array in [[0.0, 1.0, run], [0.25, 1.0, run], [0.5, 0.7, walk * 0.7], [0.7, 0.5, walk * 0.5], [1.15, 0.455, walk * 0.455]]:
		var d: float = c[0]
		await _hold(player, d)
		_check(absf(player.wading.depth_m - d) < 0.03, "глубина %.2f м (замер %.2f)" % [d, player.wading.depth_m])
		var w := await _speed(player, 0)
		var r := await _speed(player, 1)
		var s := await _speed(player, 2)
		await _check_steps(player, d)
		_check(absf(w - walk * float(c[1])) < 0.06, "%.2f м: ходьба %.2f м/с" % [d, w])
		_check(absf(r - float(c[2])) < 0.12, "%.2f м: бег %.2f м/с" % [d, r])
		_check(absf(s - strafe * float(c[1])) < 0.08, "%.2f м: боевой шаг %.2f м/с" % [d, s])

	# Рывок: глубже 0,5 м — нет, стамина цела, удар в фазе возврата не обрывается
	await _hold(player, 0.6)
	var st := player.current_stamina
	_check(not player.dash_component.can_dash() and not player.cmd_dash(DashComponent.DashDirection.FORWARD), "0,6 м: рывка нет")
	_check(player.current_stamina == st and not player.is_dashing, "0,6 м: стамина цела")
	player.cmd_attack_light()
	var guard := 0
	while player.is_attacking and not player.attack_component.is_in_recovery() and guard < 300:
		guard += 1
		await physics_frame
	_check(player.is_attacking, "удар дошёл до возврата")
	player.cmd_dash(DashComponent.DashDirection.BACKWARD)
	_check(player.is_attacking and not player.is_dashing, "0,6 м: рывок не оборвал удар")
	while player.is_attacking and guard < 600:
		guard += 1
		await physics_frame
	await _hold(player, 0.4)
	_check(player.cmd_dash(DashComponent.DashDirection.BACKWARD), "0,4 м: рывок есть")
	player.dash_component.end_dash()

	# Враг — те же правила
	await _hold(enemy, 0.9)
	_check(absf(enemy.wading.depth_m - 0.9) < 0.05, "враг: глубина %.2f" % enemy.wading.depth_m)
	_check(not enemy.cmd_dash(DashComponent.DashDirection.BACKWARD), "враг: рывка нет")
	_check(enemy.wading.speed_factor() < 0.5, "враг: замедлен (%.2f)" % enemy.wading.speed_factor())

	# Круги и брызги: стоя — только слабые круги, у врага тоже; на суше — ничего
	var fx := (root.find_children("*", "CombatFX", true, false)[0] as CombatFX).water_fx
	water.level = NAN
	await _hold(player, 0.0)
	var none := fx.rings_spawned
	for i in 120:
		await physics_frame
	_check(fx.rings_spawned == none, "суша: кругов нет")
	water.level = player.global_position.y + 0.5
	var drops := fx.drops_spawned
	for i in 180:
		await physics_frame
	_check(fx.rings_spawned > none and fx.drops_spawned == drops, "стоят в воде: кругов %d, капель 0" % (fx.rings_spawned - none))
	for i in 120:
		enemy.cmd_combat_move(1.0 if i < 60 else -1.0, 0.0)
		await physics_frame
	_check(fx.drops_spawned > drops, "враг шагает: капель %d" % (fx.drops_spawned - drops))

	await _hold(player, 0.0)
	_check(player.wading.depth_m == 0.0 and player.wading.speed_factor() == 1.0, "вышел из воды — как на суше")
	await _check_ai(player, enemy)
	await _check_edge(player, enemy)
	if fails == 0:
		print("ALL WADING TESTS PASSED 100%!")
	else:
		print("SCRIPT ERROR: провалов %d" % fails)
	quit(0 if fails == 0 else 1)
