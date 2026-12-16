package api

import (
	"context"
	"encoding/json"
	"errors"
	"io"
	"net/http"
	"net/url"
	"strings"
	"time"
	"unicode"
	"unicode/utf8"

	"dailyarch/internal/config"
	"dailyarch/internal/llm"
	"dailyarch/internal/secret"
	"dailyarch/internal/store"
)

// 后台的「模型」页：运营者在页面上换对话接口的地址、密钥、模型名，保存即生效，不用改环境变量再重启。
//
// 存在数据库的 settings 表里（key 是 ai）。有这一行时以它为准；没有时用环境变量里的 DA_AI_*。
// 密钥只进不出：接口只说「存了没有」和末四位，完整的密钥不会发回浏览器，也不进日志。

const (
	aiSettingKey    = "ai"
	aiMaxBaseURL    = 300
	aiMaxModel      = 100
	aiMaxKey        = 500
	aiMinMaxTokens  = 16
	aiMaxMaxTokens  = 32768
	aiTestTimeout   = 20 * time.Second
	aiTestMaxReply  = 120 // 测试时带回来的回答最多多少个字
	aiTestMaxDetail = 300 // 上游的报错最多带回来多少个字
)

// aiState 是现在生效的 AI 配置和按它建好的客户端。建好之后不改，要变就整个换一个。
type aiState struct {
	cfg       config.AI
	enabled   bool        // 运营者没有把 AI 关掉
	client    *llm.Client // 关掉了、或者没有密钥时为 nil
	dashboard bool        // 是在后台保存的，不是环境变量里的
	updatedAt time.Time   // 在后台保存的时间
}

func newAIState(cfg config.AI, enabled, dashboard bool, updatedAt time.Time) *aiState {
	st := &aiState{cfg: cfg, enabled: enabled, dashboard: dashboard, updatedAt: updatedAt}
	if enabled && cfg.Enabled() {
		st.client = newLLM(cfg)
	}
	return st
}

func newLLM(cfg config.AI) *llm.Client {
	thinking := cfg.Thinking
	if thinking == "omit" {
		thinking = ""
	}
	return llm.New(cfg.BaseURL, cfg.APIKey, cfg.Model, cfg.MaxTokens, thinking, cfg.ReportUsage)
}

// llm 返回现在用的客户端，没有配 AI 时是 nil。
func (s *Server) llm() *llm.Client { return s.ai.Load().client }

// setAI 换上新的配置。正在进行的回答照旧的走完。
func (s *Server) setAI(next *aiState) {
	if old := s.ai.Swap(next); old != nil && old.client != nil {
		old.client.Close()
	}
}

// aiSetting 是存在 settings 表里的样子。
type aiSetting struct {
	Enabled     bool   `json:"enabled"`
	BaseURL     string `json:"base_url"`
	APIKey      string `json:"api_key"`
	Model       string `json:"model"`
	Thinking    string `json:"thinking"`
	MaxTokens   int    `json:"max_tokens"`
	ReportUsage bool   `json:"report_usage"`
}

// LoadSettings 读出运营者在后台保存过的设置，启动时调一次。没保存过就什么都不变。
func (s *Server) LoadSettings(ctx context.Context) error {
	raw, at, err := s.st.Setting(ctx, aiSettingKey)
	if errors.Is(err, store.ErrNotFound) {
		return nil
	}
	if err != nil {
		return err
	}
	var v aiSetting
	if err := json.Unmarshal(raw, &v); err != nil {
		// 这一行坏了不该让服务起不来：照环境变量的跑，等运营者在后台重新保存
		s.log.Warn("the saved AI settings cannot be read, using the environment instead", "error", err)
		return nil
	}
	s.setAI(newAIState(config.AI{
		BaseURL: v.BaseURL, APIKey: v.APIKey, Model: v.Model, Thinking: v.Thinking,
		MaxTokens: v.MaxTokens, ReportUsage: v.ReportUsage,
	}, v.Enabled, true, at))
	s.log.Info("AI settings come from the dashboard", "model", v.Model, "enabled", v.Enabled)
	return nil
}

