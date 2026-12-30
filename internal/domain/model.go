package domain

import (
	"net/url"
	"regexp"
	"slices"
	"strings"
	"time"
)

type SourceID string

const (
	SourceTieba SourceID = "tieba"
	SourceXHS   SourceID = "xhs"
	SourceZhihu SourceID = "zhihu"
	SourceDemo  SourceID = "demo"
)

func (s SourceID) Label() string {
	switch s {
	case SourceTieba:
		return "贴吧"
	case SourceXHS:
		return "小红书"
	case SourceZhihu:
		return "知乎"
	case SourceDemo:
		return "演示"
	default:
		return string(s)
	}
}

type Ref struct {
	Source   SourceID `json:"source"`
	ID       string   `json:"id"`
	ParentID string   `json:"parentId,omitempty"`
	Token    string   `json:"token,omitempty"`
	URL      string   `json:"url,omitempty"`
	Kind     string   `json:"kind,omitempty"`
}

// ProfileRef identifies an account on one source. Token is source-owned and
// may be required when opening a profile through that source's web client.
// It is deliberately separate from Ref so content and account actions cannot
// accidentally be sent to the wrong endpoint.
type ProfileRef struct {
	Source SourceID `json:"source"`
	ID     string   `json:"id"`
	Token  string   `json:"token,omitempty"`
	URL    string   `json:"url,omitempty"`
}

type Author struct {
	Ref         ProfileRef `json:"ref"`
	Location    string     `json:"location,omitempty"`
	ID          string     `json:"id"`
	Name        string     `json:"name"`
	Avatar      string     `json:"avatar,omitempty"`
	Description string     `json:"description,omitempty"`
	Following   bool       `json:"following,omitempty"`
}

type AuthorPage struct {
	Authors    []Author `json:"authors"`
	NextCursor string   `json:"nextCursor,omitempty"`
	HasMore    bool     `json:"hasMore"`
}

type FollowedForum struct {
	ID        string `json:"id,omitempty"`
	Name      string `json:"name"`
	Avatar    string `json:"avatar,omitempty"`
	Level     int    `json:"level,omitempty"`
	LevelName string `json:"levelName,omitempty"`
	Score     int64  `json:"score,omitempty"`
	NextScore int64  `json:"nextScore,omitempty"`
	Signed    bool   `json:"signed,omitempty"`
	HotNum    int64  `json:"hotNum,omitempty"`
}

type Stats struct {
	Views     int64 `json:"views,omitempty"`
	Likes     int64 `json:"likes,omitempty"`
	Comments  int64 `json:"comments,omitempty"`
	Favorites int64 `json:"favorites,omitempty"`
	Shares    int64 `json:"shares,omitempty"`
}

type Media struct {
	Kind       string        `json:"kind"`
	URL        string        `json:"url,omitempty"`
	PreviewURL string        `json:"previewUrl,omitempty"`
	Format     string        `json:"format,omitempty"`
	Width      int           `json:"width,omitempty"`
	Height     int           `json:"height,omitempty"`
	Duration   time.Duration `json:"duration,omitempty"`
}

type CommercialSignals struct {
	ExplicitAd       bool     `json:"explicitAd,omitempty"`
	Sponsored        bool     `json:"sponsored,omitempty"`
	PaidContent      bool     `json:"paidContent,omitempty"`
	MCN              bool     `json:"mcn,omitempty"`
	Pinned           bool     `json:"pinned,omitempty"`
	ProductCard      bool     `json:"productCard,omitempty"`
	ShoppingTags     []string `json:"shoppingTags,omitempty"`
	OutboundHosts    []string `json:"outboundHosts,omitempty"`
	AffiliateMarkers []string `json:"affiliateMarkers,omitempty"`
	AuthorInferred   bool     `json:"authorInferred,omitempty"`
}

