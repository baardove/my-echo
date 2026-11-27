package api

import (
	"encoding/json"
	"fmt"
	"io"
	"net"
	"net/http"
	"net/url"
	"strings"
	"time"

	"github.com/baardove/my-echo/server/internal/artwork"
	"github.com/baardove/my-echo/server/internal/auth"
	"github.com/baardove/my-echo/server/internal/config"
	"github.com/baardove/my-echo/server/internal/db"
	"github.com/google/uuid"
)

// --- Auth: Current Session & Sign Out ---

func (s *Server) handleAuthMe(w http.ResponseWriter, r *http.Request) {
	p := auth.ResolvePrincipal(r, s.cfg, s.store)
	if !p.Authenticated && p.IsLAN {
		p = auth.Principal{
			Authenticated: true,
			Kind:          "lan",
			Username:      "local",
			DisplayName:   "Local Admin",
			Role:          auth.RoleAdmin,
			IsLAN:         true,
		}
	}
	writeJSON(w, http.StatusOK, map[string]any{
		"ok":        true,
		"principal": p,
	})
}

func (s *Server) handleAuthLogout(w http.ResponseWriter, r *http.Request) {
	if r.Method != http.MethodPost {
		writeJSON(w, http.StatusMethodNotAllowed, map[string]string{"error": "POST required"})
		return
	}
	auth.ClearSessionCookie(w, r)
	writeJSON(w, http.StatusOK, map[string]any{"ok": true})
}

// --- Admin User Management (/api/v2/users) ---

func (s *Server) handleUsers(w http.ResponseWriter, r *http.Request) {
	switch r.Method {
	case http.MethodGet:
		users, err := s.store.ListUsers()
		if err != nil {
			writeJSON(w, http.StatusInternalServerError, map[string]string{"error": err.Error()})
			return
		}
		base := s.activePublicBaseURL(r)
		type userDTO struct {
			db.UserAccount
			LoginURL string `json:"loginURL,omitempty"`
		}
		out := make([]userDTO, 0, len(users))
		for _, u := range users {
			loginURL := ""
			if base != "" {
				loginURL = base + "/u/" + url.PathEscape(u.Username)
			}
			out = append(out, userDTO{UserAccount: u, LoginURL: loginURL})
		}
		writeJSON(w, http.StatusOK, map[string]any{
			"ok":            true,
			"users":         out,
			"publicBaseURL": base,
		})

	case http.MethodPost:
		var req struct {
			Username    string `json:"username"`
			DisplayName string `json:"displayName"`
			Password    string `json:"password"`
			Role        string `json:"role"` // "admin" | "user"
		}
		if err := json.NewDecoder(io.LimitReader(r.Body, 16_384)).Decode(&req); err != nil {
			writeJSON(w, http.StatusBadRequest, map[string]string{"error": "Invalid JSON"})
			return
		}
		uname, err := auth.ValidateUsername(req.Username)
		if err != nil {
			writeJSON(w, http.StatusBadRequest, map[string]string{"error": err.Error()})
			return
		}
		hash, err := auth.HashPassword(req.Password)
		if err != nil {
			writeJSON(w, http.StatusBadRequest, map[string]string{"error": err.Error()})
			return
		}
		role := strings.ToLower(strings.TrimSpace(req.Role))
		if role != auth.RoleAdmin {
			role = auth.RoleUser
		}
		disp := strings.TrimSpace(req.DisplayName)
		if disp == "" {
			disp = uname
		}
		u := db.UserAccount{
			ID:           uuid.NewString(),
			Username:     uname,
			DisplayName:  disp,
			PasswordHash: hash,
			Role:         role,
			Enabled:      true,
			TokenVersion: 1,
			CreatedAt:    time.Now().UTC(),
		}
		if err := s.store.CreateUser(u); err != nil {
			if strings.Contains(strings.ToLower(err.Error()), "unique") {
				writeJSON(w, http.StatusConflict, map[string]string{"error": "Username already exists"})
				return
			}
			writeJSON(w, http.StatusInternalServerError, map[string]string{"error": err.Error()})
			return
		}
		writeJSON(w, http.StatusOK, map[string]any{"ok": true, "user": u})

	case http.MethodDelete:
		id := strings.TrimSpace(r.URL.Query().Get("id"))
		if id == "" {
			writeJSON(w, http.StatusBadRequest, map[string]string{"error": "Missing user id"})
			return
		}
		if err := s.store.DeleteUser(id); err != nil {
			writeJSON(w, http.StatusNotFound, map[string]string{"error": err.Error()})
			return
		}
		writeJSON(w, http.StatusOK, map[string]any{"ok": true})

	default:
		writeJSON(w, http.StatusMethodNotAllowed, map[string]string{"error": "GET, POST, or DELETE required"})
	}
}

