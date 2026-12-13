class_name PlayerController
extends Node

@export_group("Target Lock")
@export var auto_lock_distance: float = 9.0
@export var max_lock_distance: float = 16.0
@export var break_lock_on_sprint: bool = true

var actor: CombatCharacter3D = null
var spring_arm_pivot: Node3D = null
var is_lock_enabled: bool = false

@export_group("Attack Input")
## ЛКМ/F: тап короче порога = лёгкая атака, удержание дольше порога = тяжёлая.
@export var heavy_hold_threshold: float = 0.22

## Окно буфера ввода: нажатие чуть раньше, чем действие стало возможным, не теряется.
@export var input_buffer_window: float = 0.2

var _buffer: InputBuffer = InputBuffer.new()
var _attack_held: bool = false
var _attack_hold_time: float = 0.0


func _ready() -> void:
	actor = get_parent() as CombatCharacter3D
	if not is_instance_valid(actor):
		push_error("[PlayerController] Parent node must be a CombatCharacter3D!")
		return

	_buffer.window = input_buffer_window
	spring_arm_pivot = actor.get_node_or_null("SpringArmPivot") as Node3D
	actor.character_died.connect(_on_actor_died)


func _on_actor_died(_attacker: Node3D) -> void:
	is_lock_enabled = false
	_clear_target()


func _unhandled_input(event: InputEvent) -> void:
	if not is_instance_valid(actor) or not actor.is_alive():
		return

	if event.is_action_pressed("lock_target"):
		is_lock_enabled = not is_lock_enabled
		if is_lock_enabled:
			_find_best_target()
		else:
			_clear_target()

	# Attack input (strictly in combat mode with target)
	if event.is_action_pressed("attack"):
		if not is_instance_valid(actor.current_target):
			return
		# Идёт Финт: атака = тот же замах ускоренным ударом.
		if actor.technique_component.feint_input(FeintHandler.CHOICE_ATTACK):
			return
		if actor.is_blocking():
			# После удачного парирования та же кнопка = Контрудар (если экипирован и окно открыто).
			if not actor.technique_component.request_followup():
				actor.cmd_parry()
		else:
			_attack_held = true
			_attack_hold_time = 0.0

	if event.is_action_released("attack") and _attack_held:
		# Тап: отпустили до порога удержания -> лёгкая атака
		_attack_held = false
		_try_attack(true)

	for i in TechniqueComponent.SLOT_COUNT:
		if event.is_action_pressed("technique_%d" % (i + 1)):
			if not actor.technique_component.use_slot(i):
				_buffer.push(StringName("technique_%d" % (i + 1)), _now())

	if event.is_action_pressed("heal"):
		actor.cmd_heal()

	# Block input (strictly in combat mode with target)
	if event.is_action_pressed("block"):
		if is_instance_valid(actor.current_target):
			# Идёт Финт: блок = вернуться в защиту после отмены.
			if actor.technique_component.feint_input(FeintHandler.CHOICE_BLOCK):
				return
			actor.cmd_block_start()

	if event.is_action_released("block"):
		actor.cmd_block_release()

	# Dash input (strictly in combat mode with target, and NOT while holding block)
	if event.is_action_pressed("dash"):
		if is_instance_valid(actor.current_target):
			if actor.is_blocking() or Input.is_action_pressed("block"):
				return
			_trigger_directional_dash()

	# Kick input (strictly in combat mode with target, and NOT while holding block)
	if event.is_action_pressed("kick"):
		if not is_instance_valid(actor.current_target):
			return
		if actor.is_blocking():
			# Пинок в блоке = Отбив (если экипирован), иначе ничего.
			_try_contextual(TechniqueData.TRIGGER_BLOCK_KICK)
			return
		if Input.is_action_pressed("block"):
			return
		if not actor.is_attacking and not actor.is_dashing and not actor.is_kicking:
			actor.cmd_kick()


func _physics_process(_delta: float) -> void:
	if not is_instance_valid(actor) or not actor.is_alive():
		return

	_update_target_lock()

	_consume_buffered()

	# Удержание атаки дольше порога -> тяжёлая
	if _attack_held:
		_attack_hold_time += _delta
		if _attack_hold_time >= heavy_hold_threshold:
			_attack_held = false
			_try_attack(false)

	# Continuous block hold sync
	if Input.is_action_pressed("block") and is_instance_valid(actor.current_target):
		if not actor.is_blocking() and not actor.is_attacking and not actor.is_dashing and not actor.is_kicking and not actor.is_healing:
			actor.cmd_block_start()
	elif not Input.is_action_pressed("block"):
		if actor.is_blocking() and actor.defense_component and actor.defense_component.is_passive_blocking():
			actor.cmd_block_release()

	# Process locomotion input
	if actor.is_blocking() or actor.is_attacking or actor.is_dashing or actor.is_kicking or actor.is_healing or actor.is_staggered:
		return

	var input_dir := Input.get_vector("a", "d", "w", "s")

	if is_instance_valid(actor.current_target):
		var forward_step := -input_dir.y
		var lateral_step := input_dir.x
		actor.cmd_combat_move(lateral_step, forward_step)
	else:
		var cam_basis := spring_arm_pivot.global_transform.basis if is_instance_valid(spring_arm_pivot) else actor.global_transform.basis
		var cam_dir := (cam_basis * Vector3(input_dir.x, 0.0, input_dir.y)).normalized()
		var world_dir := Vector3(cam_dir.x, 0.0, cam_dir.z).normalized()
		var is_running := Input.is_action_pressed("shift")
		actor.cmd_move(world_dir, is_running)


