// Package fmt formats the values and verbs that reachable compiler code uses, without reflection. A named type must have
// a String or Error method to be formatted, and a named integer must be converted for %d; other values print as "?".
package fmt

import (
	"strconv"

	"github.com/microsoft/TypeScript/tsc/internal/goosert/io"
)

type Stringer interface{ String() string }

type wrapped struct {
	text  string
	cause error
}

func (e *wrapped) Error() string { return e.text }
func (e *wrapped) Unwrap() error { return e.cause }

func Errorf(format string, args ...any) error {
	e := &wrapped{text: Sprintf(format, args...)}
	for _, arg := range args {
		if cause, ok := arg.(error); ok {
			e.cause = cause
		}
	}
	return e
}

func text(arg any) string {
	switch arg := arg.(type) {
	case nil:
		return "<nil>"
	case string:
		return arg
	case error:
		return arg.Error()
	case Stringer:
		return arg.String()
	case bool:
		if arg {
			return "true"
		}
		return "false"
	case float64:
		return strconv.FormatFloat(arg, 'g', -1, 64)
	}
	if n, ok := integer(arg); ok {
		return strconv.FormatInt(n, 10)
	}
	return "?"
}

func integer(arg any) (int64, bool) {
	switch arg := arg.(type) {
	case int:
		return int64(arg), true
	case int32:
		return int64(arg), true
	case int64:
		return arg, true
	case uint8:
		return int64(arg), true
	case uint32:
		return int64(arg), true
	case uint64:
		return int64(arg), true
	}
	return 0, false
}

// Sprintf supports %s %v %w %d %q %c %x and %%, and a width in digits or as *. It pads with zeros if the
// width starts with one, otherwise with spaces.
func Sprintf(format string, args ...any) string {
	out := make([]byte, 0, len(format)+16*len(args))
	next := 0
	for i := 0; i < len(format); i++ {
		if format[i] != '%' {
			out = append(out, format[i])
			continue
		}
		i++
		width, padding := 0, byte(' ')
		if i < len(format) && format[i] == '0' {
			padding = '0'
		}
		if i < len(format) && format[i] == '*' && next < len(args) {
			n, _ := integer(args[next])
			width = int(n)
			next++
			i++
		}
		for i < len(format) && (format[i] == '#' || '0' <= format[i] && format[i] <= '9') {
			if format[i] != '#' {
				width = width*10 + int(format[i]-'0')
			}
			i++
		}
		if i == len(format) {
			break
		}
		if format[i] == '%' {
			out = append(out, '%')
			continue
		}
		if next == len(args) {
			out = append(out, "%!(MISSING)"...)
			continue
		}
		arg := args[next]
		next++
		n, isInteger := integer(arg)
		piece := ""
		switch format[i] {
		case 'q':
			piece = strconv.Quote(text(arg))
		case 'c':
			piece = string(rune(n))
		case 'x':
			piece = strconv.FormatInt(n, 16)
		case 'd':
			if isInteger {
				piece = strconv.FormatInt(n, 10)
			} else {
				piece = "?"
			}
		default:
			piece = text(arg)
		}
		for n := len(piece); n < width; n++ {
			out = append(out, padding)
		}
		out = append(out, piece...)
	}
	return string(out)
}

func Sprint(args ...any) string {
	out := ""
	previousString := true
	for i, arg := range args {
		_, isString := arg.(string)
		if i > 0 && !isString && !previousString {
			out += " "
		}
		out += text(arg)
		previousString = isString
	}
	return out
}

func Fprint(w io.Writer, args ...any) { _, _ = w.WriteString(Sprint(args...)) }

func Fprintf(w io.Writer, format string, args ...any) { _, _ = w.WriteString(Sprintf(format, args...)) }

func Fprintln(w io.Writer, args ...any) {
	out := ""
	for i, arg := range args {
		if i > 0 {
			out += " "
		}
		out += text(arg)
	}
	_, _ = w.WriteString(out + "\n")
}