func (s *Server) handleUserUpdate(w http.ResponseWriter, r *http.Request) {
	if r.Method != http.MethodPost {
		writeJSON(w, http.StatusMethodNotAllowed, map[string]string{"error": "POST required"})
		return
	}
	var req struct {
		ID          string  `json:"id"`
		DisplayName *string `json:"displayName"`
		Role        *string `json:"role"`
		Enabled     *bool   `json:"enabled"`
		Password    *string `json:"password"`
	}
	if err := json.NewDecoder(io.LimitReader(r.Body, 16_384)).Decode(&req); err != nil {
		writeJSON(w, http.StatusBadRequest, map[string]string{"error": "Invalid JSON"})
		return
	}
	cur, err := s.store.GetUserByID(req.ID)
	if err != nil {
		writeJSON(w, http.StatusNotFound, map[string]string{"error": "User not found"})
		return
	}
	disp := cur.DisplayName
	if req.DisplayName != nil {
		disp = strings.TrimSpace(*req.DisplayName)
	}
	role := cur.Role
	bump := false
	if req.Role != nil {
		nr := strings.ToLower(strings.TrimSpace(*req.Role))
		if nr != auth.RoleAdmin {
			nr = auth.RoleUser
		}
		if nr != cur.Role {
			role = nr
			bump = true
		}
	}
	enabled := cur.Enabled
	if req.Enabled != nil {
		if *req.Enabled != cur.Enabled {
			enabled = *req.Enabled
			bump = true
		}
	}
	if err := s.store.UpdateUser(cur.ID, disp, role, enabled, bump); err != nil {
		writeJSON(w, http.StatusInternalServerError, map[string]string{"error": err.Error()})
		return
	}
	if req.Password != nil && strings.TrimSpace(*req.Password) != "" {
		hash, err := auth.HashPassword(*req.Password)
		if err != nil {
			writeJSON(w, http.StatusBadRequest, map[string]string{"error": err.Error()})
			return
		}
		if err := s.store.UpdateUserPassword(cur.ID, hash); err != nil {
			writeJSON(w, http.StatusInternalServerError, map[string]string{"error": err.Error()})
			return
		}
	}
	updated, _ := s.store.GetUserByID(cur.ID)
	writeJSON(w, http.StatusOK, map[string]any{"ok": true, "user": updated})
}

// --- Rotate URL-Only Share Tokens (/api/v2/remote/tokens/rotate) ---

func (s *Server) handleRemoteRotateToken(w http.ResponseWriter, r *http.Request) {
	if r.Method != http.MethodPost {
		writeJSON(w, http.StatusMethodNotAllowed, map[string]string{"error": "POST required"})
		return
	}
	var req struct {
		Target string `json:"target"` // "player" | "radio" | "party" | "all"
	}
	if err := json.NewDecoder(io.LimitReader(r.Body, 4096)).Decode(&req); err != nil {
		writeJSON(w, http.StatusBadRequest, map[string]string{"error": "Invalid JSON"})
		return
	}
	switch strings.ToLower(strings.TrimSpace(req.Target)) {
	case "player":
		s.cfg.Remote.PlayerShareToken = config.GenerateURLToken(18)
	case "radio":
		s.cfg.Remote.RadioDJShareToken = config.GenerateURLToken(18)
	case "party":
		s.cfg.Remote.PartyShareToken = config.GenerateURLToken(18)
	case "all":
		s.cfg.Remote.PlayerShareToken = config.GenerateURLToken(18)
		s.cfg.Remote.RadioDJShareToken = config.GenerateURLToken(18)
		s.cfg.Remote.PartyShareToken = config.GenerateURLToken(18)
	default:
		writeJSON(w, http.StatusBadRequest, map[string]string{"error": "Unknown target (expected player, radio, party, or all)"})
		return
	}
	_ = s.cfg.Save()
	writeJSON(w, http.StatusOK, map[string]any{
		"ok":   true,
		"urls": s.buildRemoteURLs(r),
	})
}

