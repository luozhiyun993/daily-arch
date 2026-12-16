package api

import (
	"encoding/json"
	"errors"
	"net/http"
	"reflect"
	"regexp"
	"strings"
	"time"
	"unicode/utf8"

	"dailyarch/internal/store"
	"dailyarch/internal/textutil"
)

// 实战项目的格式以 skills/daily-arch-push/references/blocks.md 为准，这里的校验要和它保持一致。

const (
	sceneSchema      = 1
	maxSections      = 12
	maxBlocks        = 8
	maxBlockItems    = 30
	maxDiagramNodes  = 16
	maxFacts         = 4
	maxSceneString   = 2000 // 任何一个字符串字段的上限
	maxSceneCodeText = 4000
)

var (
	sceneKeyRe = regexp.MustCompile(`^[a-z][a-z0-9-]{0,47}$`)
	nodeIDRe   = regexp.MustCompile(`^[A-Za-z0-9_-]{1,32}$`)
)

type textPair struct {
	En string `json:"en,omitempty"`
	Zh string `json:"zh,omitempty"`
}

type trackIn struct {
	Key   string `json:"key"`
	Title string `json:"title"`
}

type sceneIn struct {
	Schema     int         `json:"schema"`
	ExternalID string      `json:"external_id"`
	Track      *trackIn    `json:"track"`
	Title      string      `json:"title"`
	TitleZh    string      `json:"title_zh"`
	Summary    string      `json:"summary"`
	Level      string      `json:"level"`
	Minutes    *int        `json:"minutes"`
	Sections   []sectionIn `json:"sections"`
	Scope      string      `json:"scope"`
	Notify     *bool       `json:"notify"`
}

type sectionIn struct {
	Key      string            `json:"key"`
	Title    string            `json:"title"`
	Subtitle string            `json:"subtitle"`
	Icon     string            `json:"icon"`
	Minutes  *int              `json:"minutes"`
	Blocks   []json.RawMessage `json:"blocks"`
}

// 存进 scenes.doc、也原样发给客户端的结构。
type sceneDoc struct {
	Sections []sectionDoc `json:"sections"`
}

type sectionDoc struct {
	Key      string `json:"key"`
	Title    string `json:"title"`
	Subtitle string `json:"subtitle,omitempty"`
	Icon     string `json:"icon,omitempty"`
	Minutes  *int   `json:"minutes,omitempty"`
	Blocks   []any  `json:"blocks"`
}

type blockCommon struct {
	Type     string `json:"type"`
	Title    string `json:"title,omitempty"`
	Fallback string `json:"fallback,omitempty"`
}

type vocabBlock struct {
	blockCommon
	Items []struct {
		Term        string    `json:"term"`
		IPA         string    `json:"ipa,omitempty"`
		Pos         string    `json:"pos,omitempty"`
		Meaning     string    `json:"meaning"`
		Collocation string    `json:"collocation,omitempty"`
		Example     *textPair `json:"example,omitempty"`
	} `json:"items"`
}

type phrasesBlock struct {
	blockCommon
	Items []struct {
		Tag string `json:"tag,omitempty"`
		En  string `json:"en"`
		Zh  string `json:"zh,omitempty"`
	} `json:"items"`
}

type dialogueBlock struct {
	blockCommon
	Context string `json:"context,omitempty"`
	Roles   []struct {
		ID      string `json:"id"`
		Name    string `json:"name"`
		Learner bool   `json:"learner,omitempty"`
	} `json:"roles"`
	Turns []struct {
		Role string `json:"role"`
		En   string `json:"en"`
		Zh   string `json:"zh,omitempty"`
		Hint string `json:"hint,omitempty"`
	} `json:"turns"`
}

type qaBlock struct {
	blockCommon
	Question textPair `json:"question"`
	Answers  []struct {
		Label string     `json:"label"`
		Zh    string     `json:"zh,omitempty"`
		Say   []textPair `json:"say,omitempty"`
	} `json:"answers"`
	Takeaway *textPair `json:"takeaway,omitempty"`
}

type passageBlock struct {
	blockCommon
	Practice   string `json:"practice,omitempty"`
	Paragraphs []struct {
		Label string `json:"label,omitempty"`
		En    string `json:"en"`
		Zh    string `json:"zh,omitempty"`
	} `json:"paragraphs"`
}