func (s *Server) aiOut(st *aiState) map[string]any {
	out := map[string]any{
		"enabled":      st.enabled,
		"active":       st.client != nil, // 现在能不能回答：开着，而且有密钥
		"source":       "env",
		"base_url":     st.cfg.BaseURL,
		"model":        st.cfg.Model,
		"thinking":     st.cfg.Thinking,
		"max_tokens":   st.cfg.MaxTokens,
		"report_usage": st.cfg.ReportUsage,
		"api_key_set":  st.cfg.APIKey != "",
		"api_key_hint": keyHint(st.cfg.APIKey),
	}
	if st.dashboard {
		out["source"] = "dashboard"
		out["updated_at"] = st.updatedAt
	}
	return out
}

// keyHint 是密钥的末四位，给运营者认是哪一把。太短的密钥不露。
func keyHint(key string) string {
	if len(key) < 12 {
		return ""
	}
	return key[len(key)-4:]
}

type adminAIIn struct {
	Enabled     *bool  `json:"enabled"` // 不给当成 true
	BaseURL     string `json:"base_url"`
	APIKey      string `json:"api_key"` // 不给或者空的：沿用现在的密钥
	Model       string `json:"model"`
	Thinking    string `json:"thinking"`
	MaxTokens   int    `json:"max_tokens"`
	ReportUsage *bool  `json:"report_usage"` // 不给当成 true
}

// resolve 校验页面交上来的配置，和现在的配置合在一起（密钥没填时沿用）。
func (in *adminAIIn) resolve(cur config.AI) (cfg config.AI, enabled bool, issues []Issue) {
	enabled = in.Enabled == nil || *in.Enabled
	base, reason := cleanBaseURL(in.BaseURL)
	if reason != "" {
		issues = append(issues, Issue{"base_url", reason})
	}
	model := strings.TrimSpace(in.Model)
	switch {
	case model == "":
		issues = append(issues, Issue{"model", "required"})
	case utf8.RuneCountInString(model) > aiMaxModel:
		issues = append(issues, Issue{"model", tooLong(aiMaxModel)})
	case strings.IndexFunc(model, func(r rune) bool { return unicode.IsSpace(r) || unicode.IsControl(r) }) >= 0:
		issues = append(issues, Issue{"model", "invalid: no spaces"})
	}
	thinking := in.Thinking
	if thinking == "" {
		thinking = "disabled"
	}
	if thinking != "enabled" && thinking != "disabled" && thinking != "omit" {
		issues = append(issues, Issue{"thinking", "invalid: use enabled, disabled or omit"})
	}
	if in.MaxTokens < aiMinMaxTokens || in.MaxTokens > aiMaxMaxTokens {
		issues = append(issues, Issue{"max_tokens", "invalid: use " + itoa(aiMinMaxTokens) + " to " + itoa(aiMaxMaxTokens)})
	}
	key := strings.TrimSpace(in.APIKey)
	switch {
	case len(key) > aiMaxKey:
		issues = append(issues, Issue{"api_key", tooLong(aiMaxKey)})
	case strings.IndexFunc(key, func(r rune) bool { return unicode.IsSpace(r) || unicode.IsControl(r) || r > unicode.MaxASCII }) >= 0:
		issues = append(issues, Issue{"api_key", "invalid: not a key"})
	case strings.HasPrefix(key, secret.APITokenPrefix) || strings.HasPrefix(key, secret.SessionPrefix) || strings.HasPrefix(key, secret.DevicePrefix):
		// 浏览器的密码管理器可能把登录页的管理员令牌填进这一格。这种东西绝不能当成密钥存下来发给上游。
		issues = append(issues, Issue{"api_key", "invalid: this is a Daily Arch token, not the AI service's key"})
	case key != "":
	case cur.APIKey == "":
		if enabled {
			issues = append(issues, Issue{"api_key", "required"})
		}
	case reason == "" && !sameOrigin(cur.BaseURL, base):
		// 存着的密钥只发给它原来的那个地址。地址换了就得重新填一遍密钥，
		// 不然拿到管理员令牌的人把地址改成自己的服务器，就能把密钥骗走。
		issues = append(issues, Issue{"api_key", "required: enter the key again when the address changes"})
	default:
		key = cur.APIKey
	}
	report := in.ReportUsage == nil || *in.ReportUsage
	return config.AI{
		BaseURL: base, APIKey: key, Model: model, Thinking: thinking,
		MaxTokens: in.MaxTokens, ReportUsage: report,
	}, enabled, issues
}

