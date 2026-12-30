package tieba

import (
	"context"
	"errors"
	"fmt"
	"net/http"
	"strings"
	"sync"
	"sync/atomic"
	"testing"
	"time"

	"github.com/xjz6626/mixsocial/internal/domain"
)

func TestUser127LocationsSurviveUserListMerge(t *testing.T) {
	user := func(id uint64, location string) []byte {
		data := appendUint(nil, 2, id)
		data = appendString(data, 4, "user")
		return appendString(data, 127, location)
	}
	thread := appendBytes(appendUint(nil, 1, 10), 18, user(1, " 北京 "))
	thread = appendString(thread, 3, "thread")
	data := appendBytes(nil, 7, thread)
	data = appendBytes(data, 17, user(1, ""))
	page, err := decodeThreadsResponse(appendBytes(nil, 2, data), "forum", 1)
	if err != nil || len(page.Items) != 1 || page.Items[0].Author.Location != "北京" {
		t.Fatalf("thread: %+v, %v", page, err)
	}
	reply := appendBytes(appendUint(nil, 1, 30), 7, user(3, " 广西 "))
	reply = appendBytes(reply, 2, appendString(nil, 2, "reply"))
	post := appendBytes(appendUint(nil, 3, 2), 23, user(2, "上海"))
	post = appendBytes(post, 15, appendBytes(nil, 2, reply))
	data = appendBytes(nil, 8, thread)
	data = appendBytes(data, 6, post)
	for _, entry := range [][]byte{user(1, ""), user(2, ""), user(3, "")} {
		data = appendBytes(data, 13, entry)
	}
	detail, err := decodePostsResponse(appendBytes(nil, 2, data), domain.Ref{ID: "10"}, 1)
	if err != nil || detail.Author.Location != "北京" || len(detail.Comments) != 1 ||
		detail.Comments[0].Author.Location != "上海" || len(detail.Comments[0].Replies) != 1 ||
		detail.Comments[0].Replies[0].Author.Location != "广西" {
		t.Fatalf("detail: %+v, %v", detail, err)
	}
	author, err := decodeAuthor(user(4, " 江苏 "))
	if err != nil || author.Location != "江苏" {
		t.Fatalf("author: %+v, %v", author, err)
	}
}

func TestForumDirectoryDedupExpiryAndSessionChange(t *testing.T) {
	var calls atomic.Int32
	started, release := make(chan struct{}), make(chan struct{})
	p := New(Config{Client: &http.Client{Transport: roundTripFunc(func(r *http.Request) (*http.Response, error) {
		if r.URL.Path == "/c/s/login" {
			return jsonHTTPResponse(r, `{"error_code":"0","user":{"id":"2"},"anti":{"tbs":"token"}}`), nil
		}
		n := calls.Add(1)
		if n == 1 {
			close(started)
			<-release
		}
		return jsonHTTPResponse(r, fmt.Sprintf(`{"like_forum":[{"forum_name":"forum%d"}]}`, n)), nil
	})}})
	p.session = sessionData{BDUSS: "original", UserID: "1"}
	ctx := context.Background()
	check := func(want string) {
		forums, err := p.FollowingForums(ctx)
		if err != nil || len(forums) != 1 || forums[0] != want {
			t.Errorf("forums=%v, want %s, err=%v", forums, want, err)
			return
		}
		forums[0] = "modified"
	}
	var wg sync.WaitGroup
	for range 16 {
		wg.Add(1)
		go func() { defer wg.Done(); check("forum1") }()
	}
	<-started
	cancelled, cancel := context.WithCancel(ctx)
	cancel()
	if _, err := p.FollowingForums(cancelled); !errors.Is(err, context.Canceled) {
		t.Errorf("err=%v", err)
	}
	close(release)
	wg.Wait()
	check("forum1")
	if calls.Load() != 1 {
		t.Fatalf("requests=%d", calls.Load())
	}
	p.directory.expires = time.Now().Add(-time.Second)
	check("forum2")
	if _, err := p.LoginWithCredential(ctx, strings.Repeat("a", 192)); err != nil {
		t.Fatal(err)
	}
	check("forum3")
	if err := p.ClearSession(); err != nil {
		t.Fatal(err)
	}
	if _, err := p.FollowingForums(ctx); err == nil || p.directory != nil || calls.Load() != 3 {
		t.Fatalf("logged out: err=%v calls=%d", err, calls.Load())
	}
}

