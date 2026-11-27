package auth

import (
	"crypto/hmac"
	"crypto/pbkdf2"
	"crypto/rand"
	"crypto/sha256"
	"crypto/subtle"
	"encoding/base64"
	"encoding/hex"
	"encoding/json"
	"fmt"
	"net"
	"net/http"
	"strconv"
	"strings"
	"time"

	"github.com/baardove/my-echo/server/internal/config"
	"github.com/baardove/my-echo/server/internal/db"
)

const (
	SessionCookieName     = "echo_session"
	PartyAccessCookieName = "echo_party_access"

	RoleAdmin  = "admin"
	RoleUser   = "user"
	RolePlayer = "player"
	RoleRadio  = "radio"

	pbkdf2Iterations = 210_000
	pbkdf2KeyLen     = 32
)

// Principal describes the resolved caller identity and access level for a request.
type Principal struct {
	Authenticated bool   `json:"authenticated"`
	Kind          string `json:"kind"` // "lan" | "pin" | "user" | "player_url" | "public_player"
	UserID        string `json:"userId,omitempty"`
	Username      string `json:"username,omitempty"`
	DisplayName   string `json:"displayName,omitempty"`
	Role          string `json:"role"` // "admin" | "user" | "player" | ""
	IsLAN         bool   `json:"isLAN"`
}

func (p Principal) IsAdmin() bool {
	return p.Authenticated && p.Role == RoleAdmin
}

func (p Principal) IsUserOrAdmin() bool {
	return p.Authenticated && (p.Role == RoleAdmin || p.Role == RoleUser)
}

func (p Principal) CanPlay() bool {
	return p.Authenticated && (p.Role == RoleAdmin || p.Role == RoleUser || p.Role == RolePlayer)
}

type sessionClaims struct {
	Kind        string `json:"k"` // "user" | "pin" | "player"
	UserID      string `json:"uid,omitempty"`
	Username    string `json:"u,omitempty"`
	DisplayName string `json:"dn,omitempty"`
	Role        string `json:"r"`
	Ver         int    `json:"v,omitempty"`
	Exp         int64  `json:"exp"`
}

// HashPassword hashes a plaintext password with PBKDF2-HMAC-SHA256 and a random 16-byte salt.
func HashPassword(password string) (string, error) {
	if len(password) < 4 {
		return "", fmt.Errorf("password must be at least 4 characters")
	}
	salt := make([]byte, 16)
	if _, err := rand.Read(salt); err != nil {
		return "", err
	}
	dk, err := pbkdf2.Key(sha256.New, password, salt, pbkdf2Iterations, pbkdf2KeyLen)
	if err != nil {
		return "", err
	}
	return fmt.Sprintf("pbkdf2_sha256$%d$%s$%s", pbkdf2Iterations, hex.EncodeToString(salt), hex.EncodeToString(dk)), nil
}

// VerifyPassword compares a plaintext password against a stored PBKDF2 hash in constant time.
func VerifyPassword(password, encoded string) bool {
	parts := strings.Split(encoded, "$")
	if len(parts) != 4 || parts[0] != "pbkdf2_sha256" {
		return false
	}
	iters, err := strconv.Atoi(parts[1])
	if err != nil || iters < 10_000 || iters > 2_000_000 {
		return false
	}
	salt, err := hex.DecodeString(parts[2])
	if err != nil || len(salt) < 8 {
		return false
	}
	want, err := hex.DecodeString(parts[3])
	if err != nil || len(want) < 16 {
		return false
	}
	got, err := pbkdf2.Key(sha256.New, password, salt, iters, len(want))
	if err != nil {
		return false
	}
	return subtle.ConstantTimeCompare(got, want) == 1
}

// ValidateUsername checks that a username is clean and URL-safe.
func ValidateUsername(raw string) (string, error) {
	u := strings.TrimSpace(raw)
	if len(u) < 2 || len(u) > 32 {
		return "", fmt.Errorf("username must be 2–32 characters")
	}
	for _, r := range u {
		ok := (r >= 'a' && r <= 'z') || (r >= 'A' && r <= 'Z') || (r >= '0' && r <= '9') || r == '_' || r == '-' || r == '.'
		if !ok {
			return "", fmt.Errorf("username may only contain letters, numbers, '.', '-', or '_'")
		}
	}
	return u, nil
}

