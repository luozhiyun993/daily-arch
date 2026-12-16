package api

import (
	"net/http"
	"time"

	"dailyarch/internal/config"
)

// 用户分级：免费（free）和付费（paid）。
// 免费用户每天能推的内容有上限，默认不能用 AI；付费用户没有每日推送配额，可以用 AI。
// 数值都在配置里（DA_FREE_*），新用户是哪一级由 DA_DEFAULT_TIER 决定，
// 之后由管理员用 dailyarch set-tier 改。

// planOut 是一个等级能做什么，App 拿它来写说明、决定显示哪些入口。
type planOut struct {
	Tier       string `json:"tier"`
	PushPerDay *int   `json:"push_per_day"` // 每天能新建多少条内容，null 表示不限
	AI         bool   `json:"ai"`           // 能不能提问、让 AI 改写
	Translate  bool   `json:"translate"`    // 能不能用选中翻译
}

func (s *Server) plan(tier string) planOut {
	if tier != config.TierFree {
		return planOut{Tier: config.TierPaid, AI: true, Translate: true}
	}
	free := s.cfg.Free
	out := planOut{Tier: config.TierFree, AI: free.AI, Translate: free.Translate}
	if free.PushPerDay > 0 {
		out.PushPerDay = &free.PushPerDay
	}
	return out
}

// dailyQuota 返回这个等级今天能新建多少条 kind 类的内容，以及各类加在一起能新建多少。0 表示不限。
func (s *Server) dailyQuota(tier, kind string) (perKind, total int) {
	if tier != config.TierFree {
		return 0, 0
	}
	return s.cfg.Limits.Quota(kind), s.cfg.Free.PushPerDay
}

func (s *Server) totalQuotaExceeded(w http.ResponseWriter, dayStart time.Time) {
	tooMany(w, dayStart.AddDate(0, 0, 1).Sub(s.now()), "quota_exceeded",
		"daily quota for free accounts ("+itoa(s.cfg.Free.PushPerDay)+" new items) is used up")
}

// registration 说这台服务器怎么收新用户：open（直接建）、code（要注册口令）、closed（不收）。
func (s *Server) registration() string {
	switch {
	case s.cfg.OpenRegistration:
		return "open"
	case s.cfg.RegistrationCode != "":
		return "code"
	}
	return "closed"
}

// serverInfo 处理 GET /v1/server：不用登录就能看的服务器说明。
// App 的引导页用它决定要不要让用户填注册口令，并告诉用户在这台服务器上新建的账户有什么限制。
func (s *Server) serverInfo(w http.ResponseWriter, r *http.Request) {
	writeJSON(w, http.StatusOK, map[string]any{
		"registration":  s.registration(),
		"default_tier":  s.cfg.DefaultTier,
		"plan":          s.plan(s.cfg.DefaultTier), // 新用户得到的
		"ai_configured": s.llm() != nil,
	})
}

// account 处理 GET /v1/account：这个用户是谁、是哪一级、能做什么。
func (s *Server) account(w http.ResponseWriter, r *http.Request, c clientAuth) {
	writeJSON(w, http.StatusOK, map[string]any{
		"user_id":       c.UserID,
		"plan":          s.plan(c.Tier),
		"default_tier":  s.cfg.DefaultTier,
		"ai_configured": s.llm() != nil,
	})
}
