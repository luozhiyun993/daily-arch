package store

import (
	"context"
	"time"

	"github.com/jackc/pgx/v5"
)

// Device 是一台已关联的设备。
type Device struct {
	ID         string
	UserID     string
	Name       string
	Platform   string
	CreatedAt  time.Time
	LastSeenAt *time.Time
}

const deviceCols = `id::text, user_id::text, name, platform, created_at, last_seen_at`

func scanDevice(row pgx.Row) (Device, error) {
	var d Device
	err := row.Scan(&d.ID, &d.UserID, &d.Name, &d.Platform, &d.CreatedAt, &d.LastSeenAt)
	return d, notFound(err)
}

func insertDevice(ctx context.Context, q querier, userID, name, platform string, credHash []byte) (Device, error) {
	return scanDevice(q.QueryRow(ctx,
		`insert into devices (user_id, name, platform, credential_hash, last_seen_at)
		 values ($1, $2, $3, $4, now()) returning `+deviceCols,
		userID, name, platform, credHash))
}

// CreateUserWithDevice 新建用户和他的第一台设备。tier 是 free 或 paid。
func (s *Store) CreateUserWithDevice(ctx context.Context, recoveryHash []byte, tier, name, platform string, credHash []byte) (Device, error) {
	tx, err := s.Pool.Begin(ctx)
	if err != nil {
		return Device{}, err
	}
	defer tx.Rollback(ctx) //nolint:errcheck

	var userID string
	if err := tx.QueryRow(ctx,
		`insert into users (recovery_hash, tier, last_active_at) values ($1, $2, now()) returning id::text`,
		recoveryHash, tier).Scan(&userID); err != nil {
		return Device{}, err
	}
	dev, err := insertDevice(ctx, tx, userID, name, platform, credHash)
	if err != nil {
		return Device{}, err
	}
	return dev, tx.Commit(ctx)
}

// AddDevice 给已有用户登记一台新设备。
func (s *Store) AddDevice(ctx context.Context, userID, name, platform string, credHash []byte) (Device, error) {
	return insertDevice(ctx, s.Pool, userID, name, platform, credHash)
}

// DeviceByCredential 用设备凭证找设备。已移除的设备找不到；用户被停用时返回 ErrDisabled。
//
// 停用和「找不到」要分开说：App 把「找不到」当成这台设备被移除了，会清掉本机的凭证和学习数据；
// 停用是可以恢复的，不能让它走到那一步。
func (s *Store) DeviceByCredential(ctx context.Context, credHash []byte) (Device, error) {
	var d Device
	var disabled bool
	err := s.Pool.QueryRow(ctx,
		`select d.id::text, d.user_id::text, d.name, d.platform, d.created_at, d.last_seen_at, u.disabled_at is not null
		 from devices d join users u on u.id = d.user_id
		 where d.credential_hash = $1 and d.revoked_at is null`,
		credHash).Scan(&d.ID, &d.UserID, &d.Name, &d.Platform, &d.CreatedAt, &d.LastSeenAt, &disabled)
	if err != nil {
		return Device{}, notFound(err)
	}
	if disabled {
		return Device{}, ErrDisabled
	}
	return d, nil
}

// ListDevices 列出用户没被移除的设备。
func (s *Store) ListDevices(ctx context.Context, userID string) ([]Device, error) {
	rows, err := s.Pool.Query(ctx,
		`select `+deviceCols+` from devices where user_id = $1 and revoked_at is null order by created_at`, userID)
	if err != nil {
		return nil, err
	}
	defer rows.Close()
	var out []Device
	for rows.Next() {
		d, err := scanDevice(rows)
		if err != nil {
			return nil, err
		}
		out = append(out, d)
	}
	return out, rows.Err()
}

