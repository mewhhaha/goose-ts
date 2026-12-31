// Package host is the program's only access to the outside world. The translator supplies these functions by name, so
// only the Go build uses the bodies here.
package host

import (
	"io"
	"os"
	"path/filepath"
	"sort"
	"time"
)

// ReadFile returns the bytes of a file, or false if it cannot be read.
func ReadFile(path string) (string, bool) {
	data, err := os.ReadFile(path)
	return string(data), err == nil
}

// WriteFile creates or replaces a file in a directory that exists.
func WriteFile(path, data string) bool { return os.WriteFile(path, []byte(data), 0o666) == nil }

// ListDir returns the names in a directory, sorted by their bytes.
func ListDir(path string) ([]string, bool) {
	entries, err := os.ReadDir(path)
	if err != nil {
		return nil, false
	}
	names := make([]string, len(entries))
	for i, entry := range entries {
		names[i] = entry.Name()
	}
	sort.Strings(names)
	return names, true
}

// ListKinds returns the names in a directory in no order, each after what it is: f for a file, d for a directory and ? for
// a link or anything else. It fails for a very large directory too.
func ListKinds(path string) ([]string, bool) {
	entries, err := os.ReadDir(path)
	if err != nil {
		return nil, false
	}
	names := make([]string, len(entries))
	for i, entry := range entries {
		kind := "?"
		if entry.Type().IsRegular() {
			kind = "f"
		} else if entry.IsDir() {
			kind = "d"
		}
		names[i] = kind + entry.Name()
	}
	return names, true
}

// ListKindsSmall is ListKinds with a small 16 KiB cap so huge directories fail fast.
func ListKindsSmall(path string) ([]string, bool) { return ListKinds(path) }

// ListKindsProbe returns directory entries and status: 1 if ok, 0 if missing/not a dir, -1 if too large.
func ListKindsProbe(path string) ([]string, int) {
	if kinds, ok := ListKinds(path); ok {
		return kinds, 1
	}
	if IsDir(path) {
		return nil, -1
	}
	return nil, 0
}

// PathKind returns 'f' for a regular file, 'd' for a directory, or 0 otherwise. It follows symbolic links.
func PathKind(path string) byte {
	info, err := os.Stat(path)
	if err != nil {
		return 0
	}
	if info.IsDir() {
		return 'd'
	}
	return 'f'
}

// IsDir follows symbolic links.
func IsDir(path string) bool {
	info, err := os.Stat(path)
	return err == nil && info.IsDir()
}

// FileExists reports whether path exists and is not a directory. It follows symbolic links.
func FileExists(path string) bool {
	info, err := os.Stat(path)
	return err == nil && !info.IsDir()
}

// Stat returns the bytes that identify the current version of a file or directory (mode, size, times, inode and device),
// and when it last changed in nanoseconds since the epoch. It follows symbolic links. A Go build does not have it.
func Stat(path string) (identity string, changed int, ok bool) { return "", 0, false }

// StatAll returns the identities of many files one after the other, each with 48 bytes, which are zero if there is no
// such file. names has their absolute paths, each with a zero byte after it, and starts the places of the second
// character of each. Several threads ask, so for many files it takes a fraction of the time that Stat does.
func StatAll(names string, starts []int) (identities string, ok bool) { return "", false }

// Realpath resolves every symbolic link in an absolute path, or returns false if the path does not exist.
func Realpath(path string) (string, bool) {
	resolved, err := filepath.EvalSymlinks(path)
	return resolved, err == nil
}

// MakeDir creates a directory and its missing parents.
func MakeDir(path string) bool { return os.MkdirAll(path, 0o777) == nil }

func DeleteFile(path string) bool { return os.Remove(path) == nil }

func Getwd() string {
	dir, _ := os.Getwd()
	return dir
}

// Args returns the arguments after the program's name.
func Args() []string { return os.Args[1:] }

func Getenv(name string) (string, bool) { return os.LookupEnv(name) }

// IsTerminal reports whether standard output is a terminal.
func IsTerminal() bool {
	info, err := os.Stdout.Stat()
	return err == nil && info.Mode()&os.ModeCharDevice != 0
}

