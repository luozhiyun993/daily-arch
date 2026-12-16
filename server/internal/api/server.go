// Package api 是 HTTP 接口层，对应设计文档第 7 节。
package api

import (
	"bytes"
	"encoding/json"
	"errors"
	"io"
	"log/slog"
	"math"
	"net"
	"net/http"
	"net/netip"
	"reflect"
	"regexp"
	"runtime/debug"
	"strconv"
	"strings"
	"sync"
	"sync/atomic"
	"time"

	"dailyarch/internal/config"
	"dailyarch/internal/ratelimit"
	"dailyarch/internal/secret"
	"dailyarch/internal/store"
)

// Server 持有接口层需要的全部依赖。
type Server struct {
	cfg config.Config
	st  *store.Store
	log *slog.Logger
	now func() time.Time

	ipRL       *ratelimit.Limiter // 每个 IP 的总请求数
	tokenRL    *ratelimit.Limiter // 每个访问令牌的请求数
	adminRL    *ratelimit.Limiter // 每个管理员令牌在后台接口上的请求数
	registerRL *ratelimit.Limiter // 每个 IP 的注册尝试
	sessionRL  *ratelimit.Limiter // 每个 IP 换会话令牌的次数
	linkFailRL *ratelimit.Limiter // 每个 IP 输错关联码 / 恢复码的次数
	aiRL       *ratelimit.Limiter // 每个用户每分钟向 AI 提问的次数
	trRL       *ratelimit.Limiter // 每个用户每分钟翻译的次数

	// 现在生效的 AI 配置和按它建的客户端。运营者在后台一改就整个换掉，所以每次用都现取（s.llm()）。
	ai   atomic.Pointer[aiState]
	aiMu sync.Mutex // 保存和恢复 AI 配置排队做，库里存的和内存里用的才对得上
}

// New 创建接口层。
func New(cfg config.Config, st *store.Store, log *slog.Logger) *Server {
	l := cfg.Limits
	if cfg.DefaultTier == "" { // 没经过 config.Load 直接拼出来的配置（测试）
		cfg.DefaultTier = config.TierPaid
	}
	s := &Server{
		cfg: cfg, st: st, log: log, now: time.Now,
		aiRL:       ratelimit.New(l.AIPerMinute, time.Minute),
		trRL:       ratelimit.New(l.AITranslatePerMinute, time.Minute),
		ipRL:       ratelimit.New(l.IPRatePerMinute, time.Minute),
		tokenRL:    ratelimit.New(l.RatePerMinute, time.Minute),
		adminRL:    ratelimit.New(adminRatePerMinute, time.Minute),
		registerRL: ratelimit.New(l.RegisterPerHour, time.Hour),
		sessionRL:  ratelimit.New(l.SessionsPerMinute, time.Minute),
		linkFailRL: ratelimit.New(l.LinkFailures, 10*time.Minute),
	}
	s.ai.Store(newAIState(cfg.AI, true, false, time.Time{}))
	return s
}

