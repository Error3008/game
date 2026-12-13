class_name PostureComponent
extends Node
## Шкала слома (этап 5 ROADMAP). Копится от тяжёлых ударов, парирования, Контрудара, пойманного Финта
## и горения; после паузы затухает. Полная шкала — актор «сломлен» (долгое оглушение, окно добивания),
## по окончании шкала обнуляется. Слом защиты от стамины (guard break) — отдельное событие, здесь его нет.

signal posture_changed(current: float, max_posture: float)
## Шкала заполнилась: актор сломлен на broken_duration.
signal posture_broken(source: Node3D)
## «Сломлен» закончился, шкала в 0.
signal posture_recovered

## Максимум шкалы (база ключа `posture.max`).
@export var max_posture: float = 100.0
## Затухание, ед/с. 0 = шкала не спадает (решение владельца 2026-12-14: бои затянуты, слом должен копиться).
@export var decay_rate: float = 0.0
## Пауза после последнего пополнения до затухания, с.
@export var decay_delay: float = 6.0
## Сколько длится «сломлен», с.
@export var broken_duration: float = 2.5

## Вклад спарированного удара в шкалу атакующего.
const PARRIED_BREAK: float = 35.0
## Вклад пойманного Финта (удар по цели в штрафе парирования).
const TRAP_BREAK: float = 40.0
## Вклад одного тика горения (тик 0.5 с → 5 в секунду; решение владельца 2026-12-13).
const BURN_TICK_BREAK: float = 2.5

var actor: CombatCharacter3D = null
var current_posture: float = 0.0
var decay_timer: float = 0.0
var is_broken: bool = false
var broken_timer: float = 0.0


func setup(parent_actor: CombatCharacter3D) -> void:
	actor = parent_actor
	if actor.stat_block != null:
		actor.stat_block.set_base(StatKeys.POSTURE_MAX, max_posture)


func get_max() -> float:
	if is_instance_valid(actor) and actor.stat_block != null:
		return actor.stat(StatKeys.POSTURE_MAX)
	return max_posture


func ratio() -> float:
	var m: float = get_max()
	return current_posture / m if m > 0.0 else 0.0


## Пополняет шкалу. Пока актор сломлен или мёртв, вклад не идёт. Полная шкала — слом.
func add(amount: float, source: Node3D = null) -> void:
	if amount <= 0.0 or is_broken or not is_instance_valid(actor) or not actor.is_alive():
		return
	var m: float = get_max()
	current_posture = minf(m, current_posture + amount)
	decay_timer = decay_delay
	posture_changed.emit(current_posture, m)
	if current_posture >= m:
		_break(source)


func _break(source: Node3D) -> void:
	is_broken = true
	broken_timer = broken_duration
	actor.stagger(broken_duration, source)
	posture_broken.emit(source)


func update(delta: float) -> void:
	if is_broken:
		broken_timer -= delta
		if broken_timer <= 0.0:
			_recover()
		return
	if current_posture <= 0.0:
		return
	if decay_timer > 0.0:
		if delta <= decay_timer:
			decay_timer -= delta
			return
		delta -= decay_timer
		decay_timer = 0.0
	current_posture = maxf(0.0, current_posture - decay_rate * delta)
	posture_changed.emit(current_posture, get_max())


func _recover() -> void:
	is_broken = false
	broken_timer = 0.0
	current_posture = 0.0
	decay_timer = 0.0
	posture_changed.emit(current_posture, get_max())
	posture_recovered.emit()


## Полный сброс (смерть, лаборатория).
func reset() -> void:
	is_broken = false
	broken_timer = 0.0
	current_posture = 0.0
	decay_timer = 0.0
	posture_changed.emit(current_posture, get_max())