// SignUserSession builds a signed cookie value for an authenticated user account.
func SignUserSession(cfg *config.Config, u db.UserAccount, ttl time.Duration) string {
	name := strings.TrimSpace(u.DisplayName)
	if name == "" {
		name = u.Username
	}
	return signClaims(cfg.Remote.SessionSecret, sessionClaims{
		Kind:        "user",
		UserID:      u.ID,
		Username:    u.Username,
		DisplayName: name,
		Role:        u.Role,
		Ver:         u.TokenVersion,
		Exp:         time.Now().UTC().Add(ttl).Unix(),
	})
}

// SignPINSession builds a signed admin session cookie bound to the current PairingPIN.
func SignPINSession(cfg *config.Config, ttl time.Duration) string {
	return signClaims(cfg.Remote.SessionSecret+":"+cfg.PairingPIN, sessionClaims{
		Kind:        "pin",
		Username:    "admin",
		DisplayName: "Admin (PIN)",
		Role:        RoleAdmin,
		Exp:         time.Now().UTC().Add(ttl).Unix(),
	})
}

// SignPlayerURLSession builds a signed playback-only session cookie bound to the current PlayerShareToken.
func SignPlayerURLSession(cfg *config.Config, ttl time.Duration) string {
	return signClaims(cfg.Remote.SessionSecret+":"+cfg.Remote.PlayerShareToken, sessionClaims{
		Kind:        "player",
		Username:    "player",
		DisplayName: "Player Link",
		Role:        RolePlayer,
		Exp:         time.Now().UTC().Add(ttl).Unix(),
	})
}

// SignPartyAccessCookie signs a scoped Party access cookie bound to the current PartyShareToken.
func SignPartyAccessCookie(cfg *config.Config) string {
	mac := hmac.New(sha256.New, []byte(cfg.Remote.SessionSecret+":party:"+cfg.Remote.PartyShareToken))
	mac.Write([]byte("party-access-v1"))
	return hex.EncodeToString(mac.Sum(nil))
}

func HasValidPartyAccessCookie(r *http.Request, cfg *config.Config) bool {
	c, err := r.Cookie(PartyAccessCookieName)
	if err != nil || c == nil || c.Value == "" {
		return false
	}
	want := SignPartyAccessCookie(cfg)
	return hmac.Equal([]byte(c.Value), []byte(want))
}

// LegacyPINCookieValue preserves compatibility with existing echo_session cookies from previous versions.
func LegacyPINCookieValue(pin string) string {
	mac := hmac.New(sha256.New, []byte("my-echo-remote-session-v1:"+pin))
	mac.Write([]byte(pin))
	return hex.EncodeToString(mac.Sum(nil))
}

func signClaims(secret string, c sessionClaims) string {
	raw, _ := json.Marshal(c)
	payload := base64.RawURLEncoding.EncodeToString(raw)
	mac := hmac.New(sha256.New, []byte(secret))
	mac.Write([]byte(payload))
	sig := base64.RawURLEncoding.EncodeToString(mac.Sum(nil))
	return payload + "." + sig
}

func parseClaims(secret, cookieVal string) (sessionClaims, bool) {
	parts := strings.Split(cookieVal, ".")
	if len(parts) != 2 {
		return sessionClaims{}, false
	}
	mac := hmac.New(sha256.New, []byte(secret))
	mac.Write([]byte(parts[0]))
	wantSig := base64.RawURLEncoding.EncodeToString(mac.Sum(nil))
	if subtle.ConstantTimeCompare([]byte(parts[1]), []byte(wantSig)) != 1 {
		return sessionClaims{}, false
	}
	raw, err := base64.RawURLEncoding.DecodeString(parts[0])
	if err != nil {
		return sessionClaims{}, false
	}
	var c sessionClaims
	if err := json.Unmarshal(raw, &c); err != nil {
		return sessionClaims{}, false
	}
	if c.Exp > 0 && time.Now().UTC().Unix() > c.Exp {
		return sessionClaims{}, false
	}
	return c, true
}

