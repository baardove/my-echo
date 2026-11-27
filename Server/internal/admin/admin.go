package admin

import (
	_ "embed"
	"fmt"
	"net/http"
	"net/url"
	"strings"

	"github.com/baardove/my-echo/server/internal/auth"
	"github.com/baardove/my-echo/server/internal/config"
	"github.com/baardove/my-echo/server/internal/db"
	"github.com/baardove/my-echo/server/internal/indexer"
	"github.com/baardove/my-echo/server/internal/party"
)

//go:embed icon.png
var appIconPNG []byte

//go:embed webui.html
var webUIHTML []byte

//go:embed radio_player.html
var radioPlayerHTML []byte

// Re-export legacy auth helpers so existing callers keep compiling cleanly.
const SessionCookieName = auth.SessionCookieName

func SessionCookieValue(pin string) string {
	return auth.LegacyPINCookieValue(pin)
}

func HasValidSessionCookie(r *http.Request, pin string) bool {
	c, err := r.Cookie(SessionCookieName)
	if err != nil || c == nil || c.Value == "" {
		return false
	}
	return c.Value == auth.LegacyPINCookieValue(pin)
}

func IsLANRequest(r *http.Request) bool {
	return auth.IsLANRequest(r)
}

type Handler struct {
	cfg   *config.Config
	store *db.Store
	idx   *indexer.Indexer
	party *party.Engine
}

func NewHandler(cfg *config.Config, store *db.Store, idx *indexer.Indexer, partyEngine *party.Engine) *Handler {
	return &Handler{cfg: cfg, store: store, idx: idx, party: partyEngine}
}

func (h *Handler) ServeIcon(w http.ResponseWriter, r *http.Request) {
	w.Header().Set("Content-Type", "image/png")
	w.Header().Set("Cache-Control", "public, max-age=86400")
	_, _ = w.Write(appIconPNG)
}

// ServeHTTP handles /, /admin, /admin/, /login, /u/<username>, and icon assets.
func (h *Handler) ServeHTTP(w http.ResponseWriter, r *http.Request) {
	switch r.URL.Path {
	case "/icon.png", "/favicon.ico", "/apple-touch-icon.png":
		h.ServeIcon(w, r)
		return
	case "/login", "/login/":
		prefill := strings.TrimSpace(r.URL.Query().Get("u"))
		nextURL := sanitizeNextPath(r.URL.Query().Get("next"))
		h.RenderLoginPage(w, r, prefill, nextURL)
		return
	}

	if strings.HasPrefix(r.URL.Path, "/u/") {
		uname := strings.Trim(strings.TrimPrefix(r.URL.Path, "/u/"), "/")
		if uname != "" && !strings.Contains(uname, "/") {
			h.RenderLoginPage(w, r, uname, "/")
			return
		}
	}

	principal := auth.ResolvePrincipal(r, h.cfg, h.store)
	isLAN := auth.IsLANRequest(r)

	// Remote security guardrail: when accessed from WAN (Cloudflare Tunnel / remote),
	// require user login or Pairing PIN before serving the Web App.
	if !isLAN && h.cfg.Remote.RequirePINOnRemote && !principal.Authenticated {
		nextURL := sanitizeNextPath(r.URL.RequestURI())
		h.RenderLoginPage(w, r, "", nextURL)
		return
	}

	// If accessed directly on LAN without an explicit user cookie, treat as local admin.
	if isLAN && !principal.Authenticated {
		principal = auth.Principal{
			Authenticated: true,
			Kind:          "lan",
			Username:      "local",
			DisplayName:   "Local Admin",
			Role:          auth.RoleAdmin,
			IsLAN:         true,
		}
	}

	// If a scoped player-only cookie visits /admin, send them to /player.
	viewMode := "full"
	if principal.Role == auth.RolePlayer {
		viewMode = "player"
	}

	h.RenderWebApp(w, r, principal, viewMode)
}

