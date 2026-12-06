// Package textutil 处理推送进来的文本：清洗、分句、把受限 Markdown 拆成块。
package textutil

import (
	"regexp"
	"strings"
	"unicode"
)

var (
	commentRe     = regexp.MustCompile(`(?s)<!--.*?-->`)
	scriptStyleRe = regexp.MustCompile(`(?is)<(script|style)\b[^>]*>.*?</(script|style)\s*>`)
	// 只去掉已知的 HTML 标签，避免误伤正文里的 Map<String, Int> 这类写法。
	tagRe        = regexp.MustCompile(`(?i)</?(a|abbr|article|aside|audio|b|blockquote|body|br|button|canvas|center|div|em|embed|figure|font|footer|form|h[1-6]|head|header|hr|html|i|iframe|img|input|label|li|link|main|meta|nav|object|ol|p|pre|script|section|small|source|span|strong|style|sub|sup|svg|table|tbody|td|th|thead|tr|u|ul|video)\b[^>]*>`)
	imageRe      = regexp.MustCompile(`!\[([^\]]*)\]\([^)]*\)`)
	blankLinesRe = regexp.MustCompile(`\n{3,}`)
	headingRe    = regexp.MustCompile(`^(#{1,6})\s+(.*)$`)
	bulletRe     = regexp.MustCompile(`^[-*+]\s+(.*)$`)
	orderedRe    = regexp.MustCompile(`^\d{1,3}[.)]\s+(.*)$`)
)

// Clean 把推送的文本规整成可以入库的样子：统一换行，去掉 HTML、图片和控制字符。
func Clean(s string) string {
	s = strings.ReplaceAll(s, "\r\n", "\n")
	s = strings.ReplaceAll(s, "\r", "\n")
	s = commentRe.ReplaceAllString(s, "")
	s = scriptStyleRe.ReplaceAllString(s, "")
	s = tagRe.ReplaceAllString(s, "")
	s = imageRe.ReplaceAllString(s, "$1")
	s = strings.Map(func(r rune) rune {
		if r == '\n' || r == '\t' {
			return r
		}
		if unicode.IsControl(r) {
			return -1
		}
		return r
	}, s)
	lines := strings.Split(s, "\n")
	for i, line := range lines {
		lines[i] = strings.TrimRightFunc(line, unicode.IsSpace)
	}
	s = strings.Join(lines, "\n")
	s = blankLinesRe.ReplaceAllString(s, "\n\n")
	return strings.TrimSpace(s)
}

// 句号后面不断句的缩写（小写、不含末尾的点）。
var abbreviations = map[string]bool{
	"mr": true, "mrs": true, "ms": true, "dr": true, "prof": true, "sr": true, "jr": true,
	"st": true, "vs": true, "e.g": true, "i.e": true, "fig": true, "inc": true, "ltd": true,
	"u.s": true, "u.k": true,
}

func isTerminator(r rune) bool {
	return r == '.' || r == '!' || r == '?' || r == '。' || r == '！' || r == '？'
}

// endsWithAbbreviation 判断句点前的那个词是不是缩写或单个大写字母（人名首字母）。
func endsWithAbbreviation(rs []rune) bool {
	i := len(rs)
	for i > 0 && (unicode.IsLetter(rs[i-1]) || rs[i-1] == '.') {
		i--
	}
	word := string(rs[i:])
	if word == "" {
		return false
	}
	if len([]rune(word)) == 1 && unicode.IsUpper([]rune(word)[0]) {
		return true
	}
	return abbreviations[strings.ToLower(word)]
}

// SplitSentences 把一段文字拆成句子。客户端按句朗读和长按选句都基于它。
//
// 规则是保守的：拿不准时不断句，宁可句子长一点，也不把一句话拆碎。
func SplitSentences(s string) []string {
	rs := []rune(strings.Join(strings.Fields(s), " "))
	var out []string
	start := 0
	for i := 0; i < len(rs); i++ {
		c := rs[i]
		if !isTerminator(c) {
			continue
		}
		j := i + 1
		for j < len(rs) && isTerminator(rs[j]) {
			j++
		}
		for j < len(rs) && strings.ContainsRune(`"'”’)]」』`, rs[j]) {
			j++
		}
		cjk := c == '。' || c == '！' || c == '？'
		if j < len(rs) && !cjk {
			if rs[j] != ' ' { // 3.5、example.com、U.S.A
				i = j - 1
				continue
			}
			if c == '.' && j == i+1 && endsWithAbbreviation(rs[start:i]) {
				i = j - 1
				continue
			}
			if j+1 < len(rs) && unicode.IsLower(rs[j+1]) { // 句点后面接小写，多半不是句末
				i = j - 1
				continue
			}
		}
		if sentence := strings.TrimSpace(string(rs[start:j])); sentence != "" {
			out = append(out, sentence)
		}
		start = j
		i = j - 1
	}
	if tail := strings.TrimSpace(string(rs[start:])); tail != "" {
		out = append(out, tail)
	}
	return out
}

// Block 是正文的一个块：标题、段落或列表项。
type Block struct {
	Type      string   `json:"type"` // heading | paragraph | list_item
	Level     int      `json:"level,omitempty"`
	Ordered   bool     `json:"ordered,omitempty"`
	Text      string   `json:"text"`
	Zh        string   `json:"zh,omitempty"`
	Sentences []string `json:"sentences"`
}

// ParseBlocks 把受限 Markdown 正文拆成块，并给每块分好句。
//
// 只识别标题、列表和段落；加粗、行内代码这些行内标记原样留在文字里，由客户端渲染。
func ParseBlocks(body string) []Block {
	var blocks []Block
	var para []string
	flush := func() {
		if len(para) == 0 {
			return
		}
		text := strings.Join(para, " ")
		blocks = append(blocks, Block{Type: "paragraph", Text: text, Sentences: SplitSentences(text)})
		para = nil
	}
	for _, line := range strings.Split(body, "\n") {
		line = strings.TrimSpace(line)
		switch {
		case line == "":
			flush()
		case headingRe.MatchString(line):
			flush()
			m := headingRe.FindStringSubmatch(line)
			text := strings.TrimSpace(strings.TrimRight(m[2], "#"))
			blocks = append(blocks, Block{Type: "heading", Level: len(m[1]), Text: text, Sentences: []string{text}})
		case bulletRe.MatchString(line):
			flush()
			text := bulletRe.FindStringSubmatch(line)[1]
			blocks = append(blocks, Block{Type: "list_item", Text: text, Sentences: SplitSentences(text)})
		case orderedRe.MatchString(line):
			flush()
			text := orderedRe.FindStringSubmatch(line)[1]
			blocks = append(blocks, Block{Type: "list_item", Ordered: true, Text: text, Sentences: SplitSentences(text)})
		default:
			para = append(para, line)
		}
	}
	flush()
	return blocks
}

// AttachTranslation 把中文译文按块对齐。只有块数完全一致时才对齐，否则返回 false，
// 由客户端把译文整体显示。
func AttachTranslation(blocks []Block, zh string) bool {
	zhBlocks := ParseBlocks(zh)
	if len(zhBlocks) != len(blocks) || len(blocks) == 0 {
		return false
	}
	for i := range blocks {
		blocks[i].Zh = zhBlocks[i].Text
	}
	return true
}

// WordCount 数英文词数。
func WordCount(s string) int { return len(strings.Fields(s)) }