// SetSessionCookie writes the HttpOnly echo_session cookie.
func SetSessionCookie(w http.ResponseWriter, r *http.Request, val string, maxAge int) {
	http.SetCookie(w, &http.Cookie{
		Name:     SessionCookieName,
		Value:    val,
		Path:     "/",
		HttpOnly: true,
		Secure:   IsHTTPSRequest(r),
		SameSite: http.SameSiteLaxMode,
		MaxAge:   maxAge,
	})
}

// ClearSessionCookie deletes the echo_session cookie.
func ClearSessionCookie(w http.ResponseWriter, r *http.Request) {
	http.SetCookie(w, &http.Cookie{
		Name:     SessionCookieName,
		Value:    "",
		Path:     "/",
		HttpOnly: true,
		Secure:   IsHTTPSRequest(r),
		SameSite: http.SameSiteLaxMode,
		MaxAge:   -1,
	})
}

// SetPartyAccessCookie writes the HttpOnly scoped Party access cookie.
func SetPartyAccessCookie(w http.ResponseWriter, r *http.Request, cfg *config.Config) {
	http.SetCookie(w, &http.Cookie{
		Name:     PartyAccessCookieName,
		Value:    SignPartyAccessCookie(cfg),
		Path:     "/",
		HttpOnly: true,
		Secure:   IsHTTPSRequest(r),
		SameSite: http.SameSiteLaxMode,
		MaxAge:   7 * 86400,
	})
}

// ResolvePrincipal resolves the caller identity from headers, query tokens, or signed session cookies.
func ResolvePrincipal(r *http.Request, cfg *config.Config, store *db.Store) Principal {
	isLAN := IsLANRequest(r)

	// 1. Explicit API token via header or query string (native Mac/iOS/tvOS apps + player share token)
	tok := strings.TrimSpace(r.Header.Get("X-Echo-Token"))
	if tok == "" {
		tok = strings.TrimSpace(r.URL.Query().Get("token"))
	}
	if tok != "" {
		if subtle.ConstantTimeCompare([]byte(tok), []byte(cfg.PairingPIN)) == 1 {
			return Principal{
				Authenticated: true,
				Kind:          "pin",
				Username:      "admin",
				DisplayName:   "Admin (PIN)",
				Role:          RoleAdmin,
				IsLAN:         isLAN,
			}
		}
		if (cfg.Remote.PlayerURLAccess == config.RemoteAccessToken || cfg.Remote.PlayerURLAccess == config.RemoteAccessPublic) &&
			cfg.Remote.PlayerShareToken != "" &&
			subtle.ConstantTimeCompare([]byte(tok), []byte(cfg.Remote.PlayerShareToken)) == 1 {
			return Principal{
				Authenticated: true,
				Kind:          "player_url",
				Username:      "player",
				DisplayName:   "Player Link",
				Role:          RolePlayer,
				IsLAN:         isLAN,
			}
		}
	}

	// 2. Signed session cookie
	if c, err := r.Cookie(SessionCookieName); err == nil && c != nil && c.Value != "" {
		// 2a. User session
		if cl, ok := parseClaims(cfg.Remote.SessionSecret, c.Value); ok && cl.Kind == "user" {
			if store != nil {
				if u, uerr := store.GetUserByID(cl.UserID); uerr == nil && u.Enabled && u.TokenVersion == cl.Ver {
					dn := strings.TrimSpace(u.DisplayName)
					if dn == "" {
						dn = u.Username
					}
					role := u.Role
					if role != RoleAdmin {
						role = RoleUser
					}
					return Principal{
						Authenticated: true,
						Kind:          "user",
						UserID:        u.ID,
						Username:      u.Username,
						DisplayName:   dn,
						Role:          role,
						IsLAN:         isLAN,
					}
				}
			}
		}
		// 2b. PIN session
		if cl, ok := parseClaims(cfg.Remote.SessionSecret+":"+cfg.PairingPIN, c.Value); ok && cl.Kind == "pin" {
			return Principal{
				Authenticated: true,
				Kind:          "pin",
				Username:      "admin",
				DisplayName:   "Admin (PIN)",
				Role:          RoleAdmin,
				IsLAN:         isLAN,
			}
		}
		// 2c. Scoped Player URL session (only valid while PlayerURLAccess allows token or public)
		if (cfg.Remote.PlayerURLAccess == config.RemoteAccessToken || cfg.Remote.PlayerURLAccess == config.RemoteAccessPublic) &&
			cfg.Remote.PlayerShareToken != "" {
			if cl, ok := parseClaims(cfg.Remote.SessionSecret+":"+cfg.Remote.PlayerShareToken, c.Value); ok && cl.Kind == "player" {
				return Principal{
					Authenticated: true,
					Kind:          "player_url",
					Username:      "player",
					DisplayName:   "Player Link",
					Role:          RolePlayer,
					IsLAN:         isLAN,
				}
			}
		}
		// 2d. Legacy PIN session cookie
		if hmac.Equal([]byte(c.Value), []byte(LegacyPINCookieValue(cfg.PairingPIN))) {
			return Principal{
				Authenticated: true,
				Kind:          "pin",
				Username:      "admin",
				DisplayName:   "Admin (PIN)",
				Role:          RoleAdmin,
				IsLAN:         isLAN,
			}
		}
	}

	return Principal{Authenticated: false, IsLAN: isLAN}
}