// RenderWebApp serves the main Web App HTML in either "full" (admin/user) or "player" mode.
func (h *Handler) RenderWebApp(w http.ResponseWriter, r *http.Request, principal auth.Principal, viewMode string) {
	if viewMode == "" {
		viewMode = "full"
	}
	// Never embed raw Pairing PIN in HTML for remote or non-admin sessions (cookie auth handles API calls).
	pinForHTML := ""
	if principal.IsLAN && principal.IsAdmin() && viewMode == "full" {
		pinForHTML = h.cfg.PairingPIN
	}
	displayName := principal.DisplayName
	if displayName == "" {
		displayName = principal.Username
	}
	isRemoteStr := "false"
	if !principal.IsLAN {
		isRemoteStr = "true"
	}

	html := string(webUIHTML)
	replacer := strings.NewReplacer(
		"__ECHO_SERVER_NAME__", htmlEscape(h.cfg.ServerName),
		"__ECHO_PAIRING_PIN__", htmlEscape(pinForHTML),
		"__ECHO_HOST__", htmlEscape(h.cfg.EffectiveAdvertiseHost()),
		"__ECHO_API_PORT__", intToStr(h.cfg.APIPort),
		"__ECHO_PARTY_PORT__", intToStr(h.cfg.PartyHTTPPort),
		"__ECHO_PARTY_HTTPS_PORT__", intToStr(h.cfg.PartyHTTPSPort),
		"__ECHO_USER_ROLE__", htmlEscape(principal.Role),
		"__ECHO_USER_NAME__", htmlEscape(displayName),
		"__ECHO_AUTH_KIND__", htmlEscape(principal.Kind),
		"__ECHO_VIEW_MODE__", htmlEscape(viewMode),
		"__ECHO_IS_REMOTE__", isRemoteStr,
	)
	w.Header().Set("Content-Type", "text/html; charset=utf-8")
	w.Header().Set("Cache-Control", "no-store")
	_, _ = w.Write([]byte(replacer.Replace(html)))
}

// RenderRadioPlayer serves the dedicated zero-clutter URL-only Radio DJ Streaming Player.
func (h *Handler) RenderRadioPlayer(w http.ResponseWriter, r *http.Request, shareToken string) {
	station := strings.TrimSpace(h.cfg.DJ.RadioStationName)
	if station == "" {
		station = "Echo FM"
	}
	streamURL := "/stream/dj.mp3"
	m3uURL := "/stream/dj.m3u"
	metaURL := "/api/public/radio/now"
	artBase := "/api/public/radio/artwork/"
	if tok := strings.TrimSpace(shareToken); tok != "" {
		escTok := url.PathEscape(tok)
		streamURL = "/stream/dj/" + escTok + ".mp3"
		m3uURL = "/stream/dj/" + escTok + ".m3u"
		metaURL = "/api/public/radio/" + escTok + "/now"
		artBase = "/api/public/radio/" + escTok + "/artwork/"
	}

	replacer := strings.NewReplacer(
		"__RADIO_SERVER_NAME__", htmlEscape(h.cfg.ServerName),
		"__RADIO_STATION_NAME__", htmlEscape(station),
		"__RADIO_STREAM_URL__", htmlEscape(streamURL),
		"__RADIO_M3U_URL__", htmlEscape(m3uURL),
		"__RADIO_META_URL__", htmlEscape(metaURL),
		"__RADIO_ART_BASE__", htmlEscape(artBase),
	)
	w.Header().Set("Content-Type", "text/html; charset=utf-8")
	w.Header().Set("Cache-Control", "no-store")
	_, _ = w.Write([]byte(replacer.Replace(string(radioPlayerHTML))))
}

