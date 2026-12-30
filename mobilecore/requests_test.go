package mobilecore

import (
	"context"
	"errors"
	"fmt"
	"net/http"
	"net/http/httptest"
	"strings"
	"sync"
	"testing"
	"time"

	"github.com/xjz6626/mixsocial/internal/source/tieba"
	"github.com/xjz6626/mixsocial/internal/source/zhihu"
)

func TestFailedReplacementRevokesAuthenticatedSession(t *testing.T) {
	server := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		if r.Method == http.MethodPost {
			if r.FormValue("bdusstoken") == strings.Repeat("a", 64) {
				fmt.Fprint(w, `{"user":{"id":"42","name":"old"},"anti":{"tbs":"token"}}`)
			} else {
				fmt.Fprint(w, `{"error_code":"1","error_msg":"invalid"}`)
			}
			return
		}
		if c, err := r.Cookie("z_c0"); err == nil && c.Value == "old" {
			fmt.Fprint(w, `{"id":"42","name":"old"}`)
		} else {
			fmt.Fprint(w, `{}`)
		}
	}))
	defer server.Close()
	tb, err := NewTieba("")
	if err != nil {
		t.Fatal(err)
	}
	defer tb.Close()
	tb.requests.newProvider = func() *tieba.Provider { return tieba.New(tieba.Config{LoginURL: server.URL}) }
	zh, err := NewZhihu("")
	if err != nil {
		t.Fatal(err)
	}
	defer zh.Close()
	zh.requests.newProvider = func() *zhihu.Provider { return zhihu.New(zhihu.Config{Endpoints: zhihu.Endpoints{APIV4: server.URL}}) }
	const ref = `{"source":"zhihu","id":"42"}`
	for _, bad := range []string{"invalid", strings.Repeat("b", 64)} {
		if status, err := tb.LoginWithCredential(strings.Repeat("a", 64)); err != nil || !strings.Contains(status, "42") {
			t.Fatalf("initial Tieba login: %s %v", status, err)
		}
		previous, err := tb.requests.acquire("in-flight", write)
		if err != nil {
			t.Fatal(err)
		}
		if _, err := tb.LoginWithCredentialRequest("replacement", bad); err == nil {
			t.Fatal("invalid Tieba replacement succeeded")
		}
		if previous.ctx.Err() != context.Canceled {
			t.Fatal("old request still active")
		}
		previous.finish()
		status, err := tb.requests.current.provider.LoginStatus(context.Background())
		if err != nil || status.LoggedIn || status.UserID != "" {
			t.Fatalf("retained Tieba identity: %+v %v", status, err)
		}
		if err := tb.FollowWithRequest("f", `{"source":"tieba","id":"42"}`, true); !errors.Is(err, errUnverified) {
			t.Fatal(err)
		}
		if err := tb.FollowForumWithRequest("ff", "golang", true); !errors.Is(err, errUnverified) {
			t.Fatal(err)
		}
	}
	const prefix = "_xsrf=a; d_c0=b; z_c0="
	for _, bad := range []string{"invalid", prefix + "bad"} {
		if status, err := zh.LoginWithCredentialRequest("old", prefix+"old"); err != nil || !strings.Contains(status, "42") {
			t.Fatalf("initial Zhihu login: %s %v", status, err)
		}
		if _, err := zh.LoginWithCredentialRequest("replacement", bad); err == nil {
			t.Fatal("invalid Zhihu replacement succeeded")
		}
		status, err := zh.requests.current.provider.LoginStatus(context.Background())
		if err != nil || status.LoggedIn || status.UserID != "" {
			t.Fatalf("retained Zhihu identity: %+v %v", status, err)
		}
		for _, err := range []error{zh.LikeWithRequest("l", ref, true), zh.FollowWithRequest("f", ref, true), zh.CommentWithRequest("c", ref, "body"), zh.ReplyWithRequest("r", ref, ref, "body")} {
			if !errors.Is(err, errUnverified) {
				t.Fatalf("write not blocked: %v", err)
			}
		}
	}
}

