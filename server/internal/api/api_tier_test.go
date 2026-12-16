package api_test

import (
	"context"
	"fmt"
	"net/http"
	"strings"
	"testing"

	"dailyarch/internal/config"
)

// 用户分级：免费用户每天能推的内容有上限、默认不能用 AI；付费用户不受这些限制。

func TestServerInfoAndRegistration(t *testing.T) {
	device := map[string]any{"name": "phone", "platform": "ios"}

	t.Run("code", func(t *testing.T) {
		e := newEnv(t, nil)
		info := e.want(200, "GET", "/v1/server", "", nil)
		plan := info["plan"].(map[string]any)
		if info["registration"] != "code" || info["default_tier"] != "paid" || plan["tier"] != "paid" ||
			plan["push_per_day"] != nil || plan["ai"] != true || plan["translate"] != true || info["ai_configured"] != false {
			t.Fatalf("server info: %v", info)
		}
		// 要口令的服务器，不带口令建不了
		e.wantErr(403, "invalid_registration_code", "POST", "/v1/users", "", map[string]any{"device": device})
		a := e.register("phone")
		acct := e.want(200, "GET", "/v1/account", a.session, nil)
		if acct["user_id"] != a.userID || acct["plan"].(map[string]any)["tier"] != "paid" || acct["default_tier"] != "paid" {
			t.Fatalf("account: %v", acct)
		}
		e.wantErr(401, "invalid_session", "GET", "/v1/account", "", nil)
	})

	t.Run("open", func(t *testing.T) {
		e := newEnv(t, func(c *config.Config) {
			c.OpenRegistration = true
			c.DefaultTier = config.TierFree
			c.Free = config.DefaultFreePlan()
		})
		info := e.want(200, "GET", "/v1/server", "", nil)
		plan := info["plan"].(map[string]any)
		if info["registration"] != "open" || info["default_tier"] != "free" || plan["tier"] != "free" ||
			plan["push_per_day"] != float64(20) || plan["ai"] != false || plan["translate"] != false {
			t.Fatalf("server info: %v", info)
		}
		// 不带口令、带一个不对的口令，都能建
		out := e.want(201, "POST", "/v1/users", "", map[string]any{"device": device})
		if out["plan"].(map[string]any)["tier"] != "free" {
			t.Fatalf("new user's plan: %v", out)
		}
		e.want(201, "POST", "/v1/users", "", map[string]any{"registration_code": "whatever", "device": device})
		acct := e.want(200, "GET", "/v1/account", e.session(out["device_credential"].(string)), nil)
		if got := acct["plan"].(map[string]any); got["tier"] != "free" || got["push_per_day"] != float64(20) {
			t.Fatalf("account: %v", acct)
		}
	})

	t.Run("open registration is still rate limited", func(t *testing.T) {
		e := newEnv(t, func(c *config.Config) {
			c.OpenRegistration = true
			c.Limits.RegisterPerHour = 2
		})
		body := map[string]any{"device": device}
		e.want(201, "POST", "/v1/users", "", body)
		e.want(201, "POST", "/v1/users", "", body)
		e.wantErr(429, "rate_limited", "POST", "/v1/users", "", body)
	})

	t.Run("closed", func(t *testing.T) {
		e := newEnv(t, func(c *config.Config) { c.RegistrationCode = "" })
		if info := e.want(200, "GET", "/v1/server", "", nil); info["registration"] != "closed" {
			t.Fatalf("server info: %v", info)
		}
	})
}

