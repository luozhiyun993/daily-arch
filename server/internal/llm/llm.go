// Package llm 调用 OpenAI 兼容格式的对话接口（默认是 DeepSeek），只做流式输出这一件事。
package llm

import (
	"bufio"
	"bytes"
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"net"
	"net/http"
	"strings"
	"time"
)

// Message 是对话里的一条。Role 是 system、user 或 assistant。
type Message struct {
	Role    string `json:"role"`
	Content string `json:"content"`
}

// Client 持有接口地址、密钥和模型。零值不可用，用 New 创建。
type Client struct {
	baseURL   string
	apiKey    string
	model     string
	maxTokens int
	// thinking 为 enabled 或 disabled 时原样传给上游；为空时不带这个字段（给不认识它的服务用）。
	thinking string
	// usage 为 true 时请求里带 stream_options.include_usage，让上游在回答结束时报这次用了多少 token。
	usage bool
	http  *http.Client
	// orig 不为空时，这个客户端是 WithoutThinking 从 orig 复制出来的：上游不接受「不思考」时按 orig 再试一次。
	orig *Client
}

// New 创建客户端。baseURL 形如 https://api.deepseek.com，后面会接 /chat/completions。
// usage 表示要不要让上游报 token 用量（个别兼容服务不认识这个参数，可以关掉）。
func New(baseURL, apiKey, model string, maxTokens int, thinking string, usage bool) *Client {
	return &Client{
		baseURL: strings.TrimRight(baseURL, "/"), apiKey: apiKey, model: model,
		maxTokens: maxTokens, thinking: thinking, usage: usage,
		// 不设总超时：回答是边生成边传的，总时长由调用方的 context 控制。
		http: &http.Client{Transport: &http.Transport{
			Proxy:                 http.ProxyFromEnvironment,
			DialContext:           (&net.Dialer{Timeout: 10 * time.Second}).DialContext,
			TLSHandshakeTimeout:   10 * time.Second,
			ResponseHeaderTimeout: 60 * time.Second,
			IdleConnTimeout:       90 * time.Second,
			MaxIdleConnsPerHost:   8,
		}},
	}
}

// Model 返回配置的模型名。
func (c *Client) Model() string { return c.model }

// Thinks 说的是这个客户端有没有让上游先思考再回答（thinking 为 enabled）。
func (c *Client) Thinks() bool { return c.thinking == "enabled" }

// WithoutThinking 返回一个这次不思考的客户端（和原来的共用连接，不要对它调 Close）。
// 原来就没开思考（disabled 或不传）时返回它自己。
func (c *Client) WithoutThinking() *Client {
	if !c.Thinks() {
		return c
	}
	cp := *c
	cp.thinking = "disabled"
	cp.orig = c
	return &cp
}

// 开着思考时，上游（DeepSeek）把思考的 token 也算进 max_tokens：只给回答上限那么多，
// 思考就会把它用完、正文一个字都没有。所以开思考时在回答上限之外另给思考这么多。
const (
	ThinkingAllowance = 8192
	maxTokensCeiling  = 65536 // 加上之后不超过这个数（DeepSeek 思考模式的上限）
)

// requestMaxTokens 是实际发给上游的 max_tokens。
func (c *Client) requestMaxTokens() int {
	if c.maxTokens <= 0 || !c.Thinks() {
		return c.maxTokens
	}
	return max(c.maxTokens, min(c.maxTokens+ThinkingAllowance, maxTokensCeiling))
}

// Close 关掉闲着的连接。正在进行的回答不受影响；换配置之后旧的客户端调一下，不用等连接自己超时。
func (c *Client) Close() { c.http.CloseIdleConnections() }

// UpstreamError 表示上游在开始输出之前就拒绝了请求。
type UpstreamError struct {
	Status int
	Body   string // 响应体的开头，只进日志
}

func (e *UpstreamError) Error() string {
	return fmt.Sprintf("upstream returned %d: %s", e.Status, e.Body)
}

type thinkingParam struct {
	Type string `json:"type"`
}

type streamOptions struct {
	IncludeUsage bool `json:"include_usage"`
}

type chatRequest struct {
	Model         string         `json:"model"`
	Messages      []Message      `json:"messages"`
	Stream        bool           `json:"stream"`
	StreamOptions *streamOptions `json:"stream_options,omitempty"`
	MaxTokens     int            `json:"max_tokens,omitempty"`
	Temperature   float64        `json:"temperature"`
	Thinking      *thinkingParam `json:"thinking,omitempty"`
}

// Usage 是上游报的一次回答的 token 用量。
type Usage struct {
	PromptTokens     int `json:"prompt_tokens"`
	CompletionTokens int `json:"completion_tokens"`
}

// Stream 是一次进行中的回答。用完必须 Close。
type Stream struct {
	body   io.ReadCloser
	rd     *bufio.Reader
	done   bool
	usage  Usage
	finish string
}

// Usage 返回到目前为止上游报的用量。上游在回答结束时才报，所以要等 Next 返回 io.EOF 之后再问；
// 上游没报、或者回答中途断了，就是零。
func (s *Stream) Usage() Usage { return s.usage }

// FinishReason 是上游说的这次回答为什么结束：stop 是说完了，length 是到了 max_tokens 被截断。
// 上游没说就是空。和 Usage 一样，要等 Next 返回 io.EOF 之后再问。
func (s *Stream) FinishReason() string { return s.finish }

