package api_test

import (
	"context"
	"encoding/json"
	"io"
	"log/slog"
	"net/http"
	"net/http/httptest"
	"strings"
	"testing"

	"dailyarch/internal/api"
	"dailyarch/internal/config"
)

// 后台的用户管理和模型管理。

func brief(id string) map[string]any { return map[string]any{"external_id": id, "text": "Hi."} }

func (e *env) adminUsersByID(admin string) map[string]map[string]any {
	e.t.Helper()
	byID := map[string]map[string]any{}
	for _, r := range list(e.want(200, "GET", "/v1/admin/users?days=30", admin, nil), "users") {
		byID[r.(map[string]any)["id"].(string)] = r.(map[string]any)
	}
	return byID
}

func TestAdminManageAuth(t *testing.T) {
	e := newEnv(t, nil)
	a := e.register("phone")
	agent := e.agentToken(a.session)
	for _, c := range []struct {
		method, path string
		body         any
	}{
		{"GET", "/v1/admin/users/" + a.userID, nil},
		{"DELETE", "/v1/admin/users/" + a.userID, nil},
		{"DELETE", "/v1/admin/users/" + a.userID + "/devices/" + a.userID, nil},
		{"DELETE", "/v1/admin/users/" + a.userID + "/tokens/" + a.userID, nil},
		{"POST", "/v1/admin/users/batch", map[string]any{"action": "delete", "ids": []string{a.userID}}},
		{"GET", "/v1/admin/ai", nil},
		{"PUT", "/v1/admin/ai", map[string]any{"base_url": "https://example.com", "model": "m", "max_tokens": 100, "api_key": "sk-x"}},
		{"DELETE", "/v1/admin/ai", nil},
		{"POST", "/v1/admin/ai/test", map[string]any{"base_url": "https://example.com", "model": "m", "max_tokens": 100, "api_key": "sk-x"}},
	} {
		e.wantErr(401, "invalid_token", c.method, c.path, "", c.body)
		e.wantErr(401, "invalid_token", c.method, c.path, a.session, c.body)
		e.wantErr(403, "forbidden", c.method, c.path, agent, c.body)
	}
	// 什么都没被动过
	e.want(200, "GET", "/v1/account", a.session, nil)
}

