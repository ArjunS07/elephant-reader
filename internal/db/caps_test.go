package db

import (
	"errors"
	"fmt"
	"slices"
	"sort"
	"testing"
	"time"

	"elephant/internal/model"
)

// Thursday Dec 17 2026, 3pm in Los Angeles: the day and the week are open,
// and Wednesday has closed (more than 6 hours ago).
var capNow = time.Date(2026, 12, 17, 15, 0, 0, 0, mustLA())

func mustLA() *time.Location {
	loc, err := time.LoadLocation("America/Los_Angeles")
	if err != nil {
		panic(err)
	}
	return loc
}

func intp(n int) *int { return &n }

func addSource(t *testing.T, store *Store, id, sourceType string) {
	t.Helper()
	if _, err := store.InsertSource(model.Source{ID: id, Name: id, SourceType: sourceType, Folder: "X", DefaultOpenMode: "external", DefaultQueue: "feed", Enabled: true}); err != nil {
		t.Fatal(err)
	}
}

func addItem(t *testing.T, store *Store, id, sourceID, day string, hour, points int) {
	t.Helper()
	link := "https://example.com/" + id
	if _, err := store.InsertItem(ItemWrite{
		ID: id, SourceID: sourceID, ExternalID: id, CanonicalURL: link, Title: id,
		PublishedAt: fmt.Sprintf("%sT%02d:00:00Z", day, hour), PublishedDay: day,
		OpenMode: "external", ActionURL: link, Metadata: []byte(fmt.Sprintf(`{"kind":"hn","points":%d}`, points)),
	}, nil); err != nil {
		t.Fatal(err)
	}
}

func members(t *testing.T, store *Store, folderID, day string) []string {
	t.Helper()
	rows, err := store.SQL.Query(`SELECT item_id FROM item_folders WHERE folder_id = ? AND published_day = ? ORDER BY item_id`, folderID, day)
	if err != nil {
		t.Fatal(err)
	}
	defer rows.Close()
	var out []string
	for rows.Next() {
		var id string
		if err := rows.Scan(&id); err != nil {
			t.Fatal(err)
		}
		out = append(out, id)
	}
	return out
}

func inboxRulesWith(extra ...model.FolderRule) []model.FolderRule {
	var rules []model.FolderRule
	for _, sourceType := range model.SourceTypes {
		rules = append(rules, model.FolderRule{Match: "type", Value: sourceType})
	}
	for _, r := range extra {
		for i := range rules {
			if rules[i].Match == r.Match && rules[i].Value == r.Value {
				rules[i] = r
				r = model.FolderRule{}
			}
		}
		if r.Match != "" {
			rules = append(rules, r)
		}
	}
	return rules
}

func TestDailyCapKeepsBestAndLeavesClosedDays(t *testing.T) {
	store := openTestDB(t)
	addSource(t, store, "src_hn", "hn")
	addSource(t, store, "src_blog", "rss")
	for i, points := range []int{10, 50, 30, 40, 20} {
		addItem(t, store, fmt.Sprintf("hn_wed_%d", i), "src_hn", "2026-12-16", 10+i, points)
		addItem(t, store, fmt.Sprintf("hn_thu_%d", i), "src_hn", "2026-12-17", 10+i, points)
	}
	addItem(t, store, "blog_thu", "src_blog", "2026-12-17", 9, 0)

	if err := store.SetFolderRules(InboxID, inboxRulesWith(model.FolderRule{Match: "type", Value: "hn", CapCount: intp(2), CapPeriod: "day"}), capNow); err != nil {
		t.Fatal(err)
	}
	if got := members(t, store, InboxID, "2026-12-17"); !slices.Equal(got, []string{"blog_thu", "hn_thu_1", "hn_thu_3"}) {
		t.Fatalf("today %v", got)
	}
	// Wednesday closed before the cap existed, so it keeps what it showed.
	if got := members(t, store, InboxID, "2026-12-16"); len(got) != 5 {
		t.Fatalf("closed day changed: %v", got)
	}
	// The feed reads the same membership.
	rows, err := store.DayItems("2026-12-17", InboxID, "")
	if err != nil || len(rows) != 3 {
		t.Fatalf("feed: %v %d", err, len(rows))
	}
}