// Handler 返回带全部路由的 http.Handler。
func (s *Server) Handler() http.Handler {
	mux := http.NewServeMux()
	mux.HandleFunc("GET /healthz", s.health)

	// 还没有身份时调用的接口
	mux.HandleFunc("GET /v1/server", s.serverInfo)
	mux.HandleFunc("POST /v1/users", s.createUser)
	mux.HandleFunc("POST /v1/devices/link", s.linkDevice)
	mux.HandleFunc("POST /v1/sessions", s.createSession)

	// 客户端接口：会话令牌
	mux.Handle("GET /v1/account", s.client(s.account))
	mux.Handle("POST /v1/link-codes", s.client(s.createLinkCode))
	mux.Handle("GET /v1/devices", s.client(s.listDevices))
	mux.Handle("DELETE /v1/devices/{id}", s.client(s.deleteDevice))
	mux.Handle("POST /v1/recovery-code", s.client(s.resetRecoveryCode))
	mux.Handle("GET /v1/tokens", s.client(s.listTokens))
	mux.Handle("POST /v1/tokens", s.client(s.createToken))
	mux.Handle("DELETE /v1/tokens/{id}", s.client(s.deleteToken))
	mux.Handle("GET /v1/daily", s.client(s.daily))
	mux.Handle("GET /v1/contents/{id}", s.client(s.content))
	mux.Handle("GET /v1/changes", s.client(s.changes))
	mux.Handle("GET /v1/push/logs", s.client(s.pushLogs))
	mux.Handle("GET /v1/dict/{word}", s.client(s.dictLookup))
	mux.Handle("GET /v1/sync", s.client(s.sync))
	mux.Handle("POST /v1/sync", s.client(s.sync))
	mux.Handle("GET /v1/tracks", s.client(s.tracks))
	mux.Handle("GET /v1/scenes/{id}", s.client(s.scene))
	mux.Handle("GET /v1/ai", s.client(s.aiStatus))
	mux.Handle("POST /v1/ai/ask", s.client(s.aiAsk))
	mux.Handle("POST /v1/ai/translate", s.client(s.aiTranslate))

	// 写入接口：访问令牌
	mux.Handle("POST /v1/push/brief", s.agent(func(w http.ResponseWriter, r *http.Request, t store.APIToken) {
		s.push(w, r, t, "brief")
	}))
	mux.Handle("POST /v1/push/article", s.agent(func(w http.ResponseWriter, r *http.Request, t store.APIToken) {
		s.push(w, r, t, "article")
	}))
	mux.Handle("POST /v1/push/scene", s.agent(func(w http.ResponseWriter, r *http.Request, t store.APIToken) {
		s.pushScene(w, r, t, false)
	}))
	mux.Handle("GET /v1/push/scenes", s.agent(s.pushedScenes))
	mux.Handle("POST /v1/push/validate", s.agent(s.validate))
	mux.Handle("DELETE /v1/push/{id}", s.agent(s.deletePush))

	// 后台：页面本身谁都能打开（里面没有数据），数据接口要管理员令牌
	mux.HandleFunc("GET /admin", s.adminPage)
	mux.HandleFunc("GET /admin/{file}", s.adminPage)
	mux.Handle("GET /admin/{$}", http.RedirectHandler("/admin", http.StatusMovedPermanently))
	mux.Handle("GET /v1/admin/overview", s.admin(s.adminOverview))
	mux.Handle("GET /v1/admin/users", s.admin(s.adminUsers))
	mux.Handle("POST /v1/admin/users/batch", s.admin(s.adminBatchUsers))
	mux.Handle("GET /v1/admin/users/{id}", s.admin(s.adminUserDetail))
	mux.Handle("PATCH /v1/admin/users/{id}", s.admin(s.adminUpdateUser))
	mux.Handle("DELETE /v1/admin/users/{id}", s.admin(s.adminDeleteUser))
	mux.Handle("DELETE /v1/admin/users/{id}/devices/{device}", s.admin(s.adminRevokeDevice))
	mux.Handle("DELETE /v1/admin/users/{id}/tokens/{token}", s.admin(s.adminRevokeToken))
	mux.Handle("GET /v1/admin/ai", s.admin(s.adminAI))
	mux.Handle("PUT /v1/admin/ai", s.admin(s.adminSetAI))
	mux.Handle("DELETE /v1/admin/ai", s.admin(s.adminResetAI))
	mux.Handle("POST /v1/admin/ai/test", s.admin(s.adminTestAI))

	// 两种身份都能查配额：Agent 推之前自查，App 的「Agent 接入」页展示
	mux.HandleFunc("GET /v1/push/quota", s.quota)

	mux.HandleFunc("/", func(w http.ResponseWriter, r *http.Request) {
		writeError(w, http.StatusNotFound, "not_found", "no such endpoint")
	})
	return s.wrap(mux)
}

// ---- 中间件 ----

