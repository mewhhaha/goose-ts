// Package checkcache repeats the result of a check when nothing that it looked at has changed.
//
// The file system goes through this package. While a cache is open it records every question that the compiler asks
// about files and directories, with the answer. The next run with the same compiler, directory and arguments asks the
// same questions again, without compiling. If every answer is the same, the compiler would do the same, so the recorded
// output and exit code are the result. Anything else is a full check.
//
// All answers are asked for again, but the content of a file is not read again if its size, times, inode and device are
// the same and it was last changed well before the recorded run began. The kernel sets the change time on every write,
// and programs cannot set it back. A cache directory belongs to one user, because permissions are not compared.
package checkcache

import (
	"slices"
	"strconv"
	"strings"

	"github.com/microsoft/TypeScript/tsc/internal/goosert/host"
	"github.com/microsoft/TypeScript/tsc/internal/goosert/xxh3"
)

type kind int

const (
	readFile kind = iota
	isDir
	fileExists
	listDir
	realpath
	checkedExists // like fileExists, but a checker asked, so that errors depend on the answer
)

type question struct {
	kind kind
	path string
}

type record struct {
	question
	answer   string
	identity string // of a file that was read
	parent   int    // if this is still true while a directory has the same entries: its place in Cache.directories, from 1
	implied  bool   // by another record
	through  bool   // whether the path of the parent must also lead to the same place, for realpath
	slot     int    // its place in Cache.expected, from 1
}

// directory is one whose entries were compared with the records.
type directory struct {
	path     string
	identity string
	state    int

	resolved  string // where the path leads
	above     int    // the place, from 1, of the directory that has this one or a link to it as an entry
	target    int    // if it is a link, the place of the directory that it leads to
	settled   bool   // whether above was looked for
	pathState int
}

const (
	notAsked = iota
	sameEntries
	otherEntries
)

type Cache struct {
	file    string
	key     string
	started int
	records []record
	known   map[question]int
	forked  int  // the number of records when the checkers started
	unsafe  bool // the result must not be stored

	directories []directory
	// What Settle found out for the next run, which asks for the identities of all files and directories at once.
	names    string
	starts   []int
	expected string // the identities
	owners   []int  // for each of them, the record, or -1 minus the index of the directory
	roots    []int  // the places of directories whose paths must be resolved again
	loose    []int  // the records that need a question of their own
	settled  int    // the number of records then
}

const (
	// A file system can round times down, and a file can change again within that step.
	timeStep = 2_000_000_000
	format   = "goosetsc check cache 1"
)

var (
	compilerIdentity string
	active           *Cache
)

// Identify gives this compiler a name that no other build has. The image build calls it.
func Identify() { compilerIdentity = strconv.Itoa(int(host.NowNanos())) }

// Open returns the cache in a directory for one command line. It is nil, which is never found and never stored, if this
// executable has no identity.
func Open(directory string, args []string) *Cache {
	if compilerIdentity == "" {
		return nil
	}
	cwd := host.Getwd()
	key := &encoder{}
	key.text(format)
	key.text(compilerIdentity)
	key.text(cwd)
	for _, arg := range args {
		key.text(arg)
	}
	c := &Cache{key: key.String(), started: int(host.NowNanos()), known: make(map[question]int)}
	if !strings.HasPrefix(directory, "/") {
		directory = cwd + "/" + directory
	}
	host.MakeDir(directory)
	c.file = directory + "/" + fingerprint(c.key)
	if !host.FileExists(c.file) {
		// The cache can be in a directory that the project lists. Then the first run must see the entry too.
		host.WriteFile(c.file, "")
	}
	active = c
	return c
}

// Image names the executable that holds this run's program, and what it must be asked for again. Colors are not part of
// that, because they do not change the program.
func ImageKey(args []string) string {
	key := &encoder{}
	key.text(host.Getwd())
	for _, arg := range args {
		key.text(arg)
	}
	return key.String()
}

// Safe reports whether the records are all that the result depends on.
func (c *Cache) Safe() bool { return c != nil && !c.unsafe }

