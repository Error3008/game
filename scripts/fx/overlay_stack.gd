class_name OverlayStack
extends RefCounted
## Общий слот material_overlay у меша делят несколько FX (телеграф, заряд клинка, горение).
## Каждый FX кладёт свой материал под ключом с приоритетом; на меше стоит верхний
## (больший приоритет, при равенстве — положенный позже). Когда стек пуст, возвращается
## оверлей, который стоял на меше до первого push (чужие оверлеи не ломаются).

const META_STACK: StringName = &"_fx_overlay_stack"
const META_BASE: StringName = &"_fx_overlay_base"

## Приоритеты FX (больше = поверх).
const PRIORITY_BURN: int = 5
const PRIORITY_CHARGE: int = 10
const PRIORITY_TELEGRAPH: int = 20

static var _seq: int = 0


static func push(mesh: GeometryInstance3D, key: StringName, mat: Material, priority: int = 0) -> void:
	if not is_instance_valid(mesh) or mat == null:
		return
	var stack: Dictionary = _stack(mesh)
	if stack.has(key) and stack[key][2] == mat and int(stack[key][0]) == priority:
		_apply(mesh, stack)
		return
	_seq += 1
	stack[key] = [priority, _seq, mat]
	_apply(mesh, stack)


static func remove(mesh: GeometryInstance3D, key: StringName) -> void:
	if not is_instance_valid(mesh) or not mesh.has_meta(META_STACK):
		return
	var stack: Dictionary = mesh.get_meta(META_STACK)
	if not stack.has(key):
		return
	stack.erase(key)
	_apply(mesh, stack)


static func has(mesh: GeometryInstance3D, key: StringName) -> bool:
	return is_instance_valid(mesh) and mesh.has_meta(META_STACK) and (mesh.get_meta(META_STACK) as Dictionary).has(key)


static func _stack(mesh: GeometryInstance3D) -> Dictionary:
	if mesh.has_meta(META_STACK):
		return mesh.get_meta(META_STACK)
	var stack: Dictionary = {}
	mesh.set_meta(META_STACK, stack)
	# В обёртке: set_meta(name, null) удалил бы мету.
	mesh.set_meta(META_BASE, [mesh.material_overlay])
	return stack


static func _apply(mesh: GeometryInstance3D, stack: Dictionary) -> void:
	if stack.is_empty():
		var base: Array = mesh.get_meta(META_BASE, [null])
		mesh.material_overlay = base[0] as Material
		mesh.remove_meta(META_STACK)
		mesh.remove_meta(META_BASE)
		return
	var top: Array = []
	for key: StringName in stack:
		var e: Array = stack[key]
		if top.is_empty() or int(e[0]) > int(top[0]) or (int(e[0]) == int(top[0]) and int(e[1]) > int(top[1])):
			top = e
	if mesh.material_overlay != top[2]:
		mesh.material_overlay = top[2] as Material
