extends SceneTree

## Измерительный инструмент (не тест): матрица дуэлей ботов для лога баланса docs/balance_log.md.
## Использует DuelRunner. Слот A — обычный враг, B — бот-союзник; слоты различаются слоем/группой,
## поэтому каждая пара играется в обоих слотах (проверка перекоса).
##
## Запуск (аргументы после `--`):
##   godot --headless --fixed-fps 60 -s res://scripts/tools/run_duel_matrix.gd -- mode=builds rounds=10
##   mode=builds        билд × билд, личности нейтральные (пустая личность = база)
##   mode=personalities личность × личность при одинаковом билде (build=<индекс>, по умолчанию balanced)
##   mode=schools       школа × школа (4.5): архетипы <школа>_<pers> с одним характером у обоих
##                      (pers=duelist|bully|turtle, по умолчанию duelist); build=-1 (по умолчанию) —
##                      билд архетипа (как в игре), build=I — у обоих билд I (изолирует школу от билда).
##                      Разброс архетипа выключен, профессионализм из архетипа (0.75).
##                      onslaught_build= / stance_build= / tricks_build= (balanced|armored|agile) —
##                      билд одной школы (важнее build=); остальные школы как без ключа.
##                      prof=X — профессионализм у всех архетипов (по умолчанию из архетипа, 0.75).
##   rounds=N           раундов на каждый состав и каждый слот (по умолчанию 10)
##   scale=X            Engine.time_scale (по умолчанию 1). НЕ поднимать выше 2: шаг физики растёт вместе
##                      с time_scale, и короткие активные окна ударов (Напролом 0.2 с, тяжёлая 0.17 с)
##                      проскакивают без попадания (замер 2026-12-10: при ×4–×8 удары не попадают вовсе).
##                      Быстрый прогон — флаг `--fixed-fps 60`: headless идёт с той скоростью, что тянет CPU.
##   maxtime=S          лимит раунда, с игровых (по умолчанию 90)
##   build=I            индекс билда для mode=personalities (по умолчанию 0: balanced)
##   margin=P           победа по очкам: при ничьей (таймаут) выигрывает бот, у которого доля HP
##                      выше на P процентных пунктов и больше (по умолчанию 15). Нокаут считается отдельно.
## Строки результата начинаются с «MATRIX|», остальной вывод — шум боевого лога: `| grep '^MATRIX|'`.
## Порядок индексов совпадает с bot_duel.gd: билды 0 balanced / 1 armored / 2 agile,
## личности 0 duelist / 1 bully / 2 turtle, 3 = нейтральная (добавляется здесь).

const BUILD_NAMES: Array[String] = ["balanced", "armored", "agile"]
const PERS_NAMES: Array[String] = ["duelist", "bully", "turtle", "none"]
const NEUTRAL_PERS: int = 3
const SCHOOL_NAMES: Array[String] = ["onslaught", "stance", "tricks"]

## Порог победы по очкам, доля от максимума HP (задаётся margin=).
var _margin: float = 0.15


func _init() -> void:
	_run.call_deferred()


func _run() -> void:
	var args: Dictionary = _parse_args()
	var mode: String = args.get("mode", "builds")
	var rounds: int = int(args.get("rounds", "10"))
	var scale: float = float(args.get("scale", "1"))
	if scale > 2.0:
		push_warning("scale=%.1f: удары будут проскакивать мимо цели (см. шапку), результаты недостоверны" % scale)
	var max_time: float = float(args.get("maxtime", "90"))
	var fixed_build: int = int(args.get("build", "0"))
	_margin = float(args.get("margin", "15")) / 100.0

	var duel: Node = DuelRunner.create_duel(self)
	await process_frame
	var neutral: AIPersonality = AIPersonality.new()
	neutral.display_name = "none"
	duel.personalities.append(neutral)

	var school_pers: String = args.get("pers", "duelist")
	var school_build: int = int(args.get("build", "-1"))
	if mode == "schools":
		var per_school: Dictionary = _school_build_overrides(args)
		var prof: float = float(args.get("prof", "-1"))
		_prepare_school_archetypes(duel, school_build, per_school, prof)
		print("MATRIX|schools: personality=%s build=%s overrides=%s prof=%s" % [school_pers,
			"archetype" if school_build < 0 else BUILD_NAMES[school_build], per_school,
			"archetype" if prof < 0.0 else "%.2f" % prof])

	print("MATRIX|mode=%s rounds=%d scale=%.1f maxtime=%.0f margin=%.0f%%" % [mode, rounds, scale, max_time, _margin * 100.0])
	print("MATRIX|%s" % "A | B | A KO | B KO | A points | B points | draws | unfinished | avg time, s | avg winner HP (KO) | avg HP A / B at end")
	var started_ms: int = Time.get_ticks_msec()
	if mode == "schools":
		# only=tricks-stance — одна пара школ (порядок неважен).
		var only: PackedStringArray = String(args.get("only", "")).split("-", false)
		for a in SCHOOL_NAMES.size():
			for b in range(a, SCHOOL_NAMES.size()):
				if only.size() == 2 and not ((SCHOOL_NAMES[a] == only[0] and SCHOOL_NAMES[b] == only[1]) \
						or (SCHOOL_NAMES[a] == only[1] and SCHOOL_NAMES[b] == only[0])):
					continue
				await _run_pair(duel, [0, NEUTRAL_PERS, _archetype_index(duel, a, school_pers)],
					[0, NEUTRAL_PERS, _archetype_index(duel, b, school_pers)], rounds, scale, max_time)
	elif mode == "personalities":
		for a in 3:
			for b in range(a, 3):
				await _run_pair(duel, [fixed_build, a], [fixed_build, b], rounds, scale, max_time)
	else:
		for a in BUILD_NAMES.size():
			for b in range(a, BUILD_NAMES.size()):
				await _run_pair(duel, [a, NEUTRAL_PERS], [b, NEUTRAL_PERS], rounds, scale, max_time)
	print("MATRIX|total real time %.0fs" % ((Time.get_ticks_msec() - started_ms) / 1000.0))
	quit()