func TestAdminUserDetailDisableDelete(t *testing.T) {
	e := newEnv(t, nil)
	admin := e.adminToken()
	a := e.register("a phone")
	b := e.register("b phone")
	aToken := e.agentToken(a.session)
	e.want(201, "POST", "/v1/push/brief", aToken, brief("b1"))
	e.want(201, "POST", "/v1/push/brief", aToken, brief("b2"))
	e.want(200, "POST", "/v1/push/brief", aToken, brief("b1"))

	// 详情
	d := e.want(200, "GET", "/v1/admin/users/"+a.userID, admin, nil)
	u := d["user"].(map[string]any)
	if u["id"] != a.userID || u["pushes"] != float64(2) || u["disabled"] != false || u["last_active_at"] == nil {
		t.Fatalf("detail user: %v", u)
	}
	devs, toks, daily := list(d, "devices"), list(d, "tokens"), list(d, "daily")
	if len(devs) != 1 || devs[0].(map[string]any)["name"] != "a phone" || devs[0].(map[string]any)["platform"] != "ios" {
		t.Fatalf("detail devices: %v", devs)
	}
	if len(toks) != 1 || toks[0].(map[string]any)["name"] != "test agent" || toks[0].(map[string]any)["last_used_at"] == nil {
		t.Fatalf("detail tokens: %v", toks)
	}
	if raw, _ := json.Marshal(d); strings.Contains(string(raw), aToken) || strings.Contains(string(raw), a.credential) {
		t.Fatal("the detail leaks a secret")
	}
	if data := d["data"].(map[string]any); data["contents"] != float64(2) || data["scenes"] != float64(0) || data["sync_records"] != float64(0) {
		t.Errorf("detail data: %v", data)
	}
	if len(daily) != 30 || d["days"] != float64(30) {
		t.Fatalf("detail daily: %d days", len(daily))
	}
	if today := daily[29].(map[string]any); today["pushes"] != float64(2) || today["push_updated"] != float64(1) {
		t.Errorf("detail today: %v", today)
	}
	if first := daily[0].(map[string]any); first["pushes"] != float64(0) {
		t.Errorf("detail first day: %v", first)
	}
	e.wantErr(404, "not_found", "GET", "/v1/admin/users/00000000-0000-0000-0000-000000000000", admin, nil)
	e.wantErr(404, "not_found", "GET", "/v1/admin/users/nope", admin, nil)

	// 停用：会话、设备凭证、令牌都不认；数据还在；恢复之后照常
	out := e.want(200, "PATCH", "/v1/admin/users/"+a.userID, admin, map[string]any{"disabled": true})
	if out["disabled"] != true || out["tier"] != "paid" {
		t.Fatalf("disabled user: %v", out)
	}
	e.wantErr(403, "account_disabled", "GET", "/v1/account", a.session, nil)
	e.wantErr(403, "account_disabled", "POST", "/v1/push/brief", aToken, brief("b3"))
	e.wantErr(403, "account_disabled", "POST", "/v1/sessions", "", map[string]any{"device_credential": a.credential})
	e.want(200, "GET", "/v1/account", b.session, nil)
	if c := e.want(200, "GET", "/v1/admin/overview", admin, nil)["users"].(map[string]any); c["disabled"] != float64(1) || c["total"] != float64(2) {
		t.Errorf("counts with one disabled: %v", c)
	}
	out = e.want(200, "PATCH", "/v1/admin/users/"+a.userID, admin, map[string]any{"disabled": false, "note": "回来了"})
	if out["disabled"] != false || out["note"] != "回来了" {
		t.Fatalf("enabled user: %v", out)
	}
	// 恢复之后原来的会话、设备凭证、令牌都照常能用：用户不用重新登录
	e.want(200, "GET", "/v1/account", a.session, nil)
	e.want(201, "POST", "/v1/sessions", "", map[string]any{"device_credential": a.credential})
	e.want(201, "POST", "/v1/push/brief", aToken, brief("b3"))

	// 吊销令牌、移除设备
	devID := devs[0].(map[string]any)["id"].(string)
	tokID := toks[0].(map[string]any)["id"].(string)
	e.wantErr(404, "not_found", "DELETE", "/v1/admin/users/"+b.userID+"/tokens/"+tokID, admin, nil) // 不是这个人的
	e.wantErr(404, "not_found", "DELETE", "/v1/admin/users/"+b.userID+"/devices/"+devID, admin, nil)
	e.want(204, "DELETE", "/v1/admin/users/"+a.userID+"/tokens/"+tokID, admin, nil)
	e.wantErr(401, "invalid_token", "POST", "/v1/push/brief", aToken, brief("b4"))
	e.wantErr(404, "not_found", "DELETE", "/v1/admin/users/"+a.userID+"/tokens/"+tokID, admin, nil)
	e.want(204, "DELETE", "/v1/admin/users/"+a.userID+"/devices/"+devID, admin, nil)
	e.wantErr(401, "invalid_session", "GET", "/v1/account", a.session, nil)
	d = e.want(200, "GET", "/v1/admin/users/"+a.userID, admin, nil)
	if len(list(d, "devices")) != 0 || len(list(d, "tokens")) != 0 {
		t.Errorf("after revoking: %v %v", d["devices"], d["tokens"])
	}

	// 系统用户（管理员令牌挂在它名下）动不了
	sys, err := e.st.EnsureSystemUser(context.Background())
	if err != nil {
		t.Fatal(err)
	}
	e.wantErr(404, "not_found", "GET", "/v1/admin/users/"+sys, admin, nil)
	e.wantErr(404, "not_found", "PATCH", "/v1/admin/users/"+sys, admin, map[string]any{"disabled": true})
	e.wantErr(404, "not_found", "DELETE", "/v1/admin/users/"+sys, admin, nil)
	e.wantErr(404, "not_found", "DELETE", "/v1/admin/users/"+sys+"/tokens/"+tokID, admin, nil)
	if got := e.want(200, "POST", "/v1/admin/users/batch", admin, map[string]any{"action": "delete", "ids": []string{sys}}); got["changed"] != float64(0) {
		t.Fatalf("batch on the system user: %v", got)
	}
	if got := e.want(200, "POST", "/v1/admin/users/batch", admin, map[string]any{"action": "disable", "ids": []string{sys}}); got["changed"] != float64(0) {
		t.Fatalf("batch on the system user: %v", got)
	}

	// 删除：人和数据都没了，别人不受影响
	e.want(204, "DELETE", "/v1/admin/users/"+a.userID, admin, nil)
	e.wantErr(404, "not_found", "DELETE", "/v1/admin/users/"+a.userID, admin, nil)
	e.wantErr(404, "not_found", "GET", "/v1/admin/users/"+a.userID, admin, nil)
	if status, _, _ := e.do("POST", "/v1/sessions", "", map[string]any{"device_credential": a.credential}); status == 201 {
		t.Fatal("a deleted user got a new session")
	}
	var left int
	if err := e.st.Pool.QueryRow(context.Background(),
		`select (select count(*) from contents where owner_user_id = $1) + (select count(*) from push_logs where user_id = $1)
		      + (select count(*) from devices where user_id = $1) + (select count(*) from api_tokens where user_id = $1)`,
		a.userID).Scan(&left); err != nil || left != 0 {
		t.Fatalf("rows left after deleting the user: %d %v", left, err)
	}
	if users := e.adminUsersByID(admin); len(users) != 1 || users[b.userID] == nil {
		t.Fatalf("users after the delete: %v", users)
	}
	e.want(200, "GET", "/v1/account", b.session, nil)
}

