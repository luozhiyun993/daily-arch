package store

import (
	"context"
	"errors"
	"time"

	"github.com/jackc/pgx/v5"
)

// Content 是一条一卒或一篇日读。
type Content struct {
	ID          string
	Kind        string
	Scope       string
	OwnerUserID string
	ExternalID  string
	Day         string // YYYY-MM-DD
	PublishAt   time.Time
	Category    *string
	Level       *string
	Title       *string
	Body        string
	Meta        string // JSON
	Notify      bool
	CreatedAt   time.Time
	UpdatedAt   time.Time
}

const contentCols = `id::text, kind, scope, owner_user_id::text, external_id, day::text, publish_at,
	category, level, title, body, meta::text, notify, created_at, updated_at`

// visible 是「这个用户现在能看到」的条件，$1 是用户 ID。
const visible = `deleted_at is null and publish_at <= now() and (scope = 'broadcast' or owner_user_id = $1)`

func scanContent(row pgx.Row) (Content, error) {
	var c Content
	err := row.Scan(&c.ID, &c.Kind, &c.Scope, &c.OwnerUserID, &c.ExternalID, &c.Day, &c.PublishAt,
		&c.Category, &c.Level, &c.Title, &c.Body, &c.Meta, &c.Notify, &c.CreatedAt, &c.UpdatedAt)
	return c, notFound(err)
}

func collectContents(rows pgx.Rows, err error) ([]Content, error) {
	if err != nil {
		return nil, err
	}
	defer rows.Close()
	var out []Content
	for rows.Next() {
		c, err := scanContent(rows)
		if err != nil {
			return nil, err
		}
		out = append(out, c)
	}
	return out, rows.Err()
}

// PushParams 是一次推送。
type PushParams struct {
	Kind        string
	Scope       string
	OwnerUserID string
	TokenID     string
	ExternalID  string
	PublishAt   *time.Time // nil：新内容立即发布，已有内容保持原来的发布时间
	TZ          string     // 用来算内容属于哪一天
	Category    *string
	Level       *string
	Title       *string
	Body        string
	Meta        string // JSON
	Notify      bool

	// 以下限制只在「新建」时检查，更新已有内容不受限。<= 0 表示不限。
	DailyQuota       int // 这一类内容今天能新建多少
	DailyTotal       int // 各类内容（含实战项目）加在一起今天能新建多少
	DayStart         time.Time
	MaxPersonalItems int
}

// checkDailyQuota 在事务里检查今天的新建数有没有到上限。perKind 和 total 都 <= 0 时什么都不查。
// 先锁住用户行：同一个用户并发推送时排队，数出来的才准。
func checkDailyQuota(ctx context.Context, tx pgx.Tx, userID, kind string, dayStart time.Time, perKind, total int) error {
	if perKind <= 0 && total <= 0 {
		return nil
	}
	var locked string
	if err := tx.QueryRow(ctx, `select id::text from users where id = $1 for update`, userID).Scan(&locked); err != nil {
		return err
	}
	var ofKind, all int
	if err := tx.QueryRow(ctx,
		`select count(*) filter (where kind = $2), count(*) from push_logs
		 where user_id = $1 and status = 'created' and created_at >= $3`,
		userID, kind, dayStart).Scan(&ofKind, &all); err != nil {
		return err
	}
	if total > 0 && all >= total {
		return ErrQuotaTotal
	}
	if perKind > 0 && ofKind >= perKind {
		return ErrQuota
	}
	return nil
}

// PushResult 是推送的结果。
type PushResult struct {
	ID        string
	Created   bool
	PublishAt time.Time
}

