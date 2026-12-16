package api

import (
	"encoding/json"
	"errors"
	"net/http"
	"strings"
	"time"

	"dailyarch/internal/secret"
	"dailyarch/internal/store"
)

// writable 检查全局写入开关。
func (s *Server) writable(w http.ResponseWriter) bool {
	if !s.cfg.WritesEnabled {
		writeError(w, http.StatusServiceUnavailable, "writes_disabled", "pushing is temporarily turned off on this server")
		return false
	}
	return true
}

func requireScope(w http.ResponseWriter, t store.APIToken, kind string) bool {
	if !t.HasScope(kind) {
		writeError(w, http.StatusForbidden, "forbidden", "this token is not allowed to push "+kind)
		return false
	}
	return true
}

func writeIssues(w http.ResponseWriter, issues []Issue, oversize bool) {
	if oversize {
		writeError(w, http.StatusRequestEntityTooLarge, "content_too_large", "content is too long", issues...)
		return
	}
	writeError(w, http.StatusBadRequest, "validation_failed", "request body is invalid", issues...)
}

// summarize 把问题列表压成一行，存进推送记录。
func summarize(issues []Issue) string {
	parts := make([]string, 0, 3)
	for i, is := range issues {
		if i == 3 {
			parts = append(parts, "…")
			break
		}
		if is.Path == "" {
			parts = append(parts, is.Reason)
		} else {
			parts = append(parts, is.Path+": "+is.Reason)
		}
	}
	return strings.Join(parts, "; ")
}

func (s *Server) logRejected(r *http.Request, t store.APIToken, kind, externalID, reason string) {
	if !externalIDRe.MatchString(externalID) {
		externalID = ""
	}
	if err := s.st.LogRejected(r.Context(), t.ID, t.UserID, kind, externalID, reason); err != nil {
		s.log.Warn("log rejected push", "error", err)
	}
}

// resolveScope 决定内容的可见范围。没填时：普通令牌是 personal，管理员令牌是 broadcast。
// 只有管理员令牌能写 broadcast。
func resolveScope(t store.APIToken, requested string) (string, bool) {
	scope := requested
	if scope == "" {
		scope = "personal"
		if t.Role == "admin" {
			scope = "broadcast"
		}
	}
	return scope, scope != "broadcast" || t.Role == "admin"
}

// push 处理一卒和日读的推送。
func (s *Server) push(w http.ResponseWriter, r *http.Request, t store.APIToken, kind string) {
	if !s.writable(w) || !requireScope(w, t, kind) {
		return
	}
	raw, ok := s.readBody(w, r)
	if !ok {
		return
	}
	p, issues, oversize := s.parseContent(kind, raw)
	if issues != nil {
		s.logRejected(r, t, kind, p.ExternalID, summarize(issues))
		writeIssues(w, issues, oversize)
		return
	}
	scope, allowed := resolveScope(t, p.Scope)
	if !allowed {
		s.logRejected(r, t, kind, p.ExternalID, "broadcast requires an admin token")
		writeError(w, http.StatusForbidden, "forbidden", "only admin tokens can push broadcast content")
		return
	}
	meta, err := json.Marshal(p.Meta)
	if err != nil {
		s.fail(w, r, err)
		return
	}
	_, dayStart := s.today()
	params := store.PushParams{
		Kind: kind, Scope: scope, OwnerUserID: t.UserID, TokenID: t.ID,
		ExternalID: p.ExternalID, PublishAt: p.PublishAt, TZ: s.cfg.TZ,
		Category: p.Category, Level: p.Level, Title: p.Title,
		Body: p.Body, Meta: string(meta), Notify: p.Notify,
	}
	if t.Role != "admin" { // 运营者的广播不受个人配额限制
		params.DailyQuota, params.DailyTotal = s.dailyQuota(t.Tier, kind)
		params.DayStart = dayStart
		params.MaxPersonalItems = s.cfg.Limits.MaxPersonalItems
	}
	res, err := s.st.PushContent(r.Context(), params)
	switch {
	case errors.Is(err, store.ErrQuotaTotal):
		s.logRejected(r, t, kind, p.ExternalID, "daily quota for free accounts exceeded")
		s.totalQuotaExceeded(w, dayStart)
		return
	case errors.Is(err, store.ErrQuota):
		s.logRejected(r, t, kind, p.ExternalID, "daily quota exceeded")
		tooMany(w, dayStart.AddDate(0, 0, 1).Sub(s.now()), "quota_exceeded",
			"daily quota for "+kind+" is used up")
		return
	case errors.Is(err, store.ErrStorage):
		s.logRejected(r, t, kind, p.ExternalID, "storage limit reached")
		writeError(w, http.StatusInsufficientStorage, "storage_full",
			"personal content limit reached, delete some items first")
		return
	case err != nil:
		s.fail(w, r, err)
		return
	}
	status, code := "updated", http.StatusOK
	if res.Created {
		status, code = "created", http.StatusCreated
	}
	writeJSON(w, code, map[string]any{
		"id":          res.ID,
		"kind":        kind,
		"status":      status,
		"scope":       scope,
		"external_id": p.ExternalID,
		"publish_at":  res.PublishAt.UTC(),
		"scheduled":   res.PublishAt.After(s.now()),
	})
}