func TestAdminBatch(t *testing.T) {
	e := newEnv(t, nil)
	admin := e.adminToken()
	a, b, c := e.register("a"), e.register("b"), e.register("c")
	ids := []string{a.userID, b.userID}
	batch := func(body map[string]any) map[string]any {
		t.Helper()
		return e.want(200, "POST", "/v1/admin/users/batch", admin, body)
	}

	// 等级：本来就是那一级的不算动过
	if got := batch(map[string]any{"action": "tier", "ids": ids, "tier": "free"}); got["changed"] != float64(2) || got["requested"] != float64(2) {
		t.Fatalf("tier: %v", got)
	}
	if got := batch(map[string]any{"action": "tier", "ids": append(ids, c.userID), "tier": "free"}); got["changed"] != float64(1) {
		t.Fatalf("tier again: %v", got)
	}
	batch(map[string]any{"action": "tier", "ids": []string{c.userID}, "tier": "paid"})
	users := e.adminUsersByID(admin)
	if users[a.userID]["tier"] != "free" || users[b.userID]["tier"] != "free" || users[c.userID]["tier"] != "paid" {
		t.Fatalf("tiers: %v", users)
	}

	// 停用、恢复
	if got := batch(map[string]any{"action": "disable", "ids": ids}); got["changed"] != float64(2) {
		t.Fatalf("disable: %v", got)
	}
	e.wantErr(403, "account_disabled", "GET", "/v1/account", a.session, nil)
	e.wantErr(403, "account_disabled", "GET", "/v1/account", b.session, nil)
	e.want(200, "GET", "/v1/account", c.session, nil)
	if got := batch(map[string]any{"action": "enable", "ids": []string{a.userID, "00000000-0000-0000-0000-000000000000"}}); got["changed"] != float64(1) {
		t.Fatalf("enable: %v", got)
	}
	e.want(200, "GET", "/v1/account", a.session, nil)
	e.wantErr(403, "account_disabled", "GET", "/v1/account", b.session, nil)

	// 删除，只删 7 天没动静的：b 的注册和最后一次活动都挪到很久以前，a 和 c 是刚才还在用的
	ctx := context.Background()
	if _, err := e.st.Pool.Exec(ctx,
		`update users set created_at = now() - interval '20 days', last_active_at = now() - interval '9 days' where id = $1`,
		b.userID); err != nil {
		t.Fatal(err)
	}
	all := []string{a.userID, b.userID, c.userID}
	if got := batch(map[string]any{"action": "delete", "ids": all, "idle_days": 10}); got["changed"] != float64(0) {
		t.Fatalf("delete idle 10 days: %v", got)
	}
	if got := batch(map[string]any{"action": "delete", "ids": all, "idle_days": 7}); got["changed"] != float64(1) || got["requested"] != float64(3) {
		t.Fatalf("delete idle 7 days: %v", got)
	}
	if users := e.adminUsersByID(admin); len(users) != 2 || users[b.userID] != nil {
		t.Fatalf("users after the idle delete: %v", users)
	}
	// Agent 令牌被用过也算动静：c 的 App 很久没连，但令牌昨天推过
	cToken := e.agentToken(c.session)
	e.want(201, "POST", "/v1/push/brief", cToken, brief("c1"))
	if _, err := e.st.Pool.Exec(ctx,
		`update users set created_at = now() - interval '20 days', last_active_at = now() - interval '9 days' where id = $1`,
		c.userID); err != nil {
		t.Fatal(err)
	}
	if got := batch(map[string]any{"action": "delete", "ids": []string{c.userID}, "idle_days": 7}); got["changed"] != float64(0) {
		t.Fatalf("a user whose token was just used was deleted: %v", got)
	}
	if users := e.adminUsersByID(admin); users[c.userID]["last_active_at"] == nil {
		t.Fatalf("last active should count token use: %v", users[c.userID])
	}
	// 不带 idle_days：都删
	if got := batch(map[string]any{"action": "delete", "ids": []string{a.userID, c.userID}}); got["changed"] != float64(2) {
		t.Fatalf("delete: %v", got)
	}
	if users := e.adminUsersByID(admin); len(users) != 0 {
		t.Fatalf("users left: %v", users)
	}

	// 不对的请求
	bad := func(path string, body map[string]any) {
		t.Helper()
		if issues := e.wantErr(400, "validation_failed", "POST", "/v1/admin/users/batch", admin, body); !hasIssue(issues, path, "") {
			t.Errorf("%v: issues %v, want one at %q", body, issues, path)
		}
	}
	bad("action", map[string]any{"action": "wipe", "ids": ids})
	bad("ids", map[string]any{"action": "delete"})
	bad("ids", map[string]any{"action": "delete", "ids": []string{}})
	bad("ids[1]", map[string]any{"action": "delete", "ids": []string{a.userID, "x"}})
	bad("tier", map[string]any{"action": "tier", "ids": ids})
	bad("tier", map[string]any{"action": "tier", "ids": ids, "tier": "vip"})
	bad("tier", map[string]any{"action": "delete", "ids": ids, "tier": "free"})
	bad("idle_days", map[string]any{"action": "delete", "ids": ids, "idle_days": 0})
	bad("idle_days", map[string]any{"action": "disable", "ids": ids, "idle_days": 7})
	many := make([]string, 501)
	for i := range many {
		many[i] = a.userID
	}
	bad("ids", map[string]any{"action": "delete", "ids": many})
}