type outlineBlock struct {
	blockCommon
	Ordered bool `json:"ordered,omitempty"`
	Items   []struct {
		Title  string `json:"title"`
		Detail string `json:"detail,omitempty"`
		Zh     string `json:"zh,omitempty"`
	} `json:"items"`
}

type compareBlock struct {
	blockCommon
	Columns []string `json:"columns"`
	Rows    []struct {
		Label string   `json:"label"`
		Cells []string `json:"cells"`
	} `json:"rows"`
	Conclusion *textPair `json:"conclusion,omitempty"`
}

type diagramBlock struct {
	blockCommon
	Direction string `json:"direction,omitempty"`
	Nodes     []struct {
		ID    string `json:"id"`
		Label string `json:"label"`
		Sub   string `json:"sub,omitempty"`
	} `json:"nodes"`
	Edges []struct {
		From  string `json:"from"`
		To    string `json:"to"`
		Label string `json:"label,omitempty"`
	} `json:"edges"`
}

type codeBlock struct {
	blockCommon
	Lang    string `json:"lang,omitempty"`
	Caption string `json:"caption,omitempty"`
	Text    string `json:"text"`
}

type factsBlock struct {
	blockCommon
	Items []struct {
		Value string `json:"value"`
		Label string `json:"label"`
		Note  string `json:"note,omitempty"`
	} `json:"items"`
}

type noteBlock struct {
	blockCommon
	Style string `json:"style,omitempty"`
	Text  string `json:"text"`
}

type checklistBlock struct {
	blockCommon
	Items []textPair `json:"items"`
}

var sceneIcons = map[string]bool{}

func init() {
	for _, name := range strings.Fields(`book chat question blocks magnifier mic target list chart code
		lightbulb flag star plane ticket suitcase hotel food map briefcase`) {
		sceneIcons[name] = true
	}
}

// issueList 收集校验问题，路径带前缀。
type issueList struct {
	issues []Issue
}

func (l *issueList) add(path, reason string) { l.issues = append(l.issues, Issue{path, reason}) }

func (l *issueList) required(path, v string) {
	if v == "" {
		l.add(path, "required")
	}
}

// count 检查条目数在 [lo, hi] 之间。
func (l *issueList) count(path string, n, lo, hi int) bool {
	switch {
	case n < lo && lo == 1:
		l.add(path, "required: at least 1")
	case n < lo:
		l.add(path, "too_short: at least "+itoa(lo))
	case n > hi:
		l.add(path, "too_long: max "+itoa(hi))
	default:
		return true
	}
	return false
}

// cleanStrings 递归清洗结构里的全部字符串（去 HTML、去控制字符），并检查长度。
// path 用 JSON 字段名拼出来，和调用方看到的请求体对得上。
func cleanStrings(v reflect.Value, path string, l *issueList) {
	switch v.Kind() {
	case reflect.Pointer:
		if !v.IsNil() {
			cleanStrings(v.Elem(), path, l)
		}
	case reflect.String:
		limit := maxSceneString
		raw := v.String()
		var s string
		if strings.HasSuffix(path, ".text") { // code 和 note 的正文：保留换行和缩进
			limit = maxSceneCodeText
			s = strings.Trim(textutil.Clean(raw), "\n")
			if strings.TrimSpace(s) == "" {
				s = ""
			}
		} else {
			s = strings.TrimSpace(textutil.Clean(raw))
		}
		if utf8.RuneCountInString(s) > limit {
			l.add(strings.TrimPrefix(path, "."), tooLong(limit))
		}
		v.SetString(s)
	case reflect.Slice:
		for i := 0; i < v.Len(); i++ {
			cleanStrings(v.Index(i), path+"["+itoa(i)+"]", l)
		}
	case reflect.Struct:
		t := v.Type()
		for i := 0; i < t.NumField(); i++ {
			f := t.Field(i)
			if f.Anonymous {
				cleanStrings(v.Field(i), path, l)
				continue
			}
			name, _, _ := strings.Cut(f.Tag.Get("json"), ",")
			cleanStrings(v.Field(i), path+"."+name, l)
		}
	}
}

// parsedScene 是校验并清洗之后、可以入库的项目。
type parsedScene struct {
	ExternalID string
	Scope      string
	Notify     bool
	TrackKey   string
	TrackTitle string
	Title      string
	TitleZh    string
	Summary    string
	Level      string
	Minutes    *int
	Doc        sceneDoc
}

