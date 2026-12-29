package mln_third_party_httpmock

import "core:strings"
import "core:sync"

// The first registered mock that matches `request`, counted; nil when none
// does.
@(private)
server_match :: proc(server: ^Mock_Server, request: ^Request) -> ^Mock {
	sync.mutex_lock(&server.mutex)
	defer sync.mutex_unlock(&server.mutex)
	for m in server.mocks {
		if when_matches(&m.request, request) {
			sync.atomic_add_explicit(&m.calls, 1, .Seq_Cst)
			return m
		}
	}
	return nil
}

// Whether `request` meets every requirement of `w`: method ASCII-case-
// insensitively; path, query parameters and header values byte for byte;
// header names ASCII-case-insensitively.
@(private)
when_matches :: proc(w: ^When, request: ^Request) -> bool {
	if w.method != "" && !strings.equal_fold(w.method, request.method) {
		return false
	}
	if w.path != "" && w.path != request.path {
		return false
	}
	for want in w.query_params {
		found := false
		for p in request.query_params {
			if p.name == want.name && p.value == want.value {
				found = true
				break
			}
		}
		if !found {
			return false
		}
	}
	for name in w.query_params_missing {
		for p in request.query_params {
			if p.name == name {
				return false
			}
		}
	}
	for want in w.headers {
		found := false
		for h in request.headers {
			if strings.equal_fold(h.name, want.name) && h.value == want.value {
				found = true
				break
			}
		}
		if !found {
			return false
		}
	}
	for name in w.headers_missing {
		for h in request.headers {
			if strings.equal_fold(h.name, name) {
				return false
			}
		}
	}
	return true
}

// Appends the `name=value` pairs of `query`, split at `&` (skipping empty
// pairs) and at each pair's first `=`, with `+` decoded to a space and `%XX` to
// its byte. The strings are allocated from `params`' allocator.
@(private)
form_urlencoded_parse :: proc(query: string, params: ^[dynamic]Query_Param) {
	rest := query
	for pair in strings.split_iterator(&rest, "&") {
		if pair == "" {
			continue
		}
		name, value := pair, ""
		if eq := strings.index_byte(pair, '='); eq >= 0 {
			name, value = pair[:eq], pair[eq + 1:]
		}
		append(params, Query_Param{form_decode(name, params.allocator), form_decode(value, params.allocator)})
	}
}

// `s` with `+` decoded to a space and each `%XX` to its byte; a `%` not
// followed by two hex digits stays as it is. Returns memory from `allocator`.
@(private = "file")
form_decode :: proc(s: string, allocator := context.allocator) -> string {
	if len(s) == 0 {
		return ""
	}
	out := make([dynamic]u8, 0, len(s), allocator)
	for i := 0; i < len(s); i += 1 {
		switch s[i] {
		case '+':
			append(&out, ' ')
		case '%':
			if i + 2 < len(s) {
				hi, hi_ok := hex_value(s[i + 1])
				lo, lo_ok := hex_value(s[i + 2])
				if hi_ok && lo_ok {
					append(&out, hi << 4 | lo)
					i += 2
					continue
				}
			}
			append(&out, '%')
		case:
			append(&out, s[i])
		}
	}
	return string(out[:])
}

@(private = "file")
hex_value :: proc(c_: u8) -> (value: u8, ok: bool) {
	switch c_ {
	case '0' ..= '9':
		return c_ - '0', true
	case 'a' ..= 'f':
		return c_ - 'a' + 10, true
	case 'A' ..= 'F':
		return c_ - 'A' + 10, true
	}
	return 0, false
}
