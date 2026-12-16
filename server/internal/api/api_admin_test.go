package api_test

import (
	"io"
	"net/http"
	"strings"
	"testing"

	"dailyarch/internal/config"
)

// 看板：页面谁都能打开，数据接口只认管理员令牌。

func TestAdminPage(t *testing.T) {
	e := newEnv(t, nil)
	for path, ctype := range map[string]string{
		"/admin":           "text/html",
		"/admin/admin.css": "text/css",
		"/admin/admin.js":  "text/javascript",
	} {
		resp, err := http.Get(e.srv.URL + path)
		if err != nil {
			t.Fatal(err)
		}
		raw, _ := io.ReadAll(resp.Body)
		resp.Body.Close()
		if resp.StatusCode != 200 || !strings.HasPrefix(resp.Header.Get("Content-Type"), ctype) || len(raw) < 500 {
			t.Errorf("%s: %d %s, %d bytes", path, resp.StatusCode, resp.Header.Get("Content-Type"), len(raw))
		}
		if csp := resp.Header.Get("Content-Security-Policy"); !strings.Contains(csp, "script-src 'self'") ||
			!strings.Contains(csp, "frame-ancestors 'none'") {
			t.Errorf("%s: content security policy %q", path, csp)
		}
	}
	// 页面里不能有内联的脚本和样式，不然会被自己的内容安全策略拦下来
	resp, _ := http.Get(e.srv.URL + "/admin")
	raw, _ := io.ReadAll(resp.Body)
	resp.Body.Close()
	page := string(raw)
	if strings.Contains(page, "<style") || strings.Contains(page, " style=") || strings.Contains(page, "<script>") ||
		strings.Contains(page, " onclick=") {
		t.Error("the page has inline script or style")
	}
	e.wantErr(404, "not_found", "GET", "/admin/server.go", "", nil)
	e.wantErr(404, "not_found", "GET", "/admin/..%2fserver.go", "", nil)
}

func TestAdminAuth(t *testing.T) {
	e := newEnv(t, nil)
	a := e.register("phone")
	agent := e.agentToken(a.session)
	for _, path := range []string{"/v1/admin/overview", "/v1/admin/users"} {
		e.wantErr(401, "invalid_token", "GET", path, "", nil)
		e.wantErr(401, "invalid_token", "GET", path, a.session, nil) // 会话令牌不行
		e.wantErr(403, "forbidden", "GET", path, agent, nil)         // 用户自己的 Agent 令牌也不行
	}
	e.wantErr(403, "forbidden", "PATCH", "/v1/admin/users/"+a.userID, agent, map[string]any{"tier": "paid"})
	e.wantErr(401, "invalid_token", "PATCH", "/v1/admin/users/"+a.userID, a.session, map[string]any{"tier": "paid"})
}