// --- Single-Domain URL Computation ---

func isLikelyPublicHostname(rawHost string) bool {
	h := strings.TrimSpace(rawHost)
	if h == "" {
		return false
	}
	if hostOnly, _, err := net.SplitHostPort(h); err == nil {
		h = hostOnly
	}
	h = strings.Trim(strings.ToLower(h), "[]")
	if h == "" || h == "localhost" || net.ParseIP(h) != nil {
		return false
	}
	if strings.HasSuffix(h, ".local") || strings.HasSuffix(h, ".lan") || strings.HasSuffix(h, ".internal") || strings.HasSuffix(h, ".home.arpa") {
		return false
	}
	return strings.Contains(h, ".")
}

func (s *Server) activePublicBaseURL(r *http.Request) string {
	if s.tunnel != nil {
		if u := strings.TrimRight(strings.TrimSpace(s.tunnel.ActiveBaseURL()), "/"); u != "" {
			return u
		}
	}
	if u := s.cfg.Remote.NormalizedPublicBaseURL(); u != "" {
		return u
	}
	// If accessed over a remote domain directly (e.g. external Cloudflare Tunnel or split-DNS reverse proxy), infer origin from request
	if r != nil && strings.TrimSpace(r.Host) != "" && (!auth.IsLANRequest(r) || isLikelyPublicHostname(r.Host)) {
		scheme := "https"
		if !auth.IsHTTPSRequest(r) && !isLikelyPublicHostname(r.Host) {
			scheme = "http"
		}
		return scheme + "://" + strings.TrimSpace(r.Host)
	}
	return ""
}

func (s *Server) requestOriginBaseURL(r *http.Request) string {
	if base := s.activePublicBaseURL(r); base != "" && !auth.IsLANRequest(r) {
		return base
	}
	if r != nil && strings.TrimSpace(r.Host) != "" {
		scheme := "http"
		if auth.IsHTTPSRequest(r) {
			scheme = "https"
		}
		return scheme + "://" + strings.TrimSpace(r.Host)
	}
	return fmt.Sprintf("http://%s:%d", s.cfg.EffectiveAdvertiseHost(), s.cfg.APIPort)
}

func (s *Server) buildRemoteURLs(r *http.Request) map[string]any {
	lanBase := fmt.Sprintf("http://%s:%d", s.cfg.EffectiveAdvertiseHost(), s.cfg.APIPort)
	pubBase := s.activePublicBaseURL(r)

	buildSet := func(base string, isLAN bool) map[string]string {
		if base == "" {
			return map[string]string{}
		}
		out := map[string]string{
			"base":  base,
			"login": base + "/login",
			"admin": base + "/admin",
		}
		switch s.cfg.Remote.PlayerURLAccess {
		case config.RemoteAccessPublic:
			out["player"] = base + "/player"
		case config.RemoteAccessToken:
			if isLAN {
				out["player"] = base + "/player"
			} else {
				out["player"] = base + "/player/" + url.PathEscape(s.cfg.Remote.PlayerShareToken)
			}
		case config.RemoteAccessLogin:
			out["player"] = base + "/player"
		default:
			if isLAN {
				out["player"] = base + "/player"
			}
		}
		switch s.cfg.Remote.RadioDJURLAccess {
		case config.RemoteAccessPublic:
			out["radioPlayer"] = base + "/radio"
			out["radioStream"] = base + "/stream/dj.mp3"
			out["radioM3U"] = base + "/stream/dj.m3u"
		case config.RemoteAccessToken:
			if isLAN {
				out["radioPlayer"] = base + "/radio"
				out["radioStream"] = base + "/stream/dj.mp3"
				out["radioM3U"] = base + "/stream/dj.m3u"
			} else {
				tok := url.PathEscape(s.cfg.Remote.RadioDJShareToken)
				out["radioPlayer"] = base + "/radio/" + tok
				out["radioStream"] = base + "/stream/dj/" + tok + ".mp3"
				out["radioM3U"] = base + "/stream/dj/" + tok + ".m3u"
			}
		case config.RemoteAccessLogin:
			out["radioPlayer"] = base + "/radio"
			out["radioStream"] = base + "/stream/dj.mp3"
			out["radioM3U"] = base + "/stream/dj.m3u"
		default:
			if isLAN {
				out["radioPlayer"] = base + "/radio"
				out["radioStream"] = base + "/stream/dj.mp3"
				out["radioM3U"] = base + "/stream/dj.m3u"
			}
		}
		switch s.cfg.Remote.PublicPartyAccess {
		case config.RemoteAccessPublic:
			out["party"] = base + "/party"
		case config.RemoteAccessToken:
			if isLAN {
				out["party"] = base + "/party"
			} else {
				out["party"] = base + "/party/" + url.PathEscape(s.cfg.Remote.PartyShareToken)
			}
		case config.RemoteAccessLogin:
			out["party"] = base + "/party"
		default:
			if isLAN {
				out["party"] = base + "/party"
			}
		}
		return out
	}

	return map[string]any{
		"publicBaseURL": pubBase,
		"lanBaseURL":    lanBase,
		"public":        buildSet(pubBase, false),
		"lan":           buildSet(lanBase, true),
	}
}

