package tieba

import (
	"context"
	"crypto/md5"
	"encoding/hex"
	"fmt"
	"io"
	"net/http"
	"sort"
	"strings"
	"testing"

	"github.com/xjz6626/mixsocial/internal/domain"
)

func TestAuthorFollowProtocolAndState(t *testing.T) {
	for _, mode := range []string{"success", "rejected", "missing-code", "wrong-target", "unconfirmed", "lost-response"} {
		t.Run(mode, func(t *testing.T) {
			state, writes := false, 0
			client := &http.Client{Transport: roundTripFunc(func(r *http.Request) (*http.Response, error) {
				var body string
				if r.URL.Path == "/c/u/user/profile" {
					reader, _ := r.MultipartReader()
					var encoded []byte
					for {
						part, err := reader.NextPart()
						if err == io.EOF {
							break
						}
						if err != nil {
							t.Fatal(err)
						}
						value, _ := io.ReadAll(part)
						if part.FormName() == "data" {
							encoded = value
						}
					}
					root, _ := parseFields(encoded)
					data, _ := parseFields(firstBytes(root, 1))
					common, _ := parseFields(firstBytes(data, 9))
					targetUID := firstUint(data, 3)
					if targetUID == 0 {
						targetUID = firstUint(data, 1)
					}
					if targetUID != 42 || firstString(common, 10) != "credential" || firstString(common, 11) != "tbs-token" {
						t.Fatal("profile query lost target or login identity")
					}
					uid := uint64(42)
					if mode == "wrong-target" {
						uid = 99
					}
					user := appendUint(nil, 2, uid)
					user = appendString(user, 5, "tb.1.canonical-portrait?t=1700000000")
					if state {
						user = appendUint(user, 35, 1)
					}
					body = string(appendBytes(appendBytes(nil, 1, []byte{}), 2, appendBytes(nil, 1, user)))
				} else {
					writes++
					if err := r.ParseForm(); err != nil {
						t.Fatal(err)
					}
					if r.Form.Get("portrait") != "tb.1.canonical-portrait" || r.Form.Get("BDUSS") != "credential" || r.Form.Get("tbs") != "tbs-token" {
						t.Fatalf("invalid follow target or auth: %s", r.URL.Path)
					}
					verifyRelationshipSignature(t, r)
					switch r.URL.Path {
					case "/c/c/user/follow":
						state = true
					case "/c/c/user/unfollow":
						state = false
					default:
						t.Fatalf("unexpected path %s", r.URL.Path)
					}
					body = `{"error_code":"0"}`
					switch mode {
					case "rejected":
						body = `{"error_code":"5","error_msg":"rejected"}`
					case "missing-code":
						body = `{}`
					case "unconfirmed":
						state = false
					case "lost-response":
						return nil, fmt.Errorf("connection reset")
					}
				}
				return &http.Response{StatusCode: 200, Header: make(http.Header), Body: io.NopCloser(strings.NewReader(body))}, nil
			})}
			p := New(Config{Client: client})
			p.session = sessionData{BDUSS: "credential", TBS: "tbs-token", UserID: "1"}
			ref := domain.ProfileRef{Source: domain.SourceTieba, ID: "42", Token: "wrong-cached-portrait"}
			err := p.Follow(context.Background(), ref, true)
			if mode == "success" {
				if err != nil {
					t.Fatal(err)
				}
				if err := p.Follow(context.Background(), ref, true); err != nil {
					t.Fatal(err)
				}
				if writes != 1 {
					t.Fatal("already-followed state caused a repeated write")
				}
				if err := p.Follow(context.Background(), ref, false); err != nil {
					t.Fatal(err)
				}
				actual, err := p.Following(context.Background(), ref)
				if err != nil || actual || writes != 2 {
					t.Fatalf("unfollow state=%v writes=%d err=%v", actual, writes, err)
				}
			} else {
				if err == nil {
					t.Fatal("unconfirmed action reported success")
				}
				want := 1
				if mode == "wrong-target" {
					want = 0
				}
				if writes != want {
					t.Fatalf("writes=%d want %d", writes, want)
				}
			}
		})
	}
}

