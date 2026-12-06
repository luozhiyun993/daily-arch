package store

import (
	"context"
	"time"

	"github.com/jackc/pgx/v5"
)

// SyncRecord 是一条学习数据：记忆本条目、复习日志、进度或足迹。
type SyncRecord struct {
	Kind      string
	ID        string
	Data      string // JSON
	UpdatedAt time.Time
	Deleted   bool
}

// Sync 先写入客户端带来的改动，再返回 since 之后的全部改动。
//
// 写入按更新时间后写覆盖：只有比库里那条更新的才会落库。
// 返回的 cursor 是下次调用该带的 since；more 为 true 表示还有没取完的。
// maxRecords > 0 时，用户的记录总数不能超过它。
func (s *Store) Sync(ctx context.Context, userID string, since int64, changes []SyncRecord, limit, maxRecords int) (out []SyncRecord, cursor int64, more bool, err error) {
	tx, err := s.Pool.Begin(ctx)
	if err != nil {
		return nil, 0, false, err
	}
	defer tx.Rollback(ctx) //nolint:errcheck

	// 同一个用户的同步串行执行：seq 的大小顺序和提交顺序一致，增量下发才不会漏。
	if _, err := tx.Exec(ctx, `select pg_advisory_xact_lock(hashtextextended($1, 0))`, userID); err != nil {
		return nil, 0, false, err
	}

	if len(changes) > 0 {
		if maxRecords > 0 {
			var n int
			if err := tx.QueryRow(ctx, `select count(*) from sync_records where user_id = $1`, userID).Scan(&n); err != nil {
				return nil, 0, false, err
			}
			if n+len(changes) > maxRecords {
				return nil, 0, false, ErrStorage
			}
		}
		batch := &pgx.Batch{}
		for _, c := range changes {
			batch.Queue(
				`insert into sync_records as r (user_id, kind, id, data, updated_at, deleted, seq)
				 values ($1, $2, $3, $4::text::jsonb, least($5::timestamptz, now()), $6, nextval('sync_seq'))
				 on conflict (user_id, kind, id) do update set
				   data = excluded.data, updated_at = excluded.updated_at,
				   deleted = excluded.deleted, seq = excluded.seq
				 where r.updated_at < excluded.updated_at`,
				userID, c.Kind, c.ID, c.Data, c.UpdatedAt, c.Deleted)
		}
		if err := tx.SendBatch(ctx, batch).Close(); err != nil {
			return nil, 0, false, err
		}
	}

	rows, err := tx.Query(ctx,
		`select kind, id, data::text, updated_at, deleted, seq from sync_records
		 where user_id = $1 and seq > $2 order by seq limit $3`, userID, since, limit+1)
	if err != nil {
		return nil, 0, false, err
	}
	defer rows.Close()
	cursor = since
	for rows.Next() {
		if len(out) == limit {
			more = true
			break
		}
		var r SyncRecord
		if err := rows.Scan(&r.Kind, &r.ID, &r.Data, &r.UpdatedAt, &r.Deleted, &cursor); err != nil {
			return nil, 0, false, err
		}
		out = append(out, r)
	}
	rows.Close()
	if err := rows.Err(); err != nil {
		return nil, 0, false, err
	}
	return out, cursor, more, tx.Commit(ctx)
}
