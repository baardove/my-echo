package auth

import (
	"net/http"
	"net/http/httptest"
	"path/filepath"
	"testing"
	"time"

	"github.com/baardove/my-echo/server/internal/config"
	"github.com/baardove/my-echo/server/internal/db"
)

func TestPasswordHashAndVerify(t *testing.T) {
	hash, err := HashPassword("s3cr3t-pass!")
	if err != nil {
		t.Fatalf("HashPassword failed: %v", err)
	}
	if !VerifyPassword("s3cr3t-pass!", hash) {
		t.Fatal("expected VerifyPassword to succeed for matching password")
	}
	if VerifyPassword("wrong-pass", hash) {
		t.Fatal("expected VerifyPassword to reject wrong password")
	}
	if _, err := HashPassword("abc"); err == nil {
		t.Fatal("expected short password (<4 chars) to fail")
	}
}

func TestValidateUsername(t *testing.T) {
	if _, err := ValidateUsername("alex_99"); err != nil {
		t.Fatalf("expected valid username: %v", err)
	}
	if _, err := ValidateUsername("bad user!"); err == nil {
		t.Fatal("expected invalid username with spaces/symbols to fail")
	}
}

func TestIsLANRequestVsCloudflareWAN(t *testing.T) {
	lanReq := httptest.NewRequest("GET", "/", nil)
	lanReq.RemoteAddr = "192.168.1.42:54321"
	if !IsLANRequest(lanReq) {
		t.Fatal("expected RFC1918 direct request to be LAN")
	}

	cfReq := httptest.NewRequest("GET", "/", nil)
	cfReq.RemoteAddr = "127.0.0.1:54321"
	cfReq.Header.Set("CF-Connecting-IP", "84.215.10.20")
	if IsLANRequest(cfReq) {
		t.Fatal("expected Cloudflare-proxied request to be WAN (not LAN)")
	}
}

func TestUserSessionRevocation(t *testing.T) {
	dir := t.TempDir()
	store, err := db.Open(filepath.Join(dir, "test.sqlite"))
	if err != nil {
		t.Fatalf("db.Open: %v", err)
	}
	defer store.Close()

	cfg := &config.Config{
		PairingPIN: "123456",
		Remote:     config.DefaultRemoteConfig(),
	}
	config.NormalizeRemoteConfig(&cfg.Remote)

	hash, _ := HashPassword("hello123")
	u := db.UserAccount{
		ID:           "u-1",
		Username:     "alex",
		DisplayName:  "Alex",
		PasswordHash: hash,
		Role:         RoleUser,
		Enabled:      true,
		TokenVersion: 1,
		CreatedAt:    time.Now().UTC(),
	}
	if err := store.CreateUser(u); err != nil {
		t.Fatalf("CreateUser: %v", err)
	}

	cookieVal := SignUserSession(cfg, u, time.Hour)
	req := httptest.NewRequest("GET", "/api/v2/web/tracks", nil)
	req.RemoteAddr = "127.0.0.1:12345"
	req.Header.Set("CF-Connecting-IP", "203.0.113.5")
	req.AddCookie(&http.Cookie{Name: SessionCookieName, Value: cookieVal})

	p := ResolvePrincipal(req, cfg, store)
	if !p.Authenticated || p.Role != RoleUser || p.Username != "alex" {
		t.Fatalf("unexpected principal: %+v", p)
	}

	// Changing password bumps token_version and must invalidate existing cookie immediately
	newHash, _ := HashPassword("newpass456")
	if err := store.UpdateUserPassword(u.ID, newHash); err != nil {
		t.Fatalf("UpdateUserPassword: %v", err)
	}
	p2 := ResolvePrincipal(req, cfg, store)
	if p2.Authenticated {
		t.Fatalf("expected old session to be revoked after password change, got %+v", p2)
	}
}
