package api_test

import (
	"context"
	"encoding/json"
	"os"
	"strings"
	"testing"
	"time"

	"dailyarch/internal/config"
)

const sampleDict = `word,phonetic,definition,translation,pos,collins,oxford,tag,bnc,frq,exchange,detail,audio
run,rʌn,"v. move fast\nn. the act of running","vi. 跑, 奔跑\nvt. 经营",,5,1,zk gk cet4,300,280,p:ran/d:run/i:running/3:runs/s:runs,,
running,'rʌniŋ,,"n. 赛跑, 运转\na. 连续的",,3,,cet4,2000,1900,0:run/1:i,,
ran,ræn,,run的过去式,,,,,9000,8000,0:run/1:p,,
move,mu:v,,"v. 移动, 搬家",,5,1,zk gk,200,190,p:moved/d:moved/i:moving/3:moves/s:moves,,
may,mei,,aux. 可以; 也许,,5,1,zk,100,90,,,
May,mei,,n. 五月,,,,zk,5000,4000,,,
cardinality,,,n. 基数,,,,,0,0,,,
look up,,,查阅; 向上看,,,,,0,0,,,
nomeaning,x,some definition,,,,,,0,0,,,
`

func TestDict(t *testing.T) {
	e := newEnv(t, nil)
	a := e.register("phone")

	e.wantErr(401, "invalid_session", "GET", "/v1/dict/run", "", nil)
	// 词典还没导入时，明确告诉客户端，而不是说「没有这个词」。
	e.wantErr(503, "dict_not_loaded", "GET", "/v1/dict/run", a.session, nil)

	n, err := e.st.ImportDict(context.Background(), strings.NewReader(sampleDict))
	if err != nil || n != 8 {
		t.Fatalf("import: n=%d err=%v, want 8 entries (the one without a translation is skipped)", n, err)
	}

	out := e.want(200, "GET", "/v1/dict/run", a.session, nil)
	entry := out["entry"].(map[string]any)
	if entry["word"] != "run" || entry["phonetic"] != "rʌn" || len(list(entry, "translation")) != 2 ||
		entry["forms"].(map[string]any)["past"] != "ran" || out["lemma"] != nil {
		t.Fatalf("run: %v", out)
	}
	if tags := list(entry, "tags"); len(tags) != 3 || tags[2] != "cet4" {
		t.Fatalf("tags: %v", tags)
	}

	// 变形词：自己的词条 + 原形
	out = e.want(200, "GET", "/v1/dict/Running,", a.session, nil)
	if out["query"] != "Running" || out["entry"].(map[string]any)["word"] != "running" ||
		out["lemma"].(map[string]any)["word"] != "run" {
		t.Fatalf("running: %v", out)
	}
	// 词典里没有这个变形时，靠规则还原
	out = e.want(200, "GET", "/v1/dict/moves", a.session, nil)
	if out["entry"] != nil || out["lemma"].(map[string]any)["word"] != "move" {
		t.Fatalf("moves: %v", out)
	}
	out = e.want(200, "GET", "/v1/dict/high-cardinality", a.session, nil)
	if out["lemma"].(map[string]any)["word"] != "cardinality" {
		t.Fatalf("hyphenated: %v", out)
	}
	// 大小写不同的同形词
	if out = e.want(200, "GET", "/v1/dict/May", a.session, nil); out["entry"].(map[string]any)["translation"].([]any)[0] != "n. 五月" {
		t.Fatalf("May: %v", out)
	}
	if out = e.want(200, "GET", "/v1/dict/may", a.session, nil); out["entry"].(map[string]any)["word"] != "may" {
		t.Fatalf("may: %v", out)
	}
	// 短语
	if out = e.want(200, "GET", "/v1/dict/look%20up", a.session, nil); out["entry"].(map[string]any)["word"] != "look up" {
		t.Fatalf("phrase: %v", out)
	}
	e.wantErr(404, "not_found", "GET", "/v1/dict/zzzqqq", a.session, nil)
	e.wantErr(404, "not_found", "GET", "/v1/dict/nomeaning", a.session, nil)
	e.wantErr(400, "validation_failed", "GET", "/v1/dict/...", a.session, nil)

	// 重新导入是整体替换
	if n, err := e.st.ImportDict(context.Background(), strings.NewReader("word,phonetic,definition,translation,pos,collins,oxford,tag,bnc,frq,exchange\nrun,,,跑,,,,,,,\n")); err != nil || n != 1 {
		t.Fatalf("reimport: n=%d err=%v", n, err)
	}
	e.wantErr(404, "not_found", "GET", "/v1/dict/move", a.session, nil)
	if _, err := e.st.ImportDict(context.Background(), strings.NewReader("a,b,c\n1,2,3\n")); err == nil {
		t.Fatal("a csv without the expected columns must be rejected")
	}
}