func validMinutes(m *int) bool { return m == nil || (*m >= 1 && *m <= 600) }

// parseScene 校验实战项目的请求体。
func parseScene(raw []byte) (p parsedScene, issues []Issue) {
	var in sceneIn
	if issues = decodeStrict(raw, &in); issues != nil {
		return p, issues
	}
	l := &issueList{}
	blocksRaw := make([][]json.RawMessage, len(in.Sections))
	for i := range in.Sections {
		blocksRaw[i], in.Sections[i].Blocks = in.Sections[i].Blocks, nil
	}
	cleanStrings(reflect.ValueOf(&in).Elem(), "", l)

	if in.Schema != sceneSchema {
		l.add("schema", "invalid: must be 1")
	}
	switch {
	case in.ExternalID == "":
		l.add("external_id", "required")
	case !externalIDRe.MatchString(in.ExternalID):
		l.add("external_id", "invalid: 1 to 128 characters from A-Z a-z 0-9 . _ : -")
	}
	if in.Track == nil {
		l.add("track", "required")
	} else {
		if !sceneKeyRe.MatchString(in.Track.Key) {
			l.add("track.key", "invalid: lowercase letters, digits and -, starting with a letter, max 48")
		}
		l.required("track.title", in.Track.Title)
		p.TrackKey, p.TrackTitle = in.Track.Key, in.Track.Title
	}
	l.required("title", in.Title)
	l.required("title_zh", in.TitleZh)
	l.required("summary", in.Summary)
	level := strings.ToUpper(in.Level)
	switch {
	case level == "":
		l.add("level", "required")
	case !cefrLevels[level]:
		l.add("level", "invalid: use A1, A2, B1, B2, C1 or C2")
	}
	if !validMinutes(in.Minutes) {
		l.add("minutes", "invalid: 1 to 600")
	}
	switch in.Scope {
	case "", "personal", "broadcast":
	default:
		l.add("scope", "invalid: use personal or broadcast")
	}

	if l.count("sections", len(in.Sections), 1, maxSections) {
		keys := map[string]bool{}
		for i, sec := range in.Sections {
			path := "sections[" + itoa(i) + "]"
			switch {
			case !sceneKeyRe.MatchString(sec.Key):
				l.add(path+".key", "invalid: lowercase letters, digits and -, starting with a letter, max 48")
			case keys[sec.Key]:
				l.add(path+".key", "duplicate: section keys must be unique within a scene")
			}
			keys[sec.Key] = true
			l.required(path+".title", sec.Title)
			if !validMinutes(sec.Minutes) {
				l.add(path+".minutes", "invalid: 1 to 600")
			}
			icon := sec.Icon
			if !sceneIcons[icon] {
				icon = "" // 不认识的图标名用默认图标，不算错
			}
			doc := sectionDoc{Key: sec.Key, Title: sec.Title, Subtitle: sec.Subtitle, Icon: icon, Minutes: sec.Minutes, Blocks: []any{}}
			if l.count(path+".blocks", len(blocksRaw[i]), 1, maxBlocks) {
				for j, rawBlock := range blocksRaw[i] {
					if b := parseBlock(rawBlock, path+".blocks["+itoa(j)+"]", l); b != nil {
						doc.Blocks = append(doc.Blocks, b)
					}
				}
			}
			p.Doc.Sections = append(p.Doc.Sections, doc)
		}
	}

	p.ExternalID, p.Scope, p.Notify = in.ExternalID, in.Scope, in.Notify == nil || *in.Notify
	p.Title, p.TitleZh, p.Summary, p.Level, p.Minutes = in.Title, in.TitleZh, in.Summary, level, in.Minutes
	return p, l.issues
}

// decodeBlock 严格解析一个块，并清洗其中的字符串。
func decodeBlock[T any](raw json.RawMessage, path string, l *issueList) (*T, bool) {
	b := new(T)
	if issues := decodeStrict(raw, b); issues != nil {
		for _, is := range issues {
			sub := path
			if is.Path != "" {
				sub += "." + is.Path
			}
			l.add(sub, is.Reason)
		}
		return nil, false
	}
	sub := &issueList{}
	cleanStrings(reflect.ValueOf(b).Elem(), "", sub)
	for _, is := range sub.issues {
		l.add(path+"."+is.Path, is.Reason)
	}
	return b, true
}

