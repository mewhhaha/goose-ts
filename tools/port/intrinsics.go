package main

import (
	"embed"
	"go/ast"
	"go/types"
	"strings"
)

//go:embed runtime.goose
var runtimeText string

//go:embed heap.goose
var heapText string

//go:embed allocations.goose
var allocationText string

// Only profiling builds import the observer and update allocation counters.
func heapSource(profile bool) string {
	if profile {
		return allocationText + "\n" + strings.ReplaceAll(heapText, "// profile: ", "")
	}
	return heapText
}

//go:embed templates.goose
var templateText string

// Files that replace standard ones whose bodies need reflection or the runtime.
//
//go:embed overlay
var overlayFiles embed.FS

type intrinsic func(f *function, call *ast.CallExpr, args []string, targs []types.Type) string

// named calls a function of the Goose runtime with the same arguments.
func named(name string) intrinsic {
	return func(_ *function, _ *ast.CallExpr, args []string, _ []types.Type) string {
		return name + "(" + strings.Join(args, ", ") + ")"
	}
}

// same leaves out a conversion between a pointer and its number.
func same(_ *function, _ *ast.CallExpr, args []string, _ []types.Type) string { return args[0] }

// generic calls the function of the same package that takes the element type of the last pointer or slice among the
// first two parameters, which the original takes as a value of any type.
func generic(name string) intrinsic {
	return func(f *function, x *ast.CallExpr, args []string, _ []types.Type) string {
		if x == nil {
			return f.errorf(nil, "%s used as a value", name)
		}
		at := 0
		if name == "portAs" {
			at = 1
		}
		var elem types.Type
		switch u := types.Unalias(f.typ(x.Args[at])).Underlying().(type) {
		case *types.Slice:
			elem = u.Elem()
		case *types.Pointer:
			elem = u.Elem()
		default:
			return f.errorf(x, "%s of %s", name, u)
		}
		args[at] = f.expr(x.Args[at])
		called := f.static(x.Fun)
		fn, ok := called.Pkg().Scope().Lookup(name).(*types.Func)
		if !ok {
			return f.errorf(x, "no replacement %s", name)
		}
		return f.callee(f.t.want(fn, []types.Type{elem}, nil)) + "(" + strings.Join(args, ", ") + ")"
	}
}

// intrinsics replaces functions whose Go bodies are assembly, unsafe or slower than the Goose equivalent.
var intrinsics map[string]intrinsic