// PushContent 写入一条内容。同一用户、同一类型、同一 external_id 视为更新。
// 整个过程在一个事务里：查重、检查配额、写入、记日志。
func (s *Store) PushContent(ctx context.Context, p PushParams) (PushResult, error) {
	tx, err := s.Pool.Begin(ctx)
	if err != nil {
		return PushResult{}, err
	}
	defer tx.Rollback(ctx) //nolint:errcheck

	var deleted bool
	err = tx.QueryRow(ctx,
		`select deleted_at is not null from contents
		 where owner_user_id = $1 and kind = $2 and external_id = $3 for update`,
		p.OwnerUserID, p.Kind, p.ExternalID).Scan(&deleted)
	exists := err == nil
	if err != nil && !errors.Is(err, pgx.ErrNoRows) {
		return PushResult{}, err
	}
	created := !exists || deleted

	if created {
		if err := checkDailyQuota(ctx, tx, p.OwnerUserID, p.Kind, p.DayStart, p.DailyQuota, p.DailyTotal); err != nil {
			return PushResult{}, err
		}
		if p.MaxPersonalItems > 0 && p.Scope == "personal" {
			var n int
			if err := tx.QueryRow(ctx,
				`select count(*) from contents
				 where owner_user_id = $1 and scope = 'personal' and deleted_at is null`,
				p.OwnerUserID).Scan(&n); err != nil {
				return PushResult{}, err
			}
			if n >= p.MaxPersonalItems {
				return PushResult{}, ErrStorage
			}
		}
	}

	res := PushResult{Created: created}
	err = tx.QueryRow(ctx,
		`insert into contents as c
		   (kind, scope, owner_user_id, token_id, external_id, publish_at, day,
		    category, level, title, body, meta, notify)
		 values ($1, $2, $3, $4, $5,
		   coalesce($6::timestamptz, now()),
		   (coalesce($6::timestamptz, now()) at time zone $7::text)::date,
		   $8, $9, $10, $11, $12::text::jsonb, $13)
		 on conflict (owner_user_id, kind, external_id) do update set
		   scope = excluded.scope,
		   token_id = excluded.token_id,
		   publish_at = case when $6::timestamptz is not null or c.deleted_at is not null
		                     then excluded.publish_at else c.publish_at end,
		   day = case when $6::timestamptz is not null or c.deleted_at is not null
		              then excluded.day else c.day end,
		   category = excluded.category,
		   level = excluded.level,
		   title = excluded.title,
		   body = excluded.body,
		   meta = excluded.meta,
		   notify = excluded.notify,
		   updated_at = now(),
		   deleted_at = null
		 returning c.id::text, c.publish_at`,
		p.Kind, p.Scope, p.OwnerUserID, p.TokenID, p.ExternalID, p.PublishAt, p.TZ,
		p.Category, p.Level, p.Title, p.Body, p.Meta, p.Notify).Scan(&res.ID, &res.PublishAt)
	if err != nil {
		return PushResult{}, err
	}

	status := "updated"
	if created {
		status = "created"
	}
	if _, err := tx.Exec(ctx,
		`insert into push_logs (token_id, user_id, kind, status, content_id, external_id)
		 values ($1, $2, $3, $4, $5, $6)`,
		p.TokenID, p.OwnerUserID, p.Kind, status, res.ID, p.ExternalID); err != nil {
		return PushResult{}, err
	}
	return res, tx.Commit(ctx)
}

// LogRejected 记一条被拒的推送，供「最近推送记录」展示原因。
func (s *Store) LogRejected(ctx context.Context, tokenID, userID, kind, externalID, reason string) error {
	_, err := s.Pool.Exec(ctx,
		`insert into push_logs (token_id, user_id, kind, status, reason, external_id)
		 values ($1, $2, $3, 'rejected', $4, nullif($5, ''))`,
		tokenID, userID, kind, reason, externalID)
	return err
}

// DeleteContent 撤回自己推的一条内容。kinds 是令牌有权限的内容类型。
func (s *Store) DeleteContent(ctx context.Context, ownerUserID, tokenID, id string, kinds []string) error {
	tx, err := s.Pool.Begin(ctx)
	if err != nil {
		return err
	}
	defer tx.Rollback(ctx) //nolint:errcheck

	var kind, externalID string
	err = tx.QueryRow(ctx,
		`update contents set deleted_at = now(), updated_at = now()
		 where id = $1 and owner_user_id = $2 and deleted_at is null and kind = any($3)
		 returning kind, external_id`,
		id, ownerUserID, kinds).Scan(&kind, &externalID)
	if err != nil {
		return notFound(err)
	}
	if _, err := tx.Exec(ctx,
		`insert into push_logs (token_id, user_id, kind, status, content_id, external_id)
		 values ($1, $2, $3, 'deleted', $4, $5)`,
		tokenID, ownerUserID, kind, id, externalID); err != nil {
		return err
	}
	return tx.Commit(ctx)
}