func pairEmpty(p textPair) bool { return p.En == "" && p.Zh == "" }

// parseBlock 校验一个内容块，返回清洗后的结构；有问题时记进 l。
func parseBlock(raw json.RawMessage, path string, l *issueList) any {
	var head struct {
		Type string `json:"type"`
	}
	if err := json.Unmarshal(raw, &head); err != nil {
		l.add(path, "invalid: a block must be an object with a type")
		return nil
	}
	item := func(name string, i int) string { return path + "." + name + "[" + itoa(i) + "]" }

	switch head.Type {
	case "vocab":
		b, ok := decodeBlock[vocabBlock](raw, path, l)
		if !ok {
			return nil
		}
		l.count(path+".items", len(b.Items), 1, maxBlockItems)
		for i, it := range b.Items {
			l.required(item("items", i)+".term", it.Term)
			l.required(item("items", i)+".meaning", it.Meaning)
			if it.Example != nil && it.Example.En == "" {
				l.add(item("items", i)+".example.en", "required")
			}
		}
		return b
	case "phrases":
		b, ok := decodeBlock[phrasesBlock](raw, path, l)
		if !ok {
			return nil
		}
		l.count(path+".items", len(b.Items), 1, maxBlockItems)
		for i, it := range b.Items {
			l.required(item("items", i)+".en", it.En)
		}
		return b
	case "dialogue":
		b, ok := decodeBlock[dialogueBlock](raw, path, l)
		if !ok {
			return nil
		}
		roles := map[string]bool{}
		learner, learners := "", 0
		if l.count(path+".roles", len(b.Roles), 2, 6) {
			for i, role := range b.Roles {
				switch {
				case !nodeIDRe.MatchString(role.ID):
					l.add(item("roles", i)+".id", "invalid: letters, digits, - and _, max 32")
				case roles[role.ID]:
					l.add(item("roles", i)+".id", "duplicate")
				}
				roles[role.ID] = true
				l.required(item("roles", i)+".name", role.Name)
				if role.Learner {
					learner = role.ID
					learners++
				}
			}
			if learners != 1 {
				l.add(path+".roles", "invalid: exactly one role must have learner: true")
			}
		}
		l.count(path+".turns", len(b.Turns), 1, maxBlockItems)
		for i, turn := range b.Turns {
			if len(roles) > 0 && !roles[turn.Role] {
				l.add(item("turns", i)+".role", "invalid: not one of the role ids")
			}
			l.required(item("turns", i)+".en", turn.En)
			if learners == 1 && turn.Role == learner && turn.Hint == "" && turn.Zh == "" {
				l.add(item("turns", i)+".hint", "required: the learner's lines need a hint (or zh) to prompt them")
			}
		}
		return b
	case "qa":
		b, ok := decodeBlock[qaBlock](raw, path, l)
		if !ok {
			return nil
		}
		if pairEmpty(b.Question) {
			l.add(path+".question", "required: give zh, en or both")
		}
		l.count(path+".answers", len(b.Answers), 1, 6)
		for i, a := range b.Answers {
			l.required(item("answers", i)+".label", a.Label)
			if len(a.Say) > 4 {
				l.add(item("answers", i)+".say", "too_long: max 4")
			}
			for k, say := range a.Say {
				l.required(item("answers", i)+".say["+itoa(k)+"].en", say.En)
			}
			if a.Zh == "" && len(a.Say) == 0 {
				l.add(item("answers", i), "required: give zh, say or both")
			}
		}
		if b.Takeaway != nil && pairEmpty(*b.Takeaway) {
			b.Takeaway = nil
		}
		return b
	case "passage":
		b, ok := decodeBlock[passageBlock](raw, path, l)
		if !ok {
			return nil
		}
		switch b.Practice {
		case "":
			b.Practice = "read"
		case "read", "recite", "retell":
		default:
			l.add(path+".practice", "invalid: use read, recite or retell")
		}
		l.count(path+".paragraphs", len(b.Paragraphs), 1, maxBlockItems)
		for i, para := range b.Paragraphs {
			l.required(item("paragraphs", i)+".en", para.En)
			if b.Practice == "retell" && para.Label == "" {
				l.add(item("paragraphs", i)+".label", "required: retell practice shows only the labels")
			}
		}
		return b
	case "outline":
		b, ok := decodeBlock[outlineBlock](raw, path, l)
		if !ok {
			return nil
		}
		l.count(path+".items", len(b.Items), 1, maxBlockItems)
		for i, it := range b.Items {
			l.required(item("items", i)+".title", it.Title)
		}
		return b
	case "compare":
		b, ok := decodeBlock[compareBlock](raw, path, l)
		if !ok {
			return nil
		}
		l.count(path+".columns", len(b.Columns), 2, 4)
		for i, c := range b.Columns {
			l.required(item("columns", i), c)
		}
		l.count(path+".rows", len(b.Rows), 1, maxBlockItems)
		for i, row := range b.Rows {
			l.required(item("rows", i)+".label", row.Label)
			if len(row.Cells) != len(b.Columns) {
				l.add(item("rows", i)+".cells", "invalid: must have one cell per column ("+itoa(len(b.Columns))+")")
			}
		}
		if b.Conclusion != nil && pairEmpty(*b.Conclusion) {
			b.Conclusion = nil
		}
		return b
	case "diagram":
		b, ok := decodeBlock[diagramBlock](raw, path, l)
		if !ok {
			return nil
		}
		switch b.Direction {
		case "":
			b.Direction = "down"
		case "down", "right":
		default:
			l.add(path+".direction", "invalid: use down or right")
		}
		ids := map[string]bool{}
		l.count(path+".nodes", len(b.Nodes), 1, maxDiagramNodes)
		for i, n := range b.Nodes {
			switch {
			case !nodeIDRe.MatchString(n.ID):
				l.add(item("nodes", i)+".id", "invalid: letters, digits, - and _, max 32")
			case ids[n.ID]:
				l.add(item("nodes", i)+".id", "duplicate")
			}
			ids[n.ID] = true
			l.required(item("nodes", i)+".label", n.Label)
		}
		if len(b.Edges) > 40 {
			l.add(path+".edges", "too_long: max 40")
		}
		for i, e := range b.Edges {
			if !ids[e.From] {
				l.add(item("edges", i)+".from", "invalid: not one of the node ids")
			}
			if !ids[e.To] {
				l.add(item("edges", i)+".to", "invalid: not one of the node ids")
			}
		}
		return b
	case "code":
		b, ok := decodeBlock[codeBlock](raw, path, l)
		if !ok {
			return nil
		}
		l.required(path+".text", b.Text)
		return b
	case "facts":
		b, ok := decodeBlock[factsBlock](raw, path, l)
		if !ok {
			return nil
		}
		l.count(path+".items", len(b.Items), 1, maxFacts)
		for i, it := range b.Items {
			l.required(item("items", i)+".value", it.Value)
			l.required(item("items", i)+".label", it.Label)
		}
		return b
	case "note":
		b, ok := decodeBlock[noteBlock](raw, path, l)
		if !ok {
			return nil
		}
		switch b.Style {
		case "":
			b.Style = "info"
		case "info", "tip", "key", "warning":
		default:
			l.add(path+".style", "invalid: use info, tip, key or warning")
		}
		l.required(path+".text", b.Text)
		return b
	case "checklist":
		b, ok := decodeBlock[checklistBlock](raw, path, l)
		if !ok {
			return nil
		}
		l.count(path+".items", len(b.Items), 1, maxBlockItems)
		for i, it := range b.Items {
			if pairEmpty(it) {
				l.add(item("items", i), "required: give en, zh or both")
			}
		}
		return b
	case "":
		l.add(path+".type", "required")
	default:
		l.add(path+".type", "invalid: unknown block type, see references/blocks.md for the 12 types")
	}
	return nil
}