// ConstantTimeTokenMatch safely compares an incoming share token against an expected token.
func ConstantTimeTokenMatch(got, want string) bool {
	got = strings.TrimSpace(got)
	want = strings.TrimSpace(want)
	if got == "" || want == "" {
		return false
	}
	return subtle.ConstantTimeCompare([]byte(got), []byte(want)) == 1
}

// IsHTTPSRequest reports whether the request arrived via TLS or an HTTPS reverse proxy (Cloudflare).
func IsHTTPSRequest(r *http.Request) bool {
	if r.TLS != nil {
		return true
	}
	if strings.EqualFold(strings.TrimSpace(r.Header.Get("X-Forwarded-Proto")), "https") {
		return true
	}
	if cfv := strings.ToLower(strings.TrimSpace(r.Header.Get("CF-Visitor"))); strings.Contains(cfv, `"https"`) {
		return true
	}
	return false
}

// IsLANRequest returns true when the request originated directly from a local/private network
// (RFC1918, loopback, link-local, or Tailscale CGNAT) and was NOT proxied from the public internet
// (e.g. Cloudflare Tunnel CF-Connecting-IP or public X-Forwarded-For).
func IsLANRequest(r *http.Request) bool {
	if strings.TrimSpace(r.Header.Get("CF-Connecting-IP")) != "" {
		return false
	}
	if xff := strings.TrimSpace(r.Header.Get("X-Forwarded-For")); xff != "" {
		first := strings.TrimSpace(strings.Split(xff, ",")[0])
		if ip := net.ParseIP(first); ip != nil && !isPrivateIP(ip) {
			return false
		}
	}
	host := r.RemoteAddr
	if h, _, err := net.SplitHostPort(r.RemoteAddr); err == nil {
		host = h
	}
	ip := net.ParseIP(strings.Trim(host, "[]"))
	if ip == nil {
		return false
	}
	return isPrivateIP(ip)
}

func isPrivateIP(ip net.IP) bool {
	if ip.IsLoopback() || ip.IsPrivate() || ip.IsLinkLocalUnicast() {
		return true
	}
	// Tailscale CGNAT 100.64.0.0/10
	if v4 := ip.To4(); v4 != nil && v4[0] == 100 && v4[1] >= 64 && v4[1] <= 127 {
		return true
	}
	return false
}
