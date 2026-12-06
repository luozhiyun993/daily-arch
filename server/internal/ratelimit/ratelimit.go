// Package ratelimit 是进程内的固定窗口计数器。
//
// 服务端是单进程部署，所以不需要外部存储；重启后计数清零是可以接受的。
package ratelimit

import (
	"sync"
	"time"
)

type entry struct {
	start time.Time
	n     int
}

// Limiter 限制每个 key 在一个时间窗口内的次数。limit <= 0 表示不限。
type Limiter struct {
	mu        sync.Mutex
	limit     int
	window    time.Duration
	now       func() time.Time
	m         map[string]*entry
	lastSweep time.Time
}

// New 创建一个限流器。
func New(limit int, window time.Duration) *Limiter {
	return &Limiter{limit: limit, window: window, now: time.Now, m: map[string]*entry{}}
}

// SetClock 替换时钟，测试用。
func (l *Limiter) SetClock(now func() time.Time) { l.now = now }

// current 返回 key 当前窗口的计数，窗口过期则重开。调用方需持锁。
func (l *Limiter) current(key string) *entry {
	now := l.now()
	if now.Sub(l.lastSweep) > l.window {
		for k, e := range l.m {
			if now.Sub(e.start) >= l.window {
				delete(l.m, k)
			}
		}
		l.lastSweep = now
	}
	e := l.m[key]
	if e == nil || now.Sub(e.start) >= l.window {
		e = &entry{start: now}
		l.m[key] = e
	}
	return e
}

// Allow 记一次请求。超出时返回 false 和还要等多久。
func (l *Limiter) Allow(key string) (bool, time.Duration) {
	if l.limit <= 0 {
		return true, 0
	}
	l.mu.Lock()
	defer l.mu.Unlock()
	e := l.current(key)
	if e.n >= l.limit {
		return false, l.window - l.now().Sub(e.start)
	}
	e.n++
	return true, 0
}

// Add 无条件记一次，用于「只统计失败」的场景。
func (l *Limiter) Add(key string) {
	if l.limit <= 0 {
		return
	}
	l.mu.Lock()
	defer l.mu.Unlock()
	l.current(key).n++
}

// Blocked 只查询不计数：已达上限时返回 true 和还要等多久。
func (l *Limiter) Blocked(key string) (bool, time.Duration) {
	if l.limit <= 0 {
		return false, 0
	}
	l.mu.Lock()
	defer l.mu.Unlock()
	e := l.current(key)
	if e.n >= l.limit {
		return true, l.window - l.now().Sub(e.start)
	}
	return false, 0
}
