class_name DuelCell
extends Node3D
## Площадка тренировочной сцены (test_player.tscn) с одним ботом.
## Бот — обычный узел Enemy в сцене (потомок площадки): его настраивают в инспекторе
## (professionalism, personality, stats, шансы, is_dummy...). При старте площадка запоминает
## его настройки как образец; respawn() (вызывает портал) удаляет прошлого бота, живого или труп,
## и создаёт свежего с теми же настройками на том же месте.

## Бот площадки (потомок в сцене). Пусто — первый найденный потомок Enemy.
@export var enemy: Enemy = null
## Тренажёр приёмов: бот (поставь ему is_dummy) в цикле исполняет выбранный приём.
@export var technique_drill: bool = false
## При входе через портал выдать игроку все приёмы (слоты 1–4 и контекстные).
@export var arm_player_techniques: bool = true
## Записывать бой в logs/fights/*.log (FightRecorder): от входа в портал до смерти или ухода с площадки.
@export var record_fights: bool = false

var recorder: FightRecorder = null

var drill: TechniqueDrill = null
## Образец бота: сцена, свойства из инспектора, место.
var _enemy_scene_path: String = ""
var _enemy_props: Dictionary = {}
var _enemy_transform: Transform3D = Transform3D.IDENTITY
var _enemy_name: StringName = &"Enemy"


func _ready() -> void:
	if enemy == null:
		for child in get_children():
			if child is Enemy:
				enemy = child as Enemy
				break
	if enemy == null:
		push_error("DuelCell %s: нет бота (потомка Enemy)" % name)
		return
	_remember(enemy)
	_start_drill()


## Снимок настроек бота: все сохраняемые свойства его скрипта (то, что видно в инспекторе).
func _remember(e: Enemy) -> void:
	_enemy_scene_path = e.scene_file_path
	_enemy_transform = e.transform
	_enemy_name = e.name
	_enemy_props.clear()
	for prop: Dictionary in e.get_property_list():
		var usage: int = prop["usage"]
		if usage & PROPERTY_USAGE_SCRIPT_VARIABLE and usage & PROPERTY_USAGE_STORAGE:
			_enemy_props[prop["name"]] = e.get(prop["name"])


func respawn() -> void:
	if _enemy_scene_path == "":
		return
	if is_instance_valid(recorder):
		recorder.stop("бот пересоздан (портал)")
	if is_instance_valid(enemy):
		remove_child(enemy)
		enemy.queue_free()
	if is_instance_valid(drill):
		drill.queue_free()
		drill = null
	var fresh := (load(_enemy_scene_path) as PackedScene).instantiate() as Enemy
	for key: String in _enemy_props:
		fresh.set(key, _enemy_props[key])
	fresh.name = _enemy_name
	fresh.transform = _enemy_transform
	add_child(fresh)
	enemy = fresh
	_start_drill()


func _start_drill() -> void:
	if not technique_drill or not is_instance_valid(enemy):
		return
	drill = TechniqueDrill.new()
	drill.name = "TechniqueDrill"
	add_child(drill)
	drill.setup(enemy, TechniqueLoadout.load_all())


## Вызывается порталом при входе игрока.
func arm_player(player: CombatCharacter3D) -> void:
	if record_fights and is_instance_valid(enemy):
		if not is_instance_valid(recorder):
			recorder = FightRecorder.new()
			recorder.name = "FightRecorder"
			add_child(recorder)
		# Запись после того, как игрок получит приёмы и бот войдёт в дерево (его _ready уже выдал школу).
		_start_recording.call_deferred(player)
	if not arm_player_techniques:
		return
	var list: Array[TechniqueData] = drill.techniques if is_instance_valid(drill) else TechniqueLoadout.load_all()
	TechniqueLoadout.give(player, list)


func _start_recording(player: CombatCharacter3D) -> void:
	if is_instance_valid(recorder) and is_instance_valid(player) and is_instance_valid(enemy):
		recorder.start(player, enemy, "ТЫ", "ВРАГ", String(name))
