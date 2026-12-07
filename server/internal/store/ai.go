package store

import "context"

// UseAI 给用户在某一天（YYYY-MM-DD）的提问次数加一，返回加完之后的次数。
// limit > 0 且已经用满时不加，返回 ErrQuota。
func (s *Store) UseAI(ctx context.Context, userID, day string, limit int) (int, error) {
	var used int
	err := s.Pool.QueryRow(ctx,
		`insert into ai_usage as u (user_id, day, requests) values ($1, $2::date, 1)
		 on conflict (user_id, day) do update set requests = u.requests + 1
		 where $3 <= 0 or u.requests < $3
		 returning requests`, userID, day, limit).Scan(&used)
	if notFound(err) == ErrNotFound {
		return 0, ErrQuota
	}
	return used, err
}

// AIUsed 返回用户在某一天已经提问的次数。
func (s *Store) AIUsed(ctx context.Context, userID, day string) (int, error) {
	var used int
	err := s.Pool.QueryRow(ctx,
		`select coalesce((select requests from ai_usage where user_id = $1 and day = $2::date), 0)`,
		userID, day).Scan(&used)
	return used, err
}
