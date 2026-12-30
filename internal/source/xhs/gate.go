package xhs

import (
	"context"
	"sync"

	"github.com/xjz6626/mixsocial/internal/source"
)

// Interactive requests serialize with each other. Cancel an active speculative
// request without waiting for its transport to finish unwinding. Queued reads
// resume only when all interactive callers have left.
type requestGate struct {
	mu          sync.Mutex
	foreground  chan struct{}
	background  chan struct{}
	interactive int
	idle        chan struct{}
	cancelRead  context.CancelFunc
}

func newRequestGate() requestGate {
	return requestGate{foreground: make(chan struct{}, 1), background: make(chan struct{}, 1)}
}

func (g *requestGate) enter(ctx context.Context) (context.Context, func(), error) {
	if source.IsPrefetch(ctx) {
		return g.enterRead(ctx)
	}
	g.mu.Lock()
	if g.interactive == 0 {
		g.idle = make(chan struct{})
	}
	g.interactive++
	if g.cancelRead != nil {
		g.cancelRead()
	}
	g.mu.Unlock()
	select {
	case g.foreground <- struct{}{}:
		return ctx, func() { <-g.foreground; g.leave() }, nil
	case <-ctx.Done():
		g.leave()
		return nil, nil, ctx.Err()
	}
}

func (g *requestGate) leave() {
	g.mu.Lock()
	defer g.mu.Unlock()
	g.interactive--
	if g.interactive == 0 {
		close(g.idle)
	}
}

func (g *requestGate) enterRead(ctx context.Context) (context.Context, func(), error) {
	select {
	case g.background <- struct{}{}:
	case <-ctx.Done():
		return nil, nil, ctx.Err()
	}
	g.mu.Lock()
	for g.interactive > 0 {
		idle := g.idle
		g.mu.Unlock()
		select {
		case <-idle:
		case <-ctx.Done():
			<-g.background
			return nil, nil, ctx.Err()
		}
		g.mu.Lock()
	}
	read, cancel := context.WithCancel(ctx)
	g.cancelRead = cancel
	g.mu.Unlock()
	return read, func() {
		cancel()
		g.mu.Lock()
		g.cancelRead = nil
		g.mu.Unlock()
		<-g.background
	}, nil
}
