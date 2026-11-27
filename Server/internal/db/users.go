package db

import (
	"database/sql"
	"fmt"
	"strings"
	"time"
)

// UserAccount represents a remote/local user account stored in SQLite.
type UserAccount struct {
	ID           string     `json:"id"`
	Username     string     `json:"username"`
	DisplayName  string     `json:"displayName"`
	PasswordHash string     `json:"-"`
	Role         string     `json:"role"` // "admin" | "user"
	Enabled      bool       `json:"enabled"`
	TokenVersion int        `json:"tokenVersion"`
	CreatedAt    time.Time  `json:"createdAt"`
	LastLoginAt  *time.Time `json:"lastLoginAt,omitempty"`
}

func (s *Store) ListUsers() ([]UserAccount, error) {
	s.mu.RLock()
	defer s.mu.RUnlock()
	rows, err := s.sql.Query(`
		SELECT id, username, display_name, password_hash, role, enabled, token_version, created_at, last_login_at
		FROM users
		ORDER BY CASE WHEN role='admin' THEN 0 ELSE 1 END, LOWER(username) ASC
	`)
	if err != nil {
		return nil, err
	}
	defer rows.Close()
	out := []UserAccount{}
	for rows.Next() {
		u, err := scanUser(rows)
		if err != nil {
			return nil, err
		}
		out = append(out, u)
	}
	return out, rows.Err()
}

func (s *Store) GetUserByID(id string) (UserAccount, error) {
	s.mu.RLock()
	defer s.mu.RUnlock()
	row := s.sql.QueryRow(`
		SELECT id, username, display_name, password_hash, role, enabled, token_version, created_at, last_login_at
		FROM users WHERE id = ?
	`, strings.TrimSpace(id))
	return scanUser(row)
}

func (s *Store) GetUserByUsername(username string) (UserAccount, error) {
	s.mu.RLock()
	defer s.mu.RUnlock()
	row := s.sql.QueryRow(`
		SELECT id, username, display_name, password_hash, role, enabled, token_version, created_at, last_login_at
		FROM users WHERE username = ? COLLATE NOCASE
	`, strings.TrimSpace(username))
	return scanUser(row)
}

func (s *Store) CreateUser(u UserAccount) error {
	s.mu.Lock()
	defer s.mu.Unlock()
	enabled := 0
	if u.Enabled {
		enabled = 1
	}
	if u.TokenVersion <= 0 {
		u.TokenVersion = 1
	}
	if u.CreatedAt.IsZero() {
		u.CreatedAt = time.Now().UTC()
	}
	_, err := s.sql.Exec(`
		INSERT INTO users (id, username, display_name, password_hash, role, enabled, token_version, created_at, last_login_at)
		VALUES (?, ?, ?, ?, ?, ?, ?, ?, NULL)
	`, u.ID, strings.TrimSpace(u.Username), strings.TrimSpace(u.DisplayName), u.PasswordHash, u.Role, enabled, u.TokenVersion, u.CreatedAt.Unix())
	return err
}

func (s *Store) UpdateUser(id string, displayName, role string, enabled bool, bumpVersion bool) error {
	s.mu.Lock()
	defer s.mu.Unlock()
	en := 0
	if enabled {
		en = 1
	}
	inc := 0
	if bumpVersion {
		inc = 1
	}
	res, err := s.sql.Exec(`
		UPDATE users
		SET display_name = ?, role = ?, enabled = ?, token_version = token_version + ?
		WHERE id = ?
	`, strings.TrimSpace(displayName), role, en, inc, strings.TrimSpace(id))
	if err != nil {
		return err
	}
	if n, _ := res.RowsAffected(); n == 0 {
		return fmt.Errorf("user not found")
	}
	return nil
}

func (s *Store) UpdateUserPassword(id, passwordHash string) error {
	s.mu.Lock()
	defer s.mu.Unlock()
	res, err := s.sql.Exec(`
		UPDATE users
		SET password_hash = ?, token_version = token_version + 1
		WHERE id = ?
	`, passwordHash, strings.TrimSpace(id))
	if err != nil {
		return err
	}
	if n, _ := res.RowsAffected(); n == 0 {
		return fmt.Errorf("user not found")
	}
	return nil
}

func (s *Store) RecordUserLogin(id string) error {
	s.mu.Lock()
	defer s.mu.Unlock()
	_, err := s.sql.Exec(`UPDATE users SET last_login_at = ? WHERE id = ?`, time.Now().UTC().Unix(), strings.TrimSpace(id))
	return err
}

func (s *Store) DeleteUser(id string) error {
	s.mu.Lock()
	defer s.mu.Unlock()
	res, err := s.sql.Exec(`DELETE FROM users WHERE id = ?`, strings.TrimSpace(id))
	if err != nil {
		return err
	}
	if n, _ := res.RowsAffected(); n == 0 {
		return fmt.Errorf("user not found")
	}
	return nil
}

type userScanner interface {
	Scan(dest ...any) error
}

func scanUser(sc userScanner) (UserAccount, error) {
	var u UserAccount
	var enabledInt int
	var createdUnix int64
	var lastLoginUnix sql.NullInt64
	if err := sc.Scan(
		&u.ID, &u.Username, &u.DisplayName, &u.PasswordHash,
		&u.Role, &enabledInt, &u.TokenVersion, &createdUnix, &lastLoginUnix,
	); err != nil {
		return UserAccount{}, err
	}
	u.Enabled = enabledInt != 0
	u.CreatedAt = time.Unix(createdUnix, 0).UTC()
	if lastLoginUnix.Valid && lastLoginUnix.Int64 > 0 {
		t := time.Unix(lastLoginUnix.Int64, 0).UTC()
		u.LastLoginAt = &t
	}
	return u, nil
}
