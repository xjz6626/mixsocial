package zhihu

import (
	"context"
	"net/http"
	"net/http/httptest"
	"testing"
)

func TestAdWrappersAndRawPagination(t *testing.T) {
	answer := map[string]any{"type": "answer", "id": "1"}
	var data []any
	for _, kind := range []string{"ad", "feed_advert", "commercial"} {
		data = append(data, map[string]any{"type": kind, "target": answer, "list": []any{answer}})
	}
	response := map[string]any{"data": data, "paging": map[string]any{"is_end": false}}
	page := pageFromResponse(response, "10", 10)
	if len(page.Items) != 0 || !page.HasMore || page.NextCursor != "13" {
		t.Fatalf("all ads: %+v", page)
	}
	response["data"] = append(data, answer)
	page = pageFromResponse(response, "10", 10)
	if len(page.Items) != 1 || page.NextCursor != "14" {
		t.Fatalf("mixed: %+v", page)
	}
}

func TestCommercialEvidenceBeforeHTMLStripping(t *testing.T) {
	detail := detailFromTarget(map[string]any{"type": "article", "id": "2", "author": map[string]any{"mcn_info": map[string]any{"id": "3"}},
		"content": `<p>盐选专栏</p><a data-draft-type="goods" href="https://link.zhihu.com/?target=https%3A%2F%2Fu.jd.com%2Fabc%3Faff_id%3D123">购买</a>`})
	s := detail.CommercialSignals
	if s == nil || !s.PaidContent || !s.MCN || !s.ProductCard || len(s.OutboundHosts) != 1 || s.OutboundHosts[0] != "u.jd.com" || len(s.AffiliateMarkers) != 1 {
		t.Fatalf("signals: %+v", s)
	}
}

func TestAllAdFeedResumesAtRawOffset(t *testing.T) {
	server := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		if r.URL.Path != "/api/v3/feed/topstory/recommend" {
			http.NotFound(w, r)
			return
		}
		if r.URL.Query().Get("offset") == "1" {
			writeTestJSON(t, w, map[string]any{"data": []any{map[string]any{"type": "answer", "id": 2}}})
			return
		}
		writeTestJSON(t, w, map[string]any{"data": []any{map[string]any{"card_type": "ad", "target": map[string]any{"type": "answer", "id": 1}}}, "paging": map[string]any{"is_end": false}})
	}))
	defer server.Close()
	p := New(Config{Client: server.Client(), Endpoints: testEndpoints(server.URL)})
	page, err := p.Feed(context.Background(), "")
	if err != nil || len(page.Items) != 0 || !page.HasMore || page.NextCursor != "1" {
		t.Fatalf("ad page: %+v, %v", page, err)
	}
	page, err = p.Feed(context.Background(), page.NextCursor)
	if err != nil || len(page.Items) != 1 || page.Items[0].Ref.ID != "2" {
		t.Fatalf("next page: %+v, %v", page, err)
	}
}

func TestStructuredSignalsAndCommentLinks(t *testing.T) {
	item, ok := itemFromActivity(map[string]any{
		"card_type": "ecommerce",
		"target":    map[string]any{"id": 3, "type": "article", "is_vip": true, "excerpt": "摘要"},
	})
	if !ok || item.CommercialSignals == nil || !item.CommercialSignals.PaidContent || !item.CommercialSignals.ProductCard {
		t.Fatalf("structured card: %+v", item)
	}
	comment := commentFromMap(map[string]any{"is_pinned": true, "content": `<a href="https://s.click.taobao.com/p">链接</a>`}, "article", "3", "")
	signals := comment.CommercialSignals
	if signals == nil || !signals.Pinned || len(signals.OutboundHosts) != 1 || signals.OutboundHosts[0] != "s.click.taobao.com" {
		t.Fatalf("comment signals: %+v", signals)
	}
}

func TestInactiveCommercialMetadata(t *testing.T) {
	raw := map[string]any{
		"vip_info":  map[string]any{"is_vip": false},
		"paid_info": map[string]any{"nested": map[string]any{"is_paid": false, "price": 0}},
		"author":    map[string]any{"mcn_info": map[string]any{"is_mcn": false}},
		"goods":     []any{nil, map[string]any{"id": "0"}, []any{}},
		"is_ad":     map[string]any{"flag": "false", "name": " "},
		"content":   "大家对知乎盐选怎么看？",
	}
	if signals := extractCommercial(raw, nil); signals != nil {
		t.Fatalf("inactive signals: %+v", signals)
	}
	raw["paid_info"] = map[string]any{"nested": []any{false, map[string]any{"is_paid": true}}}
	raw["mcn_info"] = map[string]any{"name": "传媒公司"}
	if signals := extractCommercial(raw, nil); signals == nil || !signals.PaidContent || !signals.MCN {
		t.Fatalf("missing nested signals: %+v", signals)
	}
}

func TestPaywallPhrases(t *testing.T) {
	for _, text := range []string{"盐选专栏", "盐选故事", "开通盐选", "盐选会员专享", "付费专栏", `<div data-type="vip_card">`} {
		if signals := extractCommercial(map[string]any{"content": text}, nil); signals == nil || !signals.PaidContent {
			t.Errorf("missing paywall for %q", text)
		}
	}
}