func _try_attack(light: bool) -> void:
	if not is_instance_valid(actor.current_target):
		return
	if actor.is_attacking or actor.is_dashing or actor.technique_component.current() != null:
		if light:
			_buffer.push(&"attack_light", _now())
		return
	# Сломленная цель спереди вблизи: любая атака = добивание (раньше контекстных приёмов).
	if actor.cmd_finisher():
		return
	if light:
		_light_attack()
	elif not _try_contextual(TechniqueData.TRIGGER_HEAVY_HOLD):
		actor.cmd_attack()


## Лёгкая: приём-цепочка (Серия), если экипирован, иначе обычная лёгкая.
func _light_attack() -> bool:
	return _try_contextual(TechniqueData.TRIGGER_LIGHT_CHAIN) or actor.cmd_attack_light()


func _now() -> float:
	return Time.get_ticks_msec() / 1000.0


## Контекстный вызов: если экипирован приём с этим триггером и он стартовал — true,
## иначе вызывающий выполняет обычное действие.
func _try_contextual(trigger: StringName) -> bool:
	var data: TechniqueData = actor.technique_component.find_by_trigger(trigger)
	return data != null and actor.cmd_technique(data.id)


## Повтор отложенных нажатий, когда актор освободился.
func _consume_buffered() -> void:
	if actor.is_staggered or actor.is_attacking or actor.is_dashing or actor.is_kicking or actor.is_healing:
		return
	if actor.technique_component.current() != null:
		return
	var now := _now()
	if is_instance_valid(actor.current_target) and not actor.is_blocking() and _buffer.consume(&"attack_light", now):
		_light_attack()
		return
	for i in TechniqueComponent.SLOT_COUNT:
		var key := StringName("technique_%d" % (i + 1))
		if _buffer.has(key, now) and actor.technique_component.use_slot(i):
			_buffer.consume(key, now)
			return


func _trigger_directional_dash() -> void:
	var input_dir := Input.get_vector("a", "d", "w", "s")
	var forward_step := -input_dir.y
	var lateral_step := input_dir.x

	var chosen_dir: DashComponent.DashDirection = DashComponent.DashDirection.BACKWARD

	if input_dir.length_squared() < 0.05:
		chosen_dir = DashComponent.DashDirection.BACKWARD
	else:
		if absf(forward_step) >= absf(lateral_step):
			chosen_dir = DashComponent.DashDirection.FORWARD if forward_step > 0.0 else DashComponent.DashDirection.BACKWARD
		else:
			chosen_dir = DashComponent.DashDirection.RIGHT if lateral_step > 0.0 else DashComponent.DashDirection.LEFT

	actor.cmd_dash(chosen_dir)


# --- Target Lock System ---

func _update_target_lock() -> void:
	if break_lock_on_sprint and Input.is_action_pressed("shift"):
		if is_lock_enabled or is_instance_valid(actor.current_target):
			is_lock_enabled = false
			_clear_target()
		return

	if not is_lock_enabled:
		if is_instance_valid(actor.current_target):
			_clear_target()
		return

	if is_instance_valid(actor.current_target):
		# Verify target is still valid and alive
		var target := actor.current_target
		if not target.is_inside_tree() or (target.has_method("is_alive") and not target.is_alive()):
			_clear_target()
			return

		var dist := actor.global_position.distance_to(target.global_position)
		if dist > max_lock_distance:
			is_lock_enabled = false
			_clear_target()
	else:
		_check_auto_lock()


func _check_auto_lock() -> void:
	if not is_inside_tree():
		return
	var enemies := get_tree().get_nodes_in_group("enemy")
	var closest_enemy: Node3D = null
	var closest_dist := auto_lock_distance

	for enemy in enemies:
		if enemy is Node3D and is_instance_valid(enemy) and enemy != actor and enemy.is_inside_tree():
			if enemy.has_method("is_alive") and not enemy.is_alive():
				continue
			var dist := actor.global_position.distance_to(enemy.global_position)
			if dist < closest_dist:
				closest_dist = dist
				closest_enemy = enemy

	if closest_enemy != null:
		_set_target(closest_enemy)


func _find_best_target() -> void:
	if not is_inside_tree():
		return
	var enemies := get_tree().get_nodes_in_group("enemy")
	var best_enemy: Node3D = null
	var min_dist := max_lock_distance

	for enemy in enemies:
		if enemy is Node3D and is_instance_valid(enemy) and enemy != actor and enemy.is_inside_tree():
			if enemy.has_method("is_alive") and not enemy.is_alive():
				continue
			var dist := actor.global_position.distance_to(enemy.global_position)
			if dist < min_dist:
				min_dist = dist
				best_enemy = enemy

	if best_enemy != null:
		_set_target(best_enemy)


func _set_target(target: Node3D) -> void:
	actor.cmd_set_target(target)
	if is_instance_valid(spring_arm_pivot) and "lock_target" in spring_arm_pivot:
		spring_arm_pivot.lock_target = target


## Публично снимает лок и цель (телепорт, смена арены): чистит и актора, и камеру.
func release_lock() -> void:
	is_lock_enabled = false
	_clear_target()


func _clear_target() -> void:
	actor.cmd_clear_target()
	if is_instance_valid(spring_arm_pivot) and "lock_target" in spring_arm_pivot:
		spring_arm_pivot.lock_target = null