func WriteStdout(s string) { _, _ = io.WriteString(os.Stdout, s) }

func WriteStderr(s string) { _, _ = io.WriteString(os.Stderr, s) }

func Exit(code int) { os.Exit(code) }

func NowNanos() int64 { return time.Now().UnixNano() }

// Snapshot writes an executable that starts with this program's current memory and calls the main package's Resume
// function. It reports whether the file was written. A Go build cannot do this.
func Snapshot(path string) bool { return false }

// SnapshotLight does the same for an executable that starts faster and is slower at much work.
func SnapshotLight(path string) bool { return false }

// Fork makes a copy of this process. It returns 0 in the copy and a handle for it in the original, or a negative number
// when that is not possible, as always in a Go build. Handle 0 is the way back to the original.
func Fork() int { return -1 }

// ForkForLibrary is Fork during PrepareLibrary. A host without processes
// can replay this one deterministic initialization in another instance.
func ForkForLibrary() int { return Fork() }

// Send passes data to the process on the other side of a handle.
func Send(handle int, data string) bool { return false }

// Receive returns what one call of Send on the other side passed, or false if that process has ended.
func Receive(handle int) (string, bool) { return "", false }

// Poll returns the handle of a copy from which Receive has something or fails, or 0. With wait, it waits for one if there
// are copies.
func Poll(wait bool) int { return 0 }

// Wait waits for a copy to end and returns its exit code.
func Wait(handle int) int { return -1 }

// Processors returns how many processors this process may keep busy.
func Processors() int { return 1 }

// Detach lets a copy go on after the original ended. It cannot write to the original's output from then on.
func Detach() bool { return false }

// OpenLanes prepares memory that copies of this process fill and that it can read. Each copy takes a lane, and what it
// makes from then on exists in both processes at the same place. A copy's changes to what was there before stay its own.
// This works once in a program, and not in every build. It reports whether it does.
func OpenLanes(count int) bool { return false }

func EnterLane(lane int) bool { return false }

// BeginCommon makes the maps of this process and its later copies, and what package words stores, safe to use together.
func BeginCommon() {}

// EndCommon returns this process to private memory after all processes have left the common checker.
func EndCommon() {}

// PauseCommon temporarily switches this process to private allocation/locks for an independent checker while others use the common checker.
func PauseCommon() int { return 0 }

// ResumeCommon restores the common checker mode saved by PauseCommon.
func ResumeCommon(saved int) {}

// IsCommon reports whether the process is currently inside the shared common checker.
func IsCommon() bool { return false }

// LaneStart returns the starting MEM word offset of the current lane.
func LaneStart() uint32 { return 0 }

// FillLane asks for large pages for words that all copies will use in no order.
func FillLane(at uint32, words int) {}

// WarmLane makes a large page of the memory where a lane will get its values, before the lane needs it. Pages count from
// 0. It reports whether that worked.
func WarmLane(lane int, page int) bool { return false }

// SaveLane keeps what the copy has made so far.
func SaveLane(lane int) bool { return false }

// SettleLanes makes what was saved in the first count lanes this process's own, also in later copies of it. No copy may
// change it any more. The other lanes stay shared by this process and its later copies.
func SettleLanes(count int) bool { return false }

// RenewLanes makes the lanes from first on empty and shared by this process and its later copies. In a program that
// started from a snapshot, those of the original can be used again in this way.
func RenewLanes(first int) bool { return false }

// ShareWords returns the number (see package words) of the first of count zero words that this process and its later
// copies share: each one reads what another one wrote. It returns 0 if that is not possible.
func ShareWords(count int) uint32 { return 0 }

// StoreText puts the bytes of a string in the words from number at on, four in each.
func StoreText(at uint32, s string) {}

// LoadText returns the string of size bytes that StoreText put there.
func LoadText(at uint32, size int) string { return "" }

// Share returns a number for a pointer that Shared turns back into the pointer in a process that has its memory.
func Share(pointer any) int { return 0 }

func Shared(number int) any { return nil }

// CompareAndSwap puts next in the word with number at if it still has old. It returns what the word had.
func CompareAndSwap(at uint32, old uint32, next uint32) uint32 { return old }
