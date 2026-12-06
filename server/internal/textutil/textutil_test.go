package textutil

import (
	"reflect"
	"testing"
)

func TestSplitSentences(t *testing.T) {
	cases := []struct {
		name string
		in   string
		want []string
	}{
		{"single", "A pawn moves one square at a time.", []string{"A pawn moves one square at a time."}},
		{"two", "It is small. It still crosses the board!", []string{"It is small.", "It still crosses the board!"}},
		{"no terminator", "no ending here", []string{"no ending here"}},
		{"question and quote", `He asked, "Is it idempotent?" She nodded.`, []string{`He asked, "Is it idempotent?"`, "She nodded."}},
		{"decimal and domain", "Latency is 3.5 ms at example.com today. Good.", []string{"Latency is 3.5 ms at example.com today.", "Good."}},
		{"abbreviation", "Dr. Smith met Mr. Lee. They talked.", []string{"Dr. Smith met Mr. Lee.", "They talked."}},
		{"e.g.", "Use a cache, e.g. Redis, for hot keys. It helps.", []string{"Use a cache, e.g. Redis, for hot keys.", "It helps."}},
		{"initials", "J. K. Rowling wrote it. Many read it.", []string{"J. K. Rowling wrote it.", "Many read it."}},
		{"ellipsis", "Wait... Then it worked.", []string{"Wait...", "Then it worked."}},
		{"lowercase after period", "It runs on v2. something else follows.", []string{"It runs on v2. something else follows."}},
		{"chinese", "卒子一次只走一格。却照样走到了对岸！", []string{"卒子一次只走一格。", "却照样走到了对岸！"}},
		{"whitespace", "  One.\n\nTwo.  ", []string{"One.", "Two."}},
		{"empty", "   ", nil},
	}
	for _, c := range cases {
		t.Run(c.name, func(t *testing.T) {
			if got := SplitSentences(c.in); !reflect.DeepEqual(got, c.want) {
				t.Errorf("SplitSentences(%q)\n got %q\nwant %q", c.in, got, c.want)
			}
		})
	}
}

func TestClean(t *testing.T) {
	cases := []struct{ name, in, want string }{
		{"tags", "<p>Hello <b>world</b>.</p>", "Hello world."},
		{"script", "Safe.<script>alert(1)</script> Still safe.", "Safe. Still safe."},
		{"comment", "A<!-- hidden -->B", "AB"},
		{"image", "See ![the diagram](https://x.test/a.png) here.", "See the diagram here."},
		{"generics survive", "Use Map<String, Int> and a < b.", "Use Map<String, Int> and a < b."},
		{"newlines", "One\r\n\r\n\r\n\r\nTwo  \n", "One\n\nTwo"},
		{"control chars", "A\x00B\x07C", "ABC"},
		{"markdown kept", "**bold** and `code`\n- item", "**bold** and `code`\n- item"},
	}
	for _, c := range cases {
		t.Run(c.name, func(t *testing.T) {
			if got := Clean(c.in); got != c.want {
				t.Errorf("Clean(%q) = %q, want %q", c.in, got, c.want)
			}
		})
	}
}

func TestParseBlocks(t *testing.T) {
	body := "# Title\n\nFirst line\nsame paragraph. Second sentence.\n\n- one\n- two\n\n1. first\n2) second"
	got := ParseBlocks(body)
	want := []Block{
		{Type: "heading", Level: 1, Text: "Title", Sentences: []string{"Title"}},
		{Type: "paragraph", Text: "First line same paragraph. Second sentence.", Sentences: []string{"First line same paragraph.", "Second sentence."}},
		{Type: "list_item", Text: "one", Sentences: []string{"one"}},
		{Type: "list_item", Text: "two", Sentences: []string{"two"}},
		{Type: "list_item", Ordered: true, Text: "first", Sentences: []string{"first"}},
		{Type: "list_item", Ordered: true, Text: "second", Sentences: []string{"second"}},
	}
	if !reflect.DeepEqual(got, want) {
		t.Errorf("ParseBlocks\n got %+v\nwant %+v", got, want)
	}
}

func TestAttachTranslation(t *testing.T) {
	blocks := ParseBlocks("One.\n\nTwo.")
	if !AttachTranslation(blocks, "一。\n\n二。") {
		t.Fatal("expected translation to align")
	}
	if blocks[0].Zh != "一。" || blocks[1].Zh != "二。" {
		t.Errorf("unexpected alignment: %+v", blocks)
	}
	blocks = ParseBlocks("One.\n\nTwo.")
	if AttachTranslation(blocks, "只有一段。") {
		t.Error("translation with a different block count must not align")
	}
	if blocks[0].Zh != "" {
		t.Error("blocks must stay untouched when alignment fails")
	}
}
