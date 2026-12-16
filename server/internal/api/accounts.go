package api

import (
	"crypto/subtle"
	"errors"
	"net/http"
	"strings"
	"time"
	"unicode/utf8"

	"dailyarch/internal/secret"
	"dailyarch/internal/store"
)

type deviceIn struct {
	Name     string `json:"name"`
	Platform string `json:"platform"`
}

func (d *deviceIn) validate(prefix string) []Issue {
	var issues []Issue
	d.Name = strings.TrimSpace(d.Name)
	switch {
	case d.Name == "":
		issues = append(issues, Issue{prefix + "name", "required"})
	case utf8.RuneCountInString(d.Name) > 64:
		issues = append(issues, Issue{prefix + "name", "too_long: max 64 characters"})
	}
	switch d.Platform {
	case "ios", "macos", "other":
	case "":
		issues = append(issues, Issue{prefix + "platform", "required"})
	default:
		issues = append(issues, Issue{prefix + "platform", "invalid: use ios, macos or other"})
	}
	return issues
}

type deviceOut struct {
	ID         string     `json:"id"`
	Name       string     `json:"name"`
	Platform   string     `json:"platform"`
	CreatedAt  time.Time  `json:"created_at"`
	LastSeenAt *time.Time `json:"last_seen_at"`
	Current    bool       `json:"current"`
}

func toDeviceOut(d store.Device, currentID string) deviceOut {
	return deviceOut{d.ID, d.Name, d.Platform, d.CreatedAt, d.LastSeenAt, d.ID == currentID}
}

// createUser：第一台设备新建用户。服务端开放注册时不用口令，否则必须带服务端配置的注册口令。
func (s *Server) createUser(w http.ResponseWriter, r *http.Request) {
	if ok, retry := s.registerRL.Allow(s.clientIP(r)); !ok {
		tooMany(w, retry, "rate_limited", "too many registration attempts")
		return
	}
	var in struct {
		RegistrationCode string   `json:"registration_code"`
		Device           deviceIn `json:"device"`
	}
	if !s.readJSON(w, r, &in) {
		return
	}
	switch s.registration() {
	case "closed":
		writeError(w, http.StatusForbidden, "registration_closed", "this server does not accept new users")
		return
	case "code":
		// 先哈希再比较，耗时与口令长度和内容无关。
		if subtle.ConstantTimeCompare(secret.Hash(in.RegistrationCode), secret.Hash(s.cfg.RegistrationCode)) != 1 {
			writeError(w, http.StatusForbidden, "invalid_registration_code", "registration code is wrong")
			return
		}
	}
	if issues := in.Device.validate("device."); issues != nil {
		writeError(w, http.StatusBadRequest, "validation_failed", "request body is invalid", issues...)
		return
	}
	credential, recovery := secret.NewDeviceCredential(), secret.NewRecoveryCode()
	dev, err := s.st.CreateUserWithDevice(r.Context(), secret.Hash(recovery), s.cfg.DefaultTier,
		in.Device.Name, in.Device.Platform, secret.Hash(credential))
	if err != nil {
		s.fail(w, r, err)
		return
	}
	writeJSON(w, http.StatusCreated, map[string]any{
		"user_id":           dev.UserID,
		"device":            toDeviceOut(dev, dev.ID),
		"device_credential": credential,
		"recovery_code":     recovery,
		"plan":              s.plan(s.cfg.DefaultTier),
	})
}

