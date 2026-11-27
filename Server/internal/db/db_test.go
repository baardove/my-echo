package db

import (
	"path/filepath"
	"testing"
	"time"
)

func intPtr(v int) *int          { return &v }
func strPtr(v string) *string    { return &v }
func timePtr(t time.Time) *time.Time { return &t }

func TestMergeTrackStatsLosslessBidirectional(t *testing.T) {
	store, err := Open(filepath.Join(t.TempDir(), "test.sqlite"))
	if err != nil {
		t.Fatalf("open store: %v", err)
	}
	defer store.Close()

	t1 := time.Unix(1750000100, 0).UTC()
	t2 := time.Unix(1750000200, 0).UTC()
	t3 := time.Unix(1750000300, 0).UTC()
	epoch0 := time.Unix(0, 0).UTC()

	// 1. Seed initial track stats with Web UI 5-star rating at t2 and online popularity at t1
	if err := store.MergeTrackStats([]SharedTrackStats{{
		TrackID:          "track-1",
		UserPlayCount:    2,
		LastPlayedAt:     timePtr(t1),
		UserRating:       intPtr(5),
		RatingUpdatedAt:  timePtr(t2),
		OnlinePopularity: intPtr(85),
		OnlinePlayCount:  intPtr(500000),
		OnlineListeners:  intPtr(90000),
		OnlineSource:     strPtr("deezer"),
		OnlineFetchedAt:  timePtr(t1),
		UpdatedAt:        t2,
	}}); err != nil {
		t.Fatalf("initial merge: %v", err)
	}

	// 2. Incoming play-only update from another Mac (rating untouched -> UpdatedAt epoch 0, no onlinePopularity)
	// MUST increment playCount/lastPlayedAt, MUST NOT wipe UserRating or OnlinePopularity!
	if err := store.MergeTrackStats([]SharedTrackStats{{
		TrackID:       "track-1",
		UserPlayCount: 5,
		LastPlayedAt:  timePtr(t3),
		UserRating:    nil,
		UpdatedAt:     epoch0,
	}}); err != nil {
		t.Fatalf("play-only merge: %v", err)
	}

	stats, err := store.ListTrackStats()
	if err != nil {
		t.Fatalf("list stats: %v", err)
	}
	if len(stats) != 1 {
		t.Fatalf("expected 1 track stat, got %d", len(stats))
	}
	got := stats[0]
	if got.UserPlayCount != 5 {
		t.Fatalf("expected playCount 5, got %d", got.UserPlayCount)
	}
	if got.LastPlayedAt == nil || got.LastPlayedAt.Unix() != t3.Unix() {
		t.Fatalf("expected lastPlayedAt %v, got %v", t3, got.LastPlayedAt)
	}
	if got.UserRating == nil || *got.UserRating != 5 {
		t.Fatalf("expected preserved rating 5, got %v", got.UserRating)
	}
	if got.OnlinePopularity == nil || *got.OnlinePopularity != 85 {
		t.Fatalf("expected preserved onlinePopularity 85, got %v", got.OnlinePopularity)
	}

	// 3. Explicit rating clear at t3 with stale playCount/lastPlayedAt MUST clear rating while preserving max playCount/lastPlayedAt & popularity
	if err := store.MergeTrackStats([]SharedTrackStats{{
		TrackID:         "track-1",
		UserPlayCount:   1,
		LastPlayedAt:    timePtr(t1),
		UserRating:      nil,
		RatingUpdatedAt: timePtr(t3),
		UpdatedAt:       t3,
	}}); err != nil {
		t.Fatalf("clear rating merge: %v", err)
	}

	stats, err = store.ListTrackStats()
	if err != nil {
		t.Fatalf("list stats after clear: %v", err)
	}
	got = stats[0]
	if got.UserRating != nil {
		t.Fatalf("expected nil rating after explicit clear, got %d", *got.UserRating)
	}
	if got.UserPlayCount != 5 {
		t.Fatalf("expected preserved playCount 5, got %d", got.UserPlayCount)
	}
	if got.LastPlayedAt == nil || got.LastPlayedAt.Unix() != t3.Unix() {
		t.Fatalf("expected preserved lastPlayedAt %v, got %v", t3, got.LastPlayedAt)
	}
	if got.OnlinePopularity == nil || *got.OnlinePopularity != 85 {
		t.Fatalf("expected preserved onlinePopularity 85, got %v", got.OnlinePopularity)
	}

	// 4. SetTrackRating stamps both RatingUpdatedAt and UpdatedAt and preserves existing fields
	rated, err := store.SetTrackRating("track-1", 4)
	if err != nil {
		t.Fatalf("set track rating: %v", err)
	}
	if rated.UserRating == nil || *rated.UserRating != 4 {
		t.Fatalf("expected rating 4, got %v", rated.UserRating)
	}
	if rated.RatingUpdatedAt == nil || rated.RatingUpdatedAt.Unix() <= 0 {
		t.Fatalf("expected non-zero RatingUpdatedAt, got %v", rated.RatingUpdatedAt)
	}
	if rated.UserPlayCount != 5 {
		t.Fatalf("expected SetTrackRating to preserve playCount 5, got %d", rated.UserPlayCount)
	}
}

