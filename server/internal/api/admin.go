package api

import (
	"embed"
	"errors"
	"net/http"
	"strings"
	"time"
	"unicode/utf8"

	"dailyarch/internal/config"
	"dailyarch/internal/store"
)

// 后台：运营者自己用的页面，地址是 /admin。三块：
//   - 概览：每天的推送、AI 调用和 token 用量（这个文件）
//   - 用户：每个人的用量，改等级和备注，停用、删除，看一个人的设备和令牌（这个文件和 admin_users.go）
//   - 模型：换 AI 的接口地址、密钥、模型名（admin_ai.go）
//
// 页面是几个静态文件，谁都能打开，里面没有数据；数据接口（/v1/admin/…）要管理员令牌，
// 就是 dailyarch admin-token 建的那种。页面把令牌存在浏览器这一个标签页里，关掉就没了。

//go:embed admin/index.html admin/admin.css admin/admin.js
var adminFiles embed.FS

const (
	adminTrendDays = 30   // 趋势图画多少天
	adminMaxUsers  = 2000 // 用户表最多列多少人
	adminMaxNote   = 200  // 备注的长度
	// 一个管理员令牌每分钟能调多少次后台接口。每个地址每分钟的总请求数（DA_IP_RATE_PER_MIN）照样管着。
	adminRatePerMinute = 240
)

var adminTypes = map[string]string{
	"index.html": "text/html; charset=utf-8",
	"admin.css":  "text/css; charset=utf-8",
	"admin.js":   "text/javascript; charset=utf-8",
}

func (s *Server) adminPage(w http.ResponseWriter, r *http.Request) {
	name := r.PathValue("file")
	if name == "" {
		name = "index.html"
	}
	ctype, ok := adminTypes[name]
	if !ok {
		writeError(w, http.StatusNotFound, "not_found", "no such endpoint")
		return
	}
	raw, err := adminFiles.ReadFile("admin/" + name)
	if err != nil {
		s.fail(w, r, err)
		return
	}
	h := w.Header()
	h.Set("Content-Type", ctype)
	// 页面只加载自己的脚本和样式，只连自己的服务器，不能被别的网页嵌进去
	h.Set("Content-Security-Policy",
		"default-src 'none'; script-src 'self'; style-src 'self'; connect-src 'self'; base-uri 'none'; form-action 'none'; frame-ancestors 'none'")
	h.Set("X-Content-Type-Options", "nosniff")
	h.Set("Referrer-Policy", "no-referrer")
	h.Set("Cache-Control", "no-cache")
	w.WriteHeader(http.StatusOK)
	w.Write(raw) //nolint:errcheck
}

// admin 要求请求带管理员令牌。
//
// 限流和推送接口分开算：后台是人在页面上点的，点一下要连带刷新好几个接口，
// 按 Agent 推送的额度（默认每分钟 30 次）算的话连着操作几下就被自己限住了。
func (s *Server) admin(h func(w http.ResponseWriter, r *http.Request)) http.Handler {
	return http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		t, ok := s.tokenAuth(w, r)
		if !ok {
			return
		}
		// 先限流再看角色：普通用户的令牌打到这里照旧按推送的额度算，不能白白打个不停
		limiter := s.tokenRL
		if t.Role == "admin" {
			limiter = s.adminRL
		}
		if ok, retry := limiter.Allow(t.ID); !ok {
			tooMany(w, retry, "rate_limited", "too many requests for this token")
			return
		}
		if t.Role != "admin" {
			writeError(w, http.StatusForbidden, "forbidden", "an admin token is required")
			return
		}
		w.Header().Set("Cache-Control", "no-store")
		h(w, r)
	})
}

