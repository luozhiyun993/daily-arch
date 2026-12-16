package api_test

// 这些测试对着真实的 PostgreSQL 跑整套接口。
// 需要环境变量 DA_TEST_DATABASE_URL；没设就跳过。每个测试用自己的 schema，互不影响。

import (
	"bytes"
	"context"
	"encoding/json"
	"fmt"
	"io"
	"log/slog"
	"net/http"
	"net/http/httptest"
	"os"
	"strings"
	"testing"
	"time"

	"github.com/jackc/pgx/v5"

	"dailyarch/internal/api"
	"dailyarch/internal/config"
	"dailyarch/internal/secret"
	"dailyarch/internal/store"
)

const regCode = "open-sesame"

type env struct {
	t   *testing.T
	srv *httptest.Server
	st  *store.Store
	cfg config.Config
}

func newEnv(t *testing.T, mutate func(*config.Config)) *env {
	t.Helper()
	base := os.Getenv("DA_TEST_DATABASE_URL")
	if base == "" {
		t.Skip("DA_TEST_DATABASE_URL is not set")
	}
	ctx := context.Background()
	schema := fmt.Sprintf("t_%d", time.Now().UnixNano())
	admin, err := pgx.Connect(ctx, base)
	if err != nil {
		t.Fatalf("connect: %v", err)
	}
	if _, err := admin.Exec(ctx, "create schema "+schema); err != nil {
		t.Fatalf("create schema: %v", err)
	}
	sep := "?"
	if strings.Contains(base, "?") {
		sep = "&"
	}
	st, err := store.Open(ctx, base+sep+"search_path="+schema)
	if err != nil {
		t.Fatalf("open: %v", err)
	}
	if err := st.Migrate(ctx); err != nil {
		t.Fatalf("migrate: %v", err)
	}
	loc, _ := time.LoadLocation("Asia/Shanghai")
	cfg := config.Config{
		RegistrationCode: regCode, TZ: "Asia/Shanghai", Location: loc,
		WritesEnabled: true, Limits: config.DefaultLimits(),
	}
	// 测试都来自同一个地址，按 IP 的限流默认关掉，需要时由单个测试打开。
	cfg.Limits.IPRatePerMinute, cfg.Limits.RegisterPerHour, cfg.Limits.SessionsPerMinute = 0, 0, 0
	if mutate != nil {
		mutate(&cfg)
	}
	srv := httptest.NewServer(api.New(cfg, st, slog.New(slog.DiscardHandler)).Handler())
	t.Cleanup(func() {
		srv.Close()
		st.Close()
		admin.Exec(ctx, "drop schema "+schema+" cascade") //nolint:errcheck
		admin.Close(ctx)
	})
	return &env{t: t, srv: srv, st: st, cfg: cfg}
}

// do 发一个请求。body 是字符串时原样发送，否则编码成 JSON。
func (e *env) do(method, path, bearer string, body any) (int, map[string]any, http.Header) {
	e.t.Helper()
	var rd io.Reader
	switch b := body.(type) {
	case nil:
	case string:
		rd = strings.NewReader(b)
	default:
		raw, err := json.Marshal(b)
		if err != nil {
			e.t.Fatal(err)
		}
		rd = bytes.NewReader(raw)
	}
	req, err := http.NewRequest(method, e.srv.URL+path, rd)
	if err != nil {
		e.t.Fatal(err)
	}
	if bearer != "" {
		req.Header.Set("Authorization", "Bearer "+bearer)
	}
	resp, err := http.DefaultClient.Do(req)
	if err != nil {
		e.t.Fatal(err)
	}
	defer resp.Body.Close()
	raw, _ := io.ReadAll(resp.Body)
	var out map[string]any
	if len(raw) > 0 {
		if err := json.Unmarshal(raw, &out); err != nil {
			e.t.Fatalf("%s %s: response is not JSON: %s", method, path, raw)
		}
	}
	return resp.StatusCode, out, resp.Header
}

// want 发请求并断言状态码。
func (e *env) want(status int, method, path, bearer string, body any) map[string]any {
	e.t.Helper()
	got, out, _ := e.do(method, path, bearer, body)
	if got != status {
		e.t.Fatalf("%s %s: status %d, want %d; body %v", method, path, got, status, out)
	}
	return out
}

