//go:build linux && cgo

package vps

import (
	"net"
	"sync"
	"time"
)

type bucket struct {
	tokens float64
	last   time.Time
}
type limiter struct {
	mu      sync.Mutex
	buckets map[string]bucket
	checked time.Time
}

// Fixed bounded budgets defend the local control plane independently of data
// quotas. Socket IP is used directly; untrusted forwarding headers are ignored.
func (l *limiter) allow(key string, now time.Time, burst int, perSecond float64) bool {
	l.mu.Lock()
	defer l.mu.Unlock()
	if l.buckets == nil {
		l.buckets = map[string]bucket{}
	}
	if now.Sub(l.checked) >= time.Minute {
		for k, b := range l.buckets {
			if now.Sub(b.last) > 10*time.Minute {
				delete(l.buckets, k)
			}
		}
		l.checked = now
	}
	b, ok := l.buckets[key]
	if !ok {
		if len(l.buckets) >= 16384 {
			return false
		}
		b = bucket{tokens: float64(burst), last: now}
	}
	if elapsed := now.Sub(b.last).Seconds(); elapsed > 0 {
		b.tokens += elapsed * perSecond
		if b.tokens > float64(burst) {
			b.tokens = float64(burst)
		}
	}
	b.last = now
	if b.tokens < 1 {
		l.buckets[key] = b
		return false
	}
	b.tokens--
	l.buckets[key] = b
	return true
}
func remoteIP(addr string) string {
	h, _, e := net.SplitHostPort(addr)
	if e != nil {
		return "unknown"
	}
	return h
}