type adminDayOut struct {
	Date             string `json:"date"`
	NewUsers         int    `json:"new_users"`
	ActiveUsers      int    `json:"active_users"`
	Pushes           int    `json:"pushes"` // 新建的条数
	PushUpdated      int    `json:"push_updated"`
	PushRejected     int    `json:"push_rejected"`
	Asks             int    `json:"asks"`
	Translations     int    `json:"translations"`
	PromptTokens     int64  `json:"prompt_tokens"`
	CompletionTokens int64  `json:"completion_tokens"`
}

// adminOverview 处理 GET /v1/admin/overview：用户数、服务器现在的设置、最近 30 天每天的用量。
func (s *Server) adminOverview(w http.ResponseWriter, r *http.Request) {
	day, dayStart := s.today()
	counts, err := s.st.AdminUserCounts(r.Context())
	if err != nil {
		s.fail(w, r, err)
		return
	}
	from := dayStart.AddDate(0, 0, -(adminTrendDays - 1)).Format(time.DateOnly)
	days, err := s.st.AdminDaily(r.Context(), from, day, s.cfg.TZ)
	if err != nil {
		s.fail(w, r, err)
		return
	}
	daily := make([]adminDayOut, 0, len(days))
	for _, d := range days {
		daily = append(daily, adminDayOut{
			Date: d.Day, NewUsers: d.NewUsers, ActiveUsers: d.ActiveUsers,
			Pushes: d.PushCreated, PushUpdated: d.PushUpdated, PushRejected: d.PushRejected,
			Asks: d.Asks, Translations: d.Translations,
			PromptTokens: d.PromptTokens, CompletionTokens: d.CompletionTokens,
		})
	}
	out := map[string]any{
		"date":     day,
		"timezone": s.cfg.TZ,
		"users": map[string]int{
			"total": counts.Total, "free": counts.Free, "paid": counts.Paid, "disabled": counts.Disabled,
		},
		"server": map[string]any{
			"registration":  s.registration(),
			"default_tier":  s.cfg.DefaultTier,
			"free_plan":     s.plan(config.TierFree),
			"ai_configured": s.llm() != nil,
		},
		"daily": daily,
	}
	if ai := s.llm(); ai != nil {
		out["server"].(map[string]any)["ai_model"] = ai.Model()
	}
	writeJSON(w, http.StatusOK, out)
}

type adminUserOut struct {
	ID               string     `json:"id"`
	Tier             string     `json:"tier"`
	Note             string     `json:"note"`
	CreatedAt        time.Time  `json:"created_at"`
	LastActiveAt     *time.Time `json:"last_active_at"`
	Disabled         bool       `json:"disabled"`
	Devices          []string   `json:"devices"`
	Tokens           int        `json:"tokens"`
	Pushes           int        `json:"pushes"`
	PushRejected     int        `json:"push_rejected"`
	Asks             int        `json:"asks"`
	Translations     int        `json:"translations"`
	PromptTokens     int64      `json:"prompt_tokens"`
	CompletionTokens int64      `json:"completion_tokens"`
}

func toAdminUserOut(u store.AdminUser) adminUserOut {
	return adminUserOut{
		ID: u.ID, Tier: u.Tier, Note: u.Note, CreatedAt: u.CreatedAt, LastActiveAt: u.LastActiveAt,
		Disabled: u.Disabled, Devices: u.Devices, Tokens: u.Tokens,
		Pushes: u.PushCreated, PushRejected: u.PushRejected, Asks: u.Asks, Translations: u.Translations,
		PromptTokens: u.PromptTokens, CompletionTokens: u.CompletionTokens,
	}
}

// adminSince 把 ?days=N 变成用量从哪一天算起。1 是今天，7 是含今天在内的最近 7 天。
func (s *Server) adminSince(r *http.Request) (days int, since time.Time, ok bool) {
	days = 1
	if text := r.URL.Query().Get("days"); text != "" {
		n := 0
		for _, c := range text {
			if c < '0' || c > '9' || n > 1000 {
				return 0, since, false
			}
			n = n*10 + int(c-'0')
		}
		days = n
	}
	if days < 1 || days > 366 {
		return 0, since, false
	}
	_, dayStart := s.today()
	return days, dayStart.AddDate(0, 0, -(days - 1)), true
}

