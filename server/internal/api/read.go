package api

import (
	"encoding/json"
	"errors"
	"net/http"
	"time"

	"dailyarch/internal/store"
	"dailyarch/internal/textutil"
)

// wordsPerMinute 是估算阅读时间用的语速，按学习者而不是母语者算。
const wordsPerMinute = 100

type briefOut struct {
	ID          string     `json:"id"`
	Kind        string     `json:"kind"`
	Text        string     `json:"text"`
	Zh          string     `json:"zh,omitempty"`
	Level       *string    `json:"level,omitempty"`
	Source      *sourceOut `json:"source,omitempty"`
	Scope       string     `json:"scope"`
	Mine        bool       `json:"mine"` // 是不是自己的 Agent 推的
	PublishedAt time.Time  `json:"published_at"`
	Sentences   []string   `json:"sentences"`
}

type articleOut struct {
	ID          string     `json:"id"`
	Kind        string     `json:"kind"`
	Category    *string    `json:"category"`
	Level       *string    `json:"level"`
	Title       *string    `json:"title"`
	Scope       string     `json:"scope"`
	Mine        bool       `json:"mine"`
	PublishedAt time.Time  `json:"published_at"`
	WordCount   int        `json:"word_count"`
	Minutes     int        `json:"minutes"`
	HasZh       bool       `json:"has_zh"`
	Source      *sourceOut `json:"source,omitempty"`

	// 以下只在取单篇时返回
	Body      string           `json:"body,omitempty"`
	Zh        string           `json:"zh,omitempty"`
	ZhAligned *bool            `json:"zh_aligned,omitempty"` // 译文是否已按块对齐到 blocks[].zh
	Glossary  []glossaryOut    `json:"glossary,omitempty"`
	Blocks    []textutil.Block `json:"blocks,omitempty"`
}

func parseMeta(c store.Content) contentMeta {
	var m contentMeta
	json.Unmarshal([]byte(c.Meta), &m) //nolint:errcheck // 库里的 meta 是我们自己写的
	return m
}

func toBriefOut(c store.Content, userID string) briefOut {
	m := parseMeta(c)
	return briefOut{
		ID: c.ID, Kind: c.Kind, Text: c.Body, Zh: m.Zh, Level: c.Level, Source: m.Source,
		Scope: c.Scope, Mine: c.OwnerUserID == userID, PublishedAt: c.PublishAt.UTC(),
		Sentences: textutil.SplitSentences(c.Body),
	}
}

func toArticleOut(c store.Content, userID string, full bool) articleOut {
	m := parseMeta(c)
	words := textutil.WordCount(c.Body)
	out := articleOut{
		ID: c.ID, Kind: c.Kind, Category: c.Category, Level: c.Level, Title: c.Title,
		Scope: c.Scope, Mine: c.OwnerUserID == userID, PublishedAt: c.PublishAt.UTC(),
		WordCount: words, Minutes: max(1, (words+wordsPerMinute/2)/wordsPerMinute),
		HasZh: m.Zh != "", Source: m.Source,
	}
	if full {
		out.Body, out.Zh, out.Glossary = c.Body, m.Zh, m.Glossary
		out.Blocks = textutil.ParseBlocks(c.Body)
		if m.Zh != "" {
			aligned := textutil.AttachTranslation(out.Blocks, m.Zh)
			out.ZhAligned = &aligned
		}
	}
	return out
}

// daily 返回某一天的一卒和日读，广播和个人内容合并。
func (s *Server) daily(w http.ResponseWriter, r *http.Request, c clientAuth) {
	day := r.URL.Query().Get("date")
	if day == "" {
		day, _ = s.today()
	} else if _, err := time.Parse(time.DateOnly, day); err != nil {
		writeError(w, http.StatusBadRequest, "validation_failed", "request is invalid",
			Issue{"date", "invalid: use YYYY-MM-DD"})
		return
	}
	items, err := s.st.Daily(r.Context(), c.UserID, day)
	if err != nil {
		s.fail(w, r, err)
		return
	}
	briefs, articles := []briefOut{}, []articleOut{}
	for _, it := range items {
		if it.Kind == "brief" {
			briefs = append(briefs, toBriefOut(it, c.UserID))
		} else {
			articles = append(articles, toArticleOut(it, c.UserID, false))
		}
	}
	writeJSON(w, http.StatusOK, map[string]any{"date": day, "briefs": briefs, "articles": articles})
}

