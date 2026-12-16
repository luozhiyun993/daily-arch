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

// UseAITranslation 给用户在某一天的翻译次数加一，规则和 UseAI 一样，只是另一个计数。
func (s *Store) UseAITranslation(ctx context.Context, userID, day string, limit int) (int, error) {
	var used int
	err := s.Pool.QueryRow(ctx,
		`insert into ai_usage as u (user_id, day, translations) values ($1, $2::date, 1)
		 on conflict (user_id, day) do update set translations = u.translations + 1
		 where $3 <= 0 or u.translations < $3
		 returning translations`, userID, day, limit).Scan(&used)
	if notFound(err) == ErrNotFound {
		return 0, ErrQuota
	}
	return used, err
}

// AddAITokens 把一次回答用掉的 token 加到用户当天的用量上。
func (s *Store) AddAITokens(ctx context.Context, userID, day string, prompt, completion int) error {
	_, err := s.Pool.Exec(ctx,
		`insert into ai_usage as u (user_id, day, prompt_tokens, completion_tokens) values ($1, $2::date, $3, $4)
		 on conflict (user_id, day) do update set
		   prompt_tokens = u.prompt_tokens + excluded.prompt_tokens,
		   completion_tokens = u.completion_tokens + excluded.completion_tokens`,
		userID, day, prompt, completion)
	return err
}

// AIUsed 返回用户在某一天已经提问和翻译的次数。
func (s *Store) AIUsed(ctx context.Context, userID, day string) (requests, translations int, err error) {
	err = s.Pool.QueryRow(ctx,
		`select coalesce(sum(requests), 0), coalesce(sum(translations), 0)
		 from ai_usage where user_id = $1 and day = $2::date`,
		userID, day).Scan(&requests, &translations)
	return requests, translations, err
}
