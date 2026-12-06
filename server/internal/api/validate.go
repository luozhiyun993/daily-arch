package api

import (
	"net/url"
	"regexp"
	"strconv"
	"strings"
	"time"
	"unicode/utf8"

	"dailyarch/internal/textutil"
)

// 请求体的格式以 skills/daily-arch-push/SKILL.md 为准，这里的校验要和它保持一致。

type sourceIn struct {
	Name string  `json:"name"`
	URL  *string `json:"url"`
}

type glossaryIn struct {
	Term    string `json:"term"`
	Meaning string `json:"meaning"`
	Example string `json:"example"`
}

// commonIn 是一卒和日读共有的字段。
type commonIn struct {
	ExternalID string    `json:"external_id"`
	Level      string    `json:"level"`
	Zh         string    `json:"zh"`
	Source     *sourceIn `json:"source"`
	PublishAt  *string   `json:"publish_at"`
	Notify     *bool     `json:"notify"`
	Scope      string    `json:"scope"`
}

type briefIn struct {
	commonIn
	Text string `json:"text"`
}

type articleIn struct {
	commonIn
	Category string       `json:"category"`
	Title    string       `json:"title"`
	Body     string       `json:"body"`
	Glossary []glossaryIn `json:"glossary"`
}

// 以下三个类型是存进 contents.meta 的 JSON，读取时原样取出。

type sourceOut struct {
	Name string `json:"name,omitempty"`
	URL  string `json:"url,omitempty"`
}

type glossaryOut struct {
	Term    string `json:"term"`
	Meaning string `json:"meaning"`
	Example string `json:"example,omitempty"`
}

type contentMeta struct {
	Zh       string        `json:"zh,omitempty"`
	Source   *sourceOut    `json:"source,omitempty"`
	Glossary []glossaryOut `json:"glossary,omitempty"`
}

// parsedContent 是校验并清洗之后、可以入库的内容。
type parsedContent struct {
	ExternalID string
	Scope      string // 空表示没填，由令牌角色决定默认值
	PublishAt  *time.Time
	Category   *string
	Level      *string
	Title      *string
	Body       string
	Meta       contentMeta
	Notify     bool
}

const (
	maxBriefZh      = 1000
	maxTitle        = 200
	maxGlossary     = 50
	maxSourceName   = 100
	maxURL          = 500
	maxPublishAhead = 366 * 24 * time.Hour
)

var (
	externalIDRe = regexp.MustCompile(`^[A-Za-z0-9._:\-]{1,128}$`)
	categoryRe   = regexp.MustCompile(`^[a-z][a-z0-9_-]{0,31}$`)
	cefrLevels   = map[string]bool{"A1": true, "A2": true, "B1": true, "B2": true, "C1": true, "C2": true}
)

func itoa(i int) string { return strconv.Itoa(i) }

func tooLong(max int) string { return "too_long: max " + itoa(max) + " characters" }