func rec(kind, id string, at time.Time, data map[string]any) map[string]any {
	return map[string]any{"kind": kind, "id": id, "updated_at": at.UTC().Format(time.RFC3339Nano), "data": data}
}

func TestSync(t *testing.T) {
	e := newEnv(t, nil)
	a := e.register("phone")
	// 同一个用户的第二台设备
	link := e.want(201, "POST", "/v1/link-codes", a.session, nil)
	linked := e.want(201, "POST", "/v1/devices/link", "", map[string]any{
		"code": link["code"], "device": map[string]any{"name": "mac", "platform": "macos"},
	})
	mac := e.session(linked["device_credential"].(string))
	other := e.register("someone else")

	t0 := time.Now().Add(-time.Hour)
	e.wantErr(401, "invalid_session", "POST", "/v1/sync", "", map[string]any{})

	// 空库：没有改动，游标是 0
	out := e.want(200, "POST", "/v1/sync", a.session, map[string]any{"since": 0})
	if out["cursor"].(float64) != 0 || len(list(out, "changes")) != 0 || out["more"] != false {
		t.Fatalf("empty sync: %v", out)
	}

	// 手机上传两条
	out = e.want(200, "POST", "/v1/sync", a.session, map[string]any{"since": 0, "changes": []any{
		rec("item", "11111111-1111-4111-8111-111111111111", t0, map[string]any{"text": "idempotent", "type": "word"}),
		rec("log", "22222222-2222-4222-8222-222222222222", t0, map[string]any{"grade": "good"}),
	}})
	phoneCursor := int64(out["cursor"].(float64))
	if phoneCursor == 0 || len(list(out, "changes")) != 2 {
		t.Fatalf("after first push: %v", out)
	}

	// Mac 从头拉，拿到这两条
	out = e.want(200, "GET", "/v1/sync?since=0", mac, nil)
	changes := list(out, "changes")
	if len(changes) != 2 || changes[0].(map[string]any)["data"].(map[string]any)["text"] != "idempotent" {
		t.Fatalf("mac pull: %v", out)
	}
	macCursor := int64(out["cursor"].(float64))

	// 别的用户什么也看不到
	if out = e.want(200, "GET", "/v1/sync", other.session, nil); len(list(out, "changes")) != 0 {
		t.Fatalf("another user sees my data: %v", out)
	}

	// Mac 改了那条词（更新时间更晚），手机增量拉取只拿到这一条
	t1 := t0.Add(10 * time.Minute)
	e.want(200, "POST", "/v1/sync", mac, map[string]any{"since": macCursor, "changes": []any{
		rec("item", "11111111-1111-4111-8111-111111111111", t1, map[string]any{"text": "idempotent", "note": "from mac"}),
	}})
	out = e.want(200, "POST", "/v1/sync", a.session, map[string]any{"since": phoneCursor})
	changes = list(out, "changes")
	if len(changes) != 1 || changes[0].(map[string]any)["data"].(map[string]any)["note"] != "from mac" {
		t.Fatalf("phone incremental pull: %v", out)
	}
	phoneCursor = int64(out["cursor"].(float64))

	// 手机带着更旧的改动来：不覆盖 Mac 的版本
	e.want(200, "POST", "/v1/sync", a.session, map[string]any{"since": phoneCursor, "changes": []any{
		rec("item", "11111111-1111-4111-8111-111111111111", t0.Add(time.Minute), map[string]any{"text": "idempotent", "note": "stale"}),
	}})
	out = e.want(200, "GET", "/v1/sync?since=0", mac, nil)
	for _, c := range list(out, "changes") {
		m := c.(map[string]any)
		if m["kind"] == "item" && m["data"].(map[string]any)["note"] != "from mac" {
			t.Fatalf("a stale write won: %v", m)
		}
	}

	// 删除是一条带 deleted 标记的更新
	del := rec("item", "11111111-1111-4111-8111-111111111111", t1.Add(time.Minute), map[string]any{})
	del["deleted"] = true
	e.want(200, "POST", "/v1/sync", a.session, map[string]any{"since": phoneCursor, "changes": []any{del}})
	out = e.want(200, "GET", "/v1/sync?since="+itoa64(phoneCursor), mac, nil)
	changes = list(out, "changes")
	if len(changes) != 1 || changes[0].(map[string]any)["deleted"] != true {
		t.Fatalf("delete did not propagate: %v", out)
	}

	// 来自未来的更新时间被压到现在，之后正常的修改还能盖过它
	future := rec("progress", "article:abc", time.Now().Add(240*time.Hour), map[string]any{"state": "read"})
	e.want(200, "POST", "/v1/sync", a.session, map[string]any{"changes": []any{future}})
	time.Sleep(20 * time.Millisecond)
	e.want(200, "POST", "/v1/sync", a.session, map[string]any{"changes": []any{
		rec("progress", "article:abc", time.Now(), map[string]any{"state": "done"}),
	}})
	out = e.want(200, "GET", "/v1/sync?since=0", mac, nil)
	found := false
	for _, c := range list(out, "changes") {
		if m := c.(map[string]any); m["kind"] == "progress" {
			found = m["data"].(map[string]any)["state"] == "done"
		}
	}
	if !found {
		t.Fatalf("a future timestamp locked the record: %v", out)
	}

	// 校验
	issues := e.wantErr(400, "validation_failed", "POST", "/v1/sync", a.session, map[string]any{"changes": []any{
		rec("secrets", "x", t0, map[string]any{}),
		rec("item", "bad id with spaces", t0, map[string]any{}),
		map[string]any{"kind": "item", "id": "ok", "data": map[string]any{}},
		map[string]any{"kind": "item", "id": "ok2", "updated_at": t0.Format(time.RFC3339), "data": []any{1}},
	}})
	for i, want := range []string{"kind", "id", "updated_at", "data"} {
		if !hasIssue(issues, "changes["+itoa64(int64(i))+"]."+want, "") {
			t.Errorf("missing issue for changes[%d].%s: %v", i, want, issues)
		}
	}
	e.wantErr(400, "validation_failed", "GET", "/v1/sync?since=abc", a.session, nil)
}