// pushScene 处理实战项目的推送；validateOnly 为 true 时只校验不入库。
func (s *Server) pushScene(w http.ResponseWriter, r *http.Request, t store.APIToken, validateOnly bool) {
	if (!validateOnly && !s.writable(w)) || !requireScope(w, t, "scene") {
		return
	}
	raw, ok := s.readBody(w, r)
	if !ok {
		return
	}
	reject := func(externalID, reason string) {
		if !validateOnly {
			s.logRejected(r, t, "scene", externalID, reason)
		}
	}
	if len(raw) > s.cfg.Limits.SceneMaxBytes {
		reject("", "scene is too large")
		writeError(w, http.StatusRequestEntityTooLarge, "content_too_large",
			"a scene must not exceed "+itoa(s.cfg.Limits.SceneMaxBytes>>10)+" KB, split it into several scenes")
		return
	}
	p, issues := parseScene(raw)
	if issues != nil {
		reject(p.ExternalID, summarize(issues))
		writeIssues(w, issues, false)
		return
	}
	scope, allowed := resolveScope(t, p.Scope)
	if !allowed {
		reject(p.ExternalID, "broadcast requires an admin token")
		writeError(w, http.StatusForbidden, "forbidden", "only admin tokens can push broadcast content")
		return
	}
	if validateOnly {
		writeJSON(w, http.StatusOK, map[string]any{"valid": true, "kind": "scene"})
		return
	}
	doc, err := json.Marshal(p.Doc)
	if err != nil {
		s.fail(w, r, err)
		return
	}
	_, dayStart := s.today()
	push := store.ScenePush{
		Scene: store.Scene{
			Scope: scope, OwnerUserID: t.UserID, ExternalID: p.ExternalID,
			TrackKey: p.TrackKey, TrackTitle: p.TrackTitle, Title: p.Title, TitleZh: p.TitleZh,
			Summary: p.Summary, Level: p.Level, Minutes: p.Minutes, Schema: sceneSchema,
			Doc: string(doc), Notify: p.Notify,
		},
		TokenID: t.ID,
	}
	if t.Role != "admin" {
		push.DailyQuota, push.DailyTotal = s.dailyQuota(t.Tier, "scene")
		push.DayStart = dayStart
	}
	id, created, err := s.st.PushScene(r.Context(), push)
	switch {
	case errors.Is(err, store.ErrQuotaTotal):
		reject(p.ExternalID, "daily quota for free accounts exceeded")
		s.totalQuotaExceeded(w, dayStart)
		return
	case errors.Is(err, store.ErrQuota):
		reject(p.ExternalID, "daily quota exceeded")
		tooMany(w, dayStart.AddDate(0, 0, 1).Sub(s.now()), "quota_exceeded", "daily quota for scene is used up")
		return
	case err != nil:
		s.fail(w, r, err)
		return
	}
	status, code := "updated", http.StatusOK
	if created {
		status, code = "created", http.StatusCreated
	}
	writeJSON(w, code, map[string]any{
		"id": id, "kind": "scene", "status": status, "scope": scope, "external_id": p.ExternalID,
	})
}