func verifyRelationshipSignature(t *testing.T, r *http.Request) {
	t.Helper()
	keys := []string{}
	for key := range r.Form {
		if key != "sign" {
			keys = append(keys, key)
		}
	}
	sort.Strings(keys)
	var payload strings.Builder
	for _, key := range keys {
		payload.WriteString(key + "=" + r.Form.Get(key))
	}
	payload.WriteString(appSalt)
	digest := md5.Sum([]byte(payload.String()))
	if r.Form.Get("sign") != hex.EncodeToString(digest[:]) {
		t.Fatal("invalid protocol signature")
	}
}

func TestForumFollowProtocolAndConfirmation(t *testing.T) {
	for _, reject := range []bool{false, true} {
		state, writes, directoryReads := false, 0, 0
		client := &http.Client{Transport: roundTripFunc(func(r *http.Request) (*http.Response, error) {
			body := `{"error_code":0}`
			switch r.URL.Path {
			case "/f/commit/share/fnameShareApi":
				if r.URL.Query().Get("fname") != "golang" {
					t.Fatal("forum name not normalized")
				}
				body = `{"no":0,"data":{"fid":"123","fname":"golang"}}`
			case "/c/f/forum/forumGuide":
				directoryReads++
				body = `{"error_code":0,"like_forum":[],"like_forum_has_more":false}`
				if state {
					body = `{"error_code":0,"like_forum":[{"forum_name":"golang"}],"like_forum_has_more":false}`
				}
			case "/c/c/forum/like", "/c/c/forum/unfavolike":
				writes++
				_ = r.ParseForm()
				verifyRelationshipSignature(t, r)
				if r.Form.Get("fid") != "123" || r.Form.Get("BDUSS") != "credential" || r.Form.Get("tbs") != "tbs-token" {
					t.Fatal("wrong forum target or credentials")
				}
				state = r.URL.Path == "/c/c/forum/like"
				if reject {
					body = `{"error_code":0,"error":{"errno":8,"errmsg":"rejected"}}`
				}
			default:
				t.Fatalf("unexpected path %s", r.URL.Path)
			}
			return &http.Response{StatusCode: 200, Header: make(http.Header), Body: io.NopCloser(strings.NewReader(body))}, nil
		})}
		p := New(Config{Client: client})
		p.session = sessionData{BDUSS: "credential", TBS: "tbs-token"}
		err := p.FollowForum(context.Background(), " golang吧 ", true)
		if reject {
			if err == nil || writes != 1 {
				t.Fatal("nested rejection accepted or retried")
			}
			continue
		}
		if err != nil {
			t.Fatal(err)
		}
		// Confirmation must refresh the cached pre-write directory. Feed reads
		// can then reuse that confirmed result without another directory request.
		if forums, err := p.FollowingForums(t.Context()); err != nil || len(forums) != 1 || forums[0] != "golang" || directoryReads != 2 {
			t.Fatalf("confirmed directory=%v, reads=%d, err=%v", forums, directoryReads, err)
		}
		if err := p.FollowForum(context.Background(), "golang", true); err != nil || writes != 1 {
			t.Fatalf("idempotency err=%v writes=%d", err, writes)
		}
		if err := p.FollowForum(context.Background(), "golang", false); err != nil || state || writes != 2 {
			t.Fatalf("unfollow err=%v state=%v writes=%d", err, state, writes)
		}
	}
}

func TestFollowRejectsInvalidTargetsAndLoggedOutSessions(t *testing.T) {
	p := New(Config{Client: &http.Client{Transport: roundTripFunc(func(*http.Request) (*http.Response, error) { t.Fatal("invalid action sent a request"); return nil, nil })}})
	ref := domain.ProfileRef{Source: domain.SourceTieba, ID: "42"}
	if p.Follow(context.Background(), ref, true) == nil {
		t.Fatal("logged out write accepted")
	}
	if p.FollowForum(context.Background(), "golang", true) == nil {
		t.Fatal("logged out forum write accepted")
	}
	p.session = sessionData{BDUSS: "credential", TBS: "token", UserID: "42"}
	for _, ref := range []domain.ProfileRef{ref, {Source: domain.SourceZhihu, ID: "17"}, {Source: domain.SourceTieba, ID: "0"}} {
		if p.Follow(context.Background(), ref, true) == nil {
			t.Fatal("invalid author accepted")
		}
	}
}