// Export returns everything that this process recorded, or "" if it must not be used. Import makes another process
// continue with it.
func (c *Cache) Export() string {
	if !c.Safe() {
		return ""
	}
	e := &encoder{}
	e.number(c.started)
	e.records(c.records)
	return e.String()
}

func Import(text string) {
	c := &Cache{known: make(map[question]int)}
	d := &decoder{text: text}
	c.started = d.number()
	for len(d.text) > 0 {
		r := d.record()
		c.add(r.question, r.answer, r.identity)
	}
	active = c
}

// Settle finds the records that need no question of their own while a directory is the same. Most are files that
// module resolution did not find. A directory that is the same has the same entries, because adding and removing them
// sets its times. Call this before the records become part of an image.
func Settle() {
	c := active
	places := make(map[string]int)
	entries := make(map[string]bool)
	c.directories = nil
	c.roots = nil
	find := func(path string) int {
		place, ok := places[path]
		if !ok {
			identity, changed, exists := host.Stat(path)
			names, listed := host.ListDir(path)
			if exists && listed && changed < c.started-timeStep {
				c.directories = append(c.directories, directory{path: path, identity: identity})
				place = len(c.directories)
				for _, name := range names {
					entries[path+"/"+name] = true
				}
			}
			places[path] = place
		}
		return place
	}
	// settlePath finds what makes sure that the path of a directory leads to the same place.
	var settlePath func(place int) string
	settlePath = func(place int) string {
		d := &c.directories[place-1]
		if d.settled {
			return d.resolved
		}
		d.settled = true
		resolved, _ := host.Realpath(d.path)
		d.resolved = resolved
		path := d.path
		above, target := 0, 0
		if end := strings.LastIndexByte(path, '/'); end > 0 && resolved != "" {
			above = find(path[:end])
			if above > 0 && settlePath(above)+path[end:] != resolved {
				// A link. It leads to the same directory as before if that still has its path, and if both paths have the
				// same inode as before.
				if target = find(resolved); target > 0 && settlePath(target) != resolved {
					target = 0
				}
				if target == 0 {
					above = 0
				}
			}
		}
		c.directories[place-1].above = above
		c.directories[place-1].target = target
		if above == 0 {
			c.roots = append(c.roots, place)
		}
		return resolved
	}
	for i := range c.records {
		r := &c.records[i]
		r.parent = 0
		r.through = false
		path := r.path
		if r.kind == realpath && r.answer != "" {
			if end := strings.LastIndexByte(path, '/'); end > 0 {
				if place := find(path[:end]); place > 0 && r.answer == "="+settlePath(place)+path[end:] {
					// It is no link, and becomes none while the directory has the same entries.
					r.parent = place
					r.through = true
				} else if place := find(path); place > 0 && r.answer == "="+settlePath(place) {
					r.parent = place
					r.through = true
				}
			}
			continue
		}
		if r.kind == readFile || r.kind == fileExists || r.kind == checkedExists || r.kind == isDir && r.answer == "" {
			if r.answer != "" {
				continue
			}
			end := strings.LastIndexByte(path, '/')
			if end <= 0 {
				continue
			}
			path = path[:end]
		} else if r.kind == realpath || r.answer == "" {
			continue
		}
		place := find(path)
		// A link to nothing is an entry, and what it names can appear.
		if path == r.path || !entries[r.path] {
			r.parent = place
		}
	}
	for i := range c.records {
		r := &c.records[i]
		if r.kind == isDir && r.answer != "" {
			r.parent = places[r.path]
		} else if r.kind == fileExists && r.answer != "" {
			read, ok := c.known[question{kind: readFile, path: r.path}]
			r.implied = ok && c.records[read].answer != ""
		}
	}

	// Everything that the next run asks for, in one piece.
	var names, expected strings.Builder
	c.starts, c.owners, c.loose = nil, nil, nil
	add := func(path, identity string, owner int) bool {
		if len(path) < 2 || path[0] != '/' || len(identity) != identitySize || strings.IndexByte(path, 0) >= 0 {
			return false
		}
		c.starts = append(c.starts, names.Len()+1)
		names.WriteString(path)
		names.WriteByte(0)
		expected.WriteString(identity)
		c.owners = append(c.owners, owner)
		return true
	}
	for i := range c.directories {
		if !add(c.directories[i].path, c.directories[i].identity, -1-i) {
			c.starts = nil
			return
		}
	}
	for i := range c.records {
		r := &c.records[i]
		r.slot = 0
		if r.implied || r.parent != 0 {
			continue
		}
		if r.kind == readFile && r.answer != "" {
			if identity, changed, ok := host.Stat(r.path); ok && identity == r.identity && changed < c.started-timeStep && add(r.path, identity, i) {
				r.slot = len(c.owners)
				continue
			}
		} else if r.kind == readFile || r.kind == isDir || r.kind == fileExists || r.kind == checkedExists {
			// Whatever is or is not there now gives the recorded answer, so it does while it is the same.
			identity, _, exists := host.Stat(r.path)
			if !exists {
				identity = nothing
			}
			if answer, _ := ask(r.question); answer == r.answer && exists == (answer != "") && add(r.path, identity, i) {
				r.slot = len(c.owners)
				continue
			}
		}
		c.loose = append(c.loose, i)
	}
	c.names = names.String()
	c.expected = expected.String()
	c.settled = len(c.records)
}