func itoa64(n int64) string {
	b, _ := json.Marshal(n)
	return string(b)
}

func TestSyncPagingAndLimits(t *testing.T) {
	e := newEnv(t, nil)
	a := e.register("phone")
	now := time.Now().Add(-time.Minute)
	// 分三批写 1100 条，拉取时一页 500
	for batch := 0; batch < 3; batch++ {
		var changes []any
		for i := 0; i < 400 && batch*400+i < 1100; i++ {
			changes = append(changes, rec("activity", "a-"+itoa64(int64(batch*400+i)), now, map[string]any{"kind": "brief_read"}))
		}
		e.want(200, "POST", "/v1/sync", a.session, map[string]any{"since": 1 << 40, "changes": changes})
	}
	seen, since, pages := map[string]bool{}, int64(0), 0
	for {
		out := e.want(200, "GET", "/v1/sync?since="+itoa64(since), a.session, nil)
		for _, c := range list(out, "changes") {
			seen[c.(map[string]any)["id"].(string)] = true
		}
		since = int64(out["cursor"].(float64))
		pages++
		if out["more"] != true {
			break
		}
		if pages > 10 {
			t.Fatal("paging does not terminate")
		}
	}
	if len(seen) != 1100 || pages != 3 {
		t.Fatalf("paged pull: %d records in %d pages, want 1100 in 3", len(seen), pages)
	}

	var tooMany []any
	for i := 0; i < 501; i++ {
		tooMany = append(tooMany, rec("activity", "x-"+itoa64(int64(i)), now, map[string]any{}))
	}
	e.wantErr(400, "validation_failed", "POST", "/v1/sync", a.session, map[string]any{"changes": tooMany})
	big := rec("item", "big", now, map[string]any{"text": strings.Repeat("x", 17<<10)})
	e.wantErr(400, "validation_failed", "POST", "/v1/sync", a.session, map[string]any{"changes": []any{big}})
}

