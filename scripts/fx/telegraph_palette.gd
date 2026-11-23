class_name TelegraphPalette
extends Resource
## Единый цветовой язык боя: что значит цвет. Ключ = метка телеграфа (WeaponData.telegraph)
## или состояние защиты. Цвета правятся в resources/fx/telegraph_palette.tres.

const DEFAULT_PATH: String = "res://resources/fx/telegraph_palette.tres"
const NEUTRAL: StringName = &""

@export var colors: Dictionary = {}

static var _default: TelegraphPalette = null


static func get_default() -> TelegraphPalette:
	if _default == null:
		_default = load(DEFAULT_PATH) as TelegraphPalette
		if _default == null:
			_default = TelegraphPalette.new()
			_default.colors = {NEUTRAL: Color(0.85, 0.9, 1.0, 0.55)}
	return _default


## Неизвестная метка = нейтральный бледный цвет.
func color_for(key: StringName) -> Color:
	if colors.has(key):
		return colors[key]
	return colors.get(NEUTRAL, Color(0.85, 0.9, 1.0, 0.55))