// --- Single-Domain Player via URL (/player and /player/<token>) ---

func (s *Server) handlePlayerPage(w http.ResponseWriter, r *http.Request) {
	if s.adminUI == nil {
		http.NotFound(w, r)
		return
	}
	tok := strings.Trim(strings.TrimPrefix(r.URL.Path, "/player"), "/")
	if strings.Contains(tok, "/") {
		http.NotFound(w, r)
		return
	}
	isLAN := auth.IsLANRequest(r)
	principal := auth.ResolvePrincipal(r, s.cfg, s.store)

	// LAN direct access always works
	if isLAN {
		if !principal.Authenticated {
			principal = auth.Principal{
				Authenticated: true,
				Kind:          "lan",
				Username:      "local",
				DisplayName:   "Local Player",
				Role:          auth.RoleAdmin,
				IsLAN:         true,
			}
		}
		s.adminUI.RenderWebApp(w, r, principal, "player")
		return
	}

	mode := s.cfg.Remote.PlayerURLAccess
	switch mode {
	case config.RemoteAccessOff:
		if principal.IsUserOrAdmin() {
			s.adminUI.RenderWebApp(w, r, principal, "player")
			return
		}
		http.Error(w, "Remote player URL access is disabled", http.StatusForbidden)
		return

	case config.RemoteAccessLogin:
		if !principal.IsUserOrAdmin() {
			http.Redirect(w, r, "/login?next=/player", http.StatusFound)
			return
		}
		s.adminUI.RenderWebApp(w, r, principal, "player")
		return

	case config.RemoteAccessToken:
		if tok != "" && auth.ConstantTimeTokenMatch(tok, s.cfg.Remote.PlayerShareToken) {
			if !principal.IsUserOrAdmin() {
				auth.SetSessionCookie(w, r, auth.SignPlayerURLSession(s.cfg, 7*24*time.Hour), 7*86400)
				principal = auth.Principal{
					Authenticated: true,
					Kind:          "player_url",
					Username:      "player",
					DisplayName:   "Player Link",
					Role:          auth.RolePlayer,
					IsLAN:         false,
				}
			}
			s.adminUI.RenderWebApp(w, r, principal, "player")
			return
		}
		if principal.CanPlay() {
			s.adminUI.RenderWebApp(w, r, principal, "player")
			return
		}
		if tok != "" {
			http.Error(w, "Invalid or expired player URL", http.StatusForbidden)
			return
		}
		http.Redirect(w, r, "/login?next=/player", http.StatusFound)
		return

	case config.RemoteAccessPublic:
		if !principal.Authenticated {
			auth.SetSessionCookie(w, r, auth.SignPlayerURLSession(s.cfg, 7*24*time.Hour), 7*86400)
			principal = auth.Principal{
				Authenticated: true,
				Kind:          "public_player",
				Username:      "guest",
				DisplayName:   "Public Player",
				Role:          auth.RolePlayer,
				IsLAN:         false,
			}
		}
		s.adminUI.RenderWebApp(w, r, principal, "player")
		return
	}

	http.Error(w, "Forbidden", http.StatusForbidden)
}

// --- Single-Domain Party Mode Page (/party and /party/<token>) ---

