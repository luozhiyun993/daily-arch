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