type statusWriter struct {
	http.ResponseWriter
	status int
	wrote  bool
}

func (w *statusWriter) WriteHeader(code int) {
	if !w.wrote {
		w.status, w.wrote = code, true
	}
	w.ResponseWriter.WriteHeader(code)
}

func (w *statusWriter) Write(b []byte) (int, error) {
	w.wrote = true
	return w.ResponseWriter.Write(b)
}

// Unwrap 让 http.ResponseController 能找到底下真正的连接（流式输出要用它刷新和延长写超时）。
func (w *statusWriter) Unwrap() http.ResponseWriter { return w.ResponseWriter }

// wrap 是最外层：兜住 panic、按 IP 限流、记请求日志。日志里只有路径，没有任何凭证。
func (s *Server) wrap(next http.Handler) http.Handler {
	return http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		start := time.Now()
		sw := &statusWriter{ResponseWriter: w, status: http.StatusOK}
		defer func() {
			if rec := recover(); rec != nil {
				s.log.Error("panic", "error", rec, "stack", string(debug.Stack()))
				if !sw.wrote {
					writeError(sw, http.StatusInternalServerError, "internal", "internal error")
				}
			}
			if r.URL.Path != "/healthz" {
				s.log.Info("request", "method", r.Method, "path", r.URL.Path,
					"status", sw.status, "ms", time.Since(start).Milliseconds())
			}
		}()
		if r.URL.Path != "/healthz" {
			if ok, retry := s.ipRL.Allow(s.clientIP(r)); !ok {
				tooMany(sw, retry, "rate_limited", "too many requests from this address")
				return
			}
		}
		next.ServeHTTP(sw, r)
	})
}

type clientAuth struct {
	UserID   string
	DeviceID string
	Tier     string // free 或 paid
}

type clientHandler func(w http.ResponseWriter, r *http.Request, c clientAuth)

// client 要求请求带有效的会话令牌。
func (s *Server) client(h clientHandler) http.Handler {
	return http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		tok := bearer(r)
		if !strings.HasPrefix(tok, secret.SessionPrefix) {
			writeError(w, http.StatusUnauthorized, "invalid_session", "a session token is required")
			return
		}
		userID, deviceID, tier, err := s.st.SessionAuth(r.Context(), secret.Hash(tok))
		if errors.Is(err, store.ErrNotFound) {
			writeError(w, http.StatusUnauthorized, "invalid_session", "session expired or device removed")
			return
		}
		if errors.Is(err, store.ErrDisabled) {
			accountDisabled(w)
			return
		}
		if err != nil {
			s.fail(w, r, err)
			return
		}
		if err := s.st.TouchDevice(r.Context(), deviceID); err != nil {
			s.log.Warn("touch device", "error", err)
		}
		h(w, r, clientAuth{UserID: userID, DeviceID: deviceID, Tier: tier})
	})
}

type agentHandler func(w http.ResponseWriter, r *http.Request, t store.APIToken)

// agent 要求请求带有效的访问令牌，并按令牌限流。
func (s *Server) agent(h agentHandler) http.Handler {
	return http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		t, ok := s.tokenAuth(w, r)
		if !ok {
			return
		}
		if ok, retry := s.tokenRL.Allow(t.ID); !ok {
			tooMany(w, retry, "rate_limited", "too many requests for this token")
			return
		}
		h(w, r, t)
	})
}

// tokenAuth 认出请求带的访问令牌。认不出来时已经回了 401。
func (s *Server) tokenAuth(w http.ResponseWriter, r *http.Request) (store.APIToken, bool) {
	tok := bearer(r)
	if !strings.HasPrefix(tok, secret.APITokenPrefix) {
		writeError(w, http.StatusUnauthorized, "invalid_token", "an access token (da_...) is required")
		return store.APIToken{}, false
	}
	t, err := s.st.TokenAuth(r.Context(), secret.Hash(tok))
	if errors.Is(err, store.ErrNotFound) {
		writeError(w, http.StatusUnauthorized, "invalid_token", "token is invalid or revoked")
		return store.APIToken{}, false
	}
	if errors.Is(err, store.ErrDisabled) {
		accountDisabled(w)
		return store.APIToken{}, false
	}
	if err != nil {
		s.fail(w, r, err)
		return store.APIToken{}, false
	}
	return t, true
}