type sectionSummary struct {
	Key      string         `json:"key"`
	Title    string         `json:"title"`
	Subtitle string         `json:"subtitle,omitempty"`
	Icon     string         `json:"icon,omitempty"`
	Minutes  *int           `json:"minutes,omitempty"`
	Blocks   map[string]int `json:"block_counts"` // 每种块有几个，客户端用来拼「12 词 · 1 张图」
}

type sceneOut struct {
	ID        string    `json:"id"`
	Track     trackIn   `json:"track"`
	Title     string    `json:"title"`
	TitleZh   string    `json:"title_zh"`
	Summary   string    `json:"summary"`
	Level     string    `json:"level"`
	Minutes   *int      `json:"minutes,omitempty"`
	Scope     string    `json:"scope"`
	Mine      bool      `json:"mine"`
	Schema    int       `json:"schema"`
	UpdatedAt time.Time `json:"updated_at"`

	SectionKeys []string          `json:"section_keys,omitempty"` // 列表里用：进度靠它对应
	Sections    []json.RawMessage `json:"sections,omitempty"`     // 取单个项目时返回
}

func toSceneOut(sc store.Scene, userID string, full bool) sceneOut {
	out := sceneOut{
		ID: sc.ID, Track: trackIn{sc.TrackKey, sc.TrackTitle}, Title: sc.Title, TitleZh: sc.TitleZh,
		Summary: sc.Summary, Level: sc.Level, Minutes: sc.Minutes, Scope: sc.Scope,
		Mine: sc.OwnerUserID == userID, Schema: sc.Schema, UpdatedAt: sc.UpdatedAt.UTC(),
	}
	var doc struct {
		Sections []json.RawMessage `json:"sections"`
	}
	json.Unmarshal([]byte(sc.Doc), &doc) //nolint:errcheck // 库里的 doc 是我们自己写的
	if full {
		out.Sections = doc.Sections
		return out
	}
	for _, raw := range doc.Sections {
		var head struct {
			Key string `json:"key"`
		}
		json.Unmarshal(raw, &head) //nolint:errcheck
		out.SectionKeys = append(out.SectionKeys, head.Key)
	}
	return out
}