func TestAdminAISettings(t *testing.T) {
	ai := newFakeAI(t)
	ai.usage = [2]int{12, 3}
	other := newFakeAI(t) // 另一个地址的上游
	e := newEnv(t, func(c *config.Config) { ai.use(c); c.AI.ReportUsage = true })
	admin := e.adminToken()
	a := e.register("phone")

	get := func(method, path string, body any) (map[string]any, string) {
		t.Helper()
		req, _ := http.NewRequest(method, e.srv.URL+path, nil)
		if body != nil {
			raw, _ := json.Marshal(body)
			req, _ = http.NewRequest(method, e.srv.URL+path, strings.NewReader(string(raw)))
		}
		req.Header.Set("Authorization", "Bearer "+admin)
		resp, err := http.DefaultClient.Do(req)
		if err != nil {
			t.Fatal(err)
		}
		defer resp.Body.Close()
		raw, _ := io.ReadAll(resp.Body)
		if resp.StatusCode != 200 {
			t.Fatalf("%s %s: %d %s", method, path, resp.StatusCode, raw)
		}
		// 密钥只进不出
		if strings.Contains(string(raw), "sk-fake") || strings.Contains(string(raw), "sk-other-key-1234") {
			t.Fatalf("%s %s leaks the API key: %s", method, path, raw)
		}
		var out map[string]any
		json.Unmarshal(raw, &out) //nolint:errcheck
		return out, string(raw)
	}

	// 一开始是环境变量里的
	cur, _ := get("GET", "/v1/admin/ai", nil)
	if cur["source"] != "env" || cur["enabled"] != true || cur["active"] != true || cur["base_url"] != ai.srv.URL ||
		cur["model"] != "deepseek-flash" || cur["max_tokens"] != float64(900) || cur["api_key_set"] != true ||
		cur["api_key_hint"] != "" || cur["updated_at"] != nil {
		t.Fatalf("initial settings: %v", cur)
	}

	// 测试连接：不保存
	form := map[string]any{"base_url": ai.srv.URL + "/chat/completions/", "model": "deepseek-pro", "thinking": "enabled", "max_tokens": 2000}
	res, _ := get("POST", "/v1/admin/ai/test", form)
	if res["ok"] != true || res["reply"] != "这是一个定语从句。" || res["usage_reported"] != true ||
		res["prompt_tokens"] != float64(12) || res["completion_tokens"] != float64(3) || res["model"] != "deepseek-pro" {
		t.Fatalf("test: %v", res)
	}
	// 开着思考：思考另给 8192，不占回答上限
	if ai.last["model"] != "deepseek-pro" || ai.last["max_tokens"] != float64(2000+8192) ||
		ai.last["thinking"].(map[string]any)["type"] != "enabled" {
		t.Errorf("the test request: %v", ai.last)
	}
	if cur, _ = get("GET", "/v1/admin/ai", nil); cur["model"] != "deepseek-flash" || cur["source"] != "env" {
		t.Fatalf("testing must not save: %v", cur)
	}
	// 测试失败时说出原因
	ai.status = 404
	if res, _ = get("POST", "/v1/admin/ai/test", form); res["ok"] != false || res["code"] != "ai_not_found" ||
		res["status"] != float64(404) || res["detail"] != "nope" {
		t.Errorf("test with a missing model: %v", res)
	}
	ai.status = 0
	bad := map[string]any{"base_url": ai.srv.URL, "model": "m", "max_tokens": 100, "api_key": "sk-wrong-key-0000"}
	if res, _ = get("POST", "/v1/admin/ai/test", bad); res["ok"] != false || res["code"] != "ai_bad_key" || res["detail"] != nil {
		t.Errorf("test with a wrong key: %v", res)
	}
	dead := map[string]any{"base_url": "http://127.0.0.1:1", "model": "m", "max_tokens": 100, "api_key": "sk-wrong-key-0000"}
	if res, _ = get("POST", "/v1/admin/ai/test", dead); res["ok"] != false || res["code"] != "ai_unreachable" {
		t.Errorf("test with a dead address: %v", res)
	}

	// 保存：密钥没填，地址没变，沿用原来的密钥；提问马上用新的模型
	saved, _ := get("PUT", "/v1/admin/ai", form)
	if saved["source"] != "dashboard" || saved["model"] != "deepseek-pro" || saved["base_url"] != ai.srv.URL ||
		saved["thinking"] != "enabled" || saved["max_tokens"] != float64(2000) || saved["report_usage"] != true ||
		saved["api_key_set"] != true || saved["active"] != true || saved["updated_at"] == nil {
		t.Fatalf("saved: %v", saved)
	}
	if status, text, done, _, _ := e.ask(a.session, question("why?")); status != 200 || !done || text == "" {
		t.Fatalf("ask after saving: %d %q", status, text)
	}
	if ai.last["model"] != "deepseek-pro" {
		t.Errorf("the ask should use the new model: %v", ai.last["model"])
	}
	if st := e.want(200, "GET", "/v1/ai", a.session, nil); st["model"] != "deepseek-pro" || st["enabled"] != true {
		t.Errorf("ai status: %v", st)
	}
	if o := e.want(200, "GET", "/v1/admin/overview", admin, nil)["server"].(map[string]any); o["ai_model"] != "deepseek-pro" {
		t.Errorf("overview: %v", o)
	}

	// 换地址：必须重新填密钥，存着的密钥不会发到新地址去
	moved := map[string]any{"base_url": other.srv.URL, "model": "other-model", "max_tokens": 500}
	if issues := e.wantErr(400, "validation_failed", "PUT", "/v1/admin/ai", admin, moved); !hasIssue(issues, "api_key", "required") {
		t.Errorf("moving without a key: %v", issues)
	}
	if issues := e.wantErr(400, "validation_failed", "POST", "/v1/admin/ai/test", admin, moved); !hasIssue(issues, "api_key", "required") {
		t.Errorf("testing another address without a key: %v", issues)
	}
	if other.calls != 0 {
		t.Fatalf("the other upstream was called %d times", other.calls)
	}
	moved["api_key"] = "sk-other-key-1234"
	moved["report_usage"] = false
	saved, _ = get("PUT", "/v1/admin/ai", moved)
	if saved["base_url"] != other.srv.URL || saved["api_key_hint"] != "1234" || saved["report_usage"] != false || saved["thinking"] != "disabled" {
		t.Fatalf("moved: %v", saved)
	}
	// 那个假上游只认 sk-fake，所以这次提问会被它拒掉：说明请求确实去了新地址、带的是新密钥
	if status, _, _, _, plain := e.ask(a.session, question("why?")); status != 502 || errCode(plain) != "ai_bad_key" {
		t.Errorf("ask against the new address: %d %v", status, plain)
	}
	if other.calls != 1 {
		t.Errorf("the other upstream was called %d times, want 1", other.calls)
	}

	// 关掉 AI：App 看到的是没配 AI
	off := map[string]any{"enabled": false, "base_url": other.srv.URL, "model": "other-model", "max_tokens": 500}
	saved, _ = get("PUT", "/v1/admin/ai", off)
	if saved["enabled"] != false || saved["active"] != false || saved["api_key_set"] != true {
		t.Fatalf("turned off: %v", saved)
	}
	if status, _, _, _, plain := e.ask(a.session, question("why?")); status != 503 || errCode(plain) != "ai_disabled" {
		t.Errorf("ask with AI off: %d %v", status, plain)
	}
	if info := e.want(200, "GET", "/v1/server", "", nil); info["ai_configured"] != false {
		t.Errorf("server info with AI off: %v", info)
	}

	// 重启之后还是后台保存的那一份
	again := api.New(e.cfg, e.st, slog.New(slog.DiscardHandler))
	if err := again.LoadSettings(context.Background()); err != nil {
		t.Fatal(err)
	}
	srv2 := httptest.NewServer(again.Handler())
	defer srv2.Close()
	req, _ := http.NewRequest("GET", srv2.URL+"/v1/admin/ai", nil)
	req.Header.Set("Authorization", "Bearer "+admin)
	resp, err := http.DefaultClient.Do(req)
	if err != nil {
		t.Fatal(err)
	}
	var loaded map[string]any
	json.NewDecoder(resp.Body).Decode(&loaded) //nolint:errcheck
	resp.Body.Close()
	if loaded["source"] != "dashboard" || loaded["model"] != "other-model" || loaded["enabled"] != false || loaded["api_key_hint"] != "1234" {
		t.Fatalf("after a restart: %v", loaded)
	}

	// 恢复成环境变量里的
	cur, _ = get("DELETE", "/v1/admin/ai", nil)
	if cur["source"] != "env" || cur["model"] != "deepseek-flash" || cur["base_url"] != ai.srv.URL || cur["active"] != true {
		t.Fatalf("reset: %v", cur)
	}
	if status, _, done, _, _ := e.ask(a.session, question("why?")); status != 200 || !done {
		t.Errorf("ask after the reset: %d", status)
	}

	// 不对的配置
	for path, body := range map[string]map[string]any{
		"base_url":   {"base_url": "ftp://example.com", "model": "m", "max_tokens": 100},
		"model":      {"base_url": ai.srv.URL, "model": "two words", "max_tokens": 100},
		"thinking":   {"base_url": ai.srv.URL, "model": "m", "max_tokens": 100, "thinking": "maybe"},
		"max_tokens": {"base_url": ai.srv.URL, "model": "m", "max_tokens": 1},
		"api_key":    {"base_url": ai.srv.URL, "model": "m", "max_tokens": 100, "api_key": "has space"},
	} {
		if issues := e.wantErr(400, "validation_failed", "POST", "/v1/admin/ai/test", admin, body); !hasIssue(issues, path, "") {
			t.Errorf("test, %s: issues %v", path, issues)
		}
		if issues := e.wantErr(400, "validation_failed", "PUT", "/v1/admin/ai", admin, body); !hasIssue(issues, path, "") {
			t.Errorf("%s: issues %v", path, issues)
		}
	}
	e.wantErr(400, "validation_failed", "PUT", "/v1/admin/ai", admin,
		map[string]any{"base_url": "https://user:pw@example.com", "model": "m", "max_tokens": 100, "api_key": "sk-x"})
	// 浏览器把管理员令牌自动填进了密钥那一格：不能存，更不能发给上游
	calls := ai.calls
	for _, method := range []string{"PUT /v1/admin/ai", "POST /v1/admin/ai/test"} {
		m, path, _ := strings.Cut(method, " ")
		issues := e.wantErr(400, "validation_failed", m, path, admin,
			map[string]any{"base_url": ai.srv.URL, "model": "m", "max_tokens": 100, "api_key": admin})
		if !hasIssue(issues, "api_key", "invalid: this is a Daily Arch token") {
			t.Errorf("%s with the admin token as the key: %v", method, issues)
		}
	}
	if ai.calls != calls {
		t.Error("the upstream was called with a Daily Arch token")
	}
	if cur, _ := get("GET", "/v1/admin/ai", nil); cur["source"] != "env" {
		t.Errorf("a rejected key must not be saved: %v", cur)
	}
}

