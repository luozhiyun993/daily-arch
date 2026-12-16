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
	body  io.ReadCloser
	rd    *bufio.Reader
	done  bool
	usage Usage
}

// Usage 返回到目前为止上游报的用量。上游在回答结束时才报，所以要等 Next 返回 io.EOF 之后再问；
// 上游没报、或者回答中途断了，就是零。
func (s *Stream) Usage() Usage { return s.usage }

// Open 发起一次流式对话。上游返回非 200 时得到 *UpstreamError。
func (c *Client) Open(ctx context.Context, messages []Message) (*Stream, error) {
	in := chatRequest{Model: c.model, Messages: messages, Stream: true, MaxTokens: c.maxTokens, Temperature: 0.3}
	if c.thinking != "" {
		in.Thinking = &thinkingParam{Type: c.thinking}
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
			Content string `json:"content"`
		} `json:"delta"`
	} `json:"choices"`
	// 用量在最后一个事件里（那个事件的 choices 是空的）；别的事件里是 null
	Usage *Usage `json:"usage"`
	Error *struct {
		Message string `json:"message"`
	} `json:"error"`
}

// Next 返回下一段文字。回答结束时返回 io.EOF。
// 思考过程（reasoning_content）和不带文字的事件都跳过。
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
		if len(chunk.Choices) > 0 && chunk.Choices[0].Delta.Content != "" {
			return chunk.Choices[0].Delta.Content, nil
		}
	}
}

// Close 结束这次回答并释放连接。
func (s *Stream) Close() error { return s.body.Close() }