// wantErr 断言状态码和错误码，返回 issues。
func (e *env) wantErr(status int, code, method, path, bearer string, body any) []any {
	e.t.Helper()
	out := e.want(status, method, path, bearer, body)
	errObj, _ := out["error"].(map[string]any)
	if errObj["code"] != code {
		e.t.Fatalf("%s %s: error code %v, want %s", method, path, errObj["code"], code)
	}
	issues, _ := errObj["issues"].([]any)
	return issues
}

type account struct {
	userID, credential, recovery, session string
}

func (e *env) session(credential string) string {
	e.t.Helper()
	out := e.want(201, "POST", "/v1/sessions", "", map[string]any{"device_credential": credential})
	return out["session_token"].(string)
}

func (e *env) register(name string) account {
	e.t.Helper()
	out := e.want(201, "POST", "/v1/users", "", map[string]any{
		"registration_code": regCode,
		"device":            map[string]any{"name": name, "platform": "ios"},
	})
	a := account{
		userID:     out["user_id"].(string),
		credential: out["device_credential"].(string),
		recovery:   out["recovery_code"].(string),
	}
	a.session = e.session(a.credential)
	return a
}

func (e *env) agentToken(session string, scopes ...string) string {
	e.t.Helper()
	out := e.want(201, "POST", "/v1/tokens", session, map[string]any{"name": "test agent", "scopes": scopes})
	return out["token"].(string)
}

func (e *env) adminToken() string {
	e.t.Helper()
	ctx := context.Background()
	userID, err := e.st.EnsureSystemUser(ctx)
	if err != nil {
		e.t.Fatal(err)
	}
	token := secret.NewAPIToken()
	if _, err := e.st.CreateToken(ctx, userID, "broadcast", secret.Hash(token), token[len(token)-4:],
		[]string{"brief", "article", "scene"}, "admin", 0); err != nil {
		e.t.Fatal(err)
	}
	return token
}

func list(m map[string]any, key string) []any {
	l, _ := m[key].([]any)
	return l
}

func hasIssue(issues []any, path, reasonPrefix string) bool {
	for _, it := range issues {
		is, _ := it.(map[string]any)
		reason, _ := is["reason"].(string)
		if is["path"] == path && strings.HasPrefix(reason, reasonPrefix) {
			return true
		}
	}
	return false
}