// adminUsers 处理 GET /v1/admin/users?days=N：全部用户，和每个人最近 N 天的用量。
func (s *Server) adminUsers(w http.ResponseWriter, r *http.Request) {
	days, since, ok := s.adminSince(r)
	if !ok {
		writeError(w, http.StatusBadRequest, "validation_failed", "days must be a number from 1 to 366")
		return
	}
	users, err := s.st.AdminUsers(r.Context(), since, since.Format(time.DateOnly), adminMaxUsers+1)
	if err != nil {
		s.fail(w, r, err)
		return
	}
	more := len(users) > adminMaxUsers
	if more {
		users = users[:adminMaxUsers]
	}
	out := make([]adminUserOut, 0, len(users))
	for _, u := range users {
		out = append(out, toAdminUserOut(u))
	}
	writeJSON(w, http.StatusOK, map[string]any{
		"days": days, "since": since.Format(time.DateOnly), "users": out, "more": more,
	})
}

// adminUpdateUser 处理 PATCH /v1/admin/users/{id}：改等级（tier）、备注（note）、停用或恢复（disabled），给哪个改哪个。
func (s *Server) adminUpdateUser(w http.ResponseWriter, r *http.Request) {
	id, ok := pathID(w, r)
	if !ok {
		return
	}
	var in struct {
		Tier     *string `json:"tier"`
		Note     *string `json:"note"`
		Disabled *bool   `json:"disabled"`
	}
	if !s.readJSON(w, r, &in) {
		return
	}
	var issues []Issue
	if in.Tier == nil && in.Note == nil && in.Disabled == nil {
		issues = append(issues, Issue{"", "required: provide tier, note or disabled"})
	}
	if in.Tier != nil && *in.Tier != config.TierFree && *in.Tier != config.TierPaid {
		issues = append(issues, Issue{"tier", "invalid: use free or paid"})
	}
	if in.Note != nil {
		*in.Note = strings.Join(strings.Fields(*in.Note), " ") // 备注是一行字
		if utf8.RuneCountInString(*in.Note) > adminMaxNote {
			issues = append(issues, Issue{"note", "too_long: max " + itoa(adminMaxNote) + " characters"})
		}
	}
	if issues != nil {
		writeError(w, http.StatusBadRequest, "validation_failed", "request body is invalid", issues...)
		return
	}
	var err error
	if in.Tier != nil {
		err = s.st.AdminSetUserTier(r.Context(), id, *in.Tier)
	}
	if err == nil && in.Note != nil {
		err = s.st.AdminSetUserNote(r.Context(), id, *in.Note)
	}
	if errors.Is(err, store.ErrNotFound) {
		writeError(w, http.StatusNotFound, "not_found", "no such user")
		return
	}
	if err != nil {
		s.fail(w, r, err)
		return
	}
	if in.Tier != nil {
		s.log.Info("admin set tier", "user", id, "tier", *in.Tier)
	}
	if in.Disabled != nil {
		// 前面两步没报「没有这个用户」，或者这是唯一的一步：用户在不在由下面取用户那一步说
		if _, err := s.st.AdminSetUsersDisabled(r.Context(), []string{id}, *in.Disabled); err != nil {
			s.fail(w, r, err)
			return
		}
		s.log.Info("admin set disabled", "user", id, "disabled", *in.Disabled)
	}
	_, dayStart := s.today()
	u, err := s.st.AdminUser(r.Context(), id, dayStart, dayStart.Format(time.DateOnly))
	if errors.Is(err, store.ErrNotFound) {
		writeError(w, http.StatusNotFound, "not_found", "no such user")
		return
	}
	if err != nil {
		s.fail(w, r, err)
		return
	}
	writeJSON(w, http.StatusOK, toAdminUserOut(u))
}