// identitySize is the length of what host.Stat returns.
const identitySize = 48

// nothing is what host.StatAll says of a path that names nothing.
var nothing = strings.Repeat("\x00", identitySize)

// holds reports whether the directory of a record still has the entries that it had for Settle.
func (c *Cache) holds(r *record) bool {
	if r.parent == 0 {
		return false
	}
	return c.sameEntries(r.parent) && (!r.through || c.samePath(r.parent))
}

func (c *Cache) sameEntries(place int) bool {
	d := &c.directories[place-1]
	if d.state == notAsked {
		d.state = otherEntries
		if identity, _, ok := host.Stat(d.path); ok && identity == d.identity {
			d.state = sameEntries
		}
	}
	return d.state == sameEntries
}

// samePath reports whether the path of a directory leads to where it did for Settle.
func (c *Cache) samePath(place int) bool {
	d := &c.directories[place-1]
	if d.pathState == notAsked {
		d.pathState = otherEntries
		if d.above > 0 && c.sameEntries(d.above) && c.samePath(d.above) && (d.target == 0 || c.sameEntries(place) && c.sameEntries(d.target) && c.samePath(d.target)) {
			d.pathState = sameEntries
		} else if resolved, ok := host.Realpath(d.path); ok && resolved == d.resolved {
			d.pathState = sameEntries
		}
	}
	return d.pathState == sameEntries
}

// compareAll asks for all identities at once. It returns the records to look at, or false if that must be all. Those
// that it knows to be the same are then in same.
func (c *Cache) compareAll() (rest []int, same []bool, ok bool) {
	if len(c.starts) == 0 {
		return nil, nil, false
	}
	found, ok := host.StatAll(c.names, c.starts)
	if !ok {
		return nil, nil, false
	}
	if found != c.expected {
		same = make([]bool, len(c.records))
		for i, owner := range c.owners {
			at := i * identitySize
			equal := found[at:at+identitySize] == c.expected[at:at+identitySize]
			if owner >= 0 {
				same[owner] = equal && c.records[owner].slot != 0
				if !equal {
					rest = append(rest, owner)
				}
			} else if equal {
				c.directories[-1-owner].state = sameEntries
			} else {
				c.directories[-1-owner].state = otherEntries
				ok = false
			}
		}
	}
	if ok {
		for _, place := range c.roots {
			if resolved, exists := host.Realpath(c.directories[place-1].path); !exists || resolved != c.directories[place-1].resolved {
				c.directories[place-1].pathState = otherEntries
				ok = false
			}
		}
	}
	if !ok {
		if same == nil {
			same = make([]bool, len(c.records))
		}
		return nil, same, false
	}
	rest = append(rest, c.loose...)
	for i := c.settled; i < len(c.records); i++ {
		rest = append(rest, i)
	}
	// In the order of all records.
	slices.Sort(rest)
	return slices.Compact(rest), nil, true
}