func TestFreeTierPushQuota(t *testing.T) {
	e := newEnv(t, func(c *config.Config) {
		c.DefaultTier = config.TierFree
		c.Free.PushPerDay = 3
	})
	a := e.register("a")
	token := e.agentToken(a.session)
	brief := func(id string) map[string]any { return map[string]any{"external_id": id, "text": "Hi."} }
	article := map[string]any{"external_id": "a1", "category": "tech", "level": "B1", "title": "T", "body": "Body."}
	scene := exampleScene(t)

	// 三类内容加在一起算
	e.want(201, "POST", "/v1/push/brief", token, brief("b1"))
	e.want(201, "POST", "/v1/push/article", token, article)
	e.want(201, "POST", "/v1/push/scene", token, scene)

	status, out, header := e.do("POST", "/v1/push/brief", token, brief("b2"))
	errObj, _ := out["error"].(map[string]any)
	if status != 429 || errObj["code"] != "quota_exceeded" || header.Get("Retry-After") == "" ||
		!strings.Contains(fmt.Sprint(errObj["message"]), "free accounts (3 new items)") {
		t.Fatalf("fourth new item should hit the free quota: %d %v", status, out)
	}
	scene["external_id"] = "another-scene"
	e.wantErr(429, "quota_exceeded", "POST", "/v1/push/scene", token, scene)
	// 更新已有的不占配额
	e.want(200, "POST", "/v1/push/brief", token, brief("b1"))

	for _, bearer := range []string{token, a.session} {
		q := e.want(200, "GET", "/v1/push/quota", bearer, nil)
		total := q["total"].(map[string]any)
		if q["tier"] != "free" || total["limit"] != float64(3) || total["used"] != float64(3) || total["remaining"] != float64(0) {
			t.Fatalf("quota: %v", q)
		}
	}
	logs := list(e.want(200, "GET", "/v1/push/logs", a.session, nil), "logs")
	var rejected int
	for _, l := range logs {
		if l.(map[string]any)["status"] == "rejected" {
			rejected++
		}
	}
	if rejected != 2 {
		t.Errorf("want 2 rejected pushes in the log, got %d", rejected)
	}

	// 管理员把他设成付费：马上生效，不用重新登录，也不用换令牌
	if err := e.st.AdminSetUserTier(context.Background(), a.userID, config.TierPaid); err != nil {
		t.Fatal(err)
	}
	for i := 0; i < 5; i++ {
		e.want(201, "POST", "/v1/push/brief", token, brief(fmt.Sprint("paid-", i)))
	}
	q := e.want(200, "GET", "/v1/push/quota", token, nil)
	if q["tier"] != "paid" || q["total"].(map[string]any)["limit"] != nil ||
		q["quota"].(map[string]any)["brief"].(map[string]any)["limit"] != nil {
		t.Fatalf("paid quota should be unlimited: %v", q)
	}
	if acct := e.want(200, "GET", "/v1/account", a.session, nil); acct["plan"].(map[string]any)["tier"] != "paid" {
		t.Fatalf("account: %v", acct)
	}

	// 改回免费：今天已经超了，不能再建
	if err := e.st.AdminSetUserTier(context.Background(), a.userID, config.TierFree); err != nil {
		t.Fatal(err)
	}
	e.wantErr(429, "quota_exceeded", "POST", "/v1/push/brief", token, brief("again"))

	// 管理员令牌不受影响
	admin := e.adminToken()
	for i := 0; i < 5; i++ {
		e.want(201, "POST", "/v1/push/brief", admin, brief(fmt.Sprint("bc-", i)))
	}
	if err := e.st.AdminSetUserTier(context.Background(), "00000000-0000-0000-0000-000000000000", config.TierPaid); err == nil {
		t.Error("setting the tier of an unknown user should fail")
	}
}