func TestOnboardingAndDevices(t *testing.T) {
	e := newEnv(t, nil)
	device := map[string]any{"name": "Mac", "platform": "macos"}

	e.wantErr(403, "invalid_registration_code", "POST", "/v1/users", "", map[string]any{
		"registration_code": "wrong", "device": device})
	issues := e.wantErr(400, "validation_failed", "POST", "/v1/users", "", map[string]any{
		"registration_code": regCode, "device": map[string]any{"name": "", "platform": "windows"}})
	if !hasIssue(issues, "device.name", "required") || !hasIssue(issues, "device.platform", "invalid") {
		t.Errorf("unexpected issues: %v", issues)
	}

	a := e.register("iPhone")
	if !strings.HasPrefix(a.credential, "dadev_") || !strings.HasPrefix(a.recovery, "da-rec-") || !strings.HasPrefix(a.session, "dasess_") {
		t.Fatalf("unexpected credential formats: %+v", a)
	}

	e.wantErr(401, "invalid_credential", "POST", "/v1/sessions", "", map[string]any{"device_credential": "dadev_nope"})
	e.wantErr(401, "invalid_session", "GET", "/v1/devices", "", nil)
	e.wantErr(401, "invalid_session", "GET", "/v1/devices", "dasess_nope", nil)
	e.wantErr(401, "invalid_session", "GET", "/v1/devices", a.credential, nil) // 设备凭证不能直接当会话用

	devices := list(e.want(200, "GET", "/v1/devices", a.session, nil), "devices")
	if len(devices) != 1 || devices[0].(map[string]any)["current"] != true {
		t.Fatalf("devices = %v", devices)
	}

	// 关联码：能用一次，手动输入时大小写和空格不影响
	code := e.want(201, "POST", "/v1/link-codes", a.session, nil)["code"].(string)
	if !strings.HasPrefix(code, "da-link-") || len(code) != len("da-link-xxxx-xxxx-xxxx") {
		t.Fatalf("link code = %q", code)
	}
	e.wantErr(403, "invalid_code", "POST", "/v1/devices/link", "", map[string]any{"code": "da-link-aaaa-bbbb-cccc", "device": device}) // 失败 1
	typed := " " + strings.ToUpper(code) + " "
	linked := e.want(201, "POST", "/v1/devices/link", "", map[string]any{"code": typed, "device": device})
	if linked["user_id"] != a.userID {
		t.Fatalf("linked to user %v, want %s", linked["user_id"], a.userID)
	}
	e.wantErr(403, "invalid_code", "POST", "/v1/devices/link", "", map[string]any{"code": code, "device": device}) // 失败 2：已用过

	// 重新生成后旧码作废
	old := e.want(201, "POST", "/v1/link-codes", a.session, nil)["code"].(string)
	e.want(201, "POST", "/v1/link-codes", a.session, nil)
	e.wantErr(403, "invalid_code", "POST", "/v1/devices/link", "", map[string]any{"code": old, "device": device}) // 失败 3

	// 第二台设备有自己的会话；被移除后会话和凭证都失效
	macCredential := linked["device_credential"].(string)
	macSession := e.session(macCredential)
	devices = list(e.want(200, "GET", "/v1/devices", macSession, nil), "devices")
	if len(devices) != 2 {
		t.Fatalf("want 2 devices, got %v", devices)
	}
	macID := linked["device"].(map[string]any)["id"].(string)
	e.want(204, "DELETE", "/v1/devices/"+macID, a.session, nil)
	e.wantErr(401, "invalid_session", "GET", "/v1/devices", macSession, nil)
	e.wantErr(401, "invalid_credential", "POST", "/v1/sessions", "", map[string]any{"device_credential": macCredential})
	e.wantErr(404, "not_found", "DELETE", "/v1/devices/"+macID, a.session, nil)
	e.wantErr(404, "not_found", "DELETE", "/v1/devices/not-a-uuid", a.session, nil)

	// 恢复码：长期有效，重置后旧码作废
	e.want(201, "POST", "/v1/devices/link", "", map[string]any{"recovery_code": a.recovery, "device": device})
	newRecovery := e.want(201, "POST", "/v1/recovery-code", a.session, nil)["recovery_code"].(string)
	e.wantErr(403, "invalid_code", "POST", "/v1/devices/link", "", map[string]any{"recovery_code": a.recovery, "device": device}) // 失败 4
	e.want(201, "POST", "/v1/devices/link", "", map[string]any{"recovery_code": newRecovery, "device": device})

	e.wantErr(400, "validation_failed", "POST", "/v1/devices/link", "", map[string]any{"device": device})

	// 输错 5 次后，这个地址 10 分钟内不能再试，即使码是对的
	e.wantErr(403, "invalid_code", "POST", "/v1/devices/link", "", map[string]any{"code": "da-link-zzzz-zzzz-zzzz", "device": device}) // 失败 5
	status, out, header := e.do("POST", "/v1/devices/link", "", map[string]any{"recovery_code": newRecovery, "device": device})
	if status != 429 || header.Get("Retry-After") == "" {
		t.Fatalf("want 429 with Retry-After after 5 wrong codes, got %d %v", status, out)
	}
}

func TestTokens(t *testing.T) {
	e := newEnv(t, nil)
	a := e.register("iPhone")

	issues := e.wantErr(400, "validation_failed", "POST", "/v1/tokens", a.session, map[string]any{"name": "", "scopes": []string{"video"}})
	if !hasIssue(issues, "name", "required") || !hasIssue(issues, "scopes[0]", "invalid") {
		t.Errorf("unexpected issues: %v", issues)
	}

	created := e.want(201, "POST", "/v1/tokens", a.session, map[string]any{"name": "news bot", "scopes": []string{"brief"}})
	token := created["token"].(string)
	if !strings.HasPrefix(token, "da_") {
		t.Fatalf("token = %q", token)
	}
	info := created["info"].(map[string]any)
	if info["hint"] != token[len(token)-4:] {
		t.Errorf("hint = %v", info["hint"])
	}

	for i := 0; i < 4; i++ {
		e.agentToken(a.session)
	}
	e.wantErr(409, "token_limit", "POST", "/v1/tokens", a.session, map[string]any{"name": "one too many"})

	listed := e.want(200, "GET", "/v1/tokens", a.session, nil)
	if len(list(listed, "tokens")) != 5 {
		t.Fatalf("want 5 tokens, got %v", listed)
	}
	if raw, _ := json.Marshal(listed); strings.Contains(string(raw), token) {
		t.Fatal("token list must never contain the token itself")
	}

	// 吊销后令牌立即失效，名额也空出来
	e.want(200, "GET", "/v1/push/quota", token, nil)
	e.want(204, "DELETE", "/v1/tokens/"+info["id"].(string), a.session, nil)
	e.wantErr(401, "invalid_token", "GET", "/v1/push/quota", token, nil)
	e.agentToken(a.session)

	// 别人删不掉我的令牌
	b := e.register("other")
	mine := list(e.want(200, "GET", "/v1/tokens", a.session, nil), "tokens")[0].(map[string]any)["id"].(string)
	e.wantErr(404, "not_found", "DELETE", "/v1/tokens/"+mine, b.session, nil)
}

