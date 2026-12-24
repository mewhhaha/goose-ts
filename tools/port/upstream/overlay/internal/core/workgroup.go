package core

type WorkGroup interface {
	// Queue queues a function to run in RunAndWait.
	// Queue must not be called after RunAndWait has returned.
	Queue(fn func())

	// RunAndWait runs all queued functions and those that they queue.
	RunAndWait()
}

// NewWorkGroup always returns a group that runs on the caller's thread, last queued first.
func NewWorkGroup(concurrency int) WorkGroup {
	return &singleThreadedWorkGroup{}
}

func WorkGroupConcurrency(singleThreaded bool) int { return 1 }

type singleThreadedWorkGroup struct {
	done bool
	fns  []func()
}

func (w *singleThreadedWorkGroup) Queue(fn func()) {
	if w.done {
		panic("Queue called after RunAndWait returned")
	}
	w.fns = append(w.fns, fn)
}

func (w *singleThreadedWorkGroup) RunAndWait() {
	for len(w.fns) > 0 {
		end := len(w.fns) - 1
		fn := w.fns[end]
		w.fns[end] = nil
		w.fns = w.fns[:end]
		fn()
	}
	w.done = true
}

// NewWorkQueue returns a group that runs functions in the order in which they were queued.
func NewWorkQueue() WorkGroup { return &workQueue{} }

type workQueue struct {
	fns  []func()
	next int
}

func (w *workQueue) Queue(fn func()) { w.fns = append(w.fns, fn) }

func (w *workQueue) RunAndWait() {
	for w.next < len(w.fns) {
		fn := w.fns[w.next]
		w.fns[w.next] = nil
		w.next++
		fn()
	}
}
