package ratelimit

import (
	"testing"
	"time"
)

func TestAllow(t *testing.T) {
	now := time.Unix(1_000_000, 0)
	l := New(2, time.Minute)
	l.SetClock(func() time.Time { return now })

	for i := 0; i < 2; i++ {
		if ok, _ := l.Allow("a"); !ok {
			t.Fatalf("request %d should pass", i+1)
		}
	}
	ok, retry := l.Allow("a")
	if ok {
		t.Fatal("third request should be limited")
	}
	if retry != time.Minute {
		t.Errorf("retry = %v, want 1m", retry)
	}
	if ok, _ := l.Allow("b"); !ok {
		t.Error("another key must not be affected")
	}

	now = now.Add(20 * time.Second)
	if _, retry := l.Allow("a"); retry != 40*time.Second {
		t.Errorf("retry = %v, want 40s", retry)
	}

	now = now.Add(40 * time.Second)
	if ok, _ := l.Allow("a"); !ok {
		t.Error("a new window should start after the old one ends")
	}
}

func TestAddAndBlocked(t *testing.T) {
	now := time.Unix(1_000_000, 0)
	l := New(2, 10*time.Minute)
	l.SetClock(func() time.Time { return now })

	if blocked, _ := l.Blocked("ip"); blocked {
		t.Fatal("nothing recorded yet")
	}
	l.Add("ip")
	if blocked, _ := l.Blocked("ip"); blocked {
		t.Fatal("one failure is under the limit")
	}
	l.Add("ip")
	if blocked, _ := l.Blocked("ip"); !blocked {
		t.Fatal("two failures should block")
	}
	now = now.Add(10 * time.Minute)
	if blocked, _ := l.Blocked("ip"); blocked {
		t.Error("block should lift when the window ends")
	}
}

func TestUnlimited(t *testing.T) {
	l := New(0, time.Minute)
	for i := 0; i < 100; i++ {
		if ok, _ := l.Allow("a"); !ok {
			t.Fatal("limit 0 means unlimited")
		}
	}
	l.Add("a")
	if blocked, _ := l.Blocked("a"); blocked {
		t.Fatal("limit 0 never blocks")
	}
}

func TestSweepRemovesExpired(t *testing.T) {
	now := time.Unix(1_000_000, 0)
	l := New(5, time.Minute)
	l.SetClock(func() time.Time { return now })
	for _, k := range []string{"a", "b", "c"} {
		l.Allow(k)
	}
	now = now.Add(3 * time.Minute)
	l.Allow("d")
	if len(l.m) != 1 {
		t.Errorf("expired keys should be swept, %d left", len(l.m))
	}
}