// cleanBaseURL 把接口地址整理成 llm.New 要的样子，返回空的 reason 表示没问题。
// 有人会把完整的请求地址贴进来，结尾的 /chat/completions 去掉。
func cleanBaseURL(text string) (base, reason string) {
	text = strings.TrimRight(strings.TrimSpace(text), "/")
	text = strings.TrimRight(strings.TrimSuffix(text, "/chat/completions"), "/")
	if text == "" {
		return "", "required"
	}
	if utf8.RuneCountInString(text) > aiMaxBaseURL {
		return "", tooLong(aiMaxBaseURL)
	}
	u, err := url.Parse(text)
	if err != nil || (u.Scheme != "http" && u.Scheme != "https") || u.Hostname() == "" {
		return "", "invalid: use an http(s) address such as https://api.deepseek.com"
	}
	if u.User != nil || u.RawQuery != "" || u.Fragment != "" {
		return "", "invalid: no user name, query or fragment"
	}
	return text, ""
}

// sameOrigin 判断两个地址是不是同一个协议、主机和端口。
func sameOrigin(a, b string) bool {
	ua, errA := url.Parse(a)
	ub, errB := url.Parse(b)
	if errA != nil || errB != nil {
		return false
	}
	return strings.EqualFold(ua.Scheme, ub.Scheme) && strings.EqualFold(ua.Host, ub.Host)
}

// adminAI 处理 GET /v1/admin/ai：现在生效的配置（不含密钥）。
func (s *Server) adminAI(w http.ResponseWriter, r *http.Request) {
	writeJSON(w, http.StatusOK, s.aiOut(s.ai.Load()))
}

// adminSetAI 处理 PUT /v1/admin/ai：保存配置，马上生效。
func (s *Server) adminSetAI(w http.ResponseWriter, r *http.Request) {
	var in adminAIIn
	if !s.readJSON(w, r, &in) {
		return
	}
	s.aiMu.Lock()
	defer s.aiMu.Unlock()
	cfg, enabled, issues := in.resolve(s.ai.Load().cfg)
	if issues != nil {
		writeError(w, http.StatusBadRequest, "validation_failed", "request body is invalid", issues...)
		return
	}
	raw, err := json.Marshal(aiSetting{
		Enabled: enabled, BaseURL: cfg.BaseURL, APIKey: cfg.APIKey, Model: cfg.Model,
		Thinking: cfg.Thinking, MaxTokens: cfg.MaxTokens, ReportUsage: cfg.ReportUsage,
	})
	if err != nil {
		s.fail(w, r, err)
		return
	}
	at, err := s.st.PutSetting(r.Context(), aiSettingKey, raw)
	if err != nil {
		s.fail(w, r, err)
		return
	}
	next := newAIState(cfg, enabled, true, at)
	s.setAI(next)
	s.log.Info("admin set AI", "base_url", cfg.BaseURL, "model", cfg.Model, "enabled", enabled,
		"thinking", cfg.Thinking, "max_tokens", cfg.MaxTokens, "key_changed", strings.TrimSpace(in.APIKey) != "")
	writeJSON(w, http.StatusOK, s.aiOut(next))
}

// adminResetAI 处理 DELETE /v1/admin/ai：丢掉后台保存的配置，回到环境变量里的。
func (s *Server) adminResetAI(w http.ResponseWriter, r *http.Request) {
	s.aiMu.Lock()
	defer s.aiMu.Unlock()
	if err := s.st.DeleteSetting(r.Context(), aiSettingKey); err != nil {
		s.fail(w, r, err)
		return
	}
	next := newAIState(s.cfg.AI, true, false, time.Time{})
	s.setAI(next)
	s.log.Info("admin reset AI to the environment", "model", s.cfg.AI.Model)
	writeJSON(w, http.StatusOK, s.aiOut(next))
}

