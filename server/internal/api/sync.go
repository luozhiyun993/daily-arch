package api

import (
	"encoding/json"
	"errors"
	"net/http"
	"regexp"
	"strconv"
	"time"

	"dailyarch/internal/store"
)

// 学习数据同步。记录的内容由客户端定义（见 app/DailyArchKit 的 Learning.swift），服务端只管存和发。

const (
	syncMaxBody     = 1 << 20 // 一次同步的请求体上限
	syncMaxChanges  = 500     // 一次最多带多少条改动
	syncMaxDataSize = 16 << 10
	// 提问串里有 AI 的回答，比别的记录长
	syncMaxAskSize = 64 << 10
	syncPageSize   = 500
)

var (
	syncKinds = map[string]bool{"item": true, "log": true, "progress": true, "activity": true, "ask": true}
	syncIDRe  = regexp.MustCompile(`^[A-Za-z0-9._:#\-]{1,200}$`)
)

type syncRecordJSON struct {
	Kind      string          `json:"kind"`
	ID        string          `json:"id"`
	UpdatedAt time.Time       `json:"updated_at"`
	Deleted   bool            `json:"deleted,omitempty"`
	Data      json.RawMessage `json:"data"`
}

type syncIn struct {
	Since   int64            `json:"since"`
	Changes []syncRecordJSON `json:"changes"`
}

// sync 处理 POST /v1/sync（上传改动并拉取）和 GET /v1/sync?since=（只拉取）。
func (s *Server) sync(w http.ResponseWriter, r *http.Request, c clientAuth) {
	var in syncIn
	if r.Method == http.MethodGet {
		if v := r.URL.Query().Get("since"); v != "" {
			n, err := strconv.ParseInt(v, 10, 64)
			if err != nil || n < 0 {
				writeError(w, http.StatusBadRequest, "validation_failed", "request is invalid",
					Issue{"since", "invalid: pass back the cursor from the previous response"})
				return
			}
			in.Since = n
		}
	} else {
		raw, ok := s.readBodyLimit(w, r, syncMaxBody)
		if !ok {
			return
		}
		if issues := decodeStrict(raw, &in); issues != nil {
			writeError(w, http.StatusBadRequest, "validation_failed", "request body is invalid", issues...)
			return
		}
	}

	var issues []Issue
	if in.Since < 0 {
		issues = append(issues, Issue{"since", "invalid"})
	}
	if len(in.Changes) > syncMaxChanges {
		issues = append(issues, Issue{"changes", "too_long: max " + itoa(syncMaxChanges) + " per request"})
		in.Changes = nil
	}
	if len(in.Changes) > 0 && !s.cfg.WritesEnabled {
		writeError(w, http.StatusServiceUnavailable, "writes_disabled", "writing is temporarily turned off on this server")
		return
	}
	changes := make([]store.SyncRecord, 0, len(in.Changes))
	for i, ch := range in.Changes {
		path := "changes[" + itoa(i) + "]."
		maxSize := syncMaxDataSize
		if ch.Kind == "ask" {
			maxSize = syncMaxAskSize
		}
		switch {
		case !syncKinds[ch.Kind]:
			issues = append(issues, Issue{path + "kind", "invalid: use item, log, progress, activity or ask"})
		case !syncIDRe.MatchString(ch.ID):
			issues = append(issues, Issue{path + "id", "invalid"})
		case ch.UpdatedAt.IsZero():
			issues = append(issues, Issue{path + "updated_at", "required"})
		case len(ch.Data) > maxSize:
			issues = append(issues, Issue{path + "data", "too_long: max " + itoa(maxSize>>10) + " KB"})
		case len(ch.Data) == 0 || ch.Data[0] != '{':
			issues = append(issues, Issue{path + "data", "invalid: must be an object"})
		default:
			changes = append(changes, store.SyncRecord{
				Kind: ch.Kind, ID: ch.ID, Data: string(ch.Data), UpdatedAt: ch.UpdatedAt.UTC(), Deleted: ch.Deleted,
			})
		}
	}
	if issues != nil {
		writeError(w, http.StatusBadRequest, "validation_failed", "request body is invalid", issues...)
		return
	}

	records, cursor, more, err := s.st.Sync(r.Context(), c.UserID, in.Since, changes, syncPageSize, s.cfg.Limits.MaxSyncRecords)
	if errors.Is(err, store.ErrStorage) {
		writeError(w, http.StatusInsufficientStorage, "storage_full", "learning data limit reached")
		return
	}
	if err != nil {
		s.fail(w, r, err)
		return
	}
	out := make([]syncRecordJSON, 0, len(records))
	for _, rec := range records {
		out = append(out, syncRecordJSON{rec.Kind, rec.ID, rec.UpdatedAt.UTC(), rec.Deleted, json.RawMessage(rec.Data)})
	}
	writeJSON(w, http.StatusOK, map[string]any{"cursor": cursor, "more": more, "changes": out})
}