func TestPushAndRead(t *testing.T) {
	e := newEnv(t, nil)
	a, b := e.register("a"), e.register("b")
	token := e.agentToken(a.session)
	today := time.Now().In(time.FixedZone("CST", 8*3600)).Format(time.DateOnly)

	// 一卒：新建，再用同一个 external_id 更新
	brief := map[string]any{
		"external_id": "brief-1",
		"text":        "A pawn moves one square at a time. It still crosses the board.",
		"zh":          "卒子一次只走一格，却照样走到了对岸。",
		"level":       "a2",
		"source":      map[string]any{"name": "My Agent", "url": nil},
	}
	created := e.want(201, "POST", "/v1/push/brief", token, brief)
	if created["status"] != "created" || created["scope"] != "personal" || created["scheduled"] != false {
		t.Fatalf("created = %v", created)
	}
	brief["text"] = "Small steps add up. Keep going."
	updated := e.want(200, "POST", "/v1/push/brief", token, brief)
	if updated["status"] != "updated" || updated["id"] != created["id"] {
		t.Fatalf("updated = %v", updated)
	}

	daily := e.want(200, "GET", "/v1/daily", a.session, nil)
	if daily["date"] != today {
		t.Errorf("date = %v, want %s", daily["date"], today)
	}
	briefs := list(daily, "briefs")
	if len(briefs) != 1 {
		t.Fatalf("briefs = %v", briefs)
	}
	got := briefs[0].(map[string]any)
	if got["text"] != "Small steps add up. Keep going." || got["level"] != "A2" || got["mine"] != true ||
		len(list(got, "sentences")) != 2 || got["source"].(map[string]any)["name"] != "My Agent" {
		t.Errorf("brief = %v", got)
	}

	// 日读：列表里没有正文，单篇里有正文、分好的块、对齐的译文和词表
	article := map[string]any{
		"external_id": "article-1",
		"category":    "tech",
		"level":       "B1",
		"title":       "How a URL shortener keeps its keys unique",
		"body":        "A URL shortener maps a long address to a short key. The hard part is uniqueness.\n\nAn idempotent write returns the same key twice.",
		"zh":          "短链服务把长地址映射成短键。难点在于唯一性。\n\n幂等的写入两次返回同一个键。",
		"glossary":    []any{map[string]any{"term": "idempotent", "meaning": "幂等的", "example": "The write API must be idempotent."}},
	}
	articleID := e.want(201, "POST", "/v1/push/article", token, article)["id"].(string)
	articles := list(e.want(200, "GET", "/v1/daily?date="+today, a.session, nil), "articles")
	if len(articles) != 1 {
		t.Fatalf("articles = %v", articles)
	}
	item := articles[0].(map[string]any)
	if item["category"] != "tech" || item["level"] != "B1" || item["word_count"] != float64(24) ||
		item["minutes"] != float64(1) || item["has_zh"] != true || item["body"] != nil {
		t.Errorf("article list item = %v", item)
	}
	full := e.want(200, "GET", "/v1/contents/"+articleID, a.session, nil)
	blocks := list(full, "blocks")
	if len(blocks) != 2 || full["zh_aligned"] != true || len(list(full, "glossary")) != 1 {
		t.Fatalf("article = %v", full)
	}
	first := blocks[0].(map[string]any)
	if len(list(first, "sentences")) != 2 || first["zh"] != "短链服务把长地址映射成短键。难点在于唯一性。" {
		t.Errorf("first block = %v", first)
	}

	// 个人内容只有本人可见
	other := e.want(200, "GET", "/v1/daily", b.session, nil)
	if len(list(other, "briefs")) != 0 || len(list(other, "articles")) != 0 {
		t.Fatalf("user b sees user a's personal content: %v", other)
	}
	e.wantErr(404, "not_found", "GET", "/v1/contents/"+articleID, b.session, nil)

	// 广播：只有管理员令牌能写，所有人可见，排在自己的内容后面
	e.wantErr(403, "forbidden", "POST", "/v1/push/brief", token, map[string]any{
		"external_id": "sneaky", "text": "Not allowed.", "scope": "broadcast"})
	admin := e.adminToken()
	bc := e.want(201, "POST", "/v1/push/brief", admin, map[string]any{"external_id": "bc-1", "text": "Hello, everyone."})
	if bc["scope"] != "broadcast" {
		t.Fatalf("admin push should default to broadcast: %v", bc)
	}
	seen := list(e.want(200, "GET", "/v1/daily", b.session, nil), "briefs")
	if len(seen) != 1 || seen[0].(map[string]any)["mine"] != false || seen[0].(map[string]any)["scope"] != "broadcast" {
		t.Fatalf("user b should see the broadcast: %v", seen)
	}
	both := list(e.want(200, "GET", "/v1/daily", a.session, nil), "briefs")
	if len(both) != 2 || both[0].(map[string]any)["mine"] != true || both[1].(map[string]any)["mine"] != false {
		t.Fatalf("own briefs should come before broadcast: %v", both)
	}

	// 令牌的权限范围
	briefOnly := e.agentToken(a.session, "brief")
	e.wantErr(403, "forbidden", "POST", "/v1/push/article", briefOnly, article)
	e.wantErr(403, "forbidden", "POST", "/v1/push/validate?kind=article", briefOnly, article)

	// 定时发布：到点之前看不到
	tomorrow := time.Now().Add(24 * time.Hour)
	sched := e.want(201, "POST", "/v1/push/brief", token, map[string]any{
		"external_id": "later", "text": "See you tomorrow.", "publish_at": tomorrow.Format(time.RFC3339)})
	if sched["scheduled"] != true {
		t.Fatalf("scheduled = %v", sched)
	}
	tomorrowDay := tomorrow.In(time.FixedZone("CST", 8*3600)).Format(time.DateOnly)
	if got := list(e.want(200, "GET", "/v1/daily?date="+tomorrowDay, a.session, nil), "briefs"); len(got) != 0 {
		t.Fatalf("scheduled content is visible early: %v", got)
	}
	e.wantErr(404, "not_found", "GET", "/v1/contents/"+sched["id"].(string), a.session, nil)

	// 补推旧日期：按配置的时区归到那一天
	e.want(201, "POST", "/v1/push/brief", token, map[string]any{
		"external_id": "backfill", "text": "From the past.", "publish_at": "2026-01-01T23:30:00Z"})
	if got := list(e.want(200, "GET", "/v1/daily?date=2026-01-02", a.session, nil), "briefs"); len(got) != 1 {
		t.Fatalf("23:30 UTC should land on the next day in Asia/Shanghai: %v", got)
	}
	e.wantErr(400, "validation_failed", "GET", "/v1/daily?date=tomorrow", a.session, nil)

	// 更新时不带 publish_at，发布时间保持不变
	again := e.want(200, "POST", "/v1/push/brief", token, map[string]any{"external_id": "backfill", "text": "Still from the past."})
	if !strings.HasPrefix(again["publish_at"].(string), "2026-01-01T23:30:00") {
		t.Errorf("publish_at changed on update: %v", again["publish_at"])
	}

	// 有没有新内容：先拿游标，之后只返回游标之后的
	cursor := e.want(200, "GET", "/v1/changes", a.session, nil)["cursor"].(string)
	e.want(201, "POST", "/v1/push/brief", token, map[string]any{"external_id": "fresh", "text": "Brand new.", "notify": false})
	e.want(201, "POST", "/v1/push/brief", e.agentToken(b.session), map[string]any{"external_id": "b-own", "text": "Only for b."})
	changes := e.want(200, "GET", "/v1/changes?since="+cursor, a.session, nil)
	items := list(changes, "items")
	if len(items) != 1 || items[0].(map[string]any)["title"] != "Brand new." || items[0].(map[string]any)["notify"] != false {
		t.Fatalf("changes = %v", changes)
	}
	if again := list(e.want(200, "GET", "/v1/changes?since="+changes["cursor"].(string), a.session, nil), "items"); len(again) != 0 {
		t.Fatalf("nothing new expected, got %v", again)
	}
	e.wantErr(400, "validation_failed", "GET", "/v1/changes?since=yesterday", a.session, nil)

	// 撤回：只能撤自己的；撤回后看不到；同一个 external_id 可以重新推
	e.wantErr(404, "not_found", "DELETE", "/v1/push/"+articleID, e.agentToken(b.session), nil)
	e.wantErr(404, "not_found", "DELETE", "/v1/push/"+articleID, briefOnly, nil) // 没有 article 权限
	e.want(204, "DELETE", "/v1/push/"+articleID, token, nil)
	e.wantErr(404, "not_found", "DELETE", "/v1/push/"+articleID, token, nil)
	e.wantErr(404, "not_found", "GET", "/v1/contents/"+articleID, a.session, nil)
	revived := e.want(201, "POST", "/v1/push/article", token, article)
	if revived["id"] != articleID || revived["status"] != "created" {
		t.Errorf("re-push after delete = %v", revived)
	}

	// 推送记录：新的在前，带令牌名
	logs := list(e.want(200, "GET", "/v1/push/logs", a.session, nil), "logs")
	statuses := map[string]int{}
	for _, l := range logs {
		statuses[l.(map[string]any)["status"].(string)]++
	}
	if statuses["created"] != 6 || statuses["updated"] != 2 || statuses["deleted"] != 1 || statuses["rejected"] != 1 {
		t.Errorf("log statuses = %v", statuses)
	}
	if logs[0].(map[string]any)["token"] != "test agent" {
		t.Errorf("latest log = %v", logs[0])
	}
}

