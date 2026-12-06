// Package dict 是查词用的纯文本处理：规整输入、词形还原的候选、解析 ECDICT 的词形字段。
package dict

import (
	"strings"
	"unicode"
)

// Normalize 把用户点到的词规整成可以查的形式：去掉两端的标点，统一撇号，去掉所有格。
// 大小写保持不变，由查询方决定怎么比。
func Normalize(s string) string {
	s = strings.NewReplacer("’", "'", "‘", "'", "‐", "-", "‑", "-").Replace(strings.TrimSpace(s))
	s = strings.TrimFunc(s, func(r rune) bool { return !unicode.IsLetter(r) && !unicode.IsDigit(r) })
	for _, suffix := range []string{"'s", "'S"} {
		if len(s) > len(suffix) && strings.HasSuffix(s, suffix) {
			s = s[:len(s)-len(suffix)]
		}
	}
	return strings.Join(strings.Fields(s), " ")
}

// Candidates 给出一个小写单词可能的原形，按可能性从高到低。
// 只在词典里查不到这个词本身时用：规则很粗，靠「查得到才算数」来过滤。
func Candidates(w string) []string {
	var out []string
	seen := map[string]bool{w: true}
	add := func(c string) {
		if len(c) >= 2 && !seen[c] {
			seen[c] = true
			out = append(out, c)
		}
	}
	// 常见缩写
	for _, suffix := range []string{"n't", "'ll", "'re", "'ve", "'d", "'m"} {
		if strings.HasSuffix(w, suffix) {
			add(strings.TrimSuffix(w, suffix))
		}
	}
	undouble := func(stem string) string {
		n := len(stem)
		if n >= 3 && stem[n-1] == stem[n-2] && !strings.ContainsRune("aeiou", rune(stem[n-1])) {
			return stem[:n-1]
		}
		return ""
	}
	switch {
	case strings.HasSuffix(w, "ies"):
		add(w[:len(w)-3] + "y")
		add(w[:len(w)-1])
	case strings.HasSuffix(w, "es"):
		add(w[:len(w)-2])
		add(w[:len(w)-1])
	case strings.HasSuffix(w, "s") && !strings.HasSuffix(w, "ss"):
		add(w[:len(w)-1])
	}
	switch {
	case strings.HasSuffix(w, "ied"):
		add(w[:len(w)-3] + "y")
	case strings.HasSuffix(w, "ed"):
		stem := w[:len(w)-2]
		add(stem)
		add(stem + "e")
		if u := undouble(stem); u != "" {
			add(u)
		}
	}
	if strings.HasSuffix(w, "ing") {
		stem := w[:len(w)-3]
		add(stem)
		add(stem + "e")
		if u := undouble(stem); u != "" {
			add(u)
		}
		if strings.HasSuffix(stem, "y") {
			add(stem[:len(stem)-1] + "ie") // lying → lie
		}
	}
	switch {
	case strings.HasSuffix(w, "iest"):
		add(w[:len(w)-4] + "y")
	case strings.HasSuffix(w, "est"):
		stem := w[:len(w)-3]
		add(stem)
		add(stem + "e")
		if u := undouble(stem); u != "" {
			add(u)
		}
	}
	switch {
	case strings.HasSuffix(w, "ier"):
		add(w[:len(w)-3] + "y")
	case strings.HasSuffix(w, "er"):
		stem := w[:len(w)-2]
		add(stem)
		add(stem + "e")
		if u := undouble(stem); u != "" {
			add(u)
		}
	}
	if strings.HasSuffix(w, "ly") {
		add(w[:len(w)-2])
	}
	// 连字符词：查不到整体时退到最后一段（high-cardinality → cardinality）
	if i := strings.LastIndexByte(w, '-'); i > 0 && i < len(w)-1 {
		add(w[i+1:])
	}
	return out
}

// formNames 把 ECDICT 的词形代码换成可读的名字。
var formNames = map[string]string{
	"p": "past", "d": "done", "i": "ing", "3": "third",
	"r": "comparative", "t": "superlative", "s": "plural",
}

// ParseExchange 解析 ECDICT 的 exchange 字段，如 "p:ran/d:run/i:running/3:runs/0:run/1:i"。
// 返回这个词自己的各种变形，和它的原形（它本身就是原形时为空）。
func ParseExchange(exchange string) (forms map[string]string, lemma string) {
	for _, part := range strings.Split(exchange, "/") {
		code, value, ok := strings.Cut(part, ":")
		if !ok || value == "" {
			continue
		}
		if code == "0" {
			lemma = value
			continue
		}
		if name, known := formNames[code]; known {
			if forms == nil {
				forms = map[string]string{}
			}
			forms[name] = value
		}
	}
	return forms, lemma
}

// Lines 把 ECDICT 字段里的多行内容拆成行。原始数据用字面的 \n 表示换行。
func Lines(s string) []string {
	var out []string
	for _, line := range strings.Split(strings.ReplaceAll(s, `\n`, "\n"), "\n") {
		if line = strings.TrimSpace(line); line != "" {
			out = append(out, line)
		}
	}
	return out
}