// content 返回一条内容的全文。
func (s *Server) content(w http.ResponseWriter, r *http.Request, c clientAuth) {
	id, ok := pathID(w, r)
	if !ok {
		return
	}
	it, err := s.st.ContentByID(r.Context(), c.UserID, id)
	if errors.Is(err, store.ErrNotFound) {
		writeError(w, http.StatusNotFound, "not_found", "no such content")
		return
	}
	if err != nil {
		s.fail(w, r, err)
		return
	}
	if it.Kind == "brief" {
		writeJSON(w, http.StatusOK, toBriefOut(it, c.UserID))
		return
	}
	writeJSON(w, http.StatusOK, toArticleOut(it, c.UserID, true))
}

type changeOut struct {
	ID          string    `json:"id"`
	Kind        string    `json:"kind"`
	Date        string    `json:"date"`
	Scope       string    `json:"scope"`
	Mine        bool      `json:"mine"`
	Title       string    `json:"title"` // 日读是标题，一卒是正文
	Notify      bool      `json:"notify"`
	PublishedAt time.Time `json:"published_at"`
}

// changes 是轻量的「有没有新内容」查询，供后台刷新用。
// 不带 since 时只返回游标；之后每次带上一次返回的游标。
func (s *Server) changes(w http.ResponseWriter, r *http.Request, c clientAuth) {
	var since *time.Time
	if v := r.URL.Query().Get("since"); v != "" {
		t, err := time.Parse(time.RFC3339Nano, v)
		if err != nil {
			writeError(w, http.StatusBadRequest, "validation_failed", "request is invalid",
				Issue{"since", "invalid: pass back the cursor from the previous response"})
			return
		}
		since = &t
	}
	items, cursor, err := s.st.Changes(r.Context(), c.UserID, since, 50)
	if err != nil {
		s.fail(w, r, err)
		return
	}
	out := make([]changeOut, 0, len(items))
	for _, it := range items {
		title := it.Body
		if it.Title != nil {
			title = *it.Title
		}
		out = append(out, changeOut{
			ID: it.ID, Kind: it.Kind, Date: it.Day, Scope: it.Scope, Mine: it.OwnerUserID == c.UserID,
			Title: title, Notify: it.Notify, PublishedAt: it.PublishAt.UTC(),
		})
	}
	if since != nil {
		scenes, err := s.st.SceneChanges(r.Context(), c.UserID, *since, cursor, 20)
		if err != nil {
			s.fail(w, r, err)
			return
		}
		for _, sc := range scenes {
			out = append(out, changeOut{
				ID: sc.ID, Kind: "scene", Date: sc.CreatedAt.In(s.cfg.Location).Format(time.DateOnly),
				Scope: sc.Scope, Mine: sc.OwnerUserID == c.UserID,
				Title: sc.Title, Notify: sc.Notify, PublishedAt: sc.CreatedAt.UTC(),
			})
		}
	}
	writeJSON(w, http.StatusOK, map[string]any{
		"cursor": cursor.UTC().Format(time.RFC3339Nano),
		"items":  out,
	})
}

type pushLogOut struct {
	ID         int64     `json:"id"`
	Token      *string   `json:"token"` // 令牌的名字
	Kind       string    `json:"kind"`
	Status     string    `json:"status"`
	Reason     *string   `json:"reason,omitempty"`
	ContentID  *string   `json:"content_id,omitempty"`
	ExternalID *string   `json:"external_id,omitempty"`
	CreatedAt  time.Time `json:"created_at"`
}

// pushLogs 返回最近的推送记录，App 的「Agent 接入」页用。
func (s *Server) pushLogs(w http.ResponseWriter, r *http.Request, c clientAuth) {
	logs, err := s.st.PushLogs(r.Context(), c.UserID, 50)
	if err != nil {
		s.fail(w, r, err)
		return
	}
	out := make([]pushLogOut, 0, len(logs))
	for _, l := range logs {
		out = append(out, pushLogOut{l.ID, l.TokenName, l.Kind, l.Status, l.Reason, l.ContentID, l.ExternalID, l.CreatedAt.UTC()})
	}
	writeJSON(w, http.StatusOK, map[string]any{"logs": out})
}
