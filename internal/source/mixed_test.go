package source

import (
	"context"
	"errors"
	"testing"
	"time"

	"github.com/xjz6626/mixsocial/internal/domain"
)

type stubReader struct {
	id    domain.SourceID
	items []domain.Item
	err   error
}

type relationshipStub struct{ stubReader }

func (relationshipStub) Follow(context.Context, domain.ProfileRef, bool) error { return nil }

func (s stubReader) ID() domain.SourceID      { return s.id }
func (s stubReader) Name() string             { return string(s.id) }
func (s stubReader) Capabilities() Capability { return CapabilityFeed | CapabilitySearch }
func (s stubReader) Feed(context.Context, string) (domain.Page, error) {
	return domain.Page{Items: s.items}, s.err
}
func (s stubReader) Search(context.Context, string, string) (domain.Page, error) {
	return domain.Page{Items: s.items}, s.err
}
func (s stubReader) Detail(context.Context, domain.Ref) (domain.Detail, error) {
	return domain.Detail{}, errors.New("unused")
}

func TestMixedRoundRobinAndPartialFailure(t *testing.T) {
	a := stubReader{id: domain.SourceTieba, items: []domain.Item{{Title: "a1"}, {Title: "a2"}}}
	b := stubReader{id: domain.SourceXHS, items: []domain.Item{{Title: "b1"}, {Title: "b2"}}}
	page, err := NewMixed(a, b).Feed(context.Background(), "", "")
	if err != nil {
		t.Fatal(err)
	}
	want := []string{"a1", "b1", "a2", "b2"}
	for i, title := range want {
		if page.Items[i].Title != title {
			t.Fatalf("item %d = %q, want %q", i, page.Items[i].Title, title)
		}
	}

	broken := stubReader{id: domain.SourceXHS, err: errors.New("offline")}
	page, err = NewMixed(a, broken).Feed(context.Background(), "", "")
	if err != nil {
		t.Fatalf("partial result should not fail: %v", err)
	}
	if len(page.Items) != 2 || len(page.Notices) != 1 {
		t.Fatalf("unexpected partial page: %+v", page)
	}
}

func TestMixedExposesRelationshipInteractorOnlyWhenSupported(t *testing.T) {
	plain := stubReader{id: domain.SourceTieba}
	relationships := relationshipStub{stubReader{id: domain.SourceXHS}}
	mixed := NewMixed(plain, relationships)
	if _, ok := mixed.RelationshipInteractor(domain.SourceTieba); ok {
		t.Fatal("plain reader unexpectedly exposes relationships")
	}
	if _, ok := mixed.RelationshipInteractor(domain.SourceXHS); !ok {
		t.Fatal("relationship reader was not exposed")
	}
}

type pagedReader struct {
	stubReader
	read func(context.Context, string) (domain.Page, error)
}

func (p pagedReader) Feed(ctx context.Context, cursor string) (domain.Page, error) {
	return p.read(ctx, cursor)
}
func (p pagedReader) Search(ctx context.Context, query, cursor string) (domain.Page, error) {
	if query != "term" {
		return domain.Page{}, errors.New("wrong search query")
	}
	return p.read(ctx, cursor)
}

func TestIndependentMixedCursors(t *testing.T) {
	for _, search := range []bool{false, true} {
		calls := make([]int, 3)
		var readers []Reader
		for i, id := range []domain.SourceID{domain.SourceTieba, domain.SourceZhihu, domain.SourceXHS} {
			readers = append(readers, pagedReader{stubReader{id: id}, func(ctx context.Context, cursor string) (domain.Page, error) {
				calls[i]++
				token := []string{"forums:1:8:false", "https://www.zhihu.com/api/v3/feed?next=2", ""}[i]
				if calls[i] == 1 && cursor != "" || calls[i] == 2 && cursor != token {
					t.Errorf("%s cursor %q", id, cursor)
				}
				more := calls[i] == 1 && token != ""
				return domain.Page{Items: []domain.Item{{Title: string(id)}}, NextCursor: token, HasMore: more}, nil
			}})
		}
		mixed := NewMixed(readers...)
		load := func(cursor string) (domain.Page, error) {
			if search {
				return mixed.Search(t.Context(), "", "term", cursor)
			}
			return mixed.Feed(t.Context(), "", cursor)
		}
		first, err := load("")
		if err != nil || !first.HasMore || first.NextCursor == "" {
			t.Fatalf("first %+v err=%v", first, err)
		}
		second, err := load(first.NextCursor)
		if err != nil || second.HasMore || second.NextCursor != "" || len(second.Items) != 2 || calls[0] != 2 || calls[1] != 2 || calls[2] != 1 {
			t.Fatalf("second %+v err=%v calls=%v", second, err, calls)
		}
		if _, err := load("bad"); err == nil {
			t.Fatal("accepted invalid mixed cursor")
		}
	}
}

func TestMixedProviderDeadline(t *testing.T) {
	slow := pagedReader{stubReader{id: domain.SourceTieba}, func(ctx context.Context, _ string) (domain.Page, error) {
		if _, ok := ctx.Deadline(); !ok {
			t.Error("missing deadline")
		}
		<-ctx.Done()
		return domain.Page{}, ctx.Err()
	}}
	fast := stubReader{id: domain.SourceXHS, items: []domain.Item{{Title: "ready"}}}
	page, err := NewMixed(slow, fast).LoadPage(t.Context(), PageRequest{Channel: ChannelRecommend, Timeout: 50 * time.Millisecond}, nil)
	if err != nil || len(page.Items) != 1 || len(page.Notices) != 1 || !page.HasMore {
		t.Fatalf("deadline result %+v err=%v", page, err)
	}
}
