// Package atomic is sync/atomic for a program with one thread.
package atomic

type Bool struct{ v bool }

func (x *Bool) Load() bool       { return x.v }
func (x *Bool) Store(value bool) { x.v = value }
func (x *Bool) CompareAndSwap(old, value bool) bool {
	if x.v != old {
		return false
	}
	x.v = value
	return true
}

type Int32 struct{ v int32 }

func (x *Int32) Load() int32       { return x.v }
func (x *Int32) Store(value int32) { x.v = value }
func (x *Int32) Add(delta int32) int32 {
	x.v += delta
	return x.v
}

type Uint32 struct{ v uint32 }

func (x *Uint32) Load() uint32       { return x.v }
func (x *Uint32) Store(value uint32) { x.v = value }
func (x *Uint32) Add(delta uint32) uint32 {
	x.v += delta
	return x.v
}

type Uint64 struct{ v uint64 }

func (x *Uint64) Load() uint64       { return x.v }
func (x *Uint64) Store(value uint64) { x.v = value }
func (x *Uint64) Add(delta uint64) uint64 {
	x.v += delta
	return x.v
}
func (x *Uint64) CompareAndSwap(old, value uint64) bool {
	if x.v != old {
		return false
	}
	x.v = value
	return true
}
