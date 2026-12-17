package llm

import (
	"context"
	"encoding/json"
	"errors"
	"io"
	"net/http"
	"net/http/httptest"
	"strings"
	"testing"
)

func collect(t *testing.T, s *Stream) (string, error) {
	t.Helper()
	var out strings.Builder
	for {
		delta, err := s.Next()
		if errors.Is(err, io.EOF) {
			return out.String(), nil
		}
		if err != nil {
			return out.String(), err
		}
		out.WriteString(delta)
	}
}

func TestStream(t *testing.T) {
	var got map[string]any
	var auth string
	srv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		if r.URL.Path != "/chat/completions" {
			t.Errorf("path %s", r.URL.Path)
		}
		auth = r.Header.Get("Authorization")
		json.NewDecoder(r.Body).Decode(&got) //nolint:errcheck
		w.Header().Set("Content-Type", "text/event-stream")
		io.WriteString(w, ": keep-alive\n\n")
		io.WriteString(w, `data: {"choices":[{"delta":{"role":"assistant","content":""}}]}`+"\n\n")
		// 思考过程不算回答
		io.WriteString(w, `data: {"choices":[{"delta":{"reasoning_content":"hmm"}}]}`+"\n\n")
		io.WriteString(w, `data: {"choices":[{"delta":{"content":"这是"}}]}`+"\r\n\r\n")
		io.WriteString(w, `data:{"choices":[{"delta":{"content":"定语从句。"}}]}`+"\n\n")
		io.WriteString(w, `data: {"choices":[{"delta":{"content":""},"finish_reason":"stop"}],"usage":null}`+"\n\n")
		// 用量在最后一个事件里，那个事件没有 choices
		io.WriteString(w, `data: {"choices":[],"usage":{"prompt_tokens":321,"completion_tokens":45,"total_tokens":366}}`+"\n\n")
		io.WriteString(w, "data: [DONE]\n\n")
	}))
	defer srv.Close()

	c := New(srv.URL+"/", "sk-test", "deepseek-flash", 800, "disabled", true)
	s, err := c.Open(context.Background(), []Message{{Role: "user", Content: "why?"}})
	if err != nil {
		t.Fatal(err)
	}
	defer s.Close()
	text, err := collect(t, s)
	if err != nil || text != "这是定语从句。" {
		t.Fatalf("got %q, %v", text, err)
	}
	if u := s.Usage(); u.PromptTokens != 321 || u.CompletionTokens != 45 {
		t.Errorf("usage: %+v", u)
	}
	if opts, _ := got["stream_options"].(map[string]any); opts["include_usage"] != true {
		t.Errorf("request should ask for usage: %v", got["stream_options"])
	}
	if _, err := s.Next(); !errors.Is(err, io.EOF) {
		t.Fatalf("Next after the end: %v", err)
	}
	if auth != "Bearer sk-test" {
		t.Errorf("authorization %q", auth)
	}
	if got["model"] != "deepseek-flash" || got["stream"] != true || got["max_tokens"] != float64(800) {
		t.Errorf("request %v", got)
	}
	if th, _ := got["thinking"].(map[string]any); th["type"] != "disabled" {
		t.Errorf("thinking %v", got["thinking"])
	}
}

func TestThinkingOmitted(t *testing.T) {
	var got map[string]any
	srv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		json.NewDecoder(r.Body).Decode(&got) //nolint:errcheck
		io.WriteString(w, "data: [DONE]\n\n")
	}))
	defer srv.Close()
	s, err := New(srv.URL, "k", "m", 0, "", false).Open(context.Background(), nil)
	if err != nil {
		t.Fatal(err)
	}
	s.Close()
	if _, ok := got["thinking"]; ok {
		t.Errorf("thinking should be left out: %v", got)
	}
	if _, ok := got["max_tokens"]; ok {
		t.Errorf("max_tokens should be left out when 0: %v", got)
	}
}