func TestValidation(t *testing.T) {
	e := newEnv(t, nil)
	a := e.register("a")
	token := e.agentToken(a.session)
	article := func(change func(m map[string]any)) map[string]any {
		m := map[string]any{"external_id": "x", "category": "tech", "level": "B1", "title": "T", "body": "Body."}
		change(m)
		return m
	}

	// 身份
	e.wantErr(401, "invalid_token", "POST", "/v1/push/brief", "", `{}`)
	e.wantErr(401, "invalid_token", "POST", "/v1/push/brief", "da_nope", `{}`)
	e.wantErr(401, "invalid_token", "POST", "/v1/push/brief", a.session, `{}`) // 会话令牌不能用来推送

	// 只校验不入库
	ok := e.want(200, "POST", "/v1/push/validate?kind=article", token, article(func(m map[string]any) {}))
	if ok["valid"] != true {
		t.Fatalf("validate = %v", ok)
	}
	if got := list(e.want(200, "GET", "/v1/daily", a.session, nil), "articles"); len(got) != 0 {
		t.Fatal("validate must not store anything")
	}
	e.wantErr(400, "invalid_kind", "POST", "/v1/push/validate", token, `{}`)

	// 必填和取值
	issues := e.wantErr(400, "validation_failed", "POST", "/v1/push/article", token, `{}`)
	for _, path := range []string{"external_id", "level", "category", "title", "body"} {
		if !hasIssue(issues, path, "required") {
			t.Errorf("missing required issue for %s: %v", path, issues)
		}
	}
	issues = e.wantErr(400, "validation_failed", "POST", "/v1/push/article", token, article(func(m map[string]any) {
		m["external_id"] = "has space"
		m["level"] = "B3"
		m["category"] = "Tech News"
		m["publish_at"] = "tomorrow"
		m["scope"] = "everyone"
		m["source"] = map[string]any{"name": "x", "url": "javascript:alert(1)"}
		m["glossary"] = []any{map[string]any{"term": "", "meaning": "m"}}
	}))
	for _, path := range []string{"external_id", "level", "category", "publish_at", "scope", "source.url"} {
		if !hasIssue(issues, path, "invalid") {
			t.Errorf("missing invalid issue for %s: %v", path, issues)
		}
	}
	if !hasIssue(issues, "glossary[0].term", "required") {
		t.Errorf("missing glossary issue: %v", issues)
	}

	// JSON 本身的问题
	issues = e.wantErr(400, "validation_failed", "POST", "/v1/push/brief", token, `{"external_id":"x","text":"Hi.","html":"<b>"}`)
	if !hasIssue(issues, "html", "unknown_field") {
		t.Errorf("issues = %v", issues)
	}
	issues = e.wantErr(400, "validation_failed", "POST", "/v1/push/brief", token, `{"external_id":"x","text":42}`)
	if !hasIssue(issues, "text", "wrong_type: expected string") {
		t.Errorf("issues = %v", issues)
	}
	issues = e.wantErr(400, "validation_failed", "POST", "/v1/push/brief", token, `{"external_id":`)
	if !hasIssue(issues, "", "invalid_json") {
		t.Errorf("issues = %v", issues)
	}
	e.wantErr(400, "validation_failed", "POST", "/v1/push/brief", token, `{"external_id":"x","text":"Hi."} trailing`)

	// 超长：字段超长和请求体超长都是 413
	issues = e.wantErr(413, "content_too_large", "POST", "/v1/push/brief", token, map[string]any{
		"external_id": "long", "text": strings.Repeat("a", 501)})
	if !hasIssue(issues, "text", "too_long: max 500") {
		t.Errorf("issues = %v", issues)
	}
	e.want(201, "POST", "/v1/push/brief", token, map[string]any{"external_id": "edge", "text": strings.Repeat("字", 500)})
	e.wantErr(413, "payload_too_large", "POST", "/v1/push/article", token, article(func(m map[string]any) {
		m["body"] = strings.Repeat("word ", 60000)
	}))

	// HTML 入库前去掉
	id := e.want(201, "POST", "/v1/push/brief", token, map[string]any{
		"external_id": "html", "text": "<b>Hello</b> world.<script>alert(1)</script>"})["id"].(string)
	if got := e.want(200, "GET", "/v1/contents/"+id, a.session, nil)["text"]; got != "Hello world." {
		t.Errorf("stored text = %q", got)
	}
	e.wantErr(400, "validation_failed", "POST", "/v1/push/brief", token, map[string]any{"external_id": "empty", "text": "<p></p>"})

	// 被拒的推送进了记录，带原因
	logs := list(e.want(200, "GET", "/v1/push/logs", a.session, nil), "logs")
	var rejected int
	for _, l := range logs {
		entry := l.(map[string]any)
		if entry["status"] == "rejected" {
			rejected++
			if entry["reason"] == nil || entry["reason"] == "" {
				t.Errorf("rejected log without a reason: %v", entry)
			}
		}
	}
	if rejected == 0 {
		t.Error("rejected pushes should be logged")
	}

	e.wantErr(404, "not_found", "GET", "/v1/nothing-here", "", nil)
}