// linkDevice：新设备用关联码或恢复码绑到已有用户上。
func (s *Server) linkDevice(w http.ResponseWriter, r *http.Request) {
	ip := s.clientIP(r)
	if blocked, retry := s.linkFailRL.Blocked(ip); blocked {
		tooMany(w, retry, "too_many_attempts", "too many wrong codes, try again later")
		return
	}
	var in struct {
		Code         string   `json:"code"`
		RecoveryCode string   `json:"recovery_code"`
		Device       deviceIn `json:"device"`
	}
	if !s.readJSON(w, r, &in) {
		return
	}
	issues := in.Device.validate("device.")
	if (in.Code == "") == (in.RecoveryCode == "") {
		issues = append(issues, Issue{"code", "required: provide exactly one of code or recovery_code"})
	}
	if issues != nil {
		writeError(w, http.StatusBadRequest, "validation_failed", "request body is invalid", issues...)
		return
	}

	var userID string
	var err error
	if in.Code != "" {
		userID, err = s.st.ConsumeLinkCode(r.Context(), secret.Hash(secret.NormalizeCode(in.Code)))
	} else {
		userID, err = s.st.UserByRecovery(r.Context(), secret.Hash(secret.NormalizeCode(in.RecoveryCode)))
	}
	if errors.Is(err, store.ErrNotFound) {
		s.linkFailRL.Add(ip)
		writeError(w, http.StatusForbidden, "invalid_code", "code is wrong, expired or already used")
		return
	}
	if err != nil {
		s.fail(w, r, err)
		return
	}
	credential := secret.NewDeviceCredential()
	dev, err := s.st.AddDevice(r.Context(), userID, in.Device.Name, in.Device.Platform, secret.Hash(credential))
	if err != nil {
		s.fail(w, r, err)
		return
	}
	writeJSON(w, http.StatusCreated, map[string]any{
		"user_id":           dev.UserID,
		"device":            toDeviceOut(dev, dev.ID),
		"device_credential": credential,
	})
}

// createSession：设备凭证换短期会话令牌。
func (s *Server) createSession(w http.ResponseWriter, r *http.Request) {
	if ok, retry := s.sessionRL.Allow(s.clientIP(r)); !ok {
		tooMany(w, retry, "rate_limited", "too many session requests")
		return
	}
	var in struct {
		DeviceCredential string `json:"device_credential"`
	}
	if !s.readJSON(w, r, &in) {
		return
	}
	dev, err := s.st.DeviceByCredential(r.Context(), secret.Hash(in.DeviceCredential))
	if errors.Is(err, store.ErrNotFound) {
		writeError(w, http.StatusUnauthorized, "invalid_credential", "device credential is invalid or the device was removed")
		return
	}
	if errors.Is(err, store.ErrDisabled) {
		accountDisabled(w)
		return
	}
	if err != nil {
		s.fail(w, r, err)
		return
	}
	token := secret.NewSessionToken()
	expires := s.now().Add(s.cfg.Limits.SessionTTL).UTC()
	if err := s.st.CreateSession(r.Context(), secret.Hash(token), dev.ID, expires); err != nil {
		s.fail(w, r, err)
		return
	}
	writeJSON(w, http.StatusCreated, map[string]any{
		"session_token": token,
		"expires_at":    expires,
		"user_id":       dev.UserID,
		"device_id":     dev.ID,
	})
}

func (s *Server) createLinkCode(w http.ResponseWriter, r *http.Request, c clientAuth) {
	code := secret.NewLinkCode()
	expires := s.now().Add(s.cfg.Limits.LinkCodeTTL).UTC()
	if err := s.st.CreateLinkCode(r.Context(), c.UserID, secret.Hash(code), expires); err != nil {
		s.fail(w, r, err)
		return
	}
	writeJSON(w, http.StatusCreated, map[string]any{"code": code, "expires_at": expires})
}

func (s *Server) listDevices(w http.ResponseWriter, r *http.Request, c clientAuth) {
	devices, err := s.st.ListDevices(r.Context(), c.UserID)
	if err != nil {
		s.fail(w, r, err)
		return
	}
	out := make([]deviceOut, 0, len(devices))
	for _, d := range devices {
		out = append(out, toDeviceOut(d, c.DeviceID))
	}
	writeJSON(w, http.StatusOK, map[string]any{"devices": out})
}

func (s *Server) deleteDevice(w http.ResponseWriter, r *http.Request, c clientAuth) {
	id, ok := pathID(w, r)
	if !ok {
		return
	}
	err := s.st.RevokeDevice(r.Context(), c.UserID, id)
	if errors.Is(err, store.ErrNotFound) {
		writeError(w, http.StatusNotFound, "not_found", "no such device")
		return
	}
	if err != nil {
		s.fail(w, r, err)
		return
	}
	w.WriteHeader(http.StatusNoContent)
}