func TestUpstreamRejects(t *testing.T) {
	srv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		w.WriteHeader(http.StatusPaymentRequired)
		io.WriteString(w, `{"error":{"message":"Insufficient Balance"}}`)
	}))
	defer srv.Close()
	_, err := New(srv.URL, "k", "m", 0, "", false).Open(context.Background(), nil)
	var up *UpstreamError
	if !errors.As(err, &up) || up.Status != http.StatusPaymentRequired || !strings.Contains(up.Body, "Insufficient") {
		t.Fatalf("got %v", err)
	}
}

func TestStreamCutShortAndErrorEvent(t *testing.T) {
	cut := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		io.WriteString(w, `data: {"choices":[{"delta":{"content":"half"}}]}`+"\n\n")
	}))
	defer cut.Close()
	s, err := New(cut.URL, "k", "m", 0, "", false).Open(context.Background(), nil)
	if err != nil {
		t.Fatal(err)
	}
	text, err := collect(t, s)
	s.Close()
	if text != "half" || !errors.Is(err, io.ErrUnexpectedEOF) {
		t.Fatalf("got %q, %v", text, err)
	}

	bad := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		io.WriteString(w, `data: {"error":{"message":"overloaded"}}`+"\n\n")
	}))
	defer bad.Close()
	s, err = New(bad.URL, "k", "m", 0, "", false).Open(context.Background(), nil)
	if err != nil {
		t.Fatal(err)
	}
	_, err = collect(t, s)
	s.Close()
	if err == nil || !strings.Contains(err.Error(), "overloaded") {
		t.Fatalf("got %v", err)
	}
}

func TestThinkingAllowance(t *testing.T) {
	cases := []struct {
		max      int
		thinking string
		want     int
	}{
		{1500, "enabled", 1500 + ThinkingAllowance},
		{1500, "disabled", 1500},
		{1500, "", 1500},
		{60000, "enabled", 65536},
		{70000, "enabled", 70000}, // 本来就超过上限的不往下压
		{0, "enabled", 0},
	}
	for _, c := range cases {
		cl := New("http://x", "k", "m", c.max, c.thinking, false)
		if got := cl.requestMaxTokens(); got != c.want {
			t.Errorf("max %d thinking %q: %d, want %d", c.max, c.thinking, got, c.want)
		}
	}
	on := New("http://x", "k", "m", 1500, "enabled", false)
	off := on.WithoutThinking()
	if !on.Thinks() || off.Thinks() || off.thinking != "disabled" || off.requestMaxTokens() != 1500 {
		t.Errorf("WithoutThinking: %+v", off)
	}
	if plain := New("http://x", "k", "m", 1, "", false); plain.WithoutThinking() != plain {
		t.Error("a client that does not think should come back as is")
	}
}

func TestFinishReason(t *testing.T) {
	srv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		io.WriteString(w, `data: {"choices":[{"delta":{"reasoning_content":"hmm"}}]}`+"\n\n")
		io.WriteString(w, `data: {"choices":[{"delta":{"reasoning":"hmm"}}]}`+"\n\n")
		io.WriteString(w, `data: {"choices":[{"delta":{"content":""},"finish_reason":"length"}]}`+"\n\n")
		io.WriteString(w, "data: [DONE]\n\n")
	}))
	defer srv.Close()
	s, err := New(srv.URL, "k", "m", 10, "enabled", false).Open(context.Background(), nil)
	if err != nil {
		t.Fatal(err)
	}
	defer s.Close()
	// 两段思考各返回一个空字符串（让调用方知道上游还在干活），然后结束
	for i := range 2 {
		if d, err := s.Next(); d != "" || err != nil {
			t.Fatalf("reasoning %d: %q %v", i, d, err)
		}
	}
	if _, err := s.Next(); !errors.Is(err, io.EOF) {
		t.Fatalf("end: %v", err)
	}
	if s.FinishReason() != "length" {
		t.Errorf("finish reason %q", s.FinishReason())
	}
}