type trackOut struct {
	Key    string     `json:"key"`
	Title  string     `json:"title"`
	Scenes []sceneOut `json:"scenes"`
}

// tracks 返回用户能看到的全部实战项目，按栏目归组。
func (s *Server) tracks(w http.ResponseWriter, r *http.Request, c clientAuth) {
	scenes, err := s.st.Scenes(r.Context(), c.UserID)
	if err != nil {
		s.fail(w, r, err)
		return
	}
	out := []*trackOut{}
	byKey := map[string]*trackOut{}
	for _, sc := range scenes {
		t := byKey[sc.TrackKey]
		if t == nil {
			t = &trackOut{Key: sc.TrackKey, Title: sc.TrackTitle}
			byKey[sc.TrackKey] = t
			out = append(out, t)
		}
		t.Scenes = append(t.Scenes, toSceneOut(sc, c.UserID, false))
	}
	writeJSON(w, http.StatusOK, map[string]any{"tracks": out})
}

type sceneListSection struct {
	Key   string `json:"key"`
	Title string `json:"title"`
}

type sceneListItem struct {
	ID string `json:"id"`
	// 只有自己推的才带：用它重推就是更新。别人的广播改不了，不给。
	ExternalID string             `json:"external_id,omitempty"`
	Track      trackIn            `json:"track"`
	Title      string             `json:"title"`
	TitleZh    string             `json:"title_zh"`
	Summary    string             `json:"summary"`
	Level      string             `json:"level"`
	Scope      string             `json:"scope"`
	Mine       bool               `json:"mine"`
	Sections   []sceneListSection `json:"sections"`
	UpdatedAt  time.Time          `json:"updated_at"`
}

// pushedScenes 处理 GET /v1/push/scenes：令牌的主人现在能看到的全部实战项目（自己推的和广播），
// 只有标题这一层，不带内容。Agent 在生成新项目之前先看一眼，避免做出重复的主题。
func (s *Server) pushedScenes(w http.ResponseWriter, r *http.Request, t store.APIToken) {
	if !t.HasScope("scene") {
		writeError(w, http.StatusForbidden, "forbidden", "this token is not allowed to work with scenes")
		return
	}
	scenes, err := s.st.Scenes(r.Context(), t.UserID)
	if err != nil {
		s.fail(w, r, err)
		return
	}
	out := make([]sceneListItem, 0, len(scenes))
	for _, sc := range scenes {
		item := sceneListItem{
			ID: sc.ID, Track: trackIn{sc.TrackKey, sc.TrackTitle}, Title: sc.Title, TitleZh: sc.TitleZh,
			Summary: sc.Summary, Level: sc.Level, Scope: sc.Scope, Mine: sc.OwnerUserID == t.UserID,
			Sections: []sceneListSection{}, UpdatedAt: sc.UpdatedAt.UTC(),
		}
		if item.Mine {
			item.ExternalID = sc.ExternalID
		}
		var doc struct {
			Sections []sceneListSection `json:"sections"`
		}
		json.Unmarshal([]byte(sc.Doc), &doc) //nolint:errcheck // 库里的 doc 是我们自己写的
		if doc.Sections != nil {
			item.Sections = doc.Sections
		}
		out = append(out, item)
	}
	writeJSON(w, http.StatusOK, map[string]any{"scenes": out})
}

// scene 返回一个实战项目的全部内容。
func (s *Server) scene(w http.ResponseWriter, r *http.Request, c clientAuth) {
	id, ok := pathID(w, r)
	if !ok {
		return
	}
	sc, err := s.st.SceneByID(r.Context(), c.UserID, id)
	if errors.Is(err, store.ErrNotFound) {
		writeError(w, http.StatusNotFound, "not_found", "no such scene")
		return
	}
	if err != nil {
		s.fail(w, r, err)
		return
	}
	writeJSON(w, http.StatusOK, toSceneOut(sc, c.UserID, true))
}