## Один состав «x против y»: `rounds` раундов с x в слоте A и столько же с x в слоте B.
## Строка по каждому слоту, чтобы перекос слотов был виден.
func _run_pair(duel: Node, x: Array, y: Array, rounds: int, scale: float, max_time: float) -> void:
	# Состав x в слоте A, y в слоте B
	await _run_cell(duel, x, y, rounds, scale, max_time)
	if x != y:
		# Те же составы, поменянные местами
		await _run_cell(duel, y, x, rounds, scale, max_time)


func _run_cell(duel: Node, a: Array, b: Array, rounds: int, scale: float, max_time: float) -> void:
	var a_wins: int = 0
	var b_wins: int = 0
	var a_points: int = 0
	var b_points: int = 0
	var draws: int = 0
	var hp_a_sum: float = 0.0
	var hp_b_sum: float = 0.0
	var unfinished: int = 0
	var time_sum: float = 0.0
	var hp_sum: float = 0.0
	var decided: int = 0
	for i in rounds:
		seed(7000 + i)
		var res: Dictionary = await DuelRunner.run_round(self, duel, a[0], a[1], b[0], b[1], scale, max_time,
			_arch(a), _arch(b))
		match res["outcome"]:
			DuelRunner.Outcome.A_WON:
				a_wins += 1
				hp_sum += res["hp_a"]
				decided += 1
			DuelRunner.Outcome.B_WON:
				b_wins += 1
				hp_sum += res["hp_b"]
				decided += 1
			DuelRunner.Outcome.DRAW:
				# Таймаут: сравниваем доли HP; взаимный нокаут (оба 0) остаётся ничьей
				var diff: float = float(res["hp_a"]) / float(res["max_hp_a"]) - float(res["hp_b"]) / float(res["max_hp_b"])
				if diff >= _margin:
					a_points += 1
				elif diff <= -_margin:
					b_points += 1
				else:
					draws += 1
			_:
				unfinished += 1
		time_sum += res["time"]
		hp_a_sum += res["hp_a"]
		hp_b_sum += res["hp_b"]
	var avg_hp: float = hp_sum / maxf(1.0, float(decided))
	print("MATRIX|%s | %s | %d | %d | %d | %d | %d | %d | %.1f | %.0f | %.0f / %.0f" % [
		_title(a), _title(b), a_wins, b_wins, a_points, b_points, draws, unfinished,
		time_sum / maxf(1.0, float(rounds)), avg_hp, hp_a_sum / float(rounds), hp_b_sum / float(rounds),
	])


func _title(sel: Array) -> String:
	if _arch(sel) >= 0:
		return _arch_titles[_arch(sel)]
	return "%s/%s" % [BUILD_NAMES[sel[0]], PERS_NAMES[sel[1]]]


## Индекс архетипа в составе: третий элемент, если есть (-1 = без архетипа).
func _arch(sel: Array) -> int:
	return sel[2] if sel.size() > 2 else -1


var _arch_titles: Array[String] = []


## Копии архетипов для прогона: разброс выключен у дуэли, при build >= 0 билд у всех один,
## `per_school` (id школы → индекс билда) перекрывает билд отдельной школы,
## `prof` >= 0 — профессионализм всех архетипов. Общие .tres не меняются (копии).
func _prepare_school_archetypes(duel: Node, build: int, per_school: Dictionary, prof: float = -1.0) -> void:
	duel.archetype_variation = false
	var copies: Array[EnemyArchetype] = []
	for arch: EnemyArchetype in duel.archetypes:
		var c: EnemyArchetype = arch.duplicate() as EnemyArchetype
		if build >= 0:
			c.stats = duel.builds[build]
		if c.school != null and per_school.has(String(c.school.id)):
			c.stats = duel.builds[per_school[String(c.school.id)]]
		if prof >= 0.0:
			c.professionalism = clampf(prof, 0.0, 1.0)
		copies.append(c)
		var stats_name: String = c.stats.resource_path.get_file().get_basename().trim_prefix("enemy_")
		_arch_titles.append("%s/%s" % [arch.resource_path.get_file().get_basename(), stats_name])
	duel.archetypes = copies


## Ключи `<школа>_build=<билд>` → {id школы: индекс билда}. Неизвестный билд — ошибка, ключ пропущен.
func _school_build_overrides(args: Dictionary) -> Dictionary:
	var out: Dictionary = {}
	for school: String in SCHOOL_NAMES:
		var key: String = school + "_build"
		if not args.has(key):
			continue
		var idx: int = BUILD_NAMES.find(String(args[key]))
		if idx < 0:
			push_error("%s=%s: неизвестный билд (balanced|armored|agile)" % [key, args[key]])
			continue
		out[school] = idx
	return out


## Индекс архетипа `<школа>_<pers>` в списке дуэли.
func _archetype_index(duel: Node, school: int, pers: String) -> int:
	var file: String = "%s_%s.tres" % [SCHOOL_NAMES[school], pers]
	for i in duel.archetypes.size():
		if _arch_titles[i].begins_with(file.get_basename() + "/"):
			return i
	push_error("archetype %s not found" % file)
	return -1


func _parse_args() -> Dictionary:
	var out: Dictionary = {}
	for arg in OS.get_cmdline_user_args():
		var parts: PackedStringArray = arg.split("=", true, 1)
		if parts.size() == 2:
			out[parts[0]] = parts[1]
	return out
