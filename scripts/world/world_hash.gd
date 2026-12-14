@tool
class_name WorldHash
extends RefCounted
## Детерминированные хэши мира: всё случайное в генерации берётся отсюда.
## Чистые статические функции — безопасно вызывать из любых потоков.


## Быстрый целочисленный хэш координаты ячейки и сида.
static func cell_hash(cx: int, cz: int, seed_val: int) -> int:
	var h: int = cx * 73856093 ^ cz * 19349663 ^ seed_val * 83492791
	h = (h ^ (h >> 16)) * 0x45d9f3b
	h = (h ^ (h >> 16)) * 0x45d9f3b
	h = h ^ (h >> 16)
	return h


## Детерминированное число 0.0 .. 1.0 из хэша; index — номер «броска» для той же ячейки.
static func to_float(h: int, index: int) -> float:
	var v: int = h ^ (index * 0x9e3779b9)
	v = (v ^ (v >> 13)) * 0x5bd1e995
	v = v ^ (v >> 15)
	return float(v & 0x7FFFFFFF) / float(0x7FFFFFFF)
