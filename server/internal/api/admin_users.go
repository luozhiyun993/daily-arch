package api

import (
	"context"
	"errors"
	"net/http"
	"time"

	"dailyarch/internal/config"
	"dailyarch/internal/store"
)

// 后台的「用户」页里动一个人或一批人的接口：看详情、删除、成批改，移除某台设备、吊销某个令牌。
// 改单个人的等级、备注、停用在 admin.go 的 adminUpdateUser。

const (
	adminMaxBatch    = 500  // 一次最多动多少个用户
	adminMaxIdleDays = 3650 // 「多少天没动静」最多填多少
)

type adminDeviceOut struct {
	ID         string     `json:"id"`
	Name       string     `json:"name"`
	Platform   string     `json:"platform"`
	CreatedAt  time.Time  `json:"created_at"`
	LastSeenAt *time.Time `json:"last_seen_at"`
}

type adminTokenOut struct {
	ID         string     `json:"id"`
	Name       string     `json:"name"`
	Hint       string     `json:"hint"`
	Scopes     []string   `json:"scopes"`
	CreatedAt  time.Time  `json:"created_at"`
	LastUsedAt *time.Time `json:"last_used_at"`
}

// adminUserDetail 处理 GET /v1/admin/users/{id}：一个用户的全部情况。
// 用量是最近 30 天的：合计在 user 里，每天的在 daily 里。
func (s *Server) adminUserDetail(w http.ResponseWriter, r *http.Request) {
	id, ok := pathID(w, r)
	if !ok {
		return
	}
	ctx := r.Context()
	day, dayStart := s.today()
	since := dayStart.AddDate(0, 0, -(adminTrendDays - 1))
	u, err := s.st.AdminUser(ctx, id, since, since.Format(time.DateOnly))
	if errors.Is(err, store.ErrNotFound) {
		writeError(w, http.StatusNotFound, "not_found", "no such user")
		return
	}
	if err != nil {
		s.fail(w, r, err)
		return
	}
	devices, err := s.st.ListDevices(ctx, id)
	if err != nil {
		s.fail(w, r, err)
		return
	}
	tokens, err := s.st.ListTokens(ctx, id)
	if err != nil {
		s.fail(w, r, err)
		return
	}
	data, err := s.st.AdminUserDataCounts(ctx, id)
	if err != nil {
		s.fail(w, r, err)
		return
	}
	days, err := s.st.AdminUserDaily(ctx, id, since.Format(time.DateOnly), day, s.cfg.TZ)
	if err != nil {
		s.fail(w, r, err)
		return
	}
	devOut := make([]adminDeviceOut, 0, len(devices))
	for _, d := range devices {
		devOut = append(devOut, adminDeviceOut{d.ID, d.Name, d.Platform, d.CreatedAt, d.LastSeenAt})
	}
	tokOut := make([]adminTokenOut, 0, len(tokens))
	for _, t := range tokens {
		tokOut = append(tokOut, adminTokenOut{t.ID, t.Name, t.Hint, t.Scopes, t.CreatedAt, t.LastUsedAt})
	}
	daily := make([]adminDayOut, 0, len(days))
	for _, d := range days {
		daily = append(daily, adminDayOut{
			Date: d.Day, Pushes: d.PushCreated, PushUpdated: d.PushUpdated, PushRejected: d.PushRejected,
			Asks: d.Asks, Translations: d.Translations,
			PromptTokens: d.PromptTokens, CompletionTokens: d.CompletionTokens,
		})
	}
	writeJSON(w, http.StatusOK, map[string]any{
		"user":    toAdminUserOut(u),
		"days":    adminTrendDays,
		"devices": devOut,
		"tokens":  tokOut,
		"data": map[string]int{
			"contents": data.Contents, "scenes": data.Scenes, "sync_records": data.SyncRecords,
		},
		"daily": daily,
	})
}

// adminDeleteUser 处理 DELETE /v1/admin/users/{id}：删掉这个用户和他的全部数据，不能恢复。
func (s *Server) adminDeleteUser(w http.ResponseWriter, r *http.Request) {
	id, ok := pathID(w, r)
	if !ok {
		return
	}
	n, err := s.st.AdminDeleteUsers(r.Context(), []string{id}, nil)
	if err != nil {
		s.fail(w, r, err)
		return
	}
	if n == 0 {
		writeError(w, http.StatusNotFound, "not_found", "no such user")
		return
	}
	s.log.Info("admin deleted user", "user", id)
	w.WriteHeader(http.StatusNoContent)
}