func TestSyncStorageLimitAndWriteSwitch(t *testing.T) {
	e := newEnv(t, func(c *config.Config) { c.Limits.MaxSyncRecords = 3 })
	a := e.register("phone")
	now := time.Now().Add(-time.Minute)
	e.want(200, "POST", "/v1/sync", a.session, map[string]any{"changes": []any{
		rec("item", "1", now, map[string]any{}), rec("item", "2", now, map[string]any{}), rec("item", "3", now, map[string]any{}),
	}})
	e.wantErr(507, "storage_full", "POST", "/v1/sync", a.session, map[string]any{"changes": []any{rec("item", "4", now, map[string]any{})}})
	// 拉取不受影响
	if out := e.want(200, "GET", "/v1/sync", a.session, nil); len(list(out, "changes")) != 3 {
		t.Fatalf("pull after hitting the limit: %v", out)
	}

	off := newEnv(t, func(c *config.Config) { c.WritesEnabled = false })
	b := off.register("phone")
	off.wantErr(503, "writes_disabled", "POST", "/v1/sync", b.session, map[string]any{"changes": []any{rec("item", "1", now, map[string]any{})}})
	off.want(200, "POST", "/v1/sync", b.session, map[string]any{"since": 0})
}

func exampleScene(t *testing.T) map[string]any {
	t.Helper()
	raw, err := os.ReadFile("../../../skills/daily-arch-push/references/example-scene.json")
	if err != nil {
		t.Fatal(err)
	}
	var scene map[string]any
	if err := json.Unmarshal(raw, &scene); err != nil {
		t.Fatal(err)
	}
	return scene
}

