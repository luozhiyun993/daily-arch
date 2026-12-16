package store

import (
	"context"
	"time"
)

// 看板（运营者自己看的页面）用的查询。

// AdminCounts 是用户数。
type AdminCounts struct {
	Total, Free, Paid, Disabled int
}

// AdminUserCounts 数一数各等级有多少用户（不含系统用户）。
func (s *Store) AdminUserCounts(ctx context.Context) (AdminCounts, error) {
	var c AdminCounts
	err := s.Pool.QueryRow(ctx,
		`select count(*), count(*) filter (where tier = 'free'), count(*) filter (where tier = 'paid'),
		        count(*) filter (where disabled_at is not null)
		 from users where kind = 'person'`).Scan(&c.Total, &c.Free, &c.Paid, &c.Disabled)
	return c, err
}

// AdminDay 是一天的用量，所有用户加在一起。
type AdminDay struct {
	Day              string // YYYY-MM-DD
	NewUsers         int
	ActiveUsers      int // 这一天推过内容或用过 AI 的用户数
	PushCreated      int
	PushUpdated      int
	PushRejected     int
	Asks             int
	Translations     int
	PromptTokens     int64
	CompletionTokens int64
}

// AdminDaily 返回从 from 到 to（都是 YYYY-MM-DD，含两头）每天的用量，没有数据的那天也有一行。
// tz 是「哪一天」按哪个时区算。运营者用管理员令牌推的广播不算在内。
func (s *Store) AdminDaily(ctx context.Context, from, to, tz string) ([]AdminDay, error) {
	rows, err := s.Pool.Query(ctx,
		`with days as (
		   select generate_series($1::date, $2::date, interval '1 day')::date as day),
		 p as (
		   select (l.created_at at time zone $3)::date as day,
		          count(*) filter (where l.status = 'created') as created,
		          count(*) filter (where l.status = 'updated') as updated,
		          count(*) filter (where l.status = 'rejected') as rejected,
		          array_agg(distinct l.user_id) as users
		   from push_logs l join users u on u.id = l.user_id
		   where u.kind = 'person' and l.created_at >= ($1::date::timestamp at time zone $3)
		   group by 1),
		 a as (
		   select day, sum(requests) as asks, sum(translations) as translations,
		          sum(prompt_tokens) as prompt, sum(completion_tokens) as completion,
		          array_agg(user_id) as users
		   from ai_usage where day between $1::date and $2::date
		   group by 1),
		 n as (
		   select (created_at at time zone $3)::date as day, count(*) as c
		   from users where kind = 'person' and created_at >= ($1::date::timestamp at time zone $3)
		   group by 1)
		 select d.day::text, coalesce(n.c, 0),
		        (select count(distinct x) from unnest(coalesce(p.users, '{}') || coalesce(a.users, '{}')) as x),
		        coalesce(p.created, 0), coalesce(p.updated, 0), coalesce(p.rejected, 0),
		        coalesce(a.asks, 0), coalesce(a.translations, 0), coalesce(a.prompt, 0), coalesce(a.completion, 0)
		 from days d left join p using (day) left join a using (day) left join n using (day)
		 order by d.day`,
		from, to, tz)
	if err != nil {
		return nil, err
	}
	defer rows.Close()
	var out []AdminDay
	for rows.Next() {
		var d AdminDay
		if err := rows.Scan(&d.Day, &d.NewUsers, &d.ActiveUsers, &d.PushCreated, &d.PushUpdated, &d.PushRejected,
			&d.Asks, &d.Translations, &d.PromptTokens, &d.CompletionTokens); err != nil {
			return nil, err
		}
		out = append(out, d)
	}
	return out, rows.Err()
}

// AdminUser 是看板的用户表里的一行：这个人是谁，和他在一段时间里的用量。
type AdminUser struct {
	ID           string
	Tier         string
	Note         string
	CreatedAt    time.Time
	LastActiveAt *time.Time
	Disabled     bool
	Devices      []string // 没被移除的设备的名字
	Tokens       int      // 没被吊销的 Agent 令牌数

	PushCreated      int
	PushRejected     int
	Asks             int
	Translations     int
	PromptTokens     int64
	CompletionTokens int64
}

// adminUserSelect 的 $1 是用量从哪一刻算起，$2 是同一刻对应的日期（ai_usage 按天记）。
const adminUserSelect = `
	select u.id::text, u.tier, u.note, u.created_at, u.last_active_at, u.disabled_at is not null,
	       coalesce((select array_agg(d.name order by d.created_at) from devices d
	                 where d.user_id = u.id and d.revoked_at is null), '{}'),
	       (select count(*) from api_tokens t where t.user_id = u.id and t.revoked_at is null),
	       coalesce(p.created, 0), coalesce(p.rejected, 0),
	       coalesce(a.asks, 0), coalesce(a.translations, 0), coalesce(a.prompt, 0), coalesce(a.completion, 0)
	from users u
	left join (
	  select user_id, count(*) filter (where status = 'created') as created,
	         count(*) filter (where status = 'rejected') as rejected
	  from push_logs where created_at >= $1 group by 1) p on p.user_id = u.id
	left join (
	  select user_id, sum(requests) as asks, sum(translations) as translations,
	         sum(prompt_tokens) as prompt, sum(completion_tokens) as completion
	  from ai_usage where day >= $2::date group by 1) a on a.user_id = u.id
	where u.kind = 'person'`

func scanAdminUser(row interface{ Scan(...any) error }) (AdminUser, error) {
	var u AdminUser
	err := row.Scan(&u.ID, &u.Tier, &u.Note, &u.CreatedAt, &u.LastActiveAt, &u.Disabled, &u.Devices, &u.Tokens,
		&u.PushCreated, &u.PushRejected, &u.Asks, &u.Translations, &u.PromptTokens, &u.CompletionTokens)
	return u, notFound(err)
}

// AdminUsers 列出用户和他们从 since（那一天的起点）以来的用量，最近活跃的在前，最多 limit 个。
func (s *Store) AdminUsers(ctx context.Context, since time.Time, sinceDay string, limit int) ([]AdminUser, error) {
	rows, err := s.Pool.Query(ctx,
		adminUserSelect+` order by u.last_active_at desc nulls last, u.created_at desc limit $3`,
		since, sinceDay, limit)
	if err != nil {
		return nil, err
	}
	defer rows.Close()
	var out []AdminUser
	for rows.Next() {
		u, err := scanAdminUser(rows)
		if err != nil {
			return nil, err
		}
		out = append(out, u)
	}
	return out, rows.Err()
}

// AdminUser 返回一个用户和他从 since 以来的用量。
func (s *Store) AdminUser(ctx context.Context, userID string, since time.Time, sinceDay string) (AdminUser, error) {
	return scanAdminUser(s.Pool.QueryRow(ctx, adminUserSelect+` and u.id = $3`, since, sinceDay, userID))
}

// AdminSetUserNote 改运营者给用户写的备注。
func (s *Store) AdminSetUserNote(ctx context.Context, userID, note string) error {
	tag, err := s.Pool.Exec(ctx, `update users set note = $2 where id = $1 and kind = 'person'`, userID, note)
	if err != nil {
		return err
	}
	if tag.RowsAffected() == 0 {
		return ErrNotFound
	}
	return nil
}