func (s *Server) handlePartyPage(w http.ResponseWriter, r *http.Request) {
	tok := strings.Trim(strings.TrimPrefix(r.URL.Path, "/party"), "/")
	if strings.Contains(tok, "/") {
		http.NotFound(w, r)
		return
	}
	if auth.IsLANRequest(r) {
		s.party.ServeGuestUI(w, r)
		return
	}
	principal := auth.ResolvePrincipal(r, s.cfg, s.store)
	mode := s.cfg.Remote.PublicPartyAccess
	switch mode {
	case config.RemoteAccessPublic:
		s.party.ServeGuestUI(w, r)
		return
	case config.RemoteAccessToken:
		if tok != "" && auth.ConstantTimeTokenMatch(tok, s.cfg.Remote.PartyShareToken) {
			auth.SetPartyAccessCookie(w, r, s.cfg)
			s.party.ServeGuestUI(w, r)
			return
		}
		if auth.HasValidPartyAccessCookie(r, s.cfg) || principal.IsUserOrAdmin() {
			s.party.ServeGuestUI(w, r)
			return
		}
		http.Error(w, "Valid Party Mode share link required", http.StatusForbidden)
		return
	case config.RemoteAccessLogin:
		if principal.IsUserOrAdmin() {
			s.party.ServeGuestUI(w, r)
			return
		}
		http.Redirect(w, r, "/login?next=/party", http.StatusFound)
		return
	default: // off
		if principal.IsAdmin() {
			s.party.ServeGuestUI(w, r)
			return
		}
		http.Error(w, "Remote Party Mode access is disabled", http.StatusForbidden)
	}
}

func (s *Server) requirePartyAccess(next http.Handler) http.Handler {
	return http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		// Always allow LAN or signed-in user/admin (including Apple TV / Mac companion apps)
		if auth.IsLANRequest(r) {
			next.ServeHTTP(w, r)
			return
		}
		p := auth.ResolvePrincipal(r, s.cfg, s.store)
		if p.IsUserOrAdmin() {
			next.ServeHTTP(w, r)
			return
		}
		switch s.cfg.Remote.PublicPartyAccess {
		case config.RemoteAccessPublic:
			next.ServeHTTP(w, r)
			return
		case config.RemoteAccessToken:
			if auth.HasValidPartyAccessCookie(r, s.cfg) || auth.ConstantTimeTokenMatch(r.URL.Query().Get("k"), s.cfg.Remote.PartyShareToken) {
				next.ServeHTTP(w, r)
				return
			}
		}
		writeJSON(w, http.StatusForbidden, map[string]string{"error": "Party Mode remote access requires a valid link or sign-in"})
	})
}

// --- URL-Only Radio DJ Streaming Player (/radio, /radio/<token>, /stream/dj..., /api/public/radio/...) ---

func (s *Server) isRadioAccessAuthorized(r *http.Request, urlToken string) (allowed bool, effectiveToken string) {
	if auth.IsLANRequest(r) {
		return true, urlToken
	}
	p := auth.ResolvePrincipal(r, s.cfg, s.store)
	if p.IsUserOrAdmin() {
		return true, urlToken
	}

	qTok := strings.TrimSpace(r.URL.Query().Get("token"))
	if qTok == "" {
		qTok = strings.TrimSpace(r.URL.Query().Get("k"))
	}
	cand := strings.TrimSpace(urlToken)
	if cand == "" {
		cand = qTok
	}

	switch s.cfg.Remote.RadioDJURLAccess {
	case config.RemoteAccessPublic:
		return true, cand
	case config.RemoteAccessToken:
		if auth.ConstantTimeTokenMatch(cand, s.cfg.Remote.RadioDJShareToken) {
			return true, s.cfg.Remote.RadioDJShareToken
		}
		return false, ""
	case config.RemoteAccessLogin:
		return p.CanPlay(), ""
	default: // off
		return false, ""
	}
}

func (s *Server) handleRadioPlayerPage(w http.ResponseWriter, r *http.Request) {
	if s.adminUI == nil {
		http.NotFound(w, r)
		return
	}
	tok := strings.Trim(strings.TrimPrefix(r.URL.Path, "/radio"), "/")
	if strings.Contains(tok, "/") {
		http.NotFound(w, r)
		return
	}
	ok, effTok := s.isRadioAccessAuthorized(r, tok)
	if !ok {
		if s.cfg.Remote.RadioDJURLAccess == config.RemoteAccessLogin {
			http.Redirect(w, r, "/login?next=/radio", http.StatusFound)
			return
		}
		http.Error(w, "Valid Radio DJ streaming URL required", http.StatusForbidden)
		return
	}
	// When accessed via /radio/<token> (or in token mode on LAN), wire player to tokenized stream/meta URLs.
	renderTok := ""
	if tok != "" {
		renderTok = effTok
	}
	s.adminUI.RenderRadioPlayer(w, r, renderTok)
}