func TestForumDirectoryInvalidatedDuringRead(t *testing.T) {
	started, release := make(chan struct{}), make(chan struct{})
	p := New(Config{Client: &http.Client{Transport: roundTripFunc(func(r *http.Request) (*http.Response, error) {
		if r.Header.Get("Cookie") == "BDUSS=old" {
			close(started)
			<-release
			return jsonHTTPResponse(r, `{"like_forum":[{"forum_name":"old"}]}`), nil
		}
		return jsonHTTPResponse(r, `{"like_forum":[{"forum_name":"new"}]}`), nil
	})}})
	p.session = sessionData{BDUSS: "old"}
	done := make(chan error, 1)
	go func() { _, err := p.FollowingForums(t.Context()); done <- err }()
	<-started
	if err := p.setSession(sessionData{BDUSS: "new"}); err != nil {
		t.Fatal(err)
	}
	forums, err := p.FollowingForums(t.Context())
	close(release)
	if err != nil || len(forums) != 1 || forums[0] != "new" {
		t.Fatalf("forums=%v err=%v", forums, err)
	}
	if err := <-done; !errors.Is(err, context.Canceled) {
		t.Fatalf("stale fetch err=%v", err)
	}
}

func TestForumBatchReturnsBeforeParentDeadline(t *testing.T) {
	var calls atomic.Int32
	p := New(Config{Client: &http.Client{Transport: roundTripFunc(func(r *http.Request) (*http.Response, error) {
		if calls.Add(1) == 1 {
			<-r.Context().Done()
			return nil, r.Context().Err()
		}
		return protoHTTPResponse(r, testThreadResponse()), nil
	})}})
	ctx, cancel := context.WithTimeout(t.Context(), 500*time.Millisecond)
	defer cancel()
	page, err := p.feedForums(ctx, []string{"a", "b"}, "1", 6)
	if err != nil || ctx.Err() != nil || len(page.Items) != 1 || len(page.Notices) != 1 {
		t.Fatalf("batch=%+v err=%v ctx=%v", page, err, ctx.Err())
	}
}

func TestDirectoryFirstCallerCancellationDoesNotCancelOtherWaiters(t *testing.T) {
	started, release := make(chan struct{}), make(chan struct{})
	var calls atomic.Int32
	p := New(Config{Client: &http.Client{Transport: roundTripFunc(func(r *http.Request) (*http.Response, error) {
		if calls.Add(1) == 1 {
			close(started)
		}
		select {
		case <-r.Context().Done():
			return nil, r.Context().Err()
		case <-release:
			return jsonHTTPResponse(r, `{"like_forum":[{"forum_name":"go"}]}`), nil
		}
	})}})
	p.session = sessionData{BDUSS: "session"}
	ctx, cancel := context.WithTimeout(t.Context(), 2*time.Second)
	defer cancel()
	first, stop := context.WithCancel(ctx)
	defer stop()
	done := make(chan error, 1)
	go func() {
		_, err := p.FollowingForums(first)
		done <- err
		close(release)
	}()
	<-started
	timer := time.AfterFunc(20*time.Millisecond, stop)
	defer timer.Stop()
	following, err := p.ForumFollowing(ctx, "go")
	if firstErr := <-done; !errors.Is(firstErr, context.Canceled) {
		t.Fatalf("first caller: %v", firstErr)
	}
	if err != nil || !following || calls.Load() != 1 {
		t.Fatalf("following=%v err=%v requests=%d", following, err, calls.Load())
	}
}

func TestDirectoryCancelledOnCloseOrLastWaiterExit(t *testing.T) {
	for _, op := range []string{"close", "cancel"} {
		t.Run(op, func(t *testing.T) {
			started := make(chan context.Context, 1)
			p := New(Config{Client: &http.Client{Transport: roundTripFunc(func(r *http.Request) (*http.Response, error) {
				started <- r.Context()
				<-r.Context().Done()
				return nil, r.Context().Err()
			})}})
			p.session = sessionData{BDUSS: "session"}
			ctx, cancel := context.WithCancel(t.Context())
			defer cancel()
			done := make(chan error, 1)
			go func() { _, err := p.FollowingForums(ctx); done <- err }()
			fetch := <-started
			if op == "close" {
				if err := p.Close(); err != nil {
					t.Fatal(err)
				}
			} else {
				cancel()
			}
			select {
			case <-fetch.Done():
			case <-time.After(time.Second):
				t.Fatal("directory request still running")
			}
			if err := <-done; !errors.Is(err, context.Canceled) {
				t.Fatalf("caller: %v", err)
			}
			p.sessionMu.RLock()
			defer p.sessionMu.RUnlock()
			if p.directory != nil {
				t.Fatal("directory still attached")
			}
		})
	}
}
