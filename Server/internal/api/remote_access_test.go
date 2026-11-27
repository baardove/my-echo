package api

import (
	"bytes"
	"encoding/json"
	"net/http"
	"net/http/httptest"
	"path/filepath"
	"strings"
	"testing"

	"github.com/baardove/my-echo/server/internal/admin"
	"github.com/baardove/my-echo/server/internal/artwork"
	"github.com/baardove/my-echo/server/internal/broadcast"
	"github.com/baardove/my-echo/server/internal/config"
	"github.com/baardove/my-echo/server/internal/db"
	"github.com/baardove/my-echo/server/internal/dj"
	"github.com/baardove/my-echo/server/internal/indexer"
	"github.com/baardove/my-echo/server/internal/party"
	"github.com/baardove/my-echo/server/internal/snapshot"
	"github.com/baardove/my-echo/server/internal/tunnel"
)

func newTestServer(t *testing.T) (*Server, http.Handler, *config.Config) {
	t.Helper()
	dir := t.TempDir()
	cfg := &config.Config{
		ConfigDir:      dir,
		ServerName:     "Test Echo",
		PairingPIN:     "654321",
		APIPort:        48721,
		PartyHTTPPort:  53333,
		PartyHTTPSPort: 53334,
		DJ:             config.DefaultDJConfig(),
		Remote:         config.DefaultRemoteConfig(),
		DLNA:           config.DefaultDLNAConfig(),
	}
	cfg.Remote.CloudflarePublicDomain = "echo.example.com"
	config.NormalizeDJConfig(&cfg.DJ)
	config.NormalizeRemoteConfig(&cfg.Remote)

	store, err := db.Open(filepath.Join(dir, "echo.sqlite"))
	if err != nil {
		t.Fatalf("db.Open: %v", err)
	}
	t.Cleanup(func() { _ = store.Close() })

	artCache, err := artwork.NewCache(filepath.Join(dir, "art"))
	if err != nil {
		t.Fatalf("artwork.NewCache: %v", err)
	}
	snap, err := snapshot.NewBuilder(filepath.Join(dir, "shards"), store)
	if err != nil {
		t.Fatalf("snapshot.NewBuilder: %v", err)
	}
	partyEng := party.NewEngine(cfg, store, artCache)
	idx := indexer.New(cfg, store, artCache, snap)
	djEng := dj.NewEngine(cfg, store, nil)
	bcHub := broadcast.NewHub(cfg, store, djEng, partyEng)
	tunMgr := tunnel.NewManager(cfg)
	adminUI := admin.NewHandler(cfg, store, idx, partyEng)

	srv := New(cfg, store, artCache, snap, idx, partyEng, adminUI)
	srv.SetDJEngine(djEng)
	srv.SetBroadcastHub(bcHub)
	srv.SetTunnelManager(tunMgr)
	return srv, srv.Handler(), cfg
}

func wanReq(method, target string, body []byte) *http.Request {
	var r *http.Request
	if body != nil {
		r = httptest.NewRequest(method, target, bytes.NewReader(body))
		r.Header.Set("Content-Type", "application/json")
	} else {
		r = httptest.NewRequest(method, target, nil)
	}
	r.Host = "echo.example.com"
	r.RemoteAddr = "127.0.0.1:44444"
	r.Header.Set("CF-Connecting-IP", "198.51.100.42")
	r.Header.Set("X-Forwarded-Proto", "https")
	return r
}