func (s *CommercialSignals) Optional() *CommercialSignals {
	if s.ExplicitAd || s.Sponsored || s.PaidContent || s.MCN || s.Pinned || s.ProductCard || s.AuthorInferred ||
		len(s.ShoppingTags)+len(s.OutboundHosts)+len(s.AffiliateMarkers) > 0 {
		return s
	}
	return nil
}

var outboundLink = regexp.MustCompile(`(?i)(?:https?:)?//[^\s"'<>，。！？）)]+`)

// AddLinks retains only hosts and marker names, never tracking tokens or query values.
func (s *CommercialSignals) AddLinks(text string) {
	for _, raw := range outboundLink.FindAllString(text, -1) {
		u, err := url.Parse(raw)
		if err != nil {
			continue
		}
		if strings.EqualFold(u.Hostname(), "link.zhihu.com") {
			u, err = url.Parse(u.Query().Get("target"))
			if err != nil {
				continue
			}
		}
		host := strings.TrimSuffix(strings.ToLower(u.Hostname()), ".")
		if host == "" {
			continue
		}
		if !slices.Contains(s.OutboundHosts, host) {
			s.OutboundHosts = append(s.OutboundHosts, host)
		}
		query := u.Query()
		for _, key := range []string{"affiliate_id", "union_id", "ali_trackid", "tk_cps_ut", "aff_id", "cps_id"} {
			if query.Has(key) && !slices.Contains(s.AffiliateMarkers, key) {
				s.AffiliateMarkers = append(s.AffiliateMarkers, key)
			}
		}
	}
}

type Item struct {
	Ref               Ref                `json:"ref"`
	CommercialSignals *CommercialSignals `json:"commercialSignals,omitempty"`
	Location          string             `json:"location,omitempty"`
	Title             string             `json:"title"`
	Summary           string             `json:"summary,omitempty"`
	Author            Author             `json:"author"`
	PublishedAt       time.Time          `json:"publishedAt,omitempty"`
	Stats             Stats              `json:"stats"`
	Media             []Media            `json:"media,omitempty"`
	Tags              []string           `json:"tags,omitempty"`
	Liked             bool               `json:"liked,omitempty"`
	Favorited         bool               `json:"favorited,omitempty"`
}

type Comment struct {
	Ref               Ref                `json:"ref"`
	CommercialSignals *CommercialSignals `json:"commercialSignals,omitempty"`
	Location          string             `json:"location,omitempty"`
	Author            Author             `json:"author"`
	Body              string             `json:"body"`
	PublishedAt       time.Time          `json:"publishedAt,omitempty"`
	Floor             int                `json:"floor,omitempty"`
	Likes             int64              `json:"likes,omitempty"`
	ReplyCount        int64              `json:"replyCount,omitempty"`
	Media             []Media            `json:"media,omitempty"`
	Replies           []Comment          `json:"replies,omitempty"`
}

type CommentPage struct {
	Comments   []Comment `json:"comments,omitempty"`
	NextCursor string    `json:"nextCursor,omitempty"`
	HasMore    bool      `json:"hasMore,omitempty"`
}

type Detail struct {
	Item
	Body              string    `json:"body"`
	Comments          []Comment `json:"comments,omitempty"`
	NextCursor        string    `json:"nextCursor,omitempty"`
	HasMore           bool      `json:"hasMore,omitempty"`
	CurrentPage       int       `json:"currentPage,omitempty"`
	TotalPages        int       `json:"totalPages,omitempty"`
	ContentHTML       string    `json:"contentHtml,omitempty"`
	Answers           []Item    `json:"answers,omitempty"`
	AnswersNextCursor string    `json:"answersNextCursor,omitempty"`
	AnswersHasMore    bool      `json:"answersHasMore,omitempty"`
	CommentsPending   bool      `json:"commentsPending,omitempty"`
	CommentsError     string    `json:"commentsError,omitempty"`
}

type Page struct {
	Items      []Item   `json:"items"`
	NextCursor string   `json:"nextCursor,omitempty"`
	HasMore    bool     `json:"hasMore,omitempty"`
	Notices    []string `json:"notices,omitempty"`
}