func TestQuotaAndStorage(t *testing.T) {
	e := newEnv(t, func(c *config.Config) {
		c.DefaultTier = config.TierFree // 每类内容的每日配额只对免费用户生效
		c.Limits.QuotaBrief = 2
		c.Limits.MaxPersonalItems = 3
	})
	a := e.register("a")
	token := e.agentToken(a.session)
	push := func(kind, id string) (int, map[string]any, http.Header) {
		body := map[string]any{"external_id": id, "text": "Hi."}
		if kind == "article" {
			body = map[string]any{"external_id": id, "category": "tech", "level": "B1", "title": "T", "body": "Body."}
		}
		return e.do("POST", "/v1/push/"+kind, token, body)
	}

	for _, id := range []string{"b1", "b2"} {
		if status, out, _ := push("brief", id); status != 201 {
			t.Fatalf("push %s: %d %v", id, status, out)
		}
	}
	status, out, header := push("brief", "b3")
	if status != 429 || out["error"].(map[string]any)["code"] != "quota_exceeded" || header.Get("Retry-After") == "" {
		t.Fatalf("third brief should hit the daily quota: %d %v", status, out)
	}
	if status, _, _ := push("brief", "b1"); status != 200 {
		t.Fatalf("updating an existing brief must not count against the quota, got %d", status)
	}

	// 两种身份查到的配额一致
	for _, bearer := range []string{token, a.session} {
		q := e.want(200, "GET", "/v1/push/quota", bearer, nil)
		brief := q["quota"].(map[string]any)["brief"].(map[string]any)
		if brief["limit"] != float64(2) || brief["used"] != float64(2) || brief["remaining"] != float64(0) {
			t.Errorf("quota = %v", q)
		}
		if q["storage"].(map[string]any)["used"] != float64(2) {
			t.Errorf("storage = %v", q["storage"])
		}
	}

	// 管理员令牌不受配额限制
	admin := e.adminToken()
	for i := 0; i < 4; i++ {
		e.want(201, "POST", "/v1/push/brief", admin, map[string]any{"external_id": fmt.Sprint("bc", i), "text": "Hi."})
	}
	if q := e.want(200, "GET", "/v1/push/quota", admin, nil); q["quota"].(map[string]any)["brief"].(map[string]any)["limit"] != nil {
		t.Errorf("admin quota should be unlimited: %v", q)
	}

	// 存储上限：个人内容满了之后不能新建
	if status, out, _ := push("article", "a1"); status != 201 {
		t.Fatalf("third personal item: %d %v", status, out)
	}
	status, out, _ = push("article", "a2")
	if status != 507 || out["error"].(map[string]any)["code"] != "storage_full" {
		t.Fatalf("fourth personal item should hit the storage limit: %d %v", status, out)
	}
}

