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


## Хэш строки (FNV-1a по UTF-8, 32 бита): не зависит от версии движка и порядка списков.
## Нужен для сида типа объекта по имени: новый объект в списке не сдвигает старые.
static func name_hash(s: String) -> int:
	var h: int = 0x811c9dc5
	for b in s.to_utf8_buffer():
		h = ((h ^ b) * 0x01000193) & 0xFFFFFFFF
	return h


## Детерминированное число 0.0 .. 1.0 из хэша; index — номер «броска» для той же ячейки.
static func to_float(h: int, index: int) -> float:
	var v: int = h ^ (index * 0x9e3779b9)
	v = (v ^ (v >> 13)) * 0x5bd1e995
	v = v ^ (v >> 15)
	return float(v & 0x7FFFFFFF) / float(0x7FFFFFFF)