func TestSeenAndActedItemsKeepTheirSlot(t *testing.T) {
	store := openTestDB(t)
	addSource(t, store, "src_hn", "hn")
	for i, points := range []int{50, 40, 10} {
		addItem(t, store, fmt.Sprintf("hn_%d", i), "src_hn", "2026-12-17", 10+i, points)
	}
	if err := store.SetFolderRules(InboxID, inboxRulesWith(model.FolderRule{Match: "type", Value: "hn", CapCount: intp(2)}), capNow); err != nil {
		t.Fatal(err)
	}
	if got := members(t, store, InboxID, "2026-12-17"); !slices.Equal(got, []string{"hn_0", "hn_1"}) {
		t.Fatalf("before %v", got)
	}
	// hn_1 was shown; hn_0 was not. A better story arrives.
	if err := store.PinSeen(InboxID, []string{"hn_1"}); err != nil {
		t.Fatal(err)
	}
	addItem(t, store, "hn_new", "src_hn", "2026-12-17", 14, 90)
	if err := store.AdmitOpen(capNow); err != nil {
		t.Fatal(err)
	}
	if got := members(t, store, InboxID, "2026-12-17"); !slices.Equal(got, []string{"hn_1", "hn_new"}) {
		t.Fatalf("after %v", got)
	}
	// Reading counts like seeing: hn_new stays when an even better one comes.
	if _, err := store.PatchState("hn_new", StatePatch{ReadAtSet: true, ReadAt: ptr(Now())}); err != nil {
		t.Fatal(err)
	}
	addItem(t, store, "hn_best", "src_hn", "2026-12-17", 15, 500)
	if err := store.AdmitOpen(capNow); err != nil {
		t.Fatal(err)
	}
	if got := members(t, store, InboxID, "2026-12-17"); !slices.Equal(got, []string{"hn_1", "hn_new"}) {
		t.Fatalf("acted %v", got)
	}
}

func ptr[T any](v T) *T { return &v }

// A type rule's weekly cap is shared by every source of the type, a source
// rule overrides it, and a new folder's capped rule fills its history.
func TestWeeklyTypeCapAndSourceOverride(t *testing.T) {
	store := openTestDB(t)
	for _, id := range []string{"yt_a", "yt_b", "yt_fav"} {
		addSource(t, store, id, "youtube")
	}
	weeks := []string{"2026-12-07", "2026-12-14"} // Mondays
	for _, monday := range weeks {
		start, _ := time.Parse("2006-01-02", monday)
		for d := 0; d < 3; d++ {
			day := start.AddDate(0, 0, d).Format("2006-01-02")
			for _, src := range []string{"yt_a", "yt_b", "yt_fav"} {
				addItem(t, store, src+"_"+day, src, day, 10+d, 0)
			}
		}
	}
	video, err := store.CreateFolder("Video")
	if err != nil {
		t.Fatal(err)
	}
	if err := store.SetFolderRules(video.ID, []model.FolderRule{
		{Match: "type", Value: "youtube", CapCount: intp(2), CapPeriod: "week"},
		{Match: "source", Value: "yt_fav"},
	}, capNow); err != nil {
		t.Fatal(err)
	}
	for _, monday := range weeks {
		start, _ := time.Parse("2006-01-02", monday)
		end := start.AddDate(0, 0, 6).Format("2006-01-02")
		var capped, fav int
		rows, err := store.SQL.Query(`
SELECT i.source_id FROM item_folders f JOIN items i ON i.id = f.item_id
WHERE f.folder_id = ? AND f.published_day BETWEEN ? AND ?`, video.ID, monday, end)
		if err != nil {
			t.Fatal(err)
		}
		for rows.Next() {
			var src string
			_ = rows.Scan(&src)
			if src == "yt_fav" {
				fav++
			} else {
				capped++
			}
		}
		rows.Close()
		if capped != 2 || fav != 3 {
			t.Fatalf("week %s: capped %d fav %d", monday, capped, fav)
		}
	}
	// Inbox is untouched by another folder's rules.
	if got := countQuery(t, store, `SELECT COUNT(*) FROM item_folders WHERE folder_id = ?`, InboxID); got != 18 {
		t.Fatalf("inbox %d", got)
	}
}

func TestRemovingRuleEmptiesFolderAndExcludeWorks(t *testing.T) {
	store := openTestDB(t)
	addSource(t, store, "src_hn", "hn")
	addSource(t, store, "src_blog", "rss")
	addItem(t, store, "hn_old", "src_hn", "2026-11-02", 10, 100)
	addItem(t, store, "blog_old", "src_blog", "2026-11-02", 10, 0)
	if err := store.PinSeen(InboxID, []string{"hn_old"}); err != nil {
		t.Fatal(err)
	}
	// A cap of 0 excludes, even from closed days and even once seen.
	if err := store.SetFolderRules(InboxID, inboxRulesWith(model.FolderRule{Match: "source", Value: "src_hn", CapCount: intp(0)}), capNow); err != nil {
		t.Fatal(err)
	}
	if got := members(t, store, InboxID, "2026-11-02"); !slices.Equal(got, []string{"blog_old"}) {
		t.Fatalf("after exclude %v", got)
	}
	// New items from an excluded source stay out too.
	addItem(t, store, "hn_new", "src_hn", "2026-12-17", 10, 100)
	if got := members(t, store, InboxID, "2026-12-17"); len(got) != 0 {
		t.Fatalf("excluded new item admitted: %v", got)
	}
	// Putting the type back brings history back.
	if err := store.SetFolderRules(InboxID, inboxRulesWith(), capNow); err != nil {
		t.Fatal(err)
	}
	if got := members(t, store, InboxID, "2026-11-02"); len(got) != 2 {
		t.Fatalf("restored %v", got)
	}
}