// accountDisabled 回给被停用的用户。特意不用 401：App 收到 401 会认为这台设备被移除了，
// 清掉本机的凭证和学习数据；停用是可以恢复的，恢复之后这台设备应该照常能用。
func accountDisabled(w http.ResponseWriter) {
	writeError(w, http.StatusForbidden, "account_disabled", "this account has been disabled by the operator of this server")
}

// ---- 请求与响应的小工具 ----

// Issue 指出请求体里的一处问题：路径和原因。
type Issue struct {
	Path   string `json:"path"`
	Reason string `json:"reason"`
}

type errorBody struct {
	Code    string  `json:"code"`
	Message string  `json:"message,omitempty"`
	Issues  []Issue `json:"issues,omitempty"`
}

func writeJSON(w http.ResponseWriter, status int, v any) {
	w.Header().Set("Content-Type", "application/json; charset=utf-8")
	w.WriteHeader(status)
	json.NewEncoder(w).Encode(v) //nolint:errcheck
}

func writeError(w http.ResponseWriter, status int, code, message string, issues ...Issue) {
	writeJSON(w, status, map[string]errorBody{"error": {Code: code, Message: message, Issues: issues}})
}

func tooMany(w http.ResponseWriter, retry time.Duration, code, message string) {
	secs := int(math.Ceil(retry.Seconds()))
	if secs < 1 {
		secs = 1
	}
	w.Header().Set("Retry-After", strconv.Itoa(secs))
	writeError(w, http.StatusTooManyRequests, code, message)
}

// fail 处理意料之外的错误：细节进日志，不回给调用方。
func (s *Server) fail(w http.ResponseWriter, r *http.Request, err error) {
	s.log.Error("request failed", "method", r.Method, "path", r.URL.Path, "error", err)
	writeError(w, http.StatusInternalServerError, "internal", "internal error")
}

func bearer(r *http.Request) string {
	h := r.Header.Get("Authorization")
	if len(h) > 7 && strings.EqualFold(h[:7], "Bearer ") {
		return strings.TrimSpace(h[7:])
	}
	return ""
}

// 返回值只用来给限流分组，所以 IPv6 地址归并到 /64：一个用户手里通常有一整段 /64，
// 按单个地址算的话换个地址就绕过去了（开放注册时，注册只靠这一层限流挡着）。
func (s *Server) clientIP(r *http.Request) string {
	if s.cfg.TrustProxy {
		// 取最右边一段：那是我们自己的反向代理写进去的，客户端伪造不了。
		if xff := r.Header.Get("X-Forwarded-For"); xff != "" {
			parts := strings.Split(xff, ",")
			return rateKey(strings.TrimSpace(parts[len(parts)-1]))
		}
	}
	host, _, err := net.SplitHostPort(r.RemoteAddr)
	if err != nil {
		return r.RemoteAddr
	}
	return rateKey(host)
}

// rateKey 把客户端地址变成限流用的键：IPv4 原样，IPv6 取 /64 前缀，认不出来的原样。
func rateKey(host string) string {
	addr, err := netip.ParseAddr(host)
	if err != nil {
		return host
	}
	addr = addr.Unmap().WithZone("")
	if addr.Is4() {
		return addr.String()
	}
	prefix, err := addr.Prefix(64)
	if err != nil {
		return addr.String()
	}
	return prefix.String()
}

// readBody 读出请求体，超过上限时回 413。
func (s *Server) readBody(w http.ResponseWriter, r *http.Request) ([]byte, bool) {
	return s.readBodyLimit(w, r, s.cfg.Limits.MaxBodyBytes)
}

