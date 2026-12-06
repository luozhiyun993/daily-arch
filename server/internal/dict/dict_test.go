package dict

import (
	"reflect"
	"slices"
	"testing"
)

func TestNormalize(t *testing.T) {
	cases := map[string]string{
		"  running, ":      "running",
		"“Hello”":          "Hello",
		"shortener’s":      "shortener",
		"don’t":            "don't",
		"(idempotent).":    "idempotent",
		"high‑cardinality": "high-cardinality",
		"look   up":        "look up",
		"...":              "",
		"3D":               "3D",
	}
	for in, want := range cases {
		if got := Normalize(in); got != want {
			t.Errorf("Normalize(%q) = %q, want %q", in, got, want)
		}
	}
}

func TestCandidates(t *testing.T) {
	cases := map[string]string{
		"moves": "move", "boxes": "box", "cities": "city", "stopped": "stop", "created": "create",
		"running": "run", "making": "make", "lying": "lie", "tried": "try", "bigger": "big",
		"happiest": "happy", "quickly": "quick", "doesn't": "does", "high-cardinality": "cardinality",
		"retries": "retry", "walked": "walk", "largest": "large",
	}
	for in, want := range cases {
		if got := Candidates(in); !slices.Contains(got, want) {
			t.Errorf("Candidates(%q) = %v, want it to contain %q", in, got, want)
		}
	}
	if got := Candidates("glass"); slices.Contains(got, "glas") {
		t.Errorf("Candidates(glass) = %v, should not strip the s of a double s", got)
	}
}

func TestParseExchange(t *testing.T) {
	forms, lemma := ParseExchange("p:ran/d:run/i:running/3:runs")
	want := map[string]string{"past": "ran", "done": "run", "ing": "running", "third": "runs"}
	if !reflect.DeepEqual(forms, want) || lemma != "" {
		t.Errorf("got %v %q", forms, lemma)
	}
	forms, lemma = ParseExchange("0:run/1:i")
	if forms != nil || lemma != "run" {
		t.Errorf("got %v %q", forms, lemma)
	}
	if forms, lemma = ParseExchange(""); forms != nil || lemma != "" {
		t.Errorf("empty: got %v %q", forms, lemma)
	}
}

func TestLines(t *testing.T) {
	got := Lines(`n. 奔跑\nvi. 跑, 运转\n`)
	if !reflect.DeepEqual(got, []string{"n. 奔跑", "vi. 跑, 运转"}) {
		t.Errorf("got %q", got)
	}
}