// Daily 返回某一天用户能看到的一卒和日读：自己的排在广播前面。
func (s *Store) Daily(ctx context.Context, userID, day string) ([]Content, error) {
	return collectContents(s.Pool.Query(ctx,
		`select `+contentCols+` from contents
		 where day = $2::date and `+visible+`
		 order by kind, (owner_user_id = $1) desc, publish_at, id`,
		userID, day))
}

// ContentByID 返回用户能看到的一条内容。
func (s *Store) ContentByID(ctx context.Context, userID, id string) (Content, error) {
	return scanContent(s.Pool.QueryRow(ctx,
		`select `+contentCols+` from contents where id = $2 and `+visible, userID, id))
}

// Changes 返回 since 之后变得可见的内容，以及下次查询该用的游标。
//
// 「变得可见」的时间取发布时间和创建时间中较晚的那个，这样补推的旧日期内容也能被发现。
func (s *Store) Changes(ctx context.Context, userID string, since *time.Time, limit int) ([]Content, time.Time, error) {
	var now time.Time
	if err := s.Pool.QueryRow(ctx, `select now()`).Scan(&now); err != nil {
		return nil, now, err
	}
	if since == nil {
		return nil, now, nil
	}
	items, err := collectContents(s.Pool.Query(ctx,
		`select `+contentCols+` from contents
		 where `+visible+`
		   and greatest(publish_at, created_at) > $2 and greatest(publish_at, created_at) <= $3
		 order by greatest(publish_at, created_at), id limit $4`,
		userID, *since, now, limit))
	if err != nil {
		return nil, now, err
	}
	cursor := now
	if len(items) == limit { // 可能还有没取完的，游标停在最后一条上
		last := items[len(items)-1]
		cursor = last.PublishAt
		if last.CreatedAt.After(cursor) {
			cursor = last.CreatedAt
		}
	}
	return items, cursor, nil
}

// Usage 是用户今天的配额用量和存储用量。
type Usage struct {
	Created       map[string]int // 今天新建的条数，按类型
	PersonalItems int
}

// QuotaUsage 统计配额用量。
func (s *Store) QuotaUsage(ctx context.Context, userID string, dayStart time.Time) (Usage, error) {
	u := Usage{Created: map[string]int{}}
	rows, err := s.Pool.Query(ctx,
		`select kind, count(*) from push_logs
		 where user_id = $1 and status = 'created' and created_at >= $2 group by kind`,
		userID, dayStart)
	if err != nil {
		return u, err
	}
	defer rows.Close()
	for rows.Next() {
		var kind string
		var n int
		if err := rows.Scan(&kind, &n); err != nil {
			return u, err
		}
		u.Created[kind] = n
	}
	if err := rows.Err(); err != nil {
		return u, err
	}
	err = s.Pool.QueryRow(ctx,
		`select count(*) from contents where owner_user_id = $1 and scope = 'personal' and deleted_at is null`,
		userID).Scan(&u.PersonalItems)
	return u, err
}

// PushLog 是一条推送记录。
type PushLog struct {
	ID         int64
	TokenName  *string
	Kind       string
	Status     string
	Reason     *string
	ContentID  *string
	ExternalID *string
	CreatedAt  time.Time
}

// PushLogs 返回用户最近的推送记录，新的在前。
func (s *Store) PushLogs(ctx context.Context, userID string, limit int) ([]PushLog, error) {
	rows, err := s.Pool.Query(ctx,
		`select l.id, t.name, l.kind, l.status, l.reason, l.content_id::text, l.external_id, l.created_at
		 from push_logs l left join api_tokens t on t.id = l.token_id
		 where l.user_id = $1 order by l.id desc limit $2`,
		userID, limit)
	if err != nil {
		return nil, err
	}
	defer rows.Close()
	var out []PushLog
	for rows.Next() {
		var l PushLog
		if err := rows.Scan(&l.ID, &l.TokenName, &l.Kind, &l.Status, &l.Reason, &l.ContentID, &l.ExternalID, &l.CreatedAt); err != nil {
			return nil, err
		}
		out = append(out, l)
	}
	return out, rows.Err()
}