// 环境变量里没配密钥的服务器：在后台填上就能用。
func TestAdminAIFromNothing(t *testing.T) {
	ai := newFakeAI(t)
	e := newEnv(t, nil)
	admin := e.adminToken()
	a := e.register("phone")
	if cur := e.want(200, "GET", "/v1/admin/ai", admin, nil); cur["active"] != false || cur["api_key_set"] != false || cur["source"] != "env" {
		t.Fatalf("initial: %v", cur)
	}
	form := map[string]any{"base_url": ai.srv.URL, "model": "deepseek-flash", "max_tokens": 800}
	if issues := e.wantErr(400, "validation_failed", "PUT", "/v1/admin/ai", admin, form); !hasIssue(issues, "api_key", "required") {
		t.Fatalf("saving without a key: %v", issues)
	}
	if issues := e.wantErr(400, "validation_failed", "POST", "/v1/admin/ai/test", admin, form); !hasIssue(issues, "api_key", "required") {
		t.Fatalf("testing without a key: %v", issues)
	}
	form["api_key"] = "sk-fake"
	if saved := e.want(200, "PUT", "/v1/admin/ai", admin, form); saved["active"] != true || saved["api_key_hint"] != "" {
		t.Fatalf("saved: %v", saved)
	}
	if status, _, done, _, _ := e.ask(a.session, question("why?")); status != 200 || !done {
		t.Fatalf("ask: %d", status)
	}
}