func TestScenes(t *testing.T) {
	e := newEnv(t, nil)
	a := e.register("phone")
	b := e.register("someone else")
	token := e.agentToken(a.session)
	admin := e.adminToken()

	// Skill 里的示例必须能通过校验：它是 Agent 照着写的样板
	scene := exampleScene(t)
	if out := e.want(200, "POST", "/v1/push/validate?kind=scene", token, scene); out["valid"] != true {
		t.Fatalf("validate: %v", out)
	}
	if out := e.want(200, "GET", "/v1/tracks", a.session, nil); len(list(out, "tracks")) != 0 {
		t.Fatalf("validate must not store anything: %v", out)
	}

	created := e.want(201, "POST", "/v1/push/scene", token, scene)
	id := created["id"].(string)
	if created["status"] != "created" || created["scope"] != "personal" {
		t.Fatalf("push: %v", created)
	}
	// 重推同一个 external_id 是整体覆盖
	scene["title_zh"] = "机场登机（修订）"
	if out := e.want(200, "POST", "/v1/push/scene", token, scene); out["id"] != id || out["status"] != "updated" {
		t.Fatalf("re-push: %v", out)
	}

	// 广播项目落在同一个栏目里
	broadcast := exampleScene(t)
	broadcast["external_id"], broadcast["title"] = "travel-hotel", "Checking in at a Hotel"
	bid := e.want(201, "POST", "/v1/push/scene", admin, broadcast)["id"].(string)
	// 普通令牌不能推广播
	broadcast["scope"] = "broadcast"
	e.wantErr(403, "forbidden", "POST", "/v1/push/scene", token, broadcast)

	out := e.want(200, "GET", "/v1/tracks", a.session, nil)
	tracks := list(out, "tracks")
	if len(tracks) != 1 {
		t.Fatalf("tracks: %v", out)
	}
	track := tracks[0].(map[string]any)
	scenes := list(track, "scenes")
	if track["key"] != "travel" || track["title"] != "旅行" || len(scenes) != 2 {
		t.Fatalf("track: %v", track)
	}
	mine := scenes[0].(map[string]any) // 自己的排在广播前面
	if mine["id"] != id || mine["mine"] != true || mine["title_zh"] != "机场登机（修订）" || mine["level"] != "A2" ||
		len(list(mine, "section_keys")) == 0 || mine["sections"] != nil {
		t.Fatalf("my scene in the list: %v", mine)
	}
	// 别人只能看到广播
	out = e.want(200, "GET", "/v1/tracks", b.session, nil)
	if got := list(list(out, "tracks")[0].(map[string]any), "scenes"); len(got) != 1 || got[0].(map[string]any)["id"] != bid {
		t.Fatalf("another user's tracks: %v", out)
	}
	e.wantErr(404, "not_found", "GET", "/v1/scenes/"+id, b.session, nil)

	full := e.want(200, "GET", "/v1/scenes/"+id, a.session, nil)
	sections := list(full, "sections")
	if len(sections) != len(list(mine, "section_keys")) {
		t.Fatalf("sections: %d", len(sections))
	}
	first := sections[0].(map[string]any)
	block := list(first, "blocks")[0].(map[string]any)
	if first["key"] != "vocab" || block["type"] != "vocab" || list(block, "items")[0].(map[string]any)["term"] != "boarding pass" {
		t.Fatalf("first section: %v", first)
	}

	// Agent 生成新项目之前先看已有的：自己推的带 external_id，广播的不带；只有标题，没有内容
	listed := list(e.want(200, "GET", "/v1/push/scenes", token, nil), "scenes")
	if len(listed) != 2 {
		t.Fatalf("scene list: %v", listed)
	}
	own, shared := listed[0].(map[string]any), listed[1].(map[string]any)
	if own["id"] != id || own["mine"] != true || own["external_id"] != scene["external_id"] ||
		own["title_zh"] != "机场登机（修订）" || own["scope"] != "personal" ||
		own["track"].(map[string]any)["key"] != "travel" {
		t.Fatalf("my scene in the agent's list: %v", own)
	}
	ownSections := list(own, "sections")
	if len(ownSections) != len(sections) {
		t.Fatalf("sections in the agent's list: %v", ownSections)
	}
	if head := ownSections[0].(map[string]any); head["key"] != "vocab" || head["title"] != first["title"] || head["blocks"] != nil {
		t.Fatalf("a listed section carries only key and title: %v", head)
	}
	if shared["id"] != bid || shared["mine"] != false || shared["scope"] != "broadcast" ||
		shared["title"] != "Checking in at a Hotel" || shared["external_id"] != nil {
		t.Fatalf("broadcast scene in the agent's list: %v", shared)
	}
	// 别人的令牌只看得到广播；会话令牌和不能推实战的令牌不能用
	other := list(e.want(200, "GET", "/v1/push/scenes", e.agentToken(b.session), nil), "scenes")
	if len(other) != 1 || other[0].(map[string]any)["id"] != bid {
		t.Fatalf("another user's scene list: %v", other)
	}
	e.wantErr(401, "invalid_token", "GET", "/v1/push/scenes", a.session, nil)
	e.wantErr(403, "forbidden", "GET", "/v1/push/scenes", e.agentToken(a.session, "brief"), nil)

	// 新项目出现在「有没有新内容」里
	cursor := e.want(200, "GET", "/v1/changes", a.session, nil)["cursor"].(string)
	third := exampleScene(t)
	third["external_id"] = "travel-taxi"
	e.want(201, "POST", "/v1/push/scene", token, third)
	changes := list(e.want(200, "GET", "/v1/changes?since="+cursor, a.session, nil), "items")
	if len(changes) != 1 || changes[0].(map[string]any)["kind"] != "scene" {
		t.Fatalf("changes: %v", changes)
	}

	// 撤回
	e.want(204, "DELETE", "/v1/push/"+id, token, nil)
	e.wantErr(404, "not_found", "GET", "/v1/scenes/"+id, a.session, nil)
	e.wantErr(404, "not_found", "DELETE", "/v1/push/"+id, token, nil)
	// 只能推一卒的令牌不能推、也不能撤回实战
	briefOnly := e.agentToken(a.session, "brief")
	e.wantErr(403, "forbidden", "POST", "/v1/push/scene", briefOnly, third)

	logs := list(e.want(200, "GET", "/v1/push/logs", a.session, nil), "logs")
	var statuses []string
	for _, l := range logs {
		if m := l.(map[string]any); m["kind"] == "scene" {
			statuses = append(statuses, m["status"].(string))
		}
	}
	if strings.Join(statuses, ",") != "deleted,created,rejected,updated,created" {
		t.Fatalf("scene push logs (newest first): %v", statuses)
	}
}

