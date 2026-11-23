class_name Player
extends CombatCharacter3D

@onready var controller: PlayerController = get_node_or_null("PlayerController")
@onready var spring_arm_pivot: Node3D = get_node_or_null("SpringArmPivot")

# Lock-on state forwarding for camera_spring_arm and external queries
var is_lock_enabled: bool:
	get:
		return controller.is_lock_enabled if is_instance_valid(controller) else false
	set(val):
		if is_instance_valid(controller):
			controller.is_lock_enabled = val


func _ready() -> void:
	hitbox_target_mask = LAYER_ENEMY_SIDE

	if stats == null:
		stats = preload("res://resources/stats/player_stats.tres")

	# Ensure components exist
	if not has_node("DefenseComponent"):
		var def := DefenseComponent.new()
		def.name = "DefenseComponent"
		add_child(def)
	if not has_node("MeleeAttackComponent"):
		var atk := MeleeAttackComponent.new()
		atk.name = "MeleeAttackComponent"
		atk.weapon_data = preload("res://resources/weapons/greatsword.tres")
		atk.light_weapon_data = preload("res://resources/weapons/greatsword_light.tres")
		add_child(atk)
	if not has_node("DashComponent"):
		var dsh := DashComponent.new()
		dsh.name = "DashComponent"
		add_child(dsh)
	if not has_node("StaminaComponent"):
		var stam: StaminaComponent = StaminaComponent.new()
		stam.name = "StaminaComponent"
		add_child(stam)
	if not has_node("KickComponent"):
		var kick := KickComponent.new()
		kick.name = "KickComponent"
		add_child(kick)
	if not has_node("PlayerController"):
		var ctrl := PlayerController.new()
		ctrl.name = "PlayerController"
		add_child(ctrl)
	if not has_node("CombatHUD"):
		var hud: CombatHUD = CombatHUD.new()
		hud.name = "CombatHUD"
		add_child(hud)
	if not has_node("GameOverScreen"):
		var game_over: GameOverScreen = GameOverScreen.new()
		game_over.name = "GameOverScreen"
		add_child(game_over)

	if get_tree().get_nodes_in_group(CombatFeedback.GROUP).is_empty():
		var feedback := CombatFeedback.new()
		feedback.name = "CombatFeedback"
		add_child(feedback)

	if get_tree().get_nodes_in_group(CombatFX.GROUP).is_empty():
		var fx := CombatFX.new()
		fx.name = "CombatFX"
		add_child(fx)

	if get_tree().get_nodes_in_group(CameraShake.GROUP).is_empty():
		var shake := CameraShake.new()
		shake.name = "CameraShake"
		add_child(shake)

	if get_tree().get_nodes_in_group(CombatAudio.GROUP).is_empty():
		var audio := CombatAudio.new()
		audio.name = "CombatAudio"
		add_child(audio)

	if not has_node("SwordTrail"):
		var trail := SwordTrail.new()
		trail.name = "SwordTrail"
		add_child(trail)

	if not has_node("TelegraphComponent"):
		var telegraph := TelegraphComponent.new()
		telegraph.name = "TelegraphComponent"
		add_child(telegraph)

	super._ready()
