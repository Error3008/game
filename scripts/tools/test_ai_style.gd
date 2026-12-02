extends SceneTree
## Этап 4.1б: параметры стиля ИИ (не умения). Дистанция, парирование против уклона,
## направление уклона, инициатива (терпеливый ждёт окна у цели).
## Запуск: godot --headless --fixed-fps 60 -s res://scripts/tools/test_ai_style.gd

var player: Player
var enemy: Enemy
var ai: EnemyAIController
var _dash_dirs: Array[int] = []
var _enemy_attacks: int = 0
var _reactions: Array[Dictionary] = []


func _init() -> void:
	_run_tests()


func _wait_physics(frames: int) -> void:
	for i in frames:
		await physics_frame


func _freeze_controller(actor: CombatCharacter3D) -> void:
	for child in actor.get_children():
		if child is PlayerController:
			child.set_process(false)
			child.set_physics_process(false)
			child.set_process_input(false)
			child.set_process_unhandled_input(false)


func _style(key: StringName, mult: float) -> AIPersonality:
	var p := AIPersonality.new()
	var effects: Array[TraitEffect] = [TraitEffect.make(key, mult)]
	p.traits[TraitProfile.make("test", effects)] = 1.0
	return p


## Чистый раунд: враг в COMBAT на дистанции dist, ничего не ждёт; игрок стоит.
func _reset_round(dist: float) -> void:
	for a: CombatCharacter3D in [player, enemy]:
		a.restore_full()
		a.dash_component.dash_cooldown_timer = 0.0
	player.global_position = Vector3.ZERO
	enemy.global_position = Vector3(0.0, 0.0, -dist)
	player.cmd_set_target(enemy)
	player.cmd_face_point(enemy.global_position, 1.0)
	ai.target = player
	ai.current_state = EnemyAIController.State.COMBAT
	ai.attack_cooldown_timer = 60.0
	ai.dodge_cooldown_timer = 0.0
	ai.is_defense_pending = false
	ai.is_dodge_pending = false
	ai.block_hold_timer = 0.0
	ai.combat_action_timer = 0.0
	_enemy_attacks = 0


func _on_enemy_action(action: StringName, data: Variant) -> void:
	if action == &"dash":
		_dash_dirs.append(int(data))
	elif action == &"attack_heavy" or action == &"attack_light":
		_enemy_attacks += 1


func _on_defense_reaction(threat: int, ideal: bool, action: int) -> void:
	_reactions.append({"threat": threat, "ideal": ideal, "action": action})


func _flat_dist() -> float:
	var d := enemy.global_position - player.global_position
	d.y = 0.0
	return d.length()


