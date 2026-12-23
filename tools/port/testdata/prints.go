package main

type kind uint32

// check.py compares stdout, so this only checks that every form of print translates and runs.
func main() {
	var least int64 = -1 << 63
	println("x", least, kind(7), true, uint64(1<<63), int8(-3))
	print("a", 2, false, "\n")
}