// RenderLoginPage renders the remote/user login page supporting Username + Password and optional Admin PIN fallback.
func (h *Handler) RenderLoginPage(w http.ResponseWriter, r *http.Request, prefillUsername, nextURL string) {
	allowUser := h.cfg.Remote.AllowUserLogin
	allowPIN := h.cfg.Remote.AllowPINLogin
	if !allowUser && !allowPIN {
		allowUser = true
		allowPIN = true
	}
	hasUsers := false
	if h.store != nil {
		if users, err := h.store.ListUsers(); err == nil {
			for _, u := range users {
				if u.Enabled {
					hasUsers = true
					break
				}
			}
		}
	}
	defaultTab := "user"
	if !allowUser || (prefillUsername == "" && !hasUsers && allowPIN) {
		defaultTab = "pin"
	}
	if nextURL == "" {
		nextURL = "/"
	}

	w.Header().Set("Content-Type", "text/html; charset=utf-8")
	w.Header().Set("Cache-Control", "no-store")
	_, _ = w.Write([]byte(renderRemoteLoginHTML(h.cfg.ServerName, prefillUsername, nextURL, allowUser, allowPIN, defaultTab)))
}

func renderRemoteLoginHTML(serverName, prefillUser, nextURL string, allowUser, allowPIN bool, defaultTab string) string {
	tabsHTML := ""
	if allowUser && allowPIN {
		tabsHTML = `<div class="tabs">
      <button type="button" id="tabUser" class="tab" onclick="setMode('user')">User Login</button>
      <button type="button" id="tabPIN" class="tab" onclick="setMode('pin')">Admin PIN</button>
    </div>`
	}
	userFormClass := ""
	pinFormClass := ""
	if !allowUser {
		userFormClass = "hidden"
	}
	if !allowPIN {
		pinFormClass = "hidden"
	}
	return fmt.Sprintf(`<!DOCTYPE html>
<html lang="en">
<head>
<meta charset="utf-8" />
<meta name="viewport" content="width=device-width, initial-scale=1" />
<title>Sign In · %s</title>
<link rel="icon" type="image/png" href="/icon.png" />
<style>
  body { margin:0; min-height:100vh; display:flex; align-items:center; justify-content:center; background:radial-gradient(circle at 50%% 15%%, #0f1628 0%%, #050608 65%%); color:#fff; font-family:-apple-system,BlinkMacSystemFont,"Segoe UI",Roboto,sans-serif; padding:20px; }
  .box { width:100%%; max-width:380px; background:#0d1018; border:1px solid rgba(20,241,149,0.32); border-radius:12px; padding:24px; text-align:center; box-shadow:0 24px 60px rgba(0,0,0,0.55); }
  img { width:56px; height:56px; border-radius:10px; margin-bottom:10px; }
  h1 { margin:0 0 4px; font-size:19px; font-weight:800; }
  p { margin:0 0 16px; font-size:12.5px; color:rgba(255,255,255,0.65); }
  .tabs { display:grid; grid-template-columns:1fr 1fr; gap:6px; margin-bottom:14px; background:#07090f; padding:4px; border-radius:8px; border:1px solid rgba(255,255,255,0.08); }
  .tab { border:none; border-radius:6px; padding:8px; background:transparent; color:rgba(255,255,255,0.65); font-size:12.5px; font-weight:700; cursor:pointer; }
  .tab.active { background:rgba(20,241,149,0.16); color:#14F195; }
  .field { text-align:left; margin-bottom:10px; }
  .field label { display:block; font-size:11px; font-weight:700; color:rgba(255,255,255,0.62); text-transform:uppercase; letter-spacing:0.6px; margin-bottom:4px; }
  input { width:100%%; box-sizing:border-box; background:#050608; color:#fff; border:1px solid rgba(76,217,255,0.3); border-radius:7px; padding:11px 12px; font-size:14px; outline:none; }
  input:focus { border-color:#14F195; }
  input.pin-input { font-size:21px; text-align:center; letter-spacing:6px; font-family:ui-monospace,monospace; }
  button.submit-btn { width:100%%; margin-top:8px; border:none; border-radius:7px; padding:11px; background:#14F195; color:#04150d; font-weight:800; font-size:14px; cursor:pointer; }
  button.submit-btn:hover { filter:brightness(1.06); }
  .err { color:#FF5560; font-size:12px; margin-top:10px; min-height:16px; }
  .hidden { display:none !important; }
</style>
</head>
<body>
  <div class="box">
    <img src="/icon.png" alt="My Echo" />
    <h1>%s</h1>
    <p id="subtitle">Sign in for remote access to your My Echo music server.</p>
    %s
    <form id="userForm" class="%s" onsubmit="return doUserLogin(event)">
      <div class="field">
        <label for="username">Username</label>
        <input id="username" type="text" autocomplete="username" value="%s" placeholder="Enter username" required />
      </div>
      <div class="field">
        <label for="password">Password</label>
        <input id="password" type="password" autocomplete="current-password" placeholder="••••••••" required />
      </div>
      <button class="submit-btn" type="submit">Sign In</button>
    </form>
    <form id="pinForm" class="%s" onsubmit="return doPINLogin(event)">
      <div class="field">
        <label for="pin">6-Digit Admin Pairing PIN</label>
        <input id="pin" class="pin-input" type="password" inputmode="numeric" autocomplete="one-time-code" placeholder="••••••" required />
      </div>
      <button class="submit-btn" type="submit">Unlock with PIN</button>
    </form>
    <div class="err" id="err"></div>
  </div>
  <script>
    const NEXT_URL = %q;
    function setMode(mode) {
      const uf = document.getElementById("userForm");
      const pf = document.getElementById("pinForm");
      const tu = document.getElementById("tabUser");
      const tp = document.getElementById("tabPIN");
      document.getElementById("err").textContent = "";
      if (mode === "pin") {
        uf.classList.add("hidden");
        pf.classList.remove("hidden");
        if (tu) tu.classList.remove("active");
        if (tp) tp.classList.add("active");
        document.getElementById("pin")?.focus();
      } else {
        pf.classList.add("hidden");
        uf.classList.remove("hidden");
        if (tp) tp.classList.remove("active");
        if (tu) tu.classList.add("active");
        const uEl = document.getElementById("username");
        if (uEl && uEl.value) document.getElementById("password")?.focus();
        else uEl?.focus();
      }
    }
    setMode(%q);

    async function doUserLogin(e) {
      e.preventDefault();
      const err = document.getElementById("err");
      err.textContent = "";
      const res = await fetch("/api/v2/auth/login", {
        method: "POST",
        headers: { "Content-Type": "application/json" },
        body: JSON.stringify({
          username: document.getElementById("username").value.trim(),
          password: document.getElementById("password").value
        })
      });
      const d = await res.json().catch(() => ({}));
      if (res.ok && d.ok) { location.href = NEXT_URL || "/"; return false; }
      err.textContent = d.error || "Invalid username or password";
      return false;
    }

    async function doPINLogin(e) {
      e.preventDefault();
      const err = document.getElementById("err");
      err.textContent = "";
      const res = await fetch("/api/v2/auth/login", {
        method: "POST",
        headers: { "Content-Type": "application/json" },
        body: JSON.stringify({ pin: document.getElementById("pin").value.trim() })
      });
      const d = await res.json().catch(() => ({}));
      if (res.ok && d.ok) { location.href = NEXT_URL || "/"; return false; }
      err.textContent = d.error || "Invalid PIN";
      return false;
    }
  </script>
</body>
</html>`, htmlEscape(serverName), htmlEscape(serverName), tabsHTML, userFormClass, htmlEscape(prefillUser), pinFormClass, nextURL, defaultTab)
}

func sanitizeNextPath(raw string) string {
	raw = strings.TrimSpace(raw)
	if raw == "" || !strings.HasPrefix(raw, "/") || strings.HasPrefix(raw, "//") || strings.HasPrefix(raw, "/login") {
		return "/"
	}
	return raw
}

func htmlEscape(s string) string {
	return strings.NewReplacer("&", "&amp;", "<", "&lt;", ">", "&gt;", `"`, "&quot;", "'", "&#39;").Replace(s)
}

func intToStr(n int) string {
	if n == 0 {
		return "0"
	}
	var digits [20]byte
	i := len(digits)
	neg := n < 0
	if neg {
		n = -n
	}
	for n > 0 {
		i--
		digits[i] = byte('0' + n%10)
		n /= 10
	}
	if neg {
		i--
		digits[i] = '-'
	}
	return string(digits[i:])
}