// RevokeDevice 移除一台设备，并让它的会话立即失效。
func (s *Store) RevokeDevice(ctx context.Context, userID, deviceID string) error {
	tx, err := s.Pool.Begin(ctx)
	if err != nil {
		return err
	}
	defer tx.Rollback(ctx) //nolint:errcheck

	tag, err := tx.Exec(ctx,
		`update devices set revoked_at = now() where id = $2 and user_id = $1 and revoked_at is null`,
		userID, deviceID)
	if err != nil {
		return err
	}
	if tag.RowsAffected() == 0 {
		return ErrNotFound
	}
	if _, err := tx.Exec(ctx, `delete from sessions where device_id = $1`, deviceID); err != nil {
		return err
	}
	return tx.Commit(ctx)
}

// CreateSession 保存一个会话令牌，并顺手清掉这台设备过期的会话。
func (s *Store) CreateSession(ctx context.Context, tokenHash []byte, deviceID string, expiresAt time.Time) error {
	_, err := s.Pool.Exec(ctx,
		`with cleanup as (delete from sessions where device_id = $2 and expires_at < now())
		 insert into sessions (token_hash, device_id, expires_at) values ($1, $2, $3)`,
		tokenHash, deviceID, expiresAt)
	return err
}

// SessionAuth 校验会话令牌，返回用户、设备和用户的等级。用户被停用时返回 ErrDisabled。
// 等级每次请求都现查，管理员改了之后马上生效。
func (s *Store) SessionAuth(ctx context.Context, tokenHash []byte) (userID, deviceID, tier string, err error) {
	var disabled bool
	err = s.Pool.QueryRow(ctx,
		`select d.user_id::text, d.id::text, u.tier, u.disabled_at is not null
		 from sessions s join devices d on d.id = s.device_id join users u on u.id = d.user_id
		 where s.token_hash = $1 and s.expires_at > now() and d.revoked_at is null`,
		tokenHash).Scan(&userID, &deviceID, &tier, &disabled)
	if err != nil {
		return "", "", "", notFound(err)
	}
	if disabled {
		return "", "", "", ErrDisabled
	}
	return userID, deviceID, tier, nil
}

// TouchDevice 更新设备和用户的最后活跃时间，5 分钟内最多写一次。
func (s *Store) TouchDevice(ctx context.Context, deviceID string) error {
	_, err := s.Pool.Exec(ctx,
		`with d as (
		   update devices set last_seen_at = now()
		   where id = $1 and (last_seen_at is null or last_seen_at < now() - interval '5 minutes')
		   returning user_id)
		 update users set last_active_at = now() where id in (select user_id from d)`,
		deviceID)
	return err
}

// CreateLinkCode 生成关联码。同一用户之前没用掉的码一并作废。
func (s *Store) CreateLinkCode(ctx context.Context, userID string, codeHash []byte, expiresAt time.Time) error {
	_, err := s.Pool.Exec(ctx,
		`with old as (delete from link_codes where user_id = $1)
		 insert into link_codes (code_hash, user_id, expires_at) values ($2, $1, $3)`,
		userID, codeHash, expiresAt)
	return err
}

// ConsumeLinkCode 用掉一个关联码，返回它属于哪个用户。码只能用一次。
func (s *Store) ConsumeLinkCode(ctx context.Context, codeHash []byte) (string, error) {
	var userID string
	err := s.Pool.QueryRow(ctx,
		`update link_codes l set used_at = now() from users u
		 where l.code_hash = $1 and l.used_at is null and l.expires_at > now()
		   and u.id = l.user_id and u.disabled_at is null
		 returning l.user_id::text`,
		codeHash).Scan(&userID)
	return userID, notFound(err)
}

// UserByRecovery 用恢复码找用户。
func (s *Store) UserByRecovery(ctx context.Context, recoveryHash []byte) (string, error) {
	var userID string
	err := s.Pool.QueryRow(ctx,
		`select id::text from users where recovery_hash = $1 and disabled_at is null`,
		recoveryHash).Scan(&userID)
	return userID, notFound(err)
}

// SetRecovery 重置恢复码，旧码随之作废。
func (s *Store) SetRecovery(ctx context.Context, userID string, recoveryHash []byte) error {
	_, err := s.Pool.Exec(ctx, `update users set recovery_hash = $2 where id = $1`, userID, recoveryHash)
	return err
}