func TestRateLimitAndSwitches(t *testing.T) {
	t.Run("per token", func(t *testing.T) {
		e := newEnv(t, func(c *config.Config) { c.Limits.RatePerMinute = 3 })
		a := e.register("a")
		one, two := e.agentToken(a.session), e.agentToken(a.session)
		for i := 0; i < 3; i++ {
			e.want(200, "GET", "/v1/push/quota", one, nil)
		}
		status, out, header := e.do("GET", "/v1/push/quota", one, nil)
		if status != 429 || out["error"].(map[string]any)["code"] != "rate_limited" || header.Get("Retry-After") == "" {
			t.Fatalf("fourth request should be rate limited: %d %v", status, out)
		}
		e.want(200, "GET", "/v1/push/quota", two, nil) // 另一个令牌不受影响
	})

	t.Run("per address", func(t *testing.T) {
		e := newEnv(t, func(c *config.Config) { c.Limits.IPRatePerMinute = 2 })
		e.want(404, "GET", "/v1/nope", "", nil)
		e.want(404, "GET", "/v1/nope", "", nil)
		e.wantErr(429, "rate_limited", "GET", "/v1/nope", "", nil)
		e.want(200, "GET", "/healthz", "", nil) // 健康检查不计入
	})

	t.Run("registration attempts", func(t *testing.T) {
		e := newEnv(t, func(c *config.Config) { c.Limits.RegisterPerHour = 2 })
		body := map[string]any{"registration_code": "guess", "device": map[string]any{"name": "x", "platform": "ios"}}
		e.wantErr(403, "invalid_registration_code", "POST", "/v1/users", "", body)
		e.wantErr(403, "invalid_registration_code", "POST", "/v1/users", "", body)
		e.wantErr(429, "rate_limited", "POST", "/v1/users", "", body)
	})

	t.Run("registration closed", func(t *testing.T) {
		e := newEnv(t, func(c *config.Config) { c.RegistrationCode = "" })
		e.wantErr(403, "registration_closed", "POST", "/v1/users", "", map[string]any{
			"registration_code": "", "device": map[string]any{"name": "x", "platform": "ios"}})
	})

	t.Run("writes disabled", func(t *testing.T) {
		e := newEnv(t, func(c *config.Config) { c.WritesEnabled = false })
		a := e.register("a")
		token := e.agentToken(a.session)
		e.wantErr(503, "writes_disabled", "POST", "/v1/push/brief", token, map[string]any{"external_id": "x", "text": "Hi."})
		e.want(200, "GET", "/v1/daily", a.session, nil) // 读取不受影响
	})

	t.Run("disabled user", func(t *testing.T) {
		e := newEnv(t, nil)
		a := e.register("a")
		token := e.agentToken(a.session)
		if err := e.st.AdminSetUserDisabled(context.Background(), a.userID, true); err != nil {
			t.Fatal(err)
		}
		// 不是 401：App 收到 401 会当成设备被移除，清掉本机的数据
		e.wantErr(403, "account_disabled", "GET", "/v1/daily", a.session, nil)
		e.wantErr(403, "account_disabled", "GET", "/v1/push/quota", token, nil)
		e.wantErr(403, "account_disabled", "POST", "/v1/sessions", "", map[string]any{"device_credential": a.credential})
		// 不是自己的凭证照旧是 401，看不出哪个账户被停用了
		e.wantErr(401, "invalid_credential", "POST", "/v1/sessions", "", map[string]any{"device_credential": a.credential + "x"})
		e.wantErr(401, "invalid_token", "GET", "/v1/push/quota", token+"x", nil)
		e.wantErr(403, "invalid_code", "POST", "/v1/devices/link", "", map[string]any{
			"recovery_code": a.recovery, "device": map[string]any{"name": "x", "platform": "ios"}})
	})
}
