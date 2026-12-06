package store

import (
	"context"
	"errors"
	"time"

	"github.com/jackc/pgx/v5"
)

// Scene 是一个实战项目。Doc 只在取单个项目时填。
type Scene struct {
	ID          string
	Scope       string
	OwnerUserID string
	ExternalID  string
	TrackKey    string
	TrackTitle  string
	Title       string
	TitleZh     string
	Summary     string
	Level       string
	Minutes     *int
	Schema      int
	Doc         string // JSON
	Notify      bool
	CreatedAt   time.Time
	UpdatedAt   time.Time
}

// ScenePush 是一次实战项目的推送。
type ScenePush struct {
	Scene
	TokenID string

	// 只在新建时检查，<= 0 表示不限。
	DailyQuota int
	DayStart   time.Time
}

// PushScene 写入一个实战项目。同一用户下同一个 external_id 视为整体覆盖。
func (s *Store) PushScene(ctx context.Context, p ScenePush) (id string, created bool, err error) {
	tx, err := s.Pool.Begin(ctx)
	if err != nil {
		return "", false, err
	}
	defer tx.Rollback(ctx) //nolint:errcheck

	var deleted bool
	err = tx.QueryRow(ctx,
		`select deleted_at is not null from scenes where owner_user_id = $1 and external_id = $2 for update`,
		p.OwnerUserID, p.ExternalID).Scan(&deleted)
	if err != nil && !errors.Is(err, pgx.ErrNoRows) {
		return "", false, err
	}
	created = err != nil || deleted

	if created && p.DailyQuota > 0 {
		var n int
		if err := tx.QueryRow(ctx,
			`select count(*) from push_logs
			 where user_id = $1 and kind = 'scene' and status = 'created' and created_at >= $2`,
			p.OwnerUserID, p.DayStart).Scan(&n); err != nil {
			return "", false, err
		}
		if n >= p.DailyQuota {
			return "", false, ErrQuota
		}
	}

	err = tx.QueryRow(ctx,
		`insert into scenes as s
		   (scope, owner_user_id, token_id, external_id, track_key, track_title,
		    title, title_zh, summary, level, minutes, schema, doc, notify)
		 values ($1, $2, $3, $4, $5, $6, $7, $8, $9, $10, $11, $12, $13::text::jsonb, $14)
		 on conflict (owner_user_id, external_id) do update set
		   scope = excluded.scope, token_id = excluded.token_id,
		   track_key = excluded.track_key, track_title = excluded.track_title,
		   title = excluded.title, title_zh = excluded.title_zh, summary = excluded.summary,
		   level = excluded.level, minutes = excluded.minutes, schema = excluded.schema,
		   doc = excluded.doc, notify = excluded.notify, updated_at = now(),
		   created_at = case when s.deleted_at is not null then now() else s.created_at end,
		   deleted_at = null
		 returning s.id::text`,
		p.Scope, p.OwnerUserID, p.TokenID, p.ExternalID, p.TrackKey, p.TrackTitle,
		p.Title, p.TitleZh, p.Summary, p.Level, p.Minutes, p.Schema, p.Doc, p.Notify).Scan(&id)
	if err != nil {
		return "", false, err
	}
	status := "updated"
	if created {
		status = "created"
	}
	if _, err := tx.Exec(ctx,
		`insert into push_logs (token_id, user_id, kind, status, content_id, external_id)
		 values ($1, $2, 'scene', $3, $4, $5)`,
		p.TokenID, p.OwnerUserID, status, id, p.ExternalID); err != nil {
		return "", false, err
	}
	return id, created, tx.Commit(ctx)
}

// DeleteScene 撤回自己推的一个实战项目。
func (s *Store) DeleteScene(ctx context.Context, ownerUserID, tokenID, id string) error {
	tx, err := s.Pool.Begin(ctx)
	if err != nil {
		return err
	}
	defer tx.Rollback(ctx) //nolint:errcheck
	var externalID string
	err = tx.QueryRow(ctx,
		`update scenes set deleted_at = now(), updated_at = now()
		 where id = $1 and owner_user_id = $2 and deleted_at is null returning external_id`,
		id, ownerUserID).Scan(&externalID)
	if err != nil {
		return notFound(err)
	}
	if _, err := tx.Exec(ctx,
		`insert into push_logs (token_id, user_id, kind, status, content_id, external_id)
		 values ($1, $2, 'scene', 'deleted', $3, $4)`,
		tokenID, ownerUserID, id, externalID); err != nil {
		return err
	}
	return tx.Commit(ctx)
}

const sceneCols = `id::text, scope, owner_user_id::text, external_id, track_key, track_title,
	title, title_zh, summary, level, minutes, schema, notify, created_at, updated_at`

const sceneVisible = `deleted_at is null and (scope = 'broadcast' or owner_user_id = $1)`

func scanScene(row pgx.Row, withDoc bool) (Scene, error) {
	var sc Scene
	dest := []any{&sc.ID, &sc.Scope, &sc.OwnerUserID, &sc.ExternalID, &sc.TrackKey, &sc.TrackTitle,
		&sc.Title, &sc.TitleZh, &sc.Summary, &sc.Level, &sc.Minutes, &sc.Schema, &sc.Notify, &sc.CreatedAt, &sc.UpdatedAt}
	if withDoc {
		dest = append(dest, &sc.Doc)
	}
	return sc, notFound(row.Scan(dest...))
}

// Scenes 返回用户能看到的全部实战项目（带内容，用来汇总每一节）：自己的在前，新的在前。
func (s *Store) Scenes(ctx context.Context, userID string) ([]Scene, error) {
	rows, err := s.Pool.Query(ctx,
		`select `+sceneCols+`, doc::text from scenes where `+sceneVisible+`
		 order by (owner_user_id = $1) desc, created_at desc, id`, userID)
	if err != nil {
		return nil, err
	}
	defer rows.Close()
	var out []Scene
	for rows.Next() {
		sc, err := scanScene(rows, true)
		if err != nil {
			return nil, err
		}
		out = append(out, sc)
	}
	return out, rows.Err()
}

// SceneByID 返回用户能看到的一个实战项目。
func (s *Store) SceneByID(ctx context.Context, userID, id string) (Scene, error) {
	return scanScene(s.Pool.QueryRow(ctx,
		`select `+sceneCols+`, doc::text from scenes where id = $2 and `+sceneVisible, userID, id), true)
}

// SceneChanges 返回 (since, until] 之间新建的、用户能看到的实战项目。
func (s *Store) SceneChanges(ctx context.Context, userID string, since, until time.Time, limit int) ([]Scene, error) {
	rows, err := s.Pool.Query(ctx,
		`select `+sceneCols+` from scenes where `+sceneVisible+`
		 and created_at > $2 and created_at <= $3 order by created_at, id limit $4`,
		userID, since, until, limit)
	if err != nil {
		return nil, err
	}
	defer rows.Close()
	var out []Scene
	for rows.Next() {
		sc, err := scanScene(rows, false)
		if err != nil {
			return nil, err
		}
		out = append(out, sc)
	}
	return out, rows.Err()
}