// APIToken 是 Agent 的访问令牌（不含明文）。
type APIToken struct {
	ID         string
	UserID     string
	Name       string
	Hint       string
	Scopes     []string
	Role       string
	CreatedAt  time.Time
	LastUsedAt *time.Time
	// 令牌主人的等级。只有 TokenAuth 会填。
	Tier string
}

// HasScope 判断令牌能不能推这类内容。
func (t APIToken) HasScope(kind string) bool {
	for _, s := range t.Scopes {
		if s == kind {
			return true
		}
	}
	return false
}

const tokenCols = `id::text, user_id::text, name, hint, scopes, role, created_at, last_used_at`

func scanToken(row pgx.Row) (APIToken, error) {
	var t APIToken
	err := row.Scan(&t.ID, &t.UserID, &t.Name, &t.Hint, &t.Scopes, &t.Role, &t.CreatedAt, &t.LastUsedAt)
	return t, notFound(err)
}

// CreateToken 创建令牌。max > 0 时，用户的有效令牌数达到 max 就返回 ErrLimit。
func (s *Store) CreateToken(ctx context.Context, userID, name string, tokenHash []byte, hint string, scopes []string, role string, max int) (APIToken, error) {
	tx, err := s.Pool.Begin(ctx)
	if err != nil {
		return APIToken{}, err
	}
	defer tx.Rollback(ctx) //nolint:errcheck

	// 锁住用户行，让同一用户的并发创建排队，计数才准。
	var locked string
	if err := tx.QueryRow(ctx, `select id::text from users where id = $1 for update`, userID).Scan(&locked); err != nil {
		return APIToken{}, notFound(err)
	}
	if max > 0 {
		var n int
		if err := tx.QueryRow(ctx,
			`select count(*) from api_tokens where user_id = $1 and revoked_at is null`, userID).Scan(&n); err != nil {
			return APIToken{}, err
		}
		if n >= max {
			return APIToken{}, ErrLimit
		}
	}
	t, err := scanToken(tx.QueryRow(ctx,
		`insert into api_tokens (user_id, name, token_hash, hint, scopes, role)
		 values ($1, $2, $3, $4, $5, $6) returning `+tokenCols,
		userID, name, tokenHash, hint, scopes, role))
	if err != nil {
		return APIToken{}, err
	}
	return t, tx.Commit(ctx)
}

// ListTokens 列出用户没被吊销的令牌。
func (s *Store) ListTokens(ctx context.Context, userID string) ([]APIToken, error) {
	rows, err := s.Pool.Query(ctx,
		`select `+tokenCols+` from api_tokens where user_id = $1 and revoked_at is null order by created_at`, userID)
	if err != nil {
		return nil, err
	}
	defer rows.Close()
	var out []APIToken
	for rows.Next() {
		t, err := scanToken(rows)
		if err != nil {
			return nil, err
		}
		out = append(out, t)
	}
	return out, rows.Err()
}

// RevokeToken 吊销用户自己的一个令牌。
func (s *Store) RevokeToken(ctx context.Context, userID, tokenID string) error {
	tag, err := s.Pool.Exec(ctx,
		`update api_tokens set revoked_at = now() where id = $2 and user_id = $1 and revoked_at is null`,
		userID, tokenID)
	if err != nil {
		return err
	}
	if tag.RowsAffected() == 0 {
		return ErrNotFound
	}
	return nil
}