// 上游回 400：加过思考额度的按回答上限再发一次；WithoutThinking 关掉的思考按原来的设置再发一次。
func TestRetryOnBadRequest(t *testing.T) {
	type sent struct {
		Max      float64
		Thinking string
	}
	var got []sent
	reject := func(s sent) bool { return false }
	srv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		var in map[string]any
		json.NewDecoder(r.Body).Decode(&in) //nolint:errcheck
		s := sent{Max: in["max_tokens"].(float64)}
		if th, ok := in["thinking"].(map[string]any); ok {
			s.Thinking = th["type"].(string)
		}
		got = append(got, s)
		if reject(s) {
			w.WriteHeader(http.StatusBadRequest)
			io.WriteString(w, `{"error":{"message":"no"}}`)
			return
		}
		io.WriteString(w, `data: {"choices":[{"delta":{"content":"好"}}]}`+"\n\ndata: [DONE]\n\n")
	}))
	defer srv.Close()
	c := New(srv.URL, "k", "m", 1000, "enabled", false)
	open := func(cl *Client) error {
		s, err := cl.Open(context.Background(), nil)
		if err == nil {
			_, err = collect(t, s)
			s.Close()
		}
		return err
	}

	// 输出上限只有 8192 的模型：加了额度的那次被拒，按 1000 再发
	got, reject = nil, func(s sent) bool { return s.Max > 8192 }
	if err := open(c); err != nil || len(got) != 2 || got[0].Max != 1000+ThinkingAllowance || got[1] != (sent{1000, "enabled"}) {
		t.Fatalf("allowance fallback: %v %+v", err, got)
	}
	// 只能思考的模型：不思考的那次被拒，按原来的（开思考、加额度）再发
	got, reject = nil, func(s sent) bool { return s.Thinking == "disabled" }
	if err := open(c.WithoutThinking()); err != nil || len(got) != 2 ||
		got[0] != (sent{1000, "disabled"}) || got[1] != (sent{1000 + ThinkingAllowance, "enabled"}) {
		t.Fatalf("thinking fallback: %v %+v", err, got)
	}
	// 不是我们加的东西引起的：不再试
	got, reject = nil, func(sent) bool { return true }
	var up *UpstreamError
	if err := open(New(srv.URL, "k", "m", 1000, "disabled", false)); !errors.As(err, &up) || up.Status != 400 || len(got) != 1 {
		t.Fatalf("plain 400: %v %+v", err, got)
	}
	// 两次都被拒：报第二次的错，不无限地试
	got = nil
	if err := open(c); !errors.As(err, &up) || len(got) != 2 {
		t.Fatalf("rejected twice: %v %+v", err, got)
	}
}

// reasoning 是对象时，整段不能因此解不出来（正文会跟着丢）。
func TestReasoningObject(t *testing.T) {
	srv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		io.WriteString(w, `data: {"choices":[{"delta":{"reasoning":{"text":"hmm"}}}]}`+"\n\n")
		io.WriteString(w, `data: {"choices":[{"delta":{"content":"答","reasoning":{"text":"..."}}}]}`+"\n\n")
		io.WriteString(w, `data: {"choices":[{"delta":{"content":"案","reasoning":null}}]}`+"\n\n")
		io.WriteString(w, "data: [DONE]\n\n")
	}))
	defer srv.Close()
	s, err := New(srv.URL, "k", "m", 10, "enabled", false).Open(context.Background(), nil)
	if err != nil {
		t.Fatal(err)
	}
	defer s.Close()
	if text, err := collect(t, s); text != "答案" || err != nil {
		t.Fatalf("got %q, %v", text, err)
	}
	for raw, want := range map[string]bool{``: false, `null`: false, `""`: false, `{}`: false, `[]`: false, `"x"`: true, `{"a":1}`: true} {
		if hasValue(json.RawMessage(raw)) != want {
			t.Errorf("hasValue(%s) != %v", raw, want)
		}
	}
}