// adminRevokeDevice 处理 DELETE /v1/admin/users/{id}/devices/{device}：移除用户的一台设备，它马上被退出登录。
func (s *Server) adminRevokeDevice(w http.ResponseWriter, r *http.Request) {
	s.adminRevoke(w, r, "device", s.st.RevokeDevice)
}

// adminRevokeToken 处理 DELETE /v1/admin/users/{id}/tokens/{token}：吊销用户的一个 Agent 令牌。
func (s *Server) adminRevokeToken(w http.ResponseWriter, r *http.Request) {
	s.adminRevoke(w, r, "token", s.st.RevokeToken)
}

func (s *Server) adminRevoke(w http.ResponseWriter, r *http.Request, what string,
	revoke func(ctx context.Context, userID, id string) error) {
	userID, ok := pathID(w, r)
	if !ok {
		return
	}
	id, ok := pathUUID(w, r, what)
	if !ok {
		return
	}
	// 只动普通用户的东西：系统用户名下是管理员令牌，不在这里吊销
	person, err := s.st.AdminIsPerson(r.Context(), userID)
	if err != nil {
		s.fail(w, r, err)
		return
	}
	if !person {
		writeError(w, http.StatusNotFound, "not_found", "no such user")
		return
	}
	err = revoke(r.Context(), userID, id)
	if errors.Is(err, store.ErrNotFound) {
		writeError(w, http.StatusNotFound, "not_found", "no such "+what)
		return
	}
	if err != nil {
		s.fail(w, r, err)
		return
	}
	s.log.Info("admin revoked "+what, "user", userID, what, id)
	w.WriteHeader(http.StatusNoContent)
}

// adminBatchUsers 处理 POST /v1/admin/users/batch：对一批用户做同一件事。
//
//	{"action": "tier", "ids": […], "tier": "free"}     改等级
//	{"action": "disable" | "enable", "ids": […]}        停用、恢复
//	{"action": "delete", "ids": […], "idle_days": 7}    删除；带 idle_days 时只删这么多天没动静的
//
// 返回实际动了几个（changed）：本来就是那样的、已经不存在的、因为又有了动静没删的都不算。
func (s *Server) adminBatchUsers(w http.ResponseWriter, r *http.Request) {
	var in struct {
		Action   string   `json:"action"`
		IDs      []string `json:"ids"`
		Tier     string   `json:"tier"`
		IdleDays *int     `json:"idle_days"`
	}
	if !s.readJSON(w, r, &in) {
		return
	}
	var issues []Issue
	switch in.Action {
	case "tier":
		if in.Tier != config.TierFree && in.Tier != config.TierPaid {
			issues = append(issues, Issue{"tier", "invalid: use free or paid"})
		}
	case "disable", "enable", "delete":
		if in.Tier != "" {
			issues = append(issues, Issue{"tier", "invalid: only with action tier"})
		}
	default:
		issues = append(issues, Issue{"action", "invalid: use tier, disable, enable or delete"})
	}
	if in.IdleDays != nil && (in.Action != "delete" || *in.IdleDays < 1 || *in.IdleDays > adminMaxIdleDays) {
		issues = append(issues, Issue{"idle_days", "invalid: 1 to " + itoa(adminMaxIdleDays) + ", only with action delete"})
	}
	switch {
	case len(in.IDs) == 0:
		issues = append(issues, Issue{"ids", "required"})
	case len(in.IDs) > adminMaxBatch:
		issues = append(issues, Issue{"ids", "too_long: max " + itoa(adminMaxBatch)})
	default:
		for i, id := range in.IDs {
			if !uuidRe.MatchString(id) {
				issues = append(issues, Issue{"ids[" + itoa(i) + "]", "invalid: not a user ID"})
				break
			}
		}
	}
	if issues != nil {
		writeError(w, http.StatusBadRequest, "validation_failed", "request body is invalid", issues...)
		return
	}
	var (
		n   int
		err error
	)
	switch in.Action {
	case "tier":
		n, err = s.st.AdminSetUsersTier(r.Context(), in.IDs, in.Tier)
	case "disable", "enable":
		n, err = s.st.AdminSetUsersDisabled(r.Context(), in.IDs, in.Action == "disable")
	case "delete":
		var idleSince *time.Time
		if in.IdleDays != nil {
			t := s.now().AddDate(0, 0, -*in.IdleDays)
			idleSince = &t
		}
		n, err = s.st.AdminDeleteUsers(r.Context(), in.IDs, idleSince)
	}
	if err != nil {
		s.fail(w, r, err)
		return
	}
	s.log.Info("admin batch", "action", in.Action, "tier", in.Tier, "requested", len(in.IDs), "changed", n)
	writeJSON(w, http.StatusOK, map[string]any{"action": in.Action, "requested": len(in.IDs), "changed": n})
}