// Change says what differs from the records.
type Change struct {
	Files  []string // whose text changed
	Gone   []string // source files that are not there any more
	Listed bool     // whether a directory that the project lists has other entries
	Other  bool     // whether anything but the text of files changed
	// Whether that can change errors in files that stay the same: a configuration or package file came or went, or a file
	// that a checker looked for.
	Configuration bool
	// If not, only the texts of source files and the entries of directories changed, so that every name of a module that led
	// to a file still leads there.
	Lookups bool
	// Whether something changed that Files, Gone and Listed do not say. A name of a module can then lead to another file,
	// even where it does not lead to one that is gone.
	Unclear bool
}

// IsEmpty reports whether nothing changed.
func (c *Change) IsEmpty() bool { return len(c.Files) == 0 && !c.Other }

// Changes asks every question of the imported records again and records the new answers.
func Changes() Change {
	c := active
	// An image can still have the one from when its own program was loaded.
	previous = nil
	started := int(host.NowNanos())
	var result Change
	var missing []string // files that a name of a module led to
	look := func(i int) {
		r := &c.records[i]
		if r.implied || c.holds(r) {
			return
		}
		if r.kind == readFile && r.identity != "" {
			identity, changed, ok := host.Stat(r.path)
			if ok && identity == r.identity && changed < c.started-timeStep {
				return
			}
			r.identity = identity
		}
		answer, _ := ask(r.question)
		if answer == r.answer {
			return
		}
		isJSON := strings.HasSuffix(r.path, ".json")
		if r.kind == readFile && answer != "" && r.answer != "" {
			result.Files = append(result.Files, r.path)
		} else {
			result.Other = true
			result.Configuration = result.Configuration || r.kind != listDir && isJSON || r.kind == checkedExists
			isPackage := strings.Contains(r.path+"/", "/node_modules/")
			switch {
			case r.kind == listDir && !isPackage:
				result.Listed = true
			case answer != "" || isJSON:
				result.Unclear = true
			case r.kind == readFile:
				// A successful read can stand in for FileExists. Its disappearance
				// invalidates that answer and any resolution that depended on it.
				result.Lookups = true
				result.Gone = append(result.Gone, r.path)
			case r.kind == fileExists, r.kind == realpath:
				missing = append(missing, r.path)
			default:
				result.Unclear = result.Unclear || r.kind != isDir || isPackage
			}
		}
		result.Lookups = result.Lookups || r.kind != listDir && (r.kind != readFile || isJSON)
		r.answer = answer
	}
	if rest, same, ok := c.compareAll(); ok {
		for _, i := range rest {
			look(i)
		}
	} else {
		for i := range c.records {
			if same == nil || !same[i] {
				look(i)
			}
		}
	}
	c.started = started
	for _, path := range missing {
		// A package of the project also has a path in node_modules.
		name := path[strings.LastIndexByte(path, '/'):]
		if !slices.ContainsFunc(result.Gone, func(gone string) bool { return strings.HasSuffix(gone, name) }) {
			result.Unclear = true
		}
	}
	return result
}

// Count and AddedSince let a run pass on what it recorded beyond the records of its image, for Merge.
func Count() int { return len(active.records) }

func AddedSince(count int) string { return active.addedSince(count) }

// Recorded returns what the records say about the content of a file. Assume changes that.
func Recorded(path string) (answer, identity string) {
	if i, ok := active.known[question{kind: readFile, path: path}]; ok {
		return active.records[i].answer, active.records[i].identity
	}
	return "", ""
}

func Assume(path, answer, identity string) {
	if i, ok := active.known[question{kind: readFile, path: path}]; ok {
		active.records[i].answer = answer
		active.records[i].identity = identity
		if active.records[i].slot != 0 {
			active.records[i].slot = 0
			active.loose = append(active.loose, i)
		}
	}
}

