package store

import (
	"context"
	"time"
)

// 运营者在后台改的设置：一项一行，值是 JSON，由调用的人自己编码和解码。

// Setting 读一项设置。没存过时返回 ErrNotFound。
func (s *Store) Setting(ctx context.Context, key string) (value []byte, updatedAt time.Time, err error) {
	err = s.Pool.QueryRow(ctx, `select value::text, updated_at from settings where key = $1`, key).Scan(&value, &updatedAt)
	return value, updatedAt, notFound(err)
}

// PutSetting 保存一项设置，返回保存的时间。
func (s *Store) PutSetting(ctx context.Context, key string, value []byte) (time.Time, error) {
	var at time.Time
	err := s.Pool.QueryRow(ctx,
		`insert into settings (key, value) values ($1, $2::jsonb)
		 on conflict (key) do update set value = excluded.value, updated_at = now()
		 returning updated_at`, key, string(value)).Scan(&at)
	return at, err
}

// DeleteSetting 删掉一项设置。本来就没有也不算错。
func (s *Store) DeleteSetting(ctx context.Context, key string) error {
	_, err := s.Pool.Exec(ctx, `delete from settings where key = $1`, key)
	return err
}