func TestRequestDeadlineAndQueuedCancellation(t *testing.T) {
	tb, err := NewTieba("")
	if err != nil {
		t.Fatal(err)
	}
	defer tb.Close()
	deadline := time.Now().Add(time.Second).UnixMilli()
	if err := tb.PrepareRequest("read", deadline); err != nil {
		t.Fatal(err)
	}
	op, err := tb.requests.acquire("read", read)
	if err != nil {
		t.Fatal(err)
	}
	defer op.finish()
	if d, ok := op.ctx.Deadline(); !ok || d.UnixMilli() != deadline {
		t.Fatal(d)
	}
	if err := tb.PrepareRequest("queued", deadline); err != nil {
		t.Fatal(err)
	}
	tb.Cancel("queued")
	if _, err := tb.BrowseWithRequest("queued", "recommend", ""); !errors.Is(err, context.Canceled) {
		t.Fatal(err)
	}
	if err := tb.PrepareRequest("expired", time.Now().Add(-time.Second).UnixMilli()); err != nil {
		t.Fatal(err)
	}
	if _, err := tb.BrowseWithRequest("expired", "recommend", ""); !errors.Is(err, context.DeadlineExceeded) {
		t.Fatal(err)
	}
}

func TestCloseDuringConcurrentRequests(t *testing.T) {
	for range 25 {
		tb, err := NewTieba("")
		if err != nil {
			t.Fatal(err)
		}
		zh, err := NewZhihu("")
		if err != nil {
			t.Fatal(err)
		}
		first, err := tb.requests.acquire("", read)
		if err != nil {
			t.Fatal(err)
		}
		second, err := zh.requests.acquire("active", read)
		if err != nil {
			t.Fatal(err)
		}
		start := make(chan struct{})
		var wg sync.WaitGroup
		for i := range 24 {
			wg.Add(1)
			go func() {
				defer wg.Done()
				<-start
				for range 10 {
					switch i % 6 {
					case 0:
						tb.Close()
						zh.Close()
					case 1:
						tb.ClearCredential()
						zh.ClearCredential()
					case 2:
						tb.Cancel("read")
						zh.Cancel("read")
					case 3:
						_, _ = tb.LoginWithCredential("bad")
						_, _ = zh.LoginWithCredentialRequest("replace", "bad")
					default:
						_, _ = tb.BrowseWithRequest("read", "invalid", "")
						_, _ = zh.LoginStatusWithRequest("read")
					}
				}
			}()
		}
		close(start)
		wg.Wait()
		if first.ctx.Err() != context.Canceled || second.ctx.Err() != context.Canceled {
			t.Fatal("active operations survived shutdown")
		}
		first.finish()
		second.finish()
		tb.ClearCredential()
		zh.ClearCredential()
		if _, err := tb.Browse("recommend", ""); !errors.Is(err, errClosed) {
			t.Fatal(err)
		}
		if _, err := zh.LoginStatusWithRequest("read"); !errors.Is(err, errClosed) {
			t.Fatal(err)
		}
		if _, err := zh.LoginWithCredentialRequest("replace", "bad"); !errors.Is(err, errClosed) {
			t.Fatal(err)
		}
		if err := tb.PrepareRequest("queued", 1); !errors.Is(err, errClosed) {
			t.Fatal(err)
		}
	}
}