// TokenAuth 校验访问令牌，并记下最后使用时间。返回的令牌带着主人的等级。
// 令牌是对的、但主人被停用时返回 ErrDisabled（不记使用时间）。
func (s *Store) TokenAuth(ctx context.Context, tokenHash []byte) (APIToken, error) {
	var t APIToken
	err := s.Pool.QueryRow(ctx,
		`update api_tokens t set last_used_at = now() from users u
		 where t.token_hash = $1 and t.revoked_at is null and u.id = t.user_id and u.disabled_at is null
		 returning t.id::text, t.user_id::text, t.name, t.hint, t.scopes, t.role, t.created_at, t.last_used_at, u.tier`,
		tokenHash).Scan(&t.ID, &t.UserID, &t.Name, &t.Hint, &t.Scopes, &t.Role, &t.CreatedAt, &t.LastUsedAt, &t.Tier)
	if notFound(err) != ErrNotFound {
		return t, err
	}
	// 没认出来：分清是令牌不对，还是主人被停用了
	var disabled bool
	if err := s.Pool.QueryRow(ctx,
		`select exists (select 1 from api_tokens t join users u on u.id = t.user_id
		                where t.token_hash = $1 and t.revoked_at is null and u.disabled_at is not null)`,
		tokenHash).Scan(&disabled); err != nil {
		return APIToken{}, err
	}
	if disabled {
		return APIToken{}, ErrDisabled
	}
	return APIToken{}, ErrNotFound
}

// EnsureSystemUser 返回系统用户（广播内容的所有者），没有就创建。
func (s *Store) EnsureSystemUser(ctx context.Context) (string, error) {
	var id string
	err := s.Pool.QueryRow(ctx,
		`select id::text from users where kind = 'system' order by created_at limit 1`).Scan(&id)
	if err == nil {
		return id, nil
	}
	if notFound(err) != ErrNotFound {
		return "", err
	}
	err = s.Pool.QueryRow(ctx, `insert into users (kind) values ('system') returning id::text`).Scan(&id)
	return id, err
}

// AdminRevokeToken 是管理员的兜底操作：按 ID 吊销任意令牌。
func (s *Store) AdminRevokeToken(ctx context.Context, tokenID string) error {
	tag, err := s.Pool.Exec(ctx,
		`update api_tokens set revoked_at = now() where id = $1 and revoked_at is null`, tokenID)
	if err != nil {
		return err
	}
	if tag.RowsAffected() == 0 {
		return ErrNotFound
	}
	return nil
}

// AdminSetUserDisabled 是管理员的兜底操作：禁用或恢复一个用户。
// 被禁用的用户，设备凭证、会话和令牌都不认（接口回 403 account_disabled），恢复之后照常用。
func (s *Store) AdminSetUserDisabled(ctx context.Context, userID string, disabled bool) error {
	tag, err := s.Pool.Exec(ctx,
		`update users set disabled_at = case when $2 then now() else null end where id = $1`,
		userID, disabled)
	if err != nil {
		return err
	}
	if tag.RowsAffected() == 0 {
		return ErrNotFound
	}
	return nil
}

// AdminSetUserTier 是管理员操作：把一个用户设成免费（free）或付费（paid）。马上生效。
func (s *Store) AdminSetUserTier(ctx context.Context, userID, tier string) error {
	tag, err := s.Pool.Exec(ctx,
		`update users set tier = $2 where id = $1 and kind = 'person'`, userID, tier)
	if err != nil {
		return err
	}
	if tag.RowsAffected() == 0 {
		return ErrNotFound
	}
	return nil
}

// UserInfo 是管理员列用户时看到的一行。
type UserInfo struct {
	ID           string
	Tier         string
	CreatedAt    time.Time
	LastActiveAt *time.Time
	Disabled     bool
	Devices      int // 没被移除的设备数
}

// AdminListUsers 列出所有用户（不含系统用户），最近活跃的在前。
func (s *Store) AdminListUsers(ctx context.Context) ([]UserInfo, error) {
	rows, err := s.Pool.Query(ctx,
		`select u.id::text, u.tier, u.created_at, u.last_active_at, u.disabled_at is not null,
		        (select count(*) from devices d where d.user_id = u.id and d.revoked_at is null)
		 from users u where u.kind = 'person'
		 order by u.last_active_at desc nulls last, u.created_at desc`)
	if err != nil {
		return nil, err
	}
	defer rows.Close()
	var out []UserInfo
	for rows.Next() {
		var u UserInfo
		if err := rows.Scan(&u.ID, &u.Tier, &u.CreatedAt, &u.LastActiveAt, &u.Disabled, &u.Devices); err != nil {
			return nil, err
		}
		out = append(out, u)
	}
	return out, rows.Err()
}