// Open 发起一次流式对话。上游返回非 200 时得到 *UpstreamError。
//
// 两种情况下上游回 400 会退一步再试一次（多半是我们替运营者加的东西上游不认）：
// 加了思考的额度（换成别的兼容服务时可能超过那个模型的输出上限），就按回答上限再发；
// 是 WithoutThinking 关掉的思考（有的模型只能思考），就按原来的设置再发。
func (c *Client) Open(ctx context.Context, messages []Message) (*Stream, error) {
	s, err := c.send(ctx, messages, c.thinking, c.requestMaxTokens())
	var up *UpstreamError
	if err == nil || !errors.As(err, &up) || up.Status != http.StatusBadRequest {
		return s, err
	}
	switch {
	case c.orig != nil:
		return c.orig.Open(ctx, messages)
	case c.requestMaxTokens() != c.maxTokens:
		return c.send(ctx, messages, c.thinking, c.maxTokens)
	}
	return s, err
}

func (c *Client) send(ctx context.Context, messages []Message, thinking string, maxTokens int) (*Stream, error) {
	in := chatRequest{Model: c.model, Messages: messages, Stream: true, MaxTokens: maxTokens, Temperature: 0.3}
	if thinking != "" {
		in.Thinking = &thinkingParam{Type: thinking}
	}
	if c.usage {
		in.StreamOptions = &streamOptions{IncludeUsage: true}
	}
	raw, err := json.Marshal(in)
	if err != nil {
		return nil, err
	}
	req, err := http.NewRequestWithContext(ctx, http.MethodPost, c.baseURL+"/chat/completions", bytes.NewReader(raw))
	if err != nil {
		return nil, err
	}
	req.Header.Set("Content-Type", "application/json")
	req.Header.Set("Accept", "text/event-stream")
	req.Header.Set("Authorization", "Bearer "+c.apiKey)
	resp, err := c.http.Do(req)
	if err != nil {
		return nil, err
	}
	if resp.StatusCode != http.StatusOK {
		head, _ := io.ReadAll(io.LimitReader(resp.Body, 2<<10))
		resp.Body.Close()
		return nil, &UpstreamError{Status: resp.StatusCode, Body: strings.TrimSpace(string(head))}
	}
	return &Stream{body: resp.Body, rd: bufio.NewReaderSize(resp.Body, 16<<10)}, nil
}

type chatChunk struct {
	Choices []struct {
		Delta struct {
			Content          string `json:"content"`
			ReasoningContent string `json:"reasoning_content"` // DeepSeek
			// 有的兼容服务用这个名字。不限定类型：它要是对象或数组，按字符串解会让整段（连同正文）都解不出来
			Reasoning json.RawMessage `json:"reasoning"`
		} `json:"delta"`
		FinishReason string `json:"finish_reason"`
	} `json:"choices"`
	// 用量在最后一个事件里（那个事件的 choices 是空的）；别的事件里是 null
	Usage *Usage `json:"usage"`
	Error *struct {
		Message string `json:"message"`
	} `json:"error"`
}

// Next 返回下一段文字。回答结束时返回 io.EOF。
// 思考过程（reasoning_content）不返回它的内容，只返回一个空字符串，让调用方知道上游还在干活
// （思考可能要好一会儿，这期间没有正文）；不带文字的事件跳过。
func (s *Stream) Next() (string, error) {
	if s.done {
		return "", io.EOF
	}
	for {
		line, err := s.rd.ReadString('\n')
		if err != nil {
			if errors.Is(err, io.EOF) {
				// 没等到结束标记连接就断了
				return "", io.ErrUnexpectedEOF
			}
			return "", err
		}
		// 只认 data 行；注释行（保活用）和别的字段都跳过
		payload, ok := strings.CutPrefix(strings.TrimRight(line, "\r\n"), "data:")
		if !ok {
			continue
		}
		payload = strings.TrimSpace(payload)
		if payload == "[DONE]" {
			s.done = true
			return "", io.EOF
		}
		var chunk chatChunk
		if err := json.Unmarshal([]byte(payload), &chunk); err != nil {
			continue
		}
		if chunk.Error != nil {
			return "", fmt.Errorf("upstream error in stream: %s", chunk.Error.Message)
		}
		if u := chunk.Usage; u != nil && (u.PromptTokens > 0 || u.CompletionTokens > 0) {
			s.usage = *u
		}
		if len(chunk.Choices) == 0 {
			continue
		}
		choice := chunk.Choices[0]
		if choice.FinishReason != "" {
			s.finish = choice.FinishReason
		}
		if choice.Delta.Content != "" {
			return choice.Delta.Content, nil
		}
		if choice.Delta.ReasoningContent != "" || hasValue(choice.Delta.Reasoning) {
			return "", nil
		}
	}
}

// Close 结束这次回答并释放连接。
func (s *Stream) Close() error { return s.body.Close() }

// hasValue 说的是一个不限类型的字段里有没有东西：没有、null、空字符串、空对象、空数组都算没有。
func hasValue(raw json.RawMessage) bool {
	switch strings.TrimSpace(string(raw)) {
	case "", "null", `""`, "{}", "[]":
		return false
	}
	return true
}