func (s *Server) handleDJStreamRoute(w http.ResponseWriter, r *http.Request) {
	if s.broadcast == nil {
		http.Error(w, "Broadcast hub unavailable", http.StatusServiceUnavailable)
		return
	}
	path := r.URL.Path
	switch {
	case path == "/stream/dj.mp3":
		if ok, _ := s.isRadioAccessAuthorized(r, ""); !ok {
			http.Error(w, "Radio DJ stream requires a valid streaming URL", http.StatusForbidden)
			return
		}
		s.broadcast.ServeDJStream(w, r)

	case path == "/stream/dj.m3u":
		if ok, _ := s.isRadioAccessAuthorized(r, ""); !ok {
			http.Error(w, "Radio DJ playlist requires a valid streaming URL", http.StatusForbidden)
			return
		}
		s.broadcast.ServeDJM3U(w, r, s.requestOriginBaseURL(r)+"/stream/dj.mp3")

	case strings.HasPrefix(path, "/stream/dj/"):
		tail := strings.TrimPrefix(path, "/stream/dj/")
		if strings.HasSuffix(tail, ".mp3") {
			tok := strings.TrimSuffix(tail, ".mp3")
			if ok, _ := s.isRadioAccessAuthorized(r, tok); !ok {
				http.Error(w, "Invalid Radio DJ stream URL", http.StatusForbidden)
				return
			}
			s.broadcast.ServeDJStream(w, r)
			return
		}
		if strings.HasSuffix(tail, ".m3u") {
			tok := strings.TrimSuffix(tail, ".m3u")
			if ok, _ := s.isRadioAccessAuthorized(r, tok); !ok {
				http.Error(w, "Invalid Radio DJ playlist URL", http.StatusForbidden)
				return
			}
			s.broadcast.ServeDJM3U(w, r, s.requestOriginBaseURL(r)+"/stream/dj/"+url.PathEscape(tok)+".mp3")
			return
		}
		http.NotFound(w, r)

	default:
		http.NotFound(w, r)
	}
}

func (s *Server) handlePublicRadioAPI(w http.ResponseWriter, r *http.Request) {
	// Supported paths:
	//   /api/public/radio/now
	//   /api/public/radio/artwork/<hash>
	//   /api/public/radio/<token>/now
	//   /api/public/radio/<token>/artwork/<hash>
	tail := strings.Trim(strings.TrimPrefix(r.URL.Path, "/api/public/radio/"), "/")
	parts := strings.Split(tail, "/")

	var tok, action, artHash string
	switch {
	case len(parts) == 1 && parts[0] == "now":
		action = "now"
	case len(parts) == 2 && parts[0] == "artwork":
		action = "artwork"
		artHash = parts[1]
	case len(parts) == 2 && parts[1] == "now":
		tok = parts[0]
		action = "now"
	case len(parts) == 3 && parts[1] == "artwork":
		tok = parts[0]
		action = "artwork"
		artHash = parts[2]
	default:
		http.NotFound(w, r)
		return
	}

	ok, _ := s.isRadioAccessAuthorized(r, tok)
	if !ok {
		writeJSON(w, http.StatusForbidden, map[string]string{"error": "Unauthorized radio access"})
		return
	}

	if action == "now" {
		if s.broadcast == nil {
			writeJSON(w, http.StatusServiceUnavailable, map[string]string{"error": "Broadcast hub unavailable"})
			return
		}
		w.Header().Set("Cache-Control", "no-store")
		writeJSON(w, http.StatusOK, s.broadcast.RadioStatus())
		return
	}

	// Scoped artwork serving for the Radio DJ streaming player
	if !artwork.IsSafeHash(artHash) {
		http.NotFound(w, r)
		return
	}
	data, err := s.artCache.LoadThumb(artHash)
	if err != nil {
		http.NotFound(w, r)
		return
	}
	w.Header().Set("Content-Type", "image/jpeg")
	w.Header().Set("Cache-Control", "public, max-age=86400")
	_, _ = w.Write(data)
}