// 后台接口的限流和推送接口分开算：推送的额度很小时，后台照样能连着用。
func TestAdminRateLimitIsSeparate(t *testing.T) {
	e := newEnv(t, func(c *config.Config) { c.Limits.RatePerMinute = 2 })
	admin := e.adminToken()
	for i := 0; i < 12; i++ {
		e.want(200, "GET", "/v1/admin/overview", admin, nil)
	}
	// 同一个令牌拿去推送，还是按推送的额度算，而且没有被上面那 12 次占掉
	e.want(201, "POST", "/v1/push/brief", admin, brief("b1"))
	e.want(201, "POST", "/v1/push/brief", admin, brief("b2"))
	e.wantErr(429, "rate_limited", "POST", "/v1/push/brief", admin, brief("b3"))
	e.want(200, "GET", "/v1/admin/users", admin, nil)

	// 普通用户的令牌打后台接口：照旧按推送的额度限流，不是每次都放进来回 403
	agent := e.agentToken(e.register("phone").session)
	e.wantErr(403, "forbidden", "GET", "/v1/admin/overview", agent, nil)
	e.wantErr(403, "forbidden", "GET", "/v1/admin/overview", agent, nil)
	e.wantErr(429, "rate_limited", "GET", "/v1/admin/overview", agent, nil)
}
