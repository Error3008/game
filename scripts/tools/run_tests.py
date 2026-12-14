#!/usr/bin/env python3
"""Прогон headless-тестов Godot параллельно, с итоговой таблицей.

Упавший `assert` в headless обрывает функцию теста, до `quit()` она не доходит, и процесс висит
вечно. Поэтому раннер читает вывод: после первого `SCRIPT ERROR` ждёт `--grace` секунд тишины
и убивает процесс (тест провален). Если тест после ошибки сам дошёл до конца — тоже провал.

Запуск (из корня проекта):
  python3 scripts/tools/run_tests.py                 # быстрые тесты (на каждом шаге)
  python3 scripts/tools/run_tests.py --slow          # медленные статистические (ИИ, дуэль ботов)
  python3 scripts/tools/run_tests.py --all           # все test_*.gd (конец этапа)
  python3 scripts/tools/run_tests.py test_stamina test_hud   # выбранные
Опции: -j N параллельно (4), --timeout S на тест (900), --grace S тишины после ошибки (15),
--out DIR логи по тестам (по умолчанию временная папка, путь печатается).
Код выхода 0 — все прошли.
"""
import argparse
import pathlib
import subprocess
import sys
import tempfile
import threading
import time
from concurrent.futures import ThreadPoolExecutor, as_completed

ROOT = pathlib.Path(__file__).resolve().parents[2]
TOOLS = ROOT / "scripts" / "tools"

## Статистические тесты ИИ и дуэль ботов: минуты каждый. Гонять, когда правка касается ИИ, и в конце этапа.
SLOW = [
	"test_ai_threats",
	"test_ai_style",
	"test_ai_techniques",
	"test_opponent_model",
	"test_ai_personality",
	"test_bot_duel",
]


def all_tests() -> list[str]:
	return sorted(p.stem for p in TOOLS.glob("test_*.gd"))


## Признаки ошибки в выводе Godot: упавший скрипт (в т.ч. ошибка разбора) и незагрузившийся скрипт.
ERROR_MARKERS = ("SCRIPT ERROR", "Failed to load script")


def run_godot(cmd: list[str], log_path: pathlib.Path, timeout: float, grace: float, echo: bool = False) -> dict:
	"""Запускает Godot, пишет вывод в log_path (и в консоль, если echo) и сторожит его:
	после первой ошибки ждёт grace секунд тишины и убивает процесс; общий предел — timeout.
	Вердикт: PASS / FAIL (ошибка в выводе, ненулевой код или завис после ошибки) / TIMEOUT."""
	started = time.monotonic()
	state = {"last": started, "error_at": None, "errors": 0}
	with open(log_path, "w", encoding="utf-8") as log:
		proc = subprocess.Popen(cmd, cwd=ROOT, stdout=subprocess.PIPE, stderr=subprocess.STDOUT,
				stdin=subprocess.DEVNULL, text=True, errors="replace")

		def reader() -> None:
			for line in proc.stdout:
				log.write(line)
				if echo:
					print(line, end="", flush=True)
				state["last"] = time.monotonic()
				if any(m in line for m in ERROR_MARKERS):
					state["errors"] += 1
					if state["error_at"] is None:
						state["error_at"] = state["last"]

		t = threading.Thread(target=reader, daemon=True)
		t.start()
		verdict = None
		while proc.poll() is None:
			time.sleep(0.5)
			now = time.monotonic()
			if now - started > timeout:
				verdict = "TIMEOUT"
			elif state["error_at"] is not None and now - state["last"] > grace:
				verdict = "HUNG"   # упал и завис после ошибки
			if verdict:
				proc.kill()
				break
		proc.wait()
		t.join(timeout=5)
	elapsed = time.monotonic() - started
	hung = verdict == "HUNG"
	if verdict is None:
		verdict = "FAIL" if state["errors"] or proc.returncode != 0 else "PASS"
	else:
		verdict = "FAIL" if hung else verdict
	first_error = ""
	if state["errors"]:
		for line in log_path.read_text(encoding="utf-8", errors="replace").splitlines():
			if any(m in line for m in ERROR_MARKERS):
				first_error = line.removeprefix("SCRIPT ERROR: ").strip()
				break
	return {"verdict": verdict, "hung": hung, "time": elapsed, "errors": state["errors"],
			"first_error": first_error, "log": log_path}


def run_one(name: str, out_dir: pathlib.Path, timeout: float, grace: float) -> dict:
	cmd = ["godot", "--headless", "--fixed-fps", "60", "-s", f"res://scripts/tools/{name}.gd"]
	r = run_godot(cmd, out_dir / f"{name}.txt", timeout, grace)
	r["name"] = name
	return r


def main() -> int:
	ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
	ap.add_argument("tests", nargs="*")
	ap.add_argument("--slow", action="store_true")
	ap.add_argument("--all", action="store_true")
	ap.add_argument("-j", type=int, default=4)
	ap.add_argument("--timeout", type=float, default=900.0)
	ap.add_argument("--grace", type=float, default=15.0)
	ap.add_argument("--out", type=pathlib.Path)
	args = ap.parse_args()

	known = all_tests()
	if args.tests:
		names = [n.removesuffix(".gd") for n in args.tests]
		unknown = [n for n in names if n not in known]
		if unknown:
			print("неизвестные тесты:", ", ".join(unknown))
			return 2
	elif args.all:
		names = known
	elif args.slow:
		names = [n for n in SLOW if n in known]
	else:
		names = [n for n in known if n not in SLOW]
	# Долгие первыми: общая длительность меньше
	names.sort(key=lambda n: (n not in SLOW, n))

	out_dir = args.out or pathlib.Path(tempfile.mkdtemp(prefix="godot_tests_"))
	out_dir.mkdir(parents=True, exist_ok=True)
	print(f"тестов: {len(names)}, параллельно {args.j}, логи: {out_dir}", flush=True)

	results = []
	with ThreadPoolExecutor(max_workers=args.j) as pool:
		futures = [pool.submit(run_one, n, out_dir, args.timeout, args.grace) for n in names]
		for f in as_completed(futures):
			r = f.result()
			results.append(r)
			print(f"  {r['verdict']:7} {r['time']:6.0f} с  {r['name']}", flush=True)

	failed = [r for r in results if r["verdict"] != "PASS"]
	print(f"\nпрошли {len(results) - len(failed)} из {len(results)}")
	for r in failed:
		print(f"  {r['verdict']} {r['name']}: {r['first_error'] or 'без SCRIPT ERROR (код выхода или тайм-аут)'}  ({r['log']})")
	return 1 if failed else 0


if __name__ == "__main__":
	sys.exit(main())
