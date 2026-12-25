// Package sync is the standard package for a program with one thread: locks do nothing.
package sync

type Locker interface {
	Lock()
	Unlock()
}

type Mutex struct{}

func (m *Mutex) Lock()         {}
func (m *Mutex) Unlock()       {}
func (m *Mutex) TryLock() bool { return true }

type RWMutex struct{}

func (m *RWMutex) Lock()    {}
func (m *RWMutex) Unlock()  {}
func (m *RWMutex) RLock()   {}
func (m *RWMutex) RUnlock() {}

type Once struct{ done bool }

func (o *Once) Do(f func()) {
	if !o.done {
		f()
		o.done = true
	}
}

func OnceFunc(f func()) func() {
	done := false
	return func() {
		if !done {
			done = true
			f()
		}
	}
}

func OnceValue[T any](f func() T) func() T {
	done := false
	var value T
	return func() T {
		if !done {
			value = f()
			done = true
		}
		return value
	}
}

type Pool struct {
	New  func() any
	free []any
	from int
}

var forks int

// Forked makes this process leave alone what is in the pools, because other copies of it have the same.
func Forked() { forks++ }

func (p *Pool) renew() {
	if p.from != forks {
		p.free = nil
		p.from = forks
	}
}

func (p *Pool) Get() any {
	p.renew()
	if n := len(p.free); n > 0 {
		x := p.free[n-1]
		p.free = p.free[:n-1]
		return x
	}
	if p.New == nil {
		return nil
	}
	return p.New()
}

func (p *Pool) Put(x any) {
	if x != nil {
		p.renew()
		p.free = append(p.free, x)
	}
}