// resetRecoveryCode：生成新的恢复码，旧码立即作废。
func (s *Server) resetRecoveryCode(w http.ResponseWriter, r *http.Request, c clientAuth) {
	recovery := secret.NewRecoveryCode()
	if err := s.st.SetRecovery(r.Context(), c.UserID, secret.Hash(recovery)); err != nil {
		s.fail(w, r, err)
		return
	}
	writeJSON(w, http.StatusCreated, map[string]any{"recovery_code": recovery})
}

// ---- Agent 访问令牌 ----

var allScopes = []string{"brief", "article", "scene"}

type tokenOut struct {
	ID         string     `json:"id"`
	Name       string     `json:"name"`
	Hint       string     `json:"hint"` // 令牌的末 4 位，帮用户认出是哪一个
	Scopes     []string   `json:"scopes"`
	CreatedAt  time.Time  `json:"created_at"`
	LastUsedAt *time.Time `json:"last_used_at"`
}

func toTokenOut(t store.APIToken) tokenOut {
	return tokenOut{t.ID, t.Name, t.Hint, t.Scopes, t.CreatedAt, t.LastUsedAt}
}

func (s *Server) listTokens(w http.ResponseWriter, r *http.Request, c clientAuth) {
	tokens, err := s.st.ListTokens(r.Context(), c.UserID)
	if err != nil {
		s.fail(w, r, err)
		return
	}
	out := make([]tokenOut, 0, len(tokens))
	for _, t := range tokens {
		out = append(out, toTokenOut(t))
	}
	writeJSON(w, http.StatusOK, map[string]any{"tokens": out, "max": s.cfg.Limits.MaxTokensPerUser})
}

func (s *Server) createToken(w http.ResponseWriter, r *http.Request, c clientAuth) {
	var in struct {
		Name   string   `json:"name"`
		Scopes []string `json:"scopes"`
	}
	if !s.readJSON(w, r, &in) {
		return
	}
	var issues []Issue
	in.Name = strings.TrimSpace(in.Name)
	switch {
	case in.Name == "":
		issues = append(issues, Issue{"name", "required"})
	case utf8.RuneCountInString(in.Name) > 64:
		issues = append(issues, Issue{"name", "too_long: max 64 characters"})
	}
	scopes := in.Scopes
	if len(scopes) == 0 {
		scopes = allScopes
	}
	seen := map[string]bool{}
	var clean []string
	for i, sc := range scopes {
		if sc != "brief" && sc != "article" && sc != "scene" {
			issues = append(issues, Issue{"scopes[" + itoa(i) + "]", "invalid: use brief, article or scene"})
			continue
		}
		if !seen[sc] {
			seen[sc] = true
			clean = append(clean, sc)
		}
	}
	if issues != nil {
		writeError(w, http.StatusBadRequest, "validation_failed", "request body is invalid", issues...)
		return
	}
	token := secret.NewAPIToken()
	t, err := s.st.CreateToken(r.Context(), c.UserID, in.Name, secret.Hash(token),
		token[len(token)-4:], clean, "user", s.cfg.Limits.MaxTokensPerUser)
	if errors.Is(err, store.ErrLimit) {
		writeError(w, http.StatusConflict, "token_limit", "token limit reached, revoke one first")
		return
	}
	if err != nil {
		s.fail(w, r, err)
		return
	}
	// 明文只在这里返回一次，库里只有哈希。
	writeJSON(w, http.StatusCreated, map[string]any{"token": token, "info": toTokenOut(t)})
}

func (s *Server) deleteToken(w http.ResponseWriter, r *http.Request, c clientAuth) {
	id, ok := pathID(w, r)
	if !ok {
		return
	}
	err := s.st.RevokeToken(r.Context(), c.UserID, id)
	if errors.Is(err, store.ErrNotFound) {
		writeError(w, http.StatusNotFound, "not_found", "no such token")
		return
	}
	if err != nil {
		s.fail(w, r, err)
		return
	}
	w.WriteHeader(http.StatusNoContent)
}
