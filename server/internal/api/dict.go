package api

import (
	"net/http"
	"strings"
	"unicode/utf8"

	"dailyarch/internal/dict"
	"dailyarch/internal/store"
)

type dictEntryOut struct {
	Word        string            `json:"word"`
	Phonetic    string            `json:"phonetic,omitempty"`
	Translation []string          `json:"translation"`
	Definition  []string          `json:"definition,omitempty"`
	Forms       map[string]string `json:"forms,omitempty"`
	Tags        []string          `json:"tags,omitempty"`
	Collins     int               `json:"collins,omitempty"`
	Oxford      bool              `json:"oxford,omitempty"`
}

func toDictOut(e store.DictEntry) *dictEntryOut {
	forms, _ := dict.ParseExchange(e.Exchange)
	return &dictEntryOut{
		Word: e.Word, Phonetic: e.Phonetic,
		Translation: dict.Lines(e.Translation), Definition: dict.Lines(e.Definition),
		Forms: forms, Tags: strings.Fields(e.Tag), Collins: e.Collins, Oxford: e.Oxford,
	}
}

// pickEntry 在大小写不同的同形词里选一个：完全一致的优先，其次是全小写的。
func pickEntry(entries []store.DictEntry, query string) *store.DictEntry {
	if len(entries) == 0 {
		return nil
	}
	lower := strings.ToLower(query)
	best := &entries[0]
	for i := range entries {
		switch entries[i].Word {
		case query:
			return &entries[i]
		case lower:
			best = &entries[i]
		}
	}
	return best
}

// dictLookup 查一个词。返回词条本身（entry）和它的原形（lemma），两者至少有一个。
//
// 点到 running 时：entry 是 running 自己的词条（如果词典里有），lemma 是 run。
func (s *Server) dictLookup(w http.ResponseWriter, r *http.Request, c clientAuth) {
	query := dict.Normalize(r.PathValue("word"))
	if query == "" || utf8.RuneCountInString(query) > 64 {
		writeError(w, http.StatusBadRequest, "validation_failed", "request is invalid",
			Issue{"word", "invalid: a word or short phrase, max 64 characters"})
		return
	}
	lookup := func(word string) (*store.DictEntry, bool) {
		entries, err := s.st.DictLookup(r.Context(), strings.ToLower(word))
		if err != nil {
			s.fail(w, r, err)
			return nil, false
		}
		return pickEntry(entries, word), true
	}

	entry, ok := lookup(query)
	if !ok {
		return
	}
	var lemma *store.DictEntry
	if entry != nil {
		if _, base := dict.ParseExchange(entry.Exchange); base != "" && !strings.EqualFold(base, entry.Word) {
			if lemma, ok = lookup(base); !ok {
				return
			}
		}
	} else {
		for _, cand := range dict.Candidates(strings.ToLower(query)) {
			if lemma, ok = lookup(cand); !ok {
				return
			}
			if lemma != nil {
				break
			}
		}
	}
	if entry == nil && lemma == nil {
		loaded, err := s.st.DictLoaded(r.Context())
		if err != nil {
			s.fail(w, r, err)
			return
		}
		if !loaded {
			writeError(w, http.StatusServiceUnavailable, "dict_not_loaded", "the dictionary has not been imported on this server")
			return
		}
		writeError(w, http.StatusNotFound, "not_found", "no entry for this word")
		return
	}
	out := map[string]any{"query": query}
	if entry != nil {
		out["entry"] = toDictOut(*entry)
	}
	if lemma != nil {
		out["lemma"] = toDictOut(*lemma)
	}
	// 词典内容不变，客户端和中间的缓存都可以放心存。
	w.Header().Set("Cache-Control", "private, max-age=86400")
	writeJSON(w, http.StatusOK, out)
}
