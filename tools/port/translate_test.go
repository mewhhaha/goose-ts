package main

import (
	"go/types"
	"strings"
	"testing"
)

func TestWordSamples(t *testing.T) {
	plain, profile := heapSource(false), heapSource(true)
	if strings.Contains(plain, "wt_word_sample") || !strings.Contains(profile, "wt_word_sample") {
		t.Fatal("only a profiling build should import the observer")
	}
	if strings.Count(profile, "\n    word_request(n);") != 2 || strings.Contains(plain, "\n    word_request(n);") {
		t.Fatal("expected to sample new words and successful extensions only in a profiling build")
	}
}

func TestFunctionTagsPerSignature(t *testing.T) {
	tr := newTranslator(nil)
	tr.reset()
	sig := func(result types.BasicKind) *types.Signature {
		results := types.NewTuple(types.NewVar(0, nil, "", types.Typ[result]))
		return types.NewSignatureType(nil, nil, nil, nil, results, false)
	}
	for i, v := range []struct {
		kind types.BasicKind
		key  string
		want int
	}{
		{types.Int, "a", 1},
		{types.Bool, "a", 1},
		{types.Int, "b", 2},
		{types.Int, "a", 1},
		{types.Bool, "c", 2},
	} {
		if got := tr.value(sig(v.kind), v.key, v.key, nil); got != v.want {
			t.Fatalf("case %d: tag %d, want %d", i, got, v.want)
		}
	}
	if tr.valueCount != 4 {
		t.Errorf("registered %d function values, want 4", tr.valueCount)
	}
}
