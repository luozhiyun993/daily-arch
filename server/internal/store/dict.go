package store

import (
	"context"
	"encoding/csv"
	"errors"
	"fmt"
	"io"
	"strconv"
	"strings"

	"github.com/jackc/pgx/v5"
)

// DictEntry 是词典里的一个词条。
type DictEntry struct {
	Word        string
	Phonetic    string
	Translation string
	Definition  string
	Tag         string
	Collins     int
	Oxford      bool
	Exchange    string
}

// DictLookup 按小写形式查词条。大小写不同的词（May / may）会一起返回。
func (s *Store) DictLookup(ctx context.Context, lower string) ([]DictEntry, error) {
	rows, err := s.Pool.Query(ctx,
		`select word, phonetic, translation, definition, tag, collins, oxford, exchange
		 from dict_entries where lower = $1 order by frq = 0, frq, word`, lower)
	if err != nil {
		return nil, err
	}
	defer rows.Close()
	var out []DictEntry
	for rows.Next() {
		var e DictEntry
		if err := rows.Scan(&e.Word, &e.Phonetic, &e.Translation, &e.Definition, &e.Tag, &e.Collins, &e.Oxford, &e.Exchange); err != nil {
			return nil, err
		}
		out = append(out, e)
	}
	return out, rows.Err()
}

// DictLoaded 报告词典有没有导入过。
func (s *Store) DictLoaded(ctx context.Context) (bool, error) {
	var ok bool
	err := s.Pool.QueryRow(ctx, `select exists (select 1 from dict_entries)`).Scan(&ok)
	return ok, err
}

// ImportDict 从 ECDICT 的 CSV 导入词典，整体替换已有的词条。返回导入的条数。
//
// CSV 的表头是 word,phonetic,definition,translation,pos,collins,oxford,tag,bnc,frq,exchange,…
// 没有中文释义的词条不导入。
func (s *Store) ImportDict(ctx context.Context, r io.Reader) (int64, error) {
	rd := csv.NewReader(r)
	rd.FieldsPerRecord = -1
	rd.LazyQuotes = true
	rd.ReuseRecord = true
	header, err := rd.Read()
	if err != nil {
		return 0, fmt.Errorf("read header: %w", err)
	}
	col := map[string]int{}
	for i, name := range header {
		col[strings.TrimSpace(strings.TrimPrefix(name, "\xef\xbb\xbf"))] = i
	}
	for _, need := range []string{"word", "phonetic", "definition", "translation", "collins", "oxford", "tag", "bnc", "frq", "exchange"} {
		if _, ok := col[need]; !ok {
			return 0, fmt.Errorf("column %q is missing: this does not look like ecdict.csv", need)
		}
	}

	tx, err := s.Pool.Begin(ctx)
	if err != nil {
		return 0, err
	}
	defer tx.Rollback(ctx) //nolint:errcheck
	if _, err := tx.Exec(ctx, `create temporary table dict_stage (like dict_entries) on commit drop`); err != nil {
		return 0, err
	}

	var readErr error
	src := pgx.CopyFromFunc(func() ([]any, error) {
		for {
			rec, err := rd.Read()
			if errors.Is(err, io.EOF) {
				return nil, nil
			}
			if err != nil {
				var parseErr *csv.ParseError
				if errors.As(err, &parseErr) {
					continue // 个别格式有问题的行跳过
				}
				readErr = err
				return nil, err
			}
			get := func(name string) string {
				if i := col[name]; i < len(rec) {
					return strings.ToValidUTF8(strings.ReplaceAll(rec[i], "\x00", ""), "")
				}
				return ""
			}
			word := strings.TrimSpace(get("word"))
			translation := strings.TrimSpace(strings.ReplaceAll(get("translation"), `\n`, "\n"))
			if word == "" || translation == "" || len(word) > 80 {
				continue
			}
			atoi := func(name string) int {
				n, _ := strconv.Atoi(strings.TrimSpace(get(name)))
				return n
			}
			return []any{
				word, strings.ToLower(word), strings.TrimSpace(get("phonetic")), translation,
				strings.TrimSpace(strings.ReplaceAll(get("definition"), `\n`, "\n")),
				strings.TrimSpace(get("tag")), int16(min(atoi("collins"), 5)), atoi("oxford") > 0,
				atoi("bnc"), atoi("frq"), strings.TrimSpace(get("exchange")),
			}, nil
		}
	})
	if _, err := tx.CopyFrom(ctx, pgx.Identifier{"dict_stage"},
		[]string{"word", "lower", "phonetic", "translation", "definition", "tag", "collins", "oxford", "bnc", "frq", "exchange"},
		src); err != nil {
		if readErr != nil {
			return 0, fmt.Errorf("read csv: %w", readErr)
		}
		return 0, err
	}
	if _, err := tx.Exec(ctx, `truncate dict_entries`); err != nil {
		return 0, err
	}
	tag, err := tx.Exec(ctx,
		`insert into dict_entries select distinct on (word) * from dict_stage order by word, frq desc`)
	if err != nil {
		return 0, err
	}
	return tag.RowsAffected(), tx.Commit(ctx)
}
