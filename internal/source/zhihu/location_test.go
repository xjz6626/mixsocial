package zhihu

import (
	"context"
	"net/http"
	"net/http/httptest"
	"testing"
	"time"
)

func TestCommentLocationsAndImageOnlyReplies(t *testing.T) {
	const img = `<img src="https://pic.zhimg.com/a.jpg">`
	page := commentPageFromResponse(map[string]any{"data": []any{
		map[string]any{"id": "1", "content": img, "ip_info": "fallback",
			"comment_tag": []any{map[string]any{"type": "author", "text": "作者"}, map[string]any{"type": "ip_info", "text": " 上海 "}},
			"child_comments": []any{
				map[string]any{"id": "2", "content": img, "comment_tag": []any{map[string]any{"type": "ip_info", "text": "四川"}},
					"child_comments": []any{map[string]any{"id": "3", "content": "text", "ip_info": " 北京 "}}},
				map[string]any{"id": "4", "content": "text"},
				map[string]any{"id": "5", "content": ""},
			}},
		map[string]any{"id": "6", "content": ""},
	}}, "answer", "42", "")
	if len(page.Comments) != 1 {
		t.Fatalf("comments: %+v", page)
	}
	root := page.Comments[0]
	if root.Location != "上海" || root.Body != "" || len(root.Media) != 1 || len(root.Replies) != 2 || root.Replies[1].Location != "" {
		t.Fatalf("root: %+v", root)
	}
	child := root.Replies[0]
	if child.Location != "四川" || child.Body != "" || len(child.Media) != 1 || len(child.Replies) != 1 || child.Replies[0].Location != "北京" {
		t.Fatalf("reply: %+v", child)
	}
}

func TestResolvedTargetLocation(t *testing.T) {
	for _, kind := range []string{"answer", "article", "pin"} {
		target := map[string]any{"type": kind, "id": "42", "ip_info": " 浙江 "}
		item, ok := itemFromActivity(map[string]any{"target": map[string]any{"object": target}})
		if !ok || item.Location != "浙江" || detailFromTarget(target).Location != "浙江" {
			t.Fatalf("%s: %+v", kind, item)
		}
	}
}

func TestRetryAfterBeyondDeadlineReturnsCurrentResponse(t *testing.T) {
	server := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		w.Header().Set("Retry-After", "10")
		w.WriteHeader(503)
	}))
	defer server.Close()
	ctx, cancel := context.WithTimeout(t.Context(), time.Second)
	defer cancel()
	client := newAPIClient(server.Client(), Endpoints{}, nil)
	response, err := client.do(ctx, http.MethodGet, server.URL, nil, nil)
	if err != nil {
		t.Fatal(err)
	}
	defer response.Body.Close()
	if response.StatusCode != 503 || ctx.Err() != nil {
		t.Fatalf("status=%d ctx=%v", response.StatusCode, ctx.Err())
	}
}