func TestSingleDomainRemoteAccessAndRadioPlayer(t *testing.T) {
	_, handler, cfg := newTestServer(t)

	// 1. Unauthenticated WAN request to / gets the User Login page (no PIN leaked)
	rec := httptest.NewRecorder()
	handler.ServeHTTP(rec, wanReq("GET", "/", nil))
	if rec.Code != http.StatusOK || !strings.Contains(rec.Body.String(), "User Login") {
		t.Fatalf("expected login page on WAN /, got %d", rec.Code)
	}
	if strings.Contains(rec.Body.String(), cfg.PairingPIN) {
		t.Fatal("pairing PIN must never appear in unauthenticated WAN HTML")
	}

	// 2. Admin creates a regular user account via /api/v2/users
	createBody, _ := json.Marshal(map[string]any{
		"username":    "alice",
		"displayName": "Alice",
		"password":    "music-2026",
		"role":        "user",
	})
	creq := wanReq("POST", "/api/v2/users", createBody)
	creq.Header.Set("X-Echo-Token", cfg.PairingPIN)
	crec := httptest.NewRecorder()
	handler.ServeHTTP(crec, creq)
	if crec.Code != http.StatusOK {
		t.Fatalf("create user failed: %d %s", crec.Code, crec.Body.String())
	}

	// 3. Alice signs in via /api/v2/auth/login with username + password
	loginBody, _ := json.Marshal(map[string]string{
		"username": "alice",
		"password": "music-2026",
	})
	lrec := httptest.NewRecorder()
	handler.ServeHTTP(lrec, wanReq("POST", "/api/v2/auth/login", loginBody))
	if lrec.Code != http.StatusOK {
		t.Fatalf("user login failed: %d %s", lrec.Code, lrec.Body.String())
	}
	cookies := lrec.Result().Cookies()
	if len(cookies) == 0 {
		t.Fatal("expected session cookie after user login")
	}

	// Alice can browse tracks, but is forbidden from Admin settings
	treq := wanReq("GET", "/api/v2/web/tracks", nil)
	for _, c := range cookies {
		treq.AddCookie(c)
	}
	trec := httptest.NewRecorder()
	handler.ServeHTTP(trec, treq)
	if trec.Code != http.StatusOK {
		t.Fatalf("expected Alice to browse tracks, got %d", trec.Code)
	}

	areq := wanReq("GET", "/api/v2/admin/settings", nil)
	for _, c := range cookies {
		areq.AddCookie(c)
	}
	arec := httptest.NewRecorder()
	handler.ServeHTTP(arec, areq)
	if arec.Code != http.StatusForbidden {
		t.Fatalf("expected 403 for regular user on admin settings, got %d", arec.Code)
	}

	// 4. URL-only Radio DJ Streaming Player (/radio/<token> + /api/public/radio/<token>/now + /stream/dj/<token>.m3u)
	// Without token on WAN (default mode is "token"), /radio and /stream/dj.mp3 must be blocked
	noTokRadio := httptest.NewRecorder()
	handler.ServeHTTP(noTokRadio, wanReq("GET", "/radio", nil))
	if noTokRadio.Code != http.StatusForbidden {
		t.Fatalf("expected 403 for /radio without token on WAN, got %d", noTokRadio.Code)
	}

	noTokStream := httptest.NewRecorder()
	handler.ServeHTTP(noTokStream, wanReq("GET", "/stream/dj.mp3", nil))
	if noTokStream.Code != http.StatusForbidden {
		t.Fatalf("expected 403 for /stream/dj.mp3 without token on WAN, got %d", noTokStream.Code)
	}

	// With valid Radio DJ share token: zero login required!
	radioTok := cfg.Remote.RadioDJShareToken
	okRadio := httptest.NewRecorder()
	handler.ServeHTTP(okRadio, wanReq("GET", "/radio/"+radioTok, nil))
	if okRadio.Code != http.StatusOK || !strings.Contains(okRadio.Body.String(), "/stream/dj/"+radioTok+".mp3") {
		t.Fatalf("expected tokenized radio player HTML, got %d", okRadio.Code)
	}

	okMeta := httptest.NewRecorder()
	handler.ServeHTTP(okMeta, wanReq("GET", "/api/public/radio/"+radioTok+"/now", nil))
	if okMeta.Code != http.StatusOK || !strings.Contains(okMeta.Body.String(), `"stationName"`) {
		t.Fatalf("expected public radio metadata JSON, got %d %s", okMeta.Code, okMeta.Body.String())
	}

	okM3U := httptest.NewRecorder()
	handler.ServeHTTP(okM3U, wanReq("GET", "/stream/dj/"+radioTok+".m3u", nil))
	if okM3U.Code != http.StatusOK || !strings.Contains(okM3U.Body.String(), "https://echo.example.com/stream/dj/"+radioTok+".mp3") {
		t.Fatalf("expected single-domain HTTPS M3U playlist, got %d %s", okM3U.Code, okM3U.Body.String())
	}

	// 5. Player via URL (/player/<token>) sets scoped player cookie -> can browse tracks, cannot hit admin settings or mutate ratings
	plTok := cfg.Remote.PlayerShareToken
	plRec := httptest.NewRecorder()
	handler.ServeHTTP(plRec, wanReq("GET", "/player/"+plTok, nil))
	if plRec.Code != http.StatusOK || !strings.Contains(plRec.Body.String(), `VIEW_MODE = "player"`) {
		t.Fatalf("expected player-mode Web UI, got %d", plRec.Code)
	}
	plCookies := plRec.Result().Cookies()
	if len(plCookies) == 0 {
		t.Fatal("expected scoped player session cookie")
	}

	plTracksReq := wanReq("GET", "/api/v2/web/tracks", nil)
	for _, c := range plCookies {
		plTracksReq.AddCookie(c)
	}
	plTracksRec := httptest.NewRecorder()
	handler.ServeHTTP(plTracksRec, plTracksReq)
	if plTracksRec.Code != http.StatusOK {
		t.Fatalf("expected player-URL session to browse tracks, got %d", plTracksRec.Code)
	}

	plRateReq := wanReq("POST", "/api/v2/web/rate", []byte(`{"trackId":"x","rating":5}`))
	for _, c := range plCookies {
		plRateReq.AddCookie(c)
	}
	plRateRec := httptest.NewRecorder()
	handler.ServeHTTP(plRateRec, plRateReq)
	if plRateRec.Code != http.StatusForbidden {
		t.Fatalf("expected player-URL session to be blocked from mutating ratings, got %d", plRateRec.Code)
	}

	// 6. Public Party Mode on the SAME single domain (/party)
	partyRec := httptest.NewRecorder()
	handler.ServeHTTP(partyRec, wanReq("GET", "/party", nil))
	if partyRec.Code != http.StatusOK || !strings.Contains(partyRec.Body.String(), "/api/party/") {
		t.Fatalf("expected public Party Mode Guest UI on /party, got %d", partyRec.Code)
	}

	// 7. Rotating Radio token immediately invalidates the old URL
	rotReq := wanReq("POST", "/api/v2/remote/tokens/rotate", []byte(`{"target":"radio"}`))
	rotReq.Header.Set("X-Echo-Token", cfg.PairingPIN)
	rotRec := httptest.NewRecorder()
	handler.ServeHTTP(rotRec, rotReq)
	if rotRec.Code != http.StatusOK {
		t.Fatalf("rotate token failed: %d", rotRec.Code)
	}
	oldRadioRec := httptest.NewRecorder()
	handler.ServeHTTP(oldRadioRec, wanReq("GET", "/radio/"+radioTok, nil))
	if oldRadioRec.Code != http.StatusForbidden {
		t.Fatalf("expected old radio token to be rejected after rotation, got %d", oldRadioRec.Code)
	}
}