func _run_tests() -> void:
	print("--- STARTING AI STYLE TESTS ---")
	seed(4102)
	var scene: Node = (load("res://scenes/tests/combat_fixture.tscn") as PackedScene).instantiate()
	root.add_child(scene)
	await process_frame
	await process_frame
	player = scene.get_node("Player") as Player
	enemy = scene.get_node("DynamicEnemy") as Enemy
	ai = enemy.ai_controller
	_freeze_controller(player)
	# Остальных врагов фикстуры убираем, чтобы не мешали.
	for n: Node in get_nodes_in_group(&"enemy"):
		if n != enemy:
			n.queue_free()
	enemy.action_started.connect(_on_enemy_action)
	ai.personality = null
	ai.can_kick = false
	ai.can_heal_self = false
	ai.tactical_block_chance = 0.0
	ai.can_dodge = true
	ai.can_block = true
	await process_frame
	_reset_round(2.6)

	# ---------- TEST 1 ----------
	print("\n[TEST 1] parry_over_dodge: share of parry in 'parry or dodge'")
	var counts := {}
	for v: float in [0.0, 1.0]:
		ai.parry_over_dodge = v
		var parries := 0
		for i in 100:
			if ai._parry_or_dodge() == 3:
				parries += 1
		counts[v] = parries
	assert(counts[0.0] == 0 and counts[1.0] == 100, "base value drives the choice (%s)" % counts)
	ai.parry_over_dodge = 0.5
	ai.personality = _style(AIParams.PARRY_OVER_DODGE, 1.8)
	var p_parries := 0
	for i in 200:
		if ai._parry_or_dodge() == 3:
			p_parries += 1
	ai.personality = null
	var b_parries := 0
	for i in 200:
		if ai._parry_or_dodge() == 3:
			b_parries += 1
	print("   personality x1.8: %d/200 parries, neutral: %d/200" % [p_parries, b_parries])
	assert(p_parries >= 160 and b_parries > 70 and b_parries < 130, "personality shifts parry share")
	print(">> TEST 1 PASSED")

	# ---------- TEST 2 ----------
	print("\n[TEST 2] dodge_back_bias: direction of habit dodges")
	var backs := {}
	for v: float in [1.0, 0.0]:
		ai.dodge_back_bias = v
		_dash_dirs.clear()
		for i in 30:
			_reset_round(2.5)
			ai._execute_random_dodge()
		var n_back := _dash_dirs.count(DashComponent.DashDirection.BACKWARD)
		backs[v] = [n_back, _dash_dirs.size()]
	print("   back/total: bias 1 -> %s, bias 0 -> %s" % [backs[1.0], backs[0.0]])
	assert(backs[1.0][1] == 30 and backs[1.0][0] == 30, "bias 1: always back")
	assert(backs[0.0][1] == 30 and backs[0.0][0] == 0, "bias 0: always sideways")
	var sides: int = _dash_dirs.count(DashComponent.DashDirection.LEFT)
	assert(sides > 5 and sides < 25, "sideways split between left and right (%d left)" % sides)
	ai.dodge_back_bias = 0.6
	print(">> TEST 2 PASSED")

	# ---------- TEST 3 ----------
	print("\n[TEST 3] preferred_distance: keeps its own band")
	var finals := {}
	for mult: float in [1.0, 1.6, 0.6]:
		ai.personality = null if mult == 1.0 else _style(AIParams.PREFERRED_DISTANCE, mult)
		_reset_round(2.6)
		await _wait_physics(150)
		finals[mult] = _flat_dist()
	print("   distance after 2.5 s from 2.6 m: neutral %.2f, far x1.6 %.2f, close x0.6 %.2f" % [finals[1.0], finals[1.6], finals[0.6]])
	assert(finals[1.6] > 3.1, "far style backs off")
	assert(finals[0.6] < 2.0, "close style steps in")
	assert(finals[1.0] > 1.9 and finals[1.0] < 3.3, "neutral stays in the old band")
	ai.personality = null
	print(">> TEST 3 PASSED")

	# ---------- TEST 4 ----------
	print("\n[TEST 4] initiative: patient bot waits for an opening, then strikes it")
	ai.light_attack_chance = 0.0
	# Терпеливый, цель стоит: 1.5 с без атаки.
	ai.initiative = 0.0
	ai.initiative_patience = 3.0
	_reset_round(1.5)
	ai._plan_next_attack()
	ai.attack_cooldown_timer = 0.0
	await _wait_physics(90)
	assert(_enemy_attacks == 0, "patient bot does not start first (%d)" % _enemy_attacks)
	# Окно: цель оглушена — бьёт сразу.
	# (толчок оглушения отбрасывает цель — боту нужно подойти, отсюда запас по кадрам)
	player.stagger(1.0, enemy)
	await _wait_physics(50)
	assert(_enemy_attacks == 1, "patient bot strikes the stunned target (%d)" % _enemy_attacks)
	# Терпение кончилось: ударит и без окна.
	_reset_round(1.5)
	ai._plan_next_attack()
	ai.attack_cooldown_timer = 0.0
	await _wait_physics(240)
	assert(_enemy_attacks >= 1, "patience runs out -> attacks anyway")
	# Инициативный (база): бьёт сразу.
	ai.initiative = 1.0
	_reset_round(1.5)
	ai._plan_next_attack()
	ai.attack_cooldown_timer = 0.0
	await _wait_physics(10)
	assert(_enemy_attacks == 1, "initiative 1: attacks at once")
	print(">> TEST 4 PASSED")

	# ---------- TEST 5 ----------
	print("\n[TEST 5] Same professionalism, different personality: Bully vs Turtle fight differently")
	ai.light_attack_chance = 0.30
	ai.tactical_block_chance = 0.35
	ai.initiative = 1.0
	ai.professionalism = 1.0
	enemy.ai_controller.defense_reaction.connect(_on_defense_reaction)
	var res := {}
	for name: String in ["bully", "turtle"]:
		ai.personality = load("res://resources/ai/personality_%s.tres" % name) as AIPersonality
		# Фаза A: цель стоит 20 с (бессмертна) — дистанция и темп атак.
		_reset_round(2.6)
		ai._start_attack_cooldown()
		var dist_sum := 0.0
		var frames := 1200
		for i in frames:
			await physics_frame
			player.health_component.current_health = player.max_health
			dist_sum += _flat_dist()
		var attacks := _enemy_attacks
		# Фаза B: 40 тяжёлых замахов цели — чем отвечает (парирование/уклон) и куда уклоняется.
		_reactions.clear()
		_dash_dirs.clear()
		for i in 40:
			_reset_round(1.6)
			await physics_frame
			player.cmd_attack()
			await _wait_physics(100)
		var parries := 0
		var dodges := 0
		for r: Dictionary in _reactions:
			if r.threat == EnemyAIController.Threat.HEAVY:
				parries += 1 if r.action == 3 else 0
				dodges += 1 if r.action == 1 else 0
		var n_backs := _dash_dirs.count(DashComponent.DashDirection.BACKWARD)
		res[name] = {"dist": dist_sum / frames, "attacks": attacks, "parry": float(parries) / maxi(parries + dodges, 1),
			"back": float(n_backs) / maxi(_dash_dirs.size(), 1), "dashes": _dash_dirs.size()}
		print("   %s: mean dist %.2f m, attacks in 20 s %d, parry share %.2f (%d/%d), back dashes %.2f of %d" % [
			name, res[name].dist, attacks, res[name].parry, parries, parries + dodges, res[name].back, _dash_dirs.size()])
	ai.personality = null
	var b: Dictionary = res["bully"]
	var t: Dictionary = res["turtle"]
	assert(b.dist + 0.5 < t.dist, "Bully fights closer than Turtle")
	assert(b.attacks > t.attacks, "Bully attacks more often")
	assert(b.parry > t.parry + 0.2, "Bully answers heavy with parry much more often")
	assert(t.dashes >= 5 and t.back > b.back, "Turtle dodges backwards more often")
	print(">> TEST 5 PASSED")

	print("\nALL AI STYLE TESTS PASSED 100%!")
	quit()
