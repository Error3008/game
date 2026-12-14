#!/usr/bin/env python3
"""Запуск одного headless-скрипта Godot (инструмент, проба, тест) со сторожем из run_tests.py:
вывод идёт в консоль и в лог; при ошибке скрипта (SCRIPT ERROR, ошибка разбора, «Failed to load script»)
процесс не висит вечно — после --grace секунд тишины убивается. В конце — одна строка с вердиктом.

Запуск (из корня проекта):
  python3 scripts/tools/run_headless.py res://scripts/tools/render_world_maps.gd -- /путь/к/папке new
  python3 scripts/tools/run_headless.py --physics res://scripts/tools/test_world_determinism.gd
Опции: --physics (добавить --fixed-fps 60, для физики), --timeout S (900), --grace S (10), --log FILE.
Код выхода 0 — без ошибок и с нулевым кодом Godot.
"""
import argparse
import pathlib
import sys
import tempfile

from run_tests import run_godot


def main() -> int:
	argv = sys.argv[1:]
	user_args: list[str] = []
	if "--" in argv:
		i = argv.index("--")
		argv, user_args = argv[:i], argv[i + 1:]
	ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
	ap.add_argument("script")
	ap.add_argument("--physics", action="store_true")
	ap.add_argument("--timeout", type=float, default=900.0)
	ap.add_argument("--grace", type=float, default=10.0)
	ap.add_argument("--log", type=pathlib.Path)
	args = ap.parse_args(argv)

	cmd = ["godot", "--headless"]
	if args.physics:
		cmd += ["--fixed-fps", "60"]
	cmd += ["-s", args.script]
	if user_args:
		cmd += ["--"] + user_args
	log_path = args.log or pathlib.Path(tempfile.mkstemp(prefix="godot_run_", suffix=".txt")[1])
	r = run_godot(cmd, log_path, args.timeout, args.grace, echo=True)
	note = " (завис после ошибки — убит)" if r["hung"] else ""
	print(f"\n== {r['verdict']}{note}: {r['time']:.0f} с, ошибок {r['errors']}, лог {log_path}")
	if r["first_error"]:
		print(f"   первая ошибка: {r['first_error']}")
	return 0 if r["verdict"] == "PASS" else 1


if __name__ == "__main__":
	sys.exit(main())
