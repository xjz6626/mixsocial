package mobilecore

import (
	"context"
	"errors"
	"sync"
	"time"

	"github.com/xjz6626/mixsocial/internal/source"
)

var (
	errClosed     = errors.New("mobile core closed")
	errUnverified = errors.New("登录状态未验证")
)

type provider interface {
	LoginWithCredential(context.Context, string) (source.LoginStatus, error)
	Close() error
}

type access int

const (
	read access = iota
	write
	login
)

// A retired provider stays alive until the last caller releases its reference.
// Shutdown cancels even anonymous calls without blocking the Android main thread.
type session[P provider] struct {
	provider   P
	users      int
	verified   bool
	validating bool
}

type reservation struct {
	deadline  time.Time
	cancelled bool
}

type requests[P provider] struct {
	mu          sync.Mutex
	current     *session[P]
	newProvider func() P
	timeout     time.Duration
	active      map[*operation[P]]struct{}
	queued      map[string]reservation
}

type operation[P provider] struct {
	*session[P]
	owner  *requests[P]
	id     string
	ctx    context.Context
	cancel context.CancelFunc
}

func newRequests[P provider](timeout time.Duration, factory func() P) *requests[P] {
	return &requests[P]{
		current:     &session[P]{provider: factory()},
		timeout:     timeout,
		newProvider: factory,
		active:      make(map[*operation[P]]struct{}),
		queued:      make(map[string]reservation),
	}
}

// Reserve before executor dispatch so cancellation also reaches queued calls.
func (r *requests[P]) prepare(id string, millis int64) error {
	r.mu.Lock()
	defer r.mu.Unlock()
	if r.current == nil {
		return errClosed
	}
	if id == "" || millis <= 0 {
		return errors.New("invalid request ID or deadline")
	}
	r.queued[id] = reservation{deadline: time.UnixMilli(millis)}
	return nil
}

func (r *requests[P]) discard(id string) {
	r.mu.Lock()
	defer r.mu.Unlock()
	delete(r.queued, id)
}

func (r *requests[P]) cancelLocked(id string) {
	for op := range r.active {
		if op.id == id {
			op.cancel()
		}
	}
}

func (r *requests[P]) cancel(id string) {
	if id == "" {
		return
	}
	r.mu.Lock()
	defer r.mu.Unlock()
	if queued, ok := r.queued[id]; ok {
		queued.cancelled = true
		r.queued[id] = queued
	}
	r.cancelLocked(id)
}

func (r *requests[P]) resetLocked(closeCore bool) {
	old := r.current
	if old == nil {
		return
	}
	for op := range r.active {
		op.cancel()
	}
	if closeCore {
		r.current = nil
		clear(r.queued)
	} else {
		// A queued login from the retired session must not replace a newer user.
		for id := range r.queued {
			r.queued[id] = reservation{}
		}
		r.current = &session[P]{provider: r.newProvider()}
	}
	if old.users == 0 {
		old.provider.Close()
	}
}

func (r *requests[P]) reset(closeCore bool) {
	r.mu.Lock()
	defer r.mu.Unlock()
	r.resetLocked(closeCore)
}

func (r *requests[P]) acquire(id string, mode access) (*operation[P], error) {
	r.mu.Lock()
	defer r.mu.Unlock()
	if r.current == nil {
		return nil, errClosed
	}
	queued, prepared := r.queued[id]
	delete(r.queued, id)
	if prepared && queued.deadline.IsZero() {
		return nil, context.Canceled
	}
	if queued.cancelled {
		return nil, context.Canceled
	}
	if mode == login {
		r.resetLocked(false)
	}
	deadline := time.Now().Add(r.timeout)
	if prepared && queued.deadline.Before(deadline) {
		deadline = queued.deadline
	}
	if r.current.validating || (mode == write && !r.current.verified) {
		return nil, errUnverified
	}
	if id != "" {
		r.cancelLocked(id)
	}
	ctx, cancel := context.WithDeadline(context.Background(), deadline)
	if err := ctx.Err(); err != nil {
		cancel()
		return nil, err
	}
	op := &operation[P]{session: r.current, owner: r, id: id, ctx: ctx, cancel: cancel}
	if mode == login {
		op.validating = true
	}
	op.users++
	r.active[op] = struct{}{}
	return op, nil
}

func (op *operation[P]) finish() {
	r := op.owner
	r.mu.Lock()
	defer r.mu.Unlock()
	op.cancel()
	delete(r.active, op)
	op.users--
	if op.session != r.current && op.users == 0 {
		op.provider.Close()
	}
}

func (r *requests[P]) replace(id, credential string) (string, error) {
	op, err := r.acquire(id, login)
	if err != nil {
		return "", err
	}
	defer op.finish()
	status, err := op.provider.LoginWithCredential(op.ctx, credential)
	r.mu.Lock()
	defer r.mu.Unlock()
	if op.session != r.current {
		return "", context.Canceled
	}
	if err == nil {
		err = op.ctx.Err()
	}
	if err == nil && (!status.LoggedIn || status.UserID == "") {
		err = errUnverified
	}
	if err != nil {
		r.resetLocked(false)
		return "", err
	}
	op.validating = false
	op.verified = true
	return encode(status, nil)
}
