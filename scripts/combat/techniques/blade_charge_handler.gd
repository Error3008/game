class_name BladeChargeHandler
extends TechniqueHandler
## Заряд клинка (BUFF): подготовка по клипу, в effect_time актор получает заряд (StatusComponent).
## Пока идёт подготовка, актор уязвим; hit-react/stagger отменяют приём до выдачи заряда.

var _granted: bool = false


func begin(a: CombatCharacter3D, d: TechniqueData) -> bool:
	if not is_instance_valid(a.status_component):
		return false
	super.begin(a, d)
	_granted = false
	if d.action_anim_name != &"":
		a.play_action(d.action_anim_name, 1.0)
	return true


func process(delta: float) -> void:
	elapsed += delta
	if not _granted and elapsed >= data.effect_time and is_instance_valid(actor):
		_granted = true
		actor.status_component.grant_charge(data)