func TestFollowingForumDetailsAndAuthorsAndFeed(t *testing.T) {
	client := &http.Client{Transport: roundTripFunc(func(r *http.Request) (*http.Response, error) {
		switch r.URL.Path {
		case "/c/f/forum/forumGuide":
			body := `{"error_code":0,"like_forum":[{"forum_id":"101","forum_name":"golang","avatar":"http://tb.himg.baidu.com/sys/portrait/item/g1","level_id":12,"level_name":"大神","cur_score":1580,"levelup_score":2000,"is_sign":1,"hot_num":98000}],"like_forum_has_more":false}`
			return &http.Response{StatusCode: 200, Header: make(http.Header), Body: io.NopCloser(strings.NewReader(body))}, nil
		case "/c/u/follow/followList":
			_ = r.ParseForm()
			verifyRelationshipSignature(t, r)
			if r.Form.Get("uid") != "1" || r.Form.Get("BDUSS") != "credential" {
				t.Fatalf("unexpected followList form: %v", r.Form)
			}
			body := `{"error_code":"0","follow_list":[{"id":42,"name":"gopher","name_show":"Go语言吧友","portrait":"tb.1.gopher?t=1","intro":"writing go"}],"has_more":1}`
			return &http.Response{StatusCode: 200, Header: make(http.Header), Body: io.NopCloser(strings.NewReader(body))}, nil
		case "/c/u/user/profile":
			user := appendUint(nil, 2, 42)
			user = appendString(user, 3, "gopher")
			user = appendString(user, 4, "Go语言吧友")
			user = appendString(user, 5, "tb.1.gopher")
			user = appendUint(user, 46, 1)
			post := appendUint(nil, 2, 9001)
			post = appendUint(post, 5, 1720000000)
			post = appendString(post, 6, "golang")
			post = appendString(post, 7, "Go 1.24 体验")
			data := appendBytes(nil, 1, user)
			data = appendBytes(data, 4, post)
			root := appendBytes(appendBytes(nil, 1, []byte{}), 2, data)
			return &http.Response{StatusCode: 200, Header: make(http.Header), Body: io.NopCloser(strings.NewReader(string(root)))}, nil
		default:
			t.Fatalf("unexpected path %s", r.URL.Path)
			return nil, nil
		}
	})}
	p := New(Config{Client: client})
	p.session = sessionData{BDUSS: "credential", TBS: "tbs-token", UserID: "1"}

	forums, err := p.FollowingForumDetails(context.Background())
	if err != nil || len(forums) != 1 {
		t.Fatalf("FollowingForumDetails err=%v len=%d", err, len(forums))
	}
	if forums[0].Name != "golang" || forums[0].Level != 12 || forums[0].LevelName != "大神" || !forums[0].Signed || forums[0].Score != 1580 {
		t.Fatalf("unexpected forum details: %+v", forums[0])
	}

	authorsPage, err := p.FollowingAuthors(context.Background(), "1")
	if err != nil || len(authorsPage.Authors) != 1 || !authorsPage.HasMore || authorsPage.NextCursor != "2" {
		t.Fatalf("FollowingAuthors err=%v page=%+v", err, authorsPage)
	}
	if authorsPage.Authors[0].Name != "Go语言吧友" || authorsPage.Authors[0].Description != "writing go" || authorsPage.Authors[0].Ref.Token != "tb.1.gopher" {
		t.Fatalf("unexpected author: %+v", authorsPage.Authors[0])
	}

	feedPage, err := p.Browse(context.Background(), "following", "authors")
	if err != nil || len(feedPage.Items) != 1 || feedPage.Items[0].Title != "Go 1.24 体验" {
		t.Fatalf("Browse following authors err=%v page=%+v", err, feedPage)
	}
}