func TestAdminDashboard(t *testing.T) {
	ai := newFakeAI(t)
	ai.usage = [2]int{300, 40}
	e := newEnv(t, func(c *config.Config) {
		ai.use(c)
		c.AI.ReportUsage = true
		c.OpenRegistration = true
		c.DefaultTier = config.TierFree
		c.Free = config.FreePlan{PushPerDay: 2}
	})
	admin := e.adminToken()
	free := e.register("free phone")
	paid := e.register("paid phone")

	// 改等级：马上生效
	out := e.want(200, "PATCH", "/v1/admin/users/"+paid.userID, admin, map[string]any{"tier": "paid", "note": "  老张，\n12 月开通  "})
	if out["tier"] != "paid" || out["note"] != "老张， 12 月开通" || out["id"] != paid.userID {
		t.Fatalf("updated user: %v", out)
	}
	if acct := e.want(200, "GET", "/v1/account", paid.session, nil); acct["plan"].(map[string]any)["tier"] != "paid" {
		t.Fatalf("account after the change: %v", acct)
	}

	// 免费的那位推三条，第三条被拒；付费的那位推一条、问一次、翻一次
	freeToken := e.agentToken(free.session)
	brief := func(id string) map[string]any { return map[string]any{"external_id": id, "text": "Hi."} }
	e.want(201, "POST", "/v1/push/brief", freeToken, brief("b1"))
	e.want(201, "POST", "/v1/push/brief", freeToken, brief("b2"))
	e.wantErr(429, "quota_exceeded", "POST", "/v1/push/brief", freeToken, brief("b3"))
	e.want(200, "POST", "/v1/push/brief", freeToken, brief("b1")) // 更新
	e.want(201, "POST", "/v1/push/brief", e.agentToken(paid.session), brief("p1"))
	if status, _, done, _, _ := e.ask(paid.session, question("why?")); status != 200 || !done {
		t.Fatalf("ask: %d done=%v", status, done)
	}
	e.want(200, "POST", "/v1/ai/translate", paid.session, map[string]any{"text": "set sail"})
	// 免费用户被拒的提问不算次数，也不花 token
	if status, _, _, _, plain := e.ask(free.session, question("why?")); status != 403 || errCode(plain) != "upgrade_required" {
		t.Fatalf("free ask: %d %v", status, plain)
	}
	// 管理员自己推的广播不算在用户的用量里
	e.want(201, "POST", "/v1/push/brief", admin, map[string]any{"external_id": "broadcast-1", "text": "Hello."})

	o := e.want(200, "GET", "/v1/admin/overview", admin, nil)
	users := o["users"].(map[string]any)
	if users["total"] != float64(2) || users["free"] != float64(1) || users["paid"] != float64(1) || users["disabled"] != float64(0) {
		t.Errorf("user counts: %v", users)
	}
	srv := o["server"].(map[string]any)
	if srv["registration"] != "open" || srv["default_tier"] != "free" || srv["ai_configured"] != true ||
		srv["ai_model"] != "deepseek-flash" || srv["free_plan"].(map[string]any)["push_per_day"] != float64(2) {
		t.Errorf("server settings: %v", srv)
	}
	daily := list(o, "daily")
	if len(daily) != 30 {
		t.Fatalf("want 30 days, got %d", len(daily))
	}
	today := daily[len(daily)-1].(map[string]any)
	for key, want := range map[string]float64{
		"new_users": 2, "active_users": 2, "pushes": 3, "push_updated": 1, "push_rejected": 1,
		"asks": 1, "translations": 1, "prompt_tokens": 600, "completion_tokens": 80,
	} {
		if today[key] != want {
			t.Errorf("today's %s = %v, want %v", key, today[key], want)
		}
	}
	if today["date"] != o["date"] {
		t.Errorf("last day %v should be today %v", today["date"], o["date"])
	}
	if first := daily[0].(map[string]any); first["pushes"] != float64(0) || first["asks"] != float64(0) {
		t.Errorf("a day without data should be zeros: %v", first)
	}

	for _, days := range []string{"", "?days=1", "?days=7", "?days=30"} {
		got := e.want(200, "GET", "/v1/admin/users"+days, admin, nil)
		rows := list(got, "users")
		if len(rows) != 2 || got["more"] != false {
			t.Fatalf("users%s: %v", days, got)
		}
		byID := map[string]map[string]any{}
		for _, r := range rows {
			byID[r.(map[string]any)["id"].(string)] = r.(map[string]any)
		}
		f, p := byID[free.userID], byID[paid.userID]
		if f["tier"] != "free" || f["pushes"] != float64(2) || f["push_rejected"] != float64(1) || f["asks"] != float64(0) ||
			f["prompt_tokens"] != float64(0) || f["tokens"] != float64(1) || f["note"] != "" {
			t.Errorf("users%s, free user: %v", days, f)
		}
		if p["tier"] != "paid" || p["pushes"] != float64(1) || p["asks"] != float64(1) || p["translations"] != float64(1) ||
			p["prompt_tokens"] != float64(600) || p["completion_tokens"] != float64(80) || p["note"] != "老张， 12 月开通" {
			t.Errorf("users%s, paid user: %v", days, p)
		}
		if devs := list(p, "devices"); len(devs) != 1 || devs[0] != "paid phone" || p["last_active_at"] == nil {
			t.Errorf("users%s, paid user's devices: %v", days, p)
		}
	}

	// 只改备注不动等级；清空备注
	out = e.want(200, "PATCH", "/v1/admin/users/"+paid.userID, admin, map[string]any{"note": ""})
	if out["tier"] != "paid" || out["note"] != "" {
		t.Errorf("clearing the note: %v", out)
	}
	// 改回免费
	e.want(200, "PATCH", "/v1/admin/users/"+paid.userID, admin, map[string]any{"tier": "free"})
	if status, _, _, _, plain := e.ask(paid.session, question("why?")); status != 403 || errCode(plain) != "upgrade_required" {
		t.Errorf("ask after downgrade: %d %v", status, plain)
	}

	// 不对的请求
	issues := e.wantErr(400, "validation_failed", "PATCH", "/v1/admin/users/"+paid.userID, admin, map[string]any{"tier": "vip"})
	if !hasIssue(issues, "tier", "invalid") {
		t.Errorf("issues: %v", issues)
	}
	e.wantErr(400, "validation_failed", "PATCH", "/v1/admin/users/"+paid.userID, admin, map[string]any{})
	issues = e.wantErr(400, "validation_failed", "PATCH", "/v1/admin/users/"+paid.userID, admin,
		map[string]any{"note": strings.Repeat("字", 201)})
	if !hasIssue(issues, "note", "too_long") {
		t.Errorf("issues: %v", issues)
	}
	e.wantErr(404, "not_found", "PATCH", "/v1/admin/users/00000000-0000-0000-0000-000000000000", admin, map[string]any{"tier": "paid"})
	for _, bad := range []string{"0", "367", "abc", "-1", "1.5"} {
		e.wantErr(400, "validation_failed", "GET", "/v1/admin/users?days="+bad, admin, nil)
	}
}

// 上游不报用量（或者配置里关了）时，次数照常记，token 是 0。
func TestAdminTokensNotReported(t *testing.T) {
	ai := newFakeAI(t)
	e := newEnv(t, func(c *config.Config) { ai.use(c) })
	a := e.register("phone")
	if status, _, done, _, _ := e.ask(a.session, question("why?")); status != 200 || !done {
		t.Fatalf("ask: %d done=%v", status, done)
	}
	if _, has := ai.last["stream_options"]; has {
		t.Errorf("usage reporting is off in this config, the request should not ask for it: %v", ai.last)
	}
	daily := list(e.want(200, "GET", "/v1/admin/overview", e.adminToken(), nil), "daily")
	today := daily[len(daily)-1].(map[string]any)
	if today["asks"] != float64(1) || today["prompt_tokens"] != float64(0) || today["completion_tokens"] != float64(0) {
		t.Errorf("today: %v", today)
	}
}