// adminTestAI 处理 POST /v1/admin/ai/test：用交上来的配置（不保存）真的问上游一句，看通不通。
// 配置本身不对是 400；配置没问题时总是 200，通没通看 ok。
func (s *Server) adminTestAI(w http.ResponseWriter, r *http.Request) {
	var in adminAIIn
	if !s.readJSON(w, r, &in) {
		return
	}
	cfg, _, issues := in.resolve(s.ai.Load().cfg)
	if issues == nil && cfg.APIKey == "" {
		issues = []Issue{{"api_key", "required"}}
	}
	if issues != nil {
		writeError(w, http.StatusBadRequest, "validation_failed", "request body is invalid", issues...)
		return
	}
	client := newLLM(cfg)
	defer client.Close()
	ctx, cancel := context.WithTimeout(r.Context(), aiTestTimeout)
	defer cancel()

	start := time.Now()
	out := map[string]any{"ok": false, "model": cfg.Model}
	fail := func(code string, status int, detail string) {
		out["code"] = code
		if status != 0 {
			out["status"] = status
		}
		if detail != "" {
			out["detail"] = clip(detail, aiTestMaxDetail)
		}
		out["ms"] = time.Since(start).Milliseconds()
		writeJSON(w, http.StatusOK, out)
	}
	stream, err := client.Open(ctx, []llm.Message{{Role: "user", Content: "Reply with the single word: OK"}})
	if err != nil {
		var up *llm.UpstreamError
		switch {
		case errors.As(err, &up):
			code := "ai_upstream"
			switch up.Status {
			case http.StatusUnauthorized, http.StatusForbidden:
				code = "ai_bad_key"
			case http.StatusPaymentRequired:
				code = "ai_no_balance"
			case http.StatusNotFound:
				code = "ai_not_found"
			case http.StatusTooManyRequests:
				code = "ai_busy"
			}
			fail(code, up.Status, upstreamMessage(up.Body))
		case errors.Is(ctx.Err(), context.DeadlineExceeded):
			fail("ai_timeout", 0, "")
		default:
			fail("ai_unreachable", 0, err.Error())
		}
		return
	}
	defer stream.Close()
	var reply strings.Builder
	for {
		delta, err := stream.Next()
		if errors.Is(err, io.EOF) {
			break
		}
		if err != nil {
			if errors.Is(ctx.Err(), context.DeadlineExceeded) {
				fail("ai_timeout", 0, "")
			} else {
				fail("ai_interrupted", 0, err.Error())
			}
			return
		}
		if reply.Len() < 4<<10 {
			reply.WriteString(delta)
		}
	}
	text := strings.TrimSpace(reply.String())
	if text == "" {
		// 多半是开着思考、回答上限又太小：上限全花在思考上了
		fail("ai_empty", 0, "")
		return
	}
	u := stream.Usage()
	out["ok"] = true
	out["reply"] = clip(text, aiTestMaxReply)
	out["ms"] = time.Since(start).Milliseconds()
	out["usage_reported"] = u.PromptTokens > 0 || u.CompletionTokens > 0
	out["prompt_tokens"] = u.PromptTokens
	out["completion_tokens"] = u.CompletionTokens
	writeJSON(w, http.StatusOK, out)
}

// upstreamMessage 从上游的报错里取出那句话。只认 OpenAI 那种 JSON 格式的报错：
// 别的内容（比如地址填成了内网里别的服务，回来一页 HTML）不往浏览器带。
func upstreamMessage(body string) string {
	var v struct {
		Error   json.RawMessage `json:"error"`
		Message string          `json:"message"`
	}
	if json.Unmarshal([]byte(body), &v) != nil {
		return ""
	}
	var obj struct {
		Message string `json:"message"`
	}
	if json.Unmarshal(v.Error, &obj) == nil && obj.Message != "" {
		return obj.Message
	}
	var text string
	if json.Unmarshal(v.Error, &text) == nil && text != "" {
		return text
	}
	return v.Message
}

// clip 把文字截到最多 max 个字，压成一行。
func clip(text string, max int) string {
	text = strings.Join(strings.Fields(text), " ")
	if utf8.RuneCountInString(text) <= max {
		return text
	}
	return string([]rune(text)[:max]) + "…"
}