// validate 只校验不入库，供 Agent 推送前自查。
func (s *Server) validate(w http.ResponseWriter, r *http.Request, t store.APIToken) {
	kind := r.URL.Query().Get("kind")
	switch kind {
	case "brief", "article":
	case "scene":
		s.pushScene(w, r, t, true)
		return
	default:
		writeError(w, http.StatusBadRequest, "invalid_kind", "add ?kind=brief, ?kind=article or ?kind=scene")
		return
	}
	if !requireScope(w, t, kind) {
		return
	}
	raw, ok := s.readBody(w, r)
	if !ok {
		return
	}
	p, issues, oversize := s.parseContent(kind, raw)
	if issues != nil {
		writeIssues(w, issues, oversize)
		return
	}
	if _, allowed := resolveScope(t, p.Scope); !allowed {
		writeError(w, http.StatusForbidden, "forbidden", "only admin tokens can push broadcast content")
		return
	}
	writeJSON(w, http.StatusOK, map[string]any{"valid": true, "kind": kind})
}

// deletePush 撤回自己推的一条内容。
func (s *Server) deletePush(w http.ResponseWriter, r *http.Request, t store.APIToken) {
	if !s.writable(w) {
		return
	}
	id, ok := pathID(w, r)
	if !ok {
		return
	}
	err := s.st.DeleteContent(r.Context(), t.UserID, t.ID, id, t.Scopes)
	if errors.Is(err, store.ErrNotFound) && t.HasScope("scene") {
		err = s.st.DeleteScene(r.Context(), t.UserID, t.ID, id)
	}
	if errors.Is(err, store.ErrNotFound) {
		writeError(w, http.StatusNotFound, "not_found", "no such content pushed by you")
		return
	}
	if err != nil {
		s.fail(w, r, err)
		return
	}
	w.WriteHeader(http.StatusNoContent)
}

type quotaItem struct {
	Limit     *int `json:"limit"` // null 表示不限
	Used      int  `json:"used"`
	Remaining *int `json:"remaining"`
}

// quota 返回今天的配额用量。Agent 的访问令牌和 App 的会话令牌都能查。
func (s *Server) quota(w http.ResponseWriter, r *http.Request) {
	if strings.HasPrefix(bearer(r), secret.SessionPrefix) {
		s.client(func(w http.ResponseWriter, r *http.Request, c clientAuth) {
			s.writeQuota(w, r, c.UserID, c.Tier, false)
		}).ServeHTTP(w, r)
		return
	}
	s.agent(func(w http.ResponseWriter, r *http.Request, t store.APIToken) {
		s.writeQuota(w, r, t.UserID, t.Tier, t.Role == "admin")
	}).ServeHTTP(w, r)
}

func (s *Server) writeQuota(w http.ResponseWriter, r *http.Request, userID, tier string, unlimited bool) {
	day, dayStart := s.today()
	usage, err := s.st.QuotaUsage(r.Context(), userID, dayStart)
	if err != nil {
		s.fail(w, r, err)
		return
	}
	item := func(limit, used int) quotaItem {
		if unlimited || limit <= 0 {
			return quotaItem{Used: used}
		}
		remaining := max(limit-used, 0)
		return quotaItem{Limit: &limit, Used: used, Remaining: &remaining}
	}
	quota := map[string]quotaItem{}
	created, totalLimit := 0, 0
	for _, kind := range allScopes {
		perKind, total := s.dailyQuota(tier, kind)
		quota[kind] = item(perKind, usage.Created[kind])
		created += usage.Created[kind]
		totalLimit = total
	}
	if unlimited {
		tier = ""
	}
	writeJSON(w, http.StatusOK, map[string]any{
		"date":      day,
		"resets_at": dayStart.AddDate(0, 0, 1).UTC().Format(time.RFC3339),
		"tier":      tier, // 管理员令牌是空串
		"quota":     quota,
		// 各类内容加在一起今天能新建多少：免费用户有这个上限，付费用户没有
		"total":   item(totalLimit, created),
		"storage": item(s.cfg.Limits.MaxPersonalItems, usage.PersonalItems),
	})
}