func init() {
	intrinsics = map[string]intrinsic{
		"math.Sqrt":            named("sqrt"),
		"math.sqrt":            named("sqrt"),
		"math.Floor":           named("floor"),
		"math.Ceil":            named("ceil"),
		"math.Trunc":           named("trunc"),
		"math.Float64bits":     named("bits_of_f64"),
		"math.Float64frombits": named("f64_of_bits"),
		"math.Float32bits":     named("bits_of_f32"),
		"math.Float32frombits": named("f32_of_bits"),

		"internal/strconv.float64bits":     named("bits_of_f64"),
		"internal/strconv.float64frombits": named("f64_of_bits"),
		"internal/strconv.float32bits":     named("bits_of_f32"),
		"internal/strconv.float32frombits": named("f32_of_bits"),
		"math/bits.LeadingZeros64":         named("leading_zeros"),
		"math/bits.TrailingZeros64":        named("trailing_zeros"),
		"math/bits.OnesCount64":            named("ones_count"),
		"math/bits.TrailingZeros32": func(_ *function, _ *ast.CallExpr, a []string, _ []types.Type) string {
			return "trailing_zeros((" + a[0] + " as u64) | 4294967296)"
		},
		"math/bits.OnesCount32": func(_ *function, _ *ast.CallExpr, a []string, _ []types.Type) string {
			return "ones_count(" + a[0] + " as u64)"
		},
		"math/bits.Len64": func(_ *function, _ *ast.CallExpr, a []string, _ []types.Type) string {
			return "(64 - leading_zeros(" + a[0] + "))"
		},

		"internal/bytealg.IndexByteString":     named("text_index_byte"),
		"internal/bytealg.IndexByte":           named("bytes_index_byte"),
		"internal/bytealg.LastIndexByteString": named("text_last_index_byte"),
		"internal/bytealg.CountString":         named("text_count_byte"),
		"internal/bytealg.Compare":             named("compare_bytes"),
		"internal/bytealg.CompareString":       named("compare_text"),
		"internal/bytealg.Equal":               named("equal_bytes"),
		"internal/bytealg.MakeNoZero": func(_ *function, _ *ast.CallExpr, a []string, _ []types.Type) string {
			return "slice_new(HEAP, " + a[0] + ", " + a[0] + ")"
		},
		"strings.Index":                named("text_index"),
		"strings.IndexByte":            named("text_index_byte"),
		"strings.IndexAny":             named("text_index_any"),
		"strings.TrimLeft":             named("text_trim_left"),
		"strings.HasPrefix":            named("text_has_prefix"),
		"strings.HasSuffix":            named("text_has_suffix"),
		"strings.Compare":              named("compare_text"),
		"internal/stringslite.Index":   named("text_index"),
		"(*strings.Builder).copyCheck": func(*function, *ast.CallExpr, []string, []types.Type) string { return "do_nothing()" },
		"strings.Clone":                func(_ *function, _ *ast.CallExpr, a []string, _ []types.Type) string { return a[0] },
		"internal/stringslite.Clone":   func(_ *function, _ *ast.CallExpr, a []string, _ []types.Type) string { return a[0] },
		"sort.Slice":                   generic("portSlice"),
		"sort.SliceStable":             generic("portSliceStable"),
		"sort.SliceIsSorted":           generic("portSliceIsSorted"),
		"errors.As":                    generic("portAs"),
		// Upstream allocates nodes in chunks to help its collector. The arrays do that already.
		"(*github.com/microsoft/TypeScript/tsc/internal/core.Arena[T]).New": func(f *function, _ *ast.CallExpr, a []string, targs []types.Type) string {
			return f.t.create(targs[0], f.typed(targs[0], f.t.zero(targs[0])))
		},
		"(*github.com/microsoft/TypeScript/tsc/internal/core.Arena[T]).NewSlice": func(f *function, _ *ast.CallExpr, a []string, targs []types.Type) string {
			return "slice_exact(" + f.t.arena(targs[0]) + ", " + a[1] + ")"
		},
		"github.com/microsoft/TypeScript/tsc/internal/goosert/maphash.String": func(_ *function, _ *ast.CallExpr, a []string, _ []types.Type) string {
			return "hash_value(" + a[1] + ")"
		},
		"github.com/microsoft/TypeScript/tsc/internal/goosert/words.Of":           same,
		"github.com/microsoft/TypeScript/tsc/internal/goosert/words.At":           same,
		"github.com/microsoft/TypeScript/tsc/internal/goosert/words.Publish":      named("publish"),
		"github.com/microsoft/TypeScript/tsc/internal/goosert/words.PublishMap":   named("publish"),
		"github.com/microsoft/TypeScript/tsc/internal/goosert/words.PublishSlice": named("publish_slice"),
		"github.com/microsoft/TypeScript/tsc/internal/goosert/words.Claim":        named("claim"),
		"github.com/microsoft/TypeScript/tsc/internal/goosert/words.Finish":       named("finish"),
		"github.com/microsoft/TypeScript/tsc/internal/goosert/words.Await":        named("await_word"),
		"github.com/microsoft/TypeScript/tsc/internal/goosert/words.AwaitNonZero": named("await_nonzero"),
		"github.com/microsoft/TypeScript/tsc/internal/goosert/words.Take":         named("take"),
		"github.com/microsoft/TypeScript/tsc/internal/goosert/words.Or":           named("or_word"),
		"github.com/microsoft/TypeScript/tsc/internal/goosert/words.Intern": func(f *function, x *ast.CallExpr, a []string, targs []types.Type) string {
			m := types.Unalias(f.typ(x.Args[0])).Underlying().(*types.Map)
			return "map_intern(" + f.t.entries(m) + ", " + strings.Join(a, ", ") + ")"
		},
		"github.com/microsoft/TypeScript/tsc/internal/goosert/words.Own":  named("map_own"),
		"github.com/microsoft/TypeScript/tsc/internal/goosert/words.Give": named("give_own_words"),
		"github.com/microsoft/TypeScript/tsc/internal/goosert/words.Reserve": func(f *function, x *ast.CallExpr, a []string, targs []types.Type) string {
			m := types.Unalias(f.typ(x.Args[0])).Underlying().(*types.Map)
			return "map_reserve(" + f.t.entries(m) + ", " + a[0] + ", (" + a[1] + ") as! u32)"
		},
		"github.com/microsoft/TypeScript/tsc/internal/goosert/textscan.CommentEnd":            named("text_comment_end"),
		"github.com/microsoft/TypeScript/tsc/internal/goosert/textscan.Equal":                 named("text_same_fast"),
		"github.com/microsoft/TypeScript/tsc/internal/goosert/textscan.Equal16":               named("text_same_16"),
		"github.com/microsoft/TypeScript/tsc/internal/goosert/textscan.HalfAt":                named("text_half_at"),
		"github.com/microsoft/TypeScript/tsc/internal/goosert/textscan.WordAt":                named("text_word_at"),
		"github.com/microsoft/TypeScript/tsc/internal/goosert/textscan.IdentifierEnd":         named("text_identifier_end"),
		"github.com/microsoft/TypeScript/tsc/internal/goosert/textscan.IdentifierEndAt":       named("text_identifier_end_at"),
		"github.com/microsoft/TypeScript/tsc/internal/goosert/textscan.IdentFastK":            named("text_ident_fast_k"),
		"github.com/microsoft/TypeScript/tsc/internal/goosert/textscan.IsPlainRelativePath":   named("text_is_plain_relative_path"),
		"github.com/microsoft/TypeScript/tsc/internal/goosert/textscan.LastLineStart":         named("text_last_line_start"),
		"github.com/microsoft/TypeScript/tsc/internal/goosert/textscan.LineCommentEndAt":      named("text_line_comment_end_at"),
		"github.com/microsoft/TypeScript/tsc/internal/goosert/textscan.LowerASCII":            named("text_lower_ascii"),
		"github.com/microsoft/TypeScript/tsc/internal/goosert/textscan.PlainJSONString":       named("text_plain_json_string"),
		"github.com/microsoft/TypeScript/tsc/internal/goosert/textscan.SkipSpaces":            named("text_skip_spaces"),
		"github.com/microsoft/TypeScript/tsc/internal/goosert/textscan.SkipSpacesAt":          named("text_skip_spaces_at"),
		"github.com/microsoft/TypeScript/tsc/internal/goosert/textscan.SlashBeforeSlashOrDot": named("text_slash_before_slash_or_dot"),
		"github.com/microsoft/TypeScript/tsc/internal/goosert/textscan.StringEnd":             named("text_string_end"),
		"github.com/microsoft/TypeScript/tsc/internal/goosert/textscan.StringEndAt":           named("text_string_end_at"),
		"github.com/microsoft/TypeScript/tsc/internal/goosert/textscan.Until3":                named("text_until_3"),
		"github.com/microsoft/TypeScript/tsc/internal/goosert/textscan.UntilJSDocMark":        named("text_until_jsdoc_mark"),
		"maps.Clone": func(f *function, _ *ast.CallExpr, a []string, targs []types.Type) string {
			return "map_clone(" + f.t.entries(types.Unalias(targs[0]).Underlying().(*types.Map)) + ", " + a[0] + ")"
		},
	}
}