// previous has the records of the program that a new one takes files from. Without Restart, there is nothing to copy: all
// questions stay in active.
var previous *Cache

// Restart records the questions of a new program. Keep copies the record of a file that it takes from the old one. The
// checkers' questions stay, because errors that depend on them can.
func Restart() *Cache {
	previous = active
	active = &Cache{started: previous.started, known: make(map[question]int)}
	for _, r := range previous.records {
		if r.kind == checkedExists {
			active.add(r.question, r.answer, r.identity)
		}
	}
	return active
}

func Keep(path string) bool {
	from := previous
	if from == nil {
		from = active
	}
	q := question{kind: readFile, path: path}
	i, ok := from.known[q]
	if !ok || from.records[i].answer == "" {
		// Not read before, or gone since.
		return false
	}
	if from != active {
		active.add(q, from.records[i].answer, from.records[i].identity)
	}
	return true
}

// Active returns the cache that this process records in.
func Active() *Cache { return active }

// Find returns the output and exit code of an earlier run that this one would repeat.
func (c *Cache) Find() (output string, code int, ok bool) {
	if c == nil {
		return "", 0, false
	}
	entry, ok := host.ReadFile(c.file)
	if !ok {
		return "", 0, false
	}
	entry, ok = Unseal(entry)
	if !ok {
		return "", 0, false
	}
	d := &decoder{text: entry}
	if d.next() != c.key {
		return "", 0, false
	}
	output = d.next()
	code = d.number()
	started := d.number()
	for len(d.text) > 0 {
		r := d.record()
		if r.kind == readFile && r.identity != "" {
			identity, changed, ok := host.Stat(r.path)
			if ok && identity == r.identity && changed < started-timeStep {
				continue
			}
		}
		if answer, _ := ask(r.question); answer != r.answer {
			return "", 0, false
		}
	}
	return output, code, !d.failed
}

// Forked marks the point where other processes continue with a copy of the cache.
func Forked() {
	if active != nil {
		active.forked = len(active.records)
	}
}

// Added returns what this process recorded since Forked, for Merge in the process that stores the result.
func (c *Cache) Added() string { return c.addedSince(c.forked) }

func (c *Cache) addedSince(count int) string {
	e := &encoder{}
	if c.unsafe {
		e.number(0)
	} else {
		e.number(1)
	}
	e.records(c.records[count:])
	return e.String()
}

// Merge adds what another process recorded.
func (c *Cache) Merge(added string) {
	d := &decoder{text: added}
	if d.number() == 0 {
		c.unsafe = true
	}
	for len(d.text) > 0 {
		r := d.record()
		c.add(r.question, r.answer, r.identity)
	}
	c.unsafe = c.unsafe || d.failed
}

// Store keeps the result of this run.
func (c *Cache) Store(output string, code int) {
	if c == nil || c.unsafe {
		return
	}
	e := &encoder{}
	e.text(c.key)
	e.text(output)
	e.number(code)
	e.number(c.started)
	e.records(c.records)
	entry := e.String()
	// A reader that sees part of the file finds that the hash is wrong.
	host.WriteFile(c.file, Seal(entry))
}

// ask returns a text that stands for the answer, and the answer of readFile and realpath.
func ask(q question) (answer string, result string) {
	switch q.kind {
	case readFile:
		if data, ok := host.ReadFile(q.path); ok {
			return fingerprint(data), data
		}
	case isDir:
		if host.IsDir(q.path) {
			return "1", ""
		}
	case fileExists, checkedExists:
		if host.FileExists(q.path) {
			return "1", ""
		}
	case listDir:
		if names, ok := host.ListDir(q.path); ok {
			return describe(names), ""
		}
	case realpath:
		if resolved, ok := host.Realpath(q.path); ok {
			return "=" + resolved, resolved
		}
	}
	return "", ""
}

func describe(names []string) string {
	e := &encoder{}
	for _, name := range names {
		e.text(name)
	}
	return "=" + fingerprint(e.String())
}