func TestMergeAlbumRatingsNormalizesKeysAndDeletions(t *testing.T) {
	store, err := Open(filepath.Join(t.TempDir(), "albums.sqlite"))
	if err != nil {
		t.Fatalf("open store: %v", err)
	}
	defer store.Close()

	t1 := time.Unix(1750000100, 0).UTC()
	t2 := time.Unix(1750000200, 0).UTC()

	if err := store.MergeAlbumRatings([]SharedAlbumRating{{
		AlbumKey:  "Dark Side",
		Rating:    5,
		UpdatedAt: t1,
	}}); err != nil {
		t.Fatalf("merge album rating: %v", err)
	}

	// Delete with mixed case and newer timestamp
	if err := store.MergeAlbumRatings([]SharedAlbumRating{{
		AlbumKey:  "DARK SIDE",
		Rating:    0,
		UpdatedAt: t2,
		Deleted:   true,
	}}); err != nil {
		t.Fatalf("merge album deletion: %v", err)
	}

	active, err := store.ListAlbumRatings(false)
	if err != nil {
		t.Fatalf("list active album ratings: %v", err)
	}
	if len(active) != 0 {
		t.Fatalf("expected 0 active album ratings, got %d", len(active))
	}

	all, err := store.ListAlbumRatings(true)
	if err != nil {
		t.Fatalf("list all album ratings: %v", err)
	}
	if len(all) != 1 || all[0].AlbumKey != "dark side" || !all[0].Deleted || all[0].Rating != 0 {
		t.Fatalf("unexpected album rating tombstone: %+v", all)
	}
}

func TestNationalityAudienceSetAndLosslessMergeProtectsManualEdits(t *testing.T) {
	store, err := Open(filepath.Join(t.TempDir(), "nataud.sqlite"))
	if err != nil {
		t.Fatalf("open store: %v", err)
	}
	defer store.Close()

	// 1. User manually sets Alan Walker to Origin=Norwegian, Audience=[International]
	art, err := store.SetArtistNationalityAudience("Alan Walker", strPtr("Norwegian"), []string{"International"})
	if err != nil {
		t.Fatalf("SetArtistNationalityAudience: %v", err)
	}
	if art.ArtistKey != "alan walker" || art.ArtistNationality == nil || *art.ArtistNationality != "Norwegian" || len(art.Audience) != 1 || art.Audience[0] != "International" || art.NationalityUpdatedAt == nil {
		t.Fatalf("unexpected saved artist editorial: %+v", art)
	}

	// 2. Subsequent editorial auto-refresh (newer FetchedAt, nil NationalityUpdatedAt) MUST NOT overwrite manual edit
	future := time.Now().UTC().Add(1 * time.Hour)
	if err := store.MergeArtistEditorial([]ArtistEditorial{{
		ArtistKey:         "alan walker",
		Summary:           strPtr("Updated Wikipedia summary"),
		ArtistNationality: strPtr("British"),
		Audience:          []string{"British"},
		FetchedAt:         future,
	}}); err != nil {
		t.Fatalf("MergeArtistEditorial auto-refresh: %v", err)
	}
	artists, err := store.ListArtistEditorial()
	if err != nil || len(artists) != 1 {
		t.Fatalf("ListArtistEditorial: err=%v len=%d", err, len(artists))
	}
	if artists[0].Summary == nil || *artists[0].Summary != "Updated Wikipedia summary" {
		t.Fatalf("expected updated summary, got %v", artists[0].Summary)
	}
	if artists[0].ArtistNationality == nil || *artists[0].ArtistNationality != "Norwegian" || len(artists[0].Audience) != 1 || artists[0].Audience[0] != "International" {
		t.Fatalf("manual artist nationality/audience was clobbered by auto-refresh: %+v", artists[0])
	}

	// 3. Album and Track setters also stamp NationalityUpdatedAt and survive non-manual merges
	alb, err := store.SetAlbumNationalityAudience("Different World", strPtr("Norwegian"), []string{"International", "Nordic"})
	if err != nil {
		t.Fatalf("SetAlbumNationalityAudience: %v", err)
	}
	if alb.AlbumKey != "different world" || len(alb.Audience) != 2 || alb.NationalityUpdatedAt == nil {
		t.Fatalf("unexpected album editorial: %+v", alb)
	}

	st, err := store.SetTrackNationalityAudience("track-walker-1", strPtr("Norwegian"), []string{"International"})
	if err != nil {
		t.Fatalf("SetTrackNationalityAudience: %v", err)
	}
	if st.ArtistNationality == nil || *st.ArtistNationality != "Norwegian" || len(st.Audience) != 1 || st.Audience[0] != "International" || st.NationalityUpdatedAt == nil {
		t.Fatalf("unexpected track stats: %+v", st)
	}
}
