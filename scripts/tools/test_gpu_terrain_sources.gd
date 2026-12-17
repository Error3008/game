extends SceneTree
## Сторож формулы мира на видеокарте (этап 6.2): логика terrain_sampler.gd и biome_data.gd переписана
## вручную в gpu_terrain.gd. Если эти файлы изменились после последней сверки — тест падает и подсказывает,
## что сделать (сама сверка — с окном, scripts/tools/gpu_terrain_check.gd).

const GpuTerrain := preload("res://scripts/world/gpu_terrain.gd")


func _initialize() -> void:
	var msg := GpuTerrain.check_sources()
	if msg != "":
		print(msg)
		print("FAILED: test_gpu_terrain_sources")
		quit(1)
		return
	print("PASSED: test_gpu_terrain_sources")
	quit(0)