func TestFreeTierAI(t *testing.T) {
	translation := map[string]any{"text": "set sail", "context": "The ship set sail."}

	t.Run("no AI for free accounts", func(t *testing.T) {
		ai := newFakeAI(t)
		e := newEnv(t, func(c *config.Config) {
			ai.use(c)
			c.DefaultTier = config.TierFree
		})
		a := e.register("phone")
		st := e.want(200, "GET", "/v1/ai", a.session, nil)
		if st["enabled"] != true || st["allowed"] != false || st["translate"].(map[string]any)["allowed"] != false {
			t.Fatalf("status: %v", st)
		}
		e.wantErr(403, "upgrade_required", "POST", "/v1/ai/ask", a.session, question("why?"))
		e.wantErr(403, "upgrade_required", "POST", "/v1/ai/translate", a.session, translation)
		// 被拒的不占次数，也没有去问上游
		if st := e.want(200, "GET", "/v1/ai", a.session, nil); st["used"] != float64(0) || st["translate"].(map[string]any)["used"] != float64(0) {
			t.Fatalf("refused requests must not be counted: %v", st)
		}

		if err := e.st.AdminSetUserTier(context.Background(), a.userID, config.TierPaid); err != nil {
			t.Fatal(err)
		}
		if status, text, done, _, plain := e.ask(a.session, question("why?")); status != 200 || !done || text == "" {
			t.Fatalf("paid ask: %d %q %v %v", status, text, done, plain)
		}
		e.want(200, "POST", "/v1/ai/translate", a.session, translation)
		if st := e.want(200, "GET", "/v1/ai", a.session, nil); st["allowed"] != true {
			t.Fatalf("status: %v", st)
		}
	})

	t.Run("translation can be left open", func(t *testing.T) {
		ai := newFakeAI(t)
		e := newEnv(t, func(c *config.Config) {
			ai.use(c)
			c.DefaultTier = config.TierFree
			c.Free.Translate = true
		})
		a := e.register("phone")
		e.want(200, "POST", "/v1/ai/translate", a.session, translation)
		e.wantErr(403, "upgrade_required", "POST", "/v1/ai/ask", a.session, question("why?"))
	})

	t.Run("a server without AI says so first", func(t *testing.T) {
		e := newEnv(t, func(c *config.Config) { c.DefaultTier = config.TierFree })
		a := e.register("phone")
		e.wantErr(503, "ai_disabled", "POST", "/v1/ai/ask", a.session, question("why?"))
	})
}

// 开放注册时，注册只靠按地址的限流挡着。IPv6 下一个人手里有一整段 /64，换个地址不能算成另一个人。
func TestRegistrationRateLimitGroupsIPv6(t *testing.T) {
	e := newEnv(t, func(c *config.Config) {
		c.OpenRegistration = true
		c.TrustProxy = true
		c.Limits.RegisterPerHour = 2
	})
	register := func(from string) int {
		t.Helper()
		req, _ := http.NewRequest("POST", e.srv.URL+"/v1/users",
			strings.NewReader(`{"device":{"name":"phone","platform":"ios"}}`))
		req.Header.Set("Content-Type", "application/json")
		req.Header.Set("X-Forwarded-For", from)
		resp, err := http.DefaultClient.Do(req)
		if err != nil {
			t.Fatal(err)
		}
		resp.Body.Close()
		return resp.StatusCode
	}
	// 同一段 /64 里的三个地址：第三个被限流
	if a, b, c := register("2001:db8:1:2::1"), register("2001:db8:1:2:aaaa:bbbb:cccc:dddd"), register("2001:db8:1:2::ffff"); a != 201 || b != 201 || c != 429 {
		t.Errorf("same /64: %d %d %d, want 201 201 429", a, b, c)
	}
	// 另一段 /64、一个 IPv4 地址各算各的
	if got := register("2001:db8:1:3::1"); got != 201 {
		t.Errorf("another /64: %d", got)
	}
	if a, b, c := register("203.0.113.7"), register("203.0.113.7"), register("203.0.113.7"); a != 201 || b != 201 || c != 429 {
		t.Errorf("same IPv4: %d %d %d, want 201 201 429", a, b, c)
	}
	if got := register("203.0.113.8"); got != 201 {
		t.Errorf("another IPv4: %d", got)
	}
	// 写成 IPv4 映射的 IPv6 地址，和原来的 IPv4 是同一个
	if got := register("::ffff:203.0.113.7"); got != 429 {
		t.Errorf("IPv4-mapped address should share the IPv4 limit: %d", got)
	}
}