func TestSceneValidation(t *testing.T) {
	e := newEnv(t, func(c *config.Config) {
		c.DefaultTier = config.TierFree // 每类内容的每日配额只对免费用户生效
		c.Limits.QuotaScene = 2
	})
	a := e.register("phone")
	token := e.agentToken(a.session)

	block := func(b map[string]any) map[string]any {
		return map[string]any{
			"schema": 1, "external_id": "x", "track": map[string]any{"key": "t", "title": "T"},
			"title": "T", "title_zh": "题", "summary": "s", "level": "b1",
			"sections": []any{map[string]any{"key": "s1", "title": "S", "blocks": []any{b}}},
		}
	}
	const bp = "sections[0].blocks[0]"
	cases := []struct {
		name  string
		body  map[string]any
		path  string
		token string
	}{
		{"empty object", map[string]any{}, "schema", ""},
		{"missing track", map[string]any{"schema": 1}, "track", ""},
		{"no sections", map[string]any{"schema": 1, "sections": []any{}}, "sections", ""},
		{"unknown block type", block(map[string]any{"type": "video"}), bp + ".type", ""},
		{"unknown field in a block", block(map[string]any{"type": "note", "text": "x", "colour": "red"}), bp + ".colour", "unknown_field"},
		{"vocab without meaning", block(map[string]any{"type": "vocab", "items": []any{map[string]any{"term": "gate"}}}), bp + ".items[0].meaning", "required"},
		{"empty phrases", block(map[string]any{"type": "phrases", "items": []any{}}), bp + ".items", "required"},
		{"dialogue without a learner", block(map[string]any{"type": "dialogue",
			"roles": []any{map[string]any{"id": "a", "name": "A"}, map[string]any{"id": "b", "name": "B"}},
			"turns": []any{map[string]any{"role": "a", "en": "Hi"}}}), bp + ".roles", "invalid"},
		{"dialogue turn with an unknown role", block(map[string]any{"type": "dialogue",
			"roles": []any{map[string]any{"id": "a", "name": "A"}, map[string]any{"id": "b", "name": "B", "learner": true}},
			"turns": []any{map[string]any{"role": "c", "en": "Hi"}}}), bp + ".turns[0].role", "invalid"},
		{"learner line without a hint", block(map[string]any{"type": "dialogue",
			"roles": []any{map[string]any{"id": "a", "name": "A"}, map[string]any{"id": "b", "name": "B", "learner": true}},
			"turns": []any{map[string]any{"role": "b", "en": "Hi"}}}), bp + ".turns[0].hint", "required"},
		{"qa without a question", block(map[string]any{"type": "qa", "question": map[string]any{},
			"answers": []any{map[string]any{"label": "A", "zh": "x"}}}), bp + ".question", "required"},
		{"retell passage without labels", block(map[string]any{"type": "passage", "practice": "retell",
			"paragraphs": []any{map[string]any{"en": "Hello."}}}), bp + ".paragraphs[0].label", "required"},
		{"compare with a short row", block(map[string]any{"type": "compare", "columns": []any{"A", "B"},
			"rows": []any{map[string]any{"label": "x", "cells": []any{"1"}}}}), bp + ".rows[0].cells", "invalid"},
		{"diagram edge to a missing node", block(map[string]any{"type": "diagram",
			"nodes": []any{map[string]any{"id": "a", "label": "A"}},
			"edges": []any{map[string]any{"from": "a", "to": "zz"}}}), bp + ".edges[0].to", "invalid"},
		{"too many facts", block(map[string]any{"type": "facts", "items": []any{
			map[string]any{"value": "1", "label": "a"}, map[string]any{"value": "2", "label": "b"}, map[string]any{"value": "3", "label": "c"},
			map[string]any{"value": "4", "label": "d"}, map[string]any{"value": "5", "label": "e"}}}), bp + ".items", "too_long"},
		{"note with a bad style", block(map[string]any{"type": "note", "style": "loud", "text": "x"}), bp + ".style", "invalid"},
		{"code without text", block(map[string]any{"type": "code", "text": "   "}), bp + ".text", "required"},
		{"wrong type inside a block", block(map[string]any{"type": "outline", "items": "many"}), bp + ".items", "wrong_type"},
	}
	for _, c := range cases {
		issues := e.wantErr(400, "validation_failed", "POST", "/v1/push/scene", token, c.body)
		if !hasIssue(issues, c.path, c.token) {
			t.Errorf("%s: want an issue at %q (%s), got %v", c.name, c.path, c.token, issues)
		}
	}
	// 重复的节 key
	dup := block(map[string]any{"type": "note", "text": "x"})
	dup["sections"] = append(dup["sections"].([]any), dup["sections"].([]any)[0])
	if issues := e.wantErr(400, "validation_failed", "POST", "/v1/push/scene", token, dup); !hasIssue(issues, "sections[1].key", "duplicate") {
		t.Errorf("duplicate section key: %v", issues)
	}

	// HTML 被去掉；code 里的尖括号和缩进保留；不认识的图标名不算错
	ok := block(map[string]any{"type": "code", "text": "func Get[K comparable](m Map<K>) {\n    return m\n}", "caption": "<b>generic</b> map"})
	ok["sections"].([]any)[0].(map[string]any)["icon"] = "rocket"
	ok["title"] = "<script>alert(1)</script>Clean title"
	id := e.want(201, "POST", "/v1/push/scene", token, ok)["id"].(string)
	full := e.want(200, "GET", "/v1/scenes/"+id, a.session, nil)
	sec := list(full, "sections")[0].(map[string]any)
	code := list(sec, "blocks")[0].(map[string]any)
	if full["title"] != "Clean title" || full["level"] != "B1" || code["caption"] != "generic map" ||
		code["text"] != "func Get[K comparable](m Map<K>) {\n    return m\n}" || sec["icon"] != nil {
		t.Fatalf("cleaning: title=%q code=%v icon=%v", full["title"], code, sec["icon"])
	}

	// 每日配额：只算新建
	ok["external_id"] = "y"
	e.want(201, "POST", "/v1/push/scene", token, ok)
	e.want(200, "POST", "/v1/push/scene", token, ok)
	ok["external_id"] = "z"
	e.wantErr(429, "quota_exceeded", "POST", "/v1/push/scene", token, ok)
	quota := e.want(200, "GET", "/v1/push/quota", token, nil)["quota"].(map[string]any)["scene"].(map[string]any)
	if quota["used"].(float64) != 2 || quota["remaining"].(float64) != 0 {
		t.Fatalf("quota: %v", quota)
	}

	// 体积上限
	huge := block(map[string]any{"type": "note", "text": "x"})
	var sections []any
	for i := 0; i < 12; i++ {
		var blocks []any
		for j := 0; j < 8; j++ {
			blocks = append(blocks, map[string]any{"type": "code", "text": strings.Repeat("y", 3900)})
		}
		sections = append(sections, map[string]any{"key": "s" + itoa64(int64(i)), "title": "S", "blocks": blocks})
	}
	huge["sections"] = sections
	if status, _, _ := e.do("POST", "/v1/push/scene", token, huge); status != 413 {
		t.Fatalf("oversized scene: status %d, want 413", status)
	}
}