func TestLateItemInClosedPeriodStaysOut(t *testing.T) {
	store := openTestDB(t)
	addSource(t, store, "src_hn", "hn")
	addItem(t, store, "hn_mon", "src_hn", "2026-12-14", 10, 100)
	if err := store.SetFolderRules(InboxID, inboxRulesWith(model.FolderRule{Match: "type", Value: "hn", CapCount: intp(5)}), capNow); err != nil {
		t.Fatal(err)
	}
	addItem(t, store, "hn_late", "src_hn", "2026-12-14", 11, 900)
	if err := store.AdmitOpen(capNow); err != nil {
		t.Fatal(err)
	}
	if got := members(t, store, InboxID, "2026-12-14"); !slices.Equal(got, []string{"hn_mon"}) {
		t.Fatalf("closed day %v", got)
	}
	// Until 6am the day after, yesterday is still open.
	early := time.Date(2026, 12, 15, 5, 0, 0, 0, mustLA())
	if err := store.AdmitOpen(early); err != nil {
		t.Fatal(err)
	}
	if got := members(t, store, InboxID, "2026-12-14"); !slices.Equal(got, []string{"hn_late", "hn_mon"}) {
		t.Fatalf("grace %v", got)
	}
}

func TestPreviewRules(t *testing.T) {
	store := openTestDB(t)
	addSource(t, store, "src_hn", "hn")
	addSource(t, store, "src_blog", "rss")
	for i := 0; i < 6; i++ {
		addItem(t, store, fmt.Sprintf("hn_%d", i), "src_hn", "2026-12-16", 10+i, 100*i)
	}
	addItem(t, store, "blog", "src_blog", "2026-12-16", 9, 0)
	preview, err := store.PreviewRules(inboxRulesWith(model.FolderRule{Match: "type", Value: "hn", CapCount: intp(2)}), 14, capNow)
	if err != nil {
		t.Fatal(err)
	}
	if preview.Days["2026-12-16"] != 3 || preview.SampleDay != "2026-12-16" || len(preview.Days) != 14 || preview.Max != 3 || preview.Min != 0 {
		t.Fatalf("preview %+v", preview)
	}
	titles := []string{}
	for _, item := range preview.Sample {
		titles = append(titles, item.Title)
	}
	sort.Strings(titles)
	if !slices.Equal(titles, []string{"blog", "hn_4", "hn_5"}) {
		t.Fatalf("sample %v", titles)
	}
	// Nothing was written.
	if got := countQuery(t, store, `SELECT COUNT(*) FROM folder_rules WHERE cap_count IS NOT NULL`); got != 0 {
		t.Fatalf("preview wrote rules: %d", got)
	}
}

func TestFolderCRUD(t *testing.T) {
	store := openTestDB(t)
	a, err := store.CreateFolder("Papers")
	if err != nil {
		t.Fatal(err)
	}
	b, err := store.CreateFolder("Video")
	if err != nil {
		t.Fatal(err)
	}
	if _, err := store.CreateFolder("Papers"); !errors.Is(err, ErrFolderName) {
		t.Fatalf("duplicate: %v", err)
	}
	if _, err := store.PatchFolder(b.ID, nil, intp(0)); err != nil {
		t.Fatal(err)
	}
	folders, err := store.ListFolders()
	if err != nil {
		t.Fatal(err)
	}
	names := []string{}
	for _, f := range folders {
		names = append(names, f.Name)
	}
	if names[0] != "Inbox" || names[1] != "Video" || names[2] != "Papers" {
		t.Fatalf("order %v", names)
	}
	if err := store.DeleteFolder(InboxID); !errors.Is(err, ErrInboxFixed) {
		t.Fatalf("delete inbox: %v", err)
	}
	if err := store.DeleteFolder(a.ID); err != nil {
		t.Fatal(err)
	}
	if _, err := store.GetFolder(a.ID); !errors.Is(err, ErrNotFound) {
		t.Fatalf("deleted folder: %v", err)
	}
}
