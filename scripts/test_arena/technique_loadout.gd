class_name TechniqueLoadout
extends RefCounted
## Debug-лоадаут лаборатории: все приёмы из resources/techniques/*.tres.
## Новый приём = новый .tres в этой папке, код менять не нужно.

const DIR: String = "res://resources/techniques"


static func load_all() -> Array[TechniqueData]:
	var out: Array[TechniqueData] = []
	var names: PackedStringArray = ResourceLoader.list_directory(DIR) if DirAccess.dir_exists_absolute(DIR) else PackedStringArray()
	names.sort()
	for file_name in names:
		var file := file_name.trim_suffix(".remap")
		if file.ends_with(".tres"):
			var data := load("%s/%s" % [DIR, file]) as TechniqueData
			if data != null:
				out.append(data)
	if out.is_empty():
		out = debug_telegraph_set()
	return out


## Пока в resources/techniques нет приёмов: два тестовых удара для проверки телеграфов (этап 2.4).
## Как только появится первый настоящий .tres, этот набор перестаёт подставляться.
static func debug_telegraph_set() -> Array[TechniqueData]:
	var out: Array[TechniqueData] = []
	for def: Array in [[&"debug_unblockable", "Тест: неблокируемый", &"unblockable"],
			[&"debug_uninterruptible", "Тест: непрерываемый", &"uninterruptible"]]:
		var weapon := (load("res://resources/weapons/enemy_sword.tres") as WeaponData).duplicate() as WeaponData
		weapon.telegraph = def[2]
		weapon.unblockable = def[2] == &"unblockable"
		weapon.hyper_armor = def[2] == &"uninterruptible"
		weapon.windup_time = 0.65
		weapon.active_end_time = 0.82
		var data := TechniqueData.new()
		data.id = def[0]
		data.display_name = def[1]
		data.telegraph = def[2]
		data.attacks = [weapon]
		data.cooldown = 1.0
		out.append(data)
	return out


## Экипирует все приёмы; самостоятельные (TRIGGER_SLOT) раскладывает по слотам 1–4.
static func give(actor: CombatCharacter3D, list: Array[TechniqueData]) -> void:
	var tc: TechniqueComponent = actor.technique_component
	if tc == null:
		return
	# Debug-лоадаут: без школы запала нет, а приёмам он нужен (настоящая выдача запала — этап 5).
	if is_instance_valid(actor.focus_component) and actor.focus_component.max_focus <= 0.0:
		actor.focus_component.configure(100.0)
	for i in TechniqueComponent.SLOT_COUNT:
		tc.bind_slot(i, &"")
	var slot := 0
	for data in list:
		tc.equip(data)
		if data.trigger == TechniqueData.TRIGGER_SLOT and slot < TechniqueComponent.SLOT_COUNT:
			tc.bind_slot(slot, data.id)
			slot += 1