// parseContent 校验一卒或日读的请求体。
// oversize 为 true 表示主体内容超长，调用方据此返回 413 而不是 400。
func (s *Server) parseContent(kind string, raw []byte) (p parsedContent, issues []Issue, oversize bool) {
	if kind == "brief" {
		var in briefIn
		if issues = decodeStrict(raw, &in); issues != nil {
			return p, issues, false
		}
		s.parseCommon(in.commonIn, false, maxBriefZh, &p, &issues)
		p.Body = textutil.Clean(in.Text)
		switch n := utf8.RuneCountInString(p.Body); {
		case n == 0:
			issues = append(issues, Issue{"text", "required"})
		case n > s.cfg.Limits.BriefMaxChars:
			issues = append(issues, Issue{"text", tooLong(s.cfg.Limits.BriefMaxChars)})
			oversize = true
		}
		return p, issues, oversize
	}

	var in articleIn
	if issues = decodeStrict(raw, &in); issues != nil {
		return p, issues, false
	}
	s.parseCommon(in.commonIn, true, 2*s.cfg.Limits.ArticleMaxChars, &p, &issues)

	category := strings.ToLower(strings.TrimSpace(in.Category))
	switch {
	case category == "":
		issues = append(issues, Issue{"category", "required"})
	case !categoryRe.MatchString(category):
		issues = append(issues, Issue{"category", "invalid: lowercase letters, digits, - and _, starting with a letter, max 32"})
	default:
		p.Category = &category
	}

	title := strings.Join(strings.Fields(textutil.Clean(in.Title)), " ")
	switch n := utf8.RuneCountInString(title); {
	case n == 0:
		issues = append(issues, Issue{"title", "required"})
	case n > maxTitle:
		issues = append(issues, Issue{"title", tooLong(maxTitle)})
	default:
		p.Title = &title
	}

	p.Body = textutil.Clean(in.Body)
	switch n := utf8.RuneCountInString(p.Body); {
	case n == 0:
		issues = append(issues, Issue{"body", "required"})
	case n > s.cfg.Limits.ArticleMaxChars:
		issues = append(issues, Issue{"body", tooLong(s.cfg.Limits.ArticleMaxChars)})
		oversize = true
	}

	if len(in.Glossary) > maxGlossary {
		issues = append(issues, Issue{"glossary", "too_long: max " + itoa(maxGlossary) + " items"})
	} else {
		for i, g := range in.Glossary {
			path := "glossary[" + itoa(i) + "]."
			out := glossaryOut{
				Term:    textutil.Clean(g.Term),
				Meaning: textutil.Clean(g.Meaning),
				Example: textutil.Clean(g.Example),
			}
			switch n := utf8.RuneCountInString(out.Term); {
			case n == 0:
				issues = append(issues, Issue{path + "term", "required"})
			case n > 100:
				issues = append(issues, Issue{path + "term", tooLong(100)})
			}
			switch n := utf8.RuneCountInString(out.Meaning); {
			case n == 0:
				issues = append(issues, Issue{path + "meaning", "required"})
			case n > 300:
				issues = append(issues, Issue{path + "meaning", tooLong(300)})
			}
			if utf8.RuneCountInString(out.Example) > 500 {
				issues = append(issues, Issue{path + "example", tooLong(500)})
			}
			p.Meta.Glossary = append(p.Meta.Glossary, out)
		}
	}
	return p, issues, oversize
}

func (s *Server) parseCommon(in commonIn, levelRequired bool, maxZh int, p *parsedContent, issues *[]Issue) {
	add := func(path, reason string) { *issues = append(*issues, Issue{path, reason}) }

	switch {
	case in.ExternalID == "":
		add("external_id", "required")
	case !externalIDRe.MatchString(in.ExternalID):
		add("external_id", "invalid: 1 to 128 characters from A-Z a-z 0-9 . _ : -")
	}
	p.ExternalID = in.ExternalID

	level := strings.ToUpper(strings.TrimSpace(in.Level))
	switch {
	case level == "" && levelRequired:
		add("level", "required")
	case level == "":
	case !cefrLevels[level]:
		add("level", "invalid: use A1, A2, B1, B2, C1 or C2")
	default:
		p.Level = &level
	}

	p.Meta.Zh = textutil.Clean(in.Zh)
	if utf8.RuneCountInString(p.Meta.Zh) > maxZh {
		add("zh", tooLong(maxZh))
	}

	if in.Source != nil {
		src := sourceOut{Name: strings.Join(strings.Fields(textutil.Clean(in.Source.Name)), " ")}
		if utf8.RuneCountInString(src.Name) > maxSourceName {
			add("source.name", tooLong(maxSourceName))
		}
		if in.Source.URL != nil && strings.TrimSpace(*in.Source.URL) != "" {
			raw := strings.TrimSpace(*in.Source.URL)
			u, err := url.Parse(raw)
			switch {
			case len(raw) > maxURL:
				add("source.url", tooLong(maxURL))
			case err != nil || (u.Scheme != "http" && u.Scheme != "https") || u.Host == "":
				add("source.url", "invalid: must be an http or https URL")
			default:
				src.URL = raw
			}
		}
		if src.Name != "" || src.URL != "" {
			p.Meta.Source = &src
		}
	}

	if in.PublishAt != nil && strings.TrimSpace(*in.PublishAt) != "" {
		t, err := time.Parse(time.RFC3339, strings.TrimSpace(*in.PublishAt))
		switch {
		case err != nil:
			add("publish_at", "invalid: use ISO 8601 with a time zone, e.g. 2026-12-07T07:00:00+08:00")
		case t.After(s.now().Add(maxPublishAhead)):
			add("publish_at", "invalid: more than one year ahead")
		default:
			t = t.UTC()
			p.PublishAt = &t
		}
	}

	p.Notify = in.Notify == nil || *in.Notify

	switch in.Scope {
	case "", "personal", "broadcast":
		p.Scope = in.Scope
	default:
		add("scope", "invalid: use personal or broadcast")
	}
}