func (s *Server) readBodyLimit(w http.ResponseWriter, r *http.Request, limit int64) ([]byte, bool) {
	raw, err := io.ReadAll(http.MaxBytesReader(w, r.Body, limit))
	if err != nil {
		var tooLarge *http.MaxBytesError
		if errors.As(err, &tooLarge) {
			writeError(w, http.StatusRequestEntityTooLarge, "payload_too_large",
				"request body exceeds "+strconv.FormatInt(limit>>10, 10)+" KB")
			return nil, false
		}
		writeError(w, http.StatusBadRequest, "invalid_request", "could not read request body")
		return nil, false
	}
	return raw, true
}

// decodeStrict 严格解析 JSON：不认识的字段、类型不对、多余的内容都算错。
func decodeStrict(raw []byte, v any) []Issue {
	dec := json.NewDecoder(bytes.NewReader(raw))
	dec.DisallowUnknownFields()
	if err := dec.Decode(v); err != nil {
		var typeErr *json.UnmarshalTypeError
		switch {
		case errors.As(err, &typeErr):
			return []Issue{{Path: typeErr.Field, Reason: "wrong_type: expected " + jsonTypeName(typeErr.Type)}}
		case strings.HasPrefix(err.Error(), "json: unknown field "):
			name := strings.Trim(strings.TrimPrefix(err.Error(), "json: unknown field "), `"`)
			return []Issue{{Path: name, Reason: "unknown_field"}}
		default:
			return []Issue{{Path: "", Reason: "invalid_json: " + err.Error()}}
		}
	}
	if _, err := dec.Token(); err != io.EOF {
		return []Issue{{Path: "", Reason: "invalid_json: unexpected content after the JSON value"}}
	}
	return nil
}

func jsonTypeName(t reflect.Type) string {
	for t.Kind() == reflect.Pointer {
		t = t.Elem()
	}
	switch t.Kind() {
	case reflect.String:
		return "string"
	case reflect.Bool:
		return "boolean"
	case reflect.Slice, reflect.Array:
		return "array"
	case reflect.Struct, reflect.Map:
		return "object"
	default:
		return "number"
	}
}

// readJSON 用于客户端接口：读请求体并严格解析，出错直接回 400。
func (s *Server) readJSON(w http.ResponseWriter, r *http.Request, v any) bool {
	raw, ok := s.readBody(w, r)
	if !ok {
		return false
	}
	if issues := decodeStrict(raw, v); issues != nil {
		writeError(w, http.StatusBadRequest, "validation_failed", "request body is invalid", issues...)
		return false
	}
	return true
}

var uuidRe = regexp.MustCompile(`^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}$`)

// pathID 取路径里的 ID。格式不对的直接当成不存在，不拿去查库。
func pathID(w http.ResponseWriter, r *http.Request) (string, bool) {
	return pathUUID(w, r, "id")
}

// pathUUID 取路径里名叫 name 的那一段，规则和 pathID 一样。
func pathUUID(w http.ResponseWriter, r *http.Request, name string) (string, bool) {
	id := r.PathValue(name)
	if !uuidRe.MatchString(id) {
		writeError(w, http.StatusNotFound, "not_found", "not found")
		return "", false
	}
	return id, true
}

func (s *Server) health(w http.ResponseWriter, r *http.Request) {
	if err := s.st.Pool.Ping(r.Context()); err != nil {
		writeError(w, http.StatusServiceUnavailable, "unavailable", "database is not reachable")
		return
	}
	writeJSON(w, http.StatusOK, map[string]string{"status": "ok"})
}

// today 返回配置时区里的今天和今天的起点。
func (s *Server) today() (day string, start time.Time) {
	now := s.now().In(s.cfg.Location)
	start = time.Date(now.Year(), now.Month(), now.Day(), 0, 0, 0, 0, s.cfg.Location)
	return start.Format(time.DateOnly), start
}
