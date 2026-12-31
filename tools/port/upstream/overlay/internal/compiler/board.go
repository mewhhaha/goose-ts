package compiler

import (
	"github.com/microsoft/TypeScript/tsc/internal/ast"
	"github.com/microsoft/TypeScript/tsc/internal/checker"
	"github.com/microsoft/TypeScript/tsc/internal/goosert/host"
	"github.com/microsoft/TypeScript/tsc/internal/goosert/words"
	"github.com/microsoft/TypeScript/tsc/internal/tspath"
)

// The first process and the parsers exchange thousands of files, so they do that in words that they all share: see
// host.ShareWords. The first process puts files on the board, any parser takes the next one, and the numbers of the
// finished ones come back in a ring. A process sends a message only to one that sleeps, because a message costs as much
// as looking up most of the imports of a file.
type board struct {
	base uint32 // the number of the first word
}

const (
	boardPlaces    = 512 // a power of two. More files wait in the first process.
	boardNameWords = 128 // for up to 511 bytes. The first process parses files with longer names itself.
	boardLooks     = 1000 // before a process goes to sleep

	// Words that processes compete for have a line of the processor's cache of their own.
	boardNext     uint32 = 0  // the number of the file that a parser takes next
	boardEnd      uint32 = 16 // how many files were put on the board
	boardFinished uint32 = 32 // how many files are in the ring
	boardSleeping uint32 = 48 // 1 if the first process waits for a message
	boardClosed   uint32 = 64 // 1 when there will be no more files
	boardSleepers uint32 = 65 // 1 for each parser that waits for a message
	boardChecking   uint32 = 68 // 1 when the checkers begin
	boardLaneMiddle uint32 = 69 // starting MEM word offset of lane 0 (shared parser/checker memory)
	boardRing       uint32 = 80 // 1 + the place of a finished file, or 0
	boardFirst    uint32 = boardRing + boardPlaces

	// A place
	slotState     uint32 = 0
	slotNameSize  uint32 = 1
	slotKeySize   uint32 = 2 // 0 if it is the same text
	slotIndicator uint32 = 3
	slotFile      uint32 = 5 // a parser fills this in
	slotRecords   uint32 = 6 // two words
	slotName      uint32 = 8
	slotKey       uint32 = slotName + boardNameWords
	slotWords     uint32 = slotKey + boardNameWords

	// Its states
	stateFree    uint32 = 0
	stateWaiting uint32 = 1
	stateTaken   uint32 = 2 // by the first parser, 3 by the second
)

func newBoard() *board {
	if base := host.ShareWords(int(boardFirst + boardPlaces*slotWords)); base != 0 {
		return &board{base: base}
	}
	return nil
}

func (b *board) get(at uint32) uint32        { return *words.At[uint32](b.base + at) }
func (b *board) set(at uint32, value uint32) { *words.At[uint32](b.base + at) = value }

// swap reports whether the word had the old value and now has the next one. Everything that this process stored before
// is there for a process that finds the new value with swap.
func (b *board) swap(at uint32, old uint32, next uint32) bool {
	return host.CompareAndSwap(b.base+at, old, next) == old
}

func slotAt(number uint32) uint32 { return boardFirst + number%boardPlaces*slotWords }

// The first process

func fitsOnBoard(opts ast.SourceFileParseOptions) bool {
	return len(opts.FileName.AsString()) < boardNameWords*4 && len(opts.PathKey.AsString()) < boardNameWords*4
}

// put puts a file with the next number on the board. Its place must be free.
func (b *board) put(number uint32, opts ast.SourceFileParseOptions) {
	at := slotAt(number)
	name, key := opts.FileName.AsString(), opts.PathKey.AsString()
	b.set(at+slotNameSize, uint32(len(name)))
	host.StoreText(b.base+at+slotName, name)
	if key == name {
		b.set(at+slotKeySize, 0)
	} else {
		b.set(at+slotKeySize, uint32(len(key)))
		host.StoreText(b.base+at+slotKey, key)
	}
	var indicator uint32
	if opts.ExternalModuleIndicatorOptions.JSX {
		indicator |= 1
	}
	if opts.ExternalModuleIndicatorOptions.Force {
		indicator |= 2
	}
	b.set(at+slotIndicator, indicator)
	b.set(at+slotState, stateWaiting)
	b.swap(boardEnd, number, number+1)
}

// takeBack reports whether no parser has begun with the file, so that none will.
func (b *board) takeBack(number uint32) bool {
	return b.swap(slotAt(number)+slotState, stateWaiting, stateFree)
}

// finished returns the place of the file that was finished after count others, from 0, or -1 if there is none yet.
func (b *board) finished(count uint32) int {
	at := boardRing + count%boardPlaces
	found := b.get(at)
	if found == 0 || !b.swap(at, found, 0) {
		return -1
	}
	return int(found - 1)
}

// The parsers

// take returns the number of a file to parse, or -1 if there is none now.
func (b *board) take(parser int) int {
	for {
		number := b.get(boardNext)
		if number == b.get(boardEnd) {
			return -1
		}
		if !b.swap(boardNext, number, number+1) {
			continue
		}
		// The first process can have taken it back.
		if at := slotAt(number); b.swap(at+slotState, stateWaiting, stateTaken+uint32(parser)) {
			return int(number)
		}
	}
}

func (b *board) options(number uint32) ast.SourceFileParseOptions {
	at := slotAt(number)
	name := host.LoadText(b.base+at+slotName, int(b.get(at+slotNameSize)))
	key := name
	if size := b.get(at + slotKeySize); size != 0 {
		key = host.LoadText(b.base+at+slotKey, int(size))
	}
	opts := ast.SourceFileParseOptions{FileName: tspath.RootedFilePath(name), PathKey: tspath.PathKey(key)}
	opts.ExternalModuleIndicatorOptions.JSX = b.get(at+slotIndicator)&1 != 0
	opts.ExternalModuleIndicatorOptions.Force = b.get(at+slotIndicator)&2 != 0
	return opts
}

// finish gives a file back.
func (b *board) finish(number uint32, file *ast.SourceFile, records string) {
	at := slotAt(number)
	b.set(at+slotFile, words.Of(file))
	*words.At[string](b.base + at + slotRecords) = records
	count := b.get(boardFinished)
	for !b.swap(boardFinished, count, count+1) {
		count = b.get(boardFinished)
	}
	b.swap(boardRing+count%boardPlaces, 0, number%boardPlaces+1)
}

// looked reports whether a file came onto the board within a moment.
func (b *board) looked() bool {
	for i := range boardLooks {
		if b.get(boardClosed) != 0 {
			return false
		}
		if b.get(boardNext) != b.get(boardEnd) {
			return true
		}
		if i&63 == 63 {
			b.swap(boardClosed, 1, 1)
		}
	}
	return false
}

// wait returns true when there may be another file for the parser, and false when there will be none.
func (b *board) wait(parser int) bool {
	sleeper := boardSleepers + uint32(parser)
	b.swap(sleeper, 0, 1)
	if b.get(boardNext) == b.get(boardEnd) && b.get(boardClosed) == 0 {
		message, ok := host.Receive(0)
		return ok && message != ""
	}
	// If the first process was faster, its message ends the next sleep early, which does no harm.
	b.swap(sleeper, 1, 0)
	return b.get(boardClosed) == 0
}

const _ = uint(boardChecking - boardSleepers - checker.CommonLane) // each parser has a word