func (c *Cache) add(q question, answer string, identity string) {
	if i, ok := c.known[q]; ok {
		if c.records[i].answer != answer {
			// The file system changes while the compiler runs.
			c.unsafe = true
		}
		return
	}
	c.known[q] = len(c.records)
	c.records = append(c.records, record{question: q, answer: answer, identity: identity})
}

func ReadFile(path string) (string, bool) {
	if active == nil {
		return host.ReadFile(path)
	}
	// Before reading: if the file changes in between, the identity is the old one and the next run compares the text.
	identity, _, _ := host.Stat(path)
	q := question{kind: readFile, path: path}
	answer, data := ask(q)
	active.add(q, answer, identity)
	return data, answer != ""
}

// Checked records the answer to a checker's question whether a file exists.
func Checked(path string, exists bool) {
	if active == nil || !strings.HasPrefix(path, "/") {
		return
	}
	answer := ""
	if exists {
		answer = "1"
	}
	active.add(question{kind: checkedExists, path: path}, answer, "")
}

func IsDir(path string) bool { return exists(isDir, path) }

func FileExists(path string) bool { return exists(fileExists, path) }

func exists(kind kind, path string) bool {
	q := question{kind: kind, path: path}
	answer, _ := ask(q)
	if active != nil {
		active.add(q, answer, "")
	}
	return answer != ""
}

func ListDir(path string) ([]string, bool) {
	names, ok := host.ListDir(path)
	if active != nil {
		answer := ""
		if ok {
			answer = describe(names)
		}
		active.add(question{kind: listDir, path: path}, answer, "")
	}
	return names, ok
}

func Realpath(path string) (string, bool) {
	q := question{kind: realpath, path: path}
	answer, resolved := ask(q)
	if active != nil {
		active.add(q, answer, "")
	}
	return resolved, answer != ""
}

// Forget keeps this run's result out of the cache.
func Forget() {
	if active != nil {
		active.unsafe = true
	}
}

// WriteFile passes a file on. A run that writes files is not repeated from the cache, because they may be gone by then.
func WriteFile(path, data string) bool {
	Forget()
	return host.WriteFile(path, data)
}

// Seal adds a hash, so that Unseal can tell a whole file from part of one.
func Seal(text string) string { return fingerprint(text) + text }

func Unseal(text string) (string, bool) {
	if len(text) < 32 || fingerprint(text[32:]) != text[:32] {
		return "", false
	}
	return text[32:], true
}

// fingerprint returns 32 characters that depend on every byte and the length.
func fingerprint(text string) string {
	h := xxh3.Hash128([]byte(text))
	var out [32]byte
	const digits = "0123456789abcdef"
	for i := range 16 {
		out[15-i] = digits[h.Hi>>(4*i)&15]
		out[31-i] = digits[h.Lo>>(4*i)&15]
	}
	return string(out[:])
}

// The entry is a sequence of texts, each after its length.

type encoder struct{ strings.Builder }

func (e *encoder) text(s string) {
	e.WriteString(strconv.Itoa(len(s)))
	e.WriteByte(':')
	e.WriteString(s)
}

func (e *encoder) number(n int) { e.text(strconv.Itoa(n)) }

func (e *encoder) records(records []record) {
	for _, r := range records {
		e.number(int(r.kind))
		e.text(r.path)
		e.text(r.answer)
		e.text(r.identity)
	}
}

type decoder struct {
	text   string
	failed bool
}

func (d *decoder) next() string {
	size, rest, _ := strings.Cut(d.text, ":")
	n, err := strconv.Atoi(size)
	if err != nil || n < 0 || n > len(rest) {
		d.text = ""
		d.failed = true
		return ""
	}
	d.text = rest[n:]
	return rest[:n]
}

func (d *decoder) record() record {
	r := record{}
	r.kind = kind(d.number())
	r.path = d.next()
	r.answer = d.next()
	r.identity = d.next()
	return r
}

func (d *decoder) number() int {
	n, err := strconv.Atoi(d.next())
	d.failed = d.failed || err != nil
	return n
}