func TestCloseCancelsValidatingLoginAndBlocksWrites(t *testing.T) {
	started := make(chan struct{})
	stopped := make(chan struct{})
	server := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		close(started)
		<-r.Context().Done()
		close(stopped)
	}))
	defer server.Close()
	core, err := NewZhihu(`{"timeout":"5s"}`)
	if err != nil {
		t.Fatal(err)
	}
	defer core.Close()
	core.requests.newProvider = func() *zhihu.Provider {
		return zhihu.New(zhihu.Config{Endpoints: zhihu.Endpoints{APIV4: server.URL}})
	}
	done := make(chan error, 1)
	go func() {
		_, err := core.LoginWithCredentialRequest("new", "_xsrf=a; d_c0=b; z_c0=c")
		done <- err
	}()
	select {
	case <-started:
	case <-time.After(time.Second):
		t.Fatal("login did not start")
	}
	if err := core.LikeWithRequest("like", `{"id":"42"}`, true); !errors.Is(err, errUnverified) {
		t.Fatal(err)
	}
	core.Close()
	select {
	case err := <-done:
		if !errors.Is(err, context.Canceled) {
			t.Fatal(err)
		}
	case <-time.After(time.Second):
		t.Fatal("login not cancelled by Close")
	}
	select {
	case <-stopped:
	case <-time.After(time.Second):
		t.Fatal("HTTP request outlived Close")
	}
}

func TestQueuedLoginCannotReviveOrEvictAReplacement(t *testing.T) {
	core, err := NewZhihu("")
	if err != nil {
		t.Fatal(err)
	}
	defer core.Close()
	deadline := time.Now().Add(time.Second).UnixMilli()
	if err := core.PrepareRequest("stale", deadline); err != nil {
		t.Fatal(err)
	}
	core.ClearCredential()
	replacement := core.requests.current
	if _, err := core.LoginWithCredentialRequest("stale", "bad"); !errors.Is(err, context.Canceled) {
		t.Fatal(err)
	}
	if core.requests.current != replacement {
		t.Fatal("stale login evicted new session")
	}
}

func TestCancelledQueuedLoginPreservesActiveSession(t *testing.T) {
	server := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		fmt.Fprint(w, `{"id":"42","name":"alice"}`)
	}))
	defer server.Close()
	core, err := NewZhihu("")
	if err != nil {
		t.Fatal(err)
	}
	defer core.Close()
	core.requests.newProvider = func() *zhihu.Provider {
		return zhihu.New(zhihu.Config{Endpoints: zhihu.Endpoints{APIV4: server.URL}})
	}
	if _, err := core.LoginWithCredentialRequest("initial", "_xsrf=a; d_c0=b; z_c0=c"); err != nil {
		t.Fatal(err)
	}
	active, err := core.requests.acquire("active", write)
	if err != nil {
		t.Fatal(err)
	}
	defer active.finish()
	if err := core.PrepareRequest("cancelled", time.Now().Add(time.Second).UnixMilli()); err != nil {
		t.Fatal(err)
	}
	core.Cancel("cancelled")
	if _, err := core.LoginWithCredentialRequest("cancelled", "bad"); !errors.Is(err, context.Canceled) {
		t.Fatal(err)
	}
	if active.ctx.Err() != nil || core.requests.current != active.session || !active.verified {
		t.Fatal("cancelled login interrupted a verified session")
	}
}

func TestTiebaLoginStatusPreservesActiveRequests(t *testing.T) {
	server := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		fmt.Fprint(w, `{"user":{"id":"42","name":"alice"},"anti":{"tbs":"token"}}`)
	}))
	defer server.Close()
	core, err := NewTieba("")
	if err != nil {
		t.Fatal(err)
	}
	defer core.Close()
	core.requests.newProvider = func() *tieba.Provider { return tieba.New(tieba.Config{LoginURL: server.URL}) }
	if _, err := core.LoginWithCredential(strings.Repeat("a", 64)); err != nil {
		t.Fatal(err)
	}
	for _, mode := range []access{read, write} {
		op, err := core.requests.acquire("active", mode)
		if err != nil {
			t.Fatal(err)
		}
		status, err := core.LoginStatusWithRequest("check")
		if err != nil || !strings.Contains(status, "alice") {
			t.Fatalf("status %s, %v", status, err)
		}
		if op.ctx.Err() != nil || op.session != core.requests.current {
			t.Fatal("login check cancelled active operation or changed providers")
		}
		op.finish()
	}
	core.Close()
	if _, err := core.LoginStatusWithRequest("closed"); !errors.Is(err, errClosed) {
		t.Fatal(err)
	}
}
