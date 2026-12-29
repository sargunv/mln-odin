package mln_engine

import "core:slice"
import "core:strings"
import "mln:support"

// Where a redirect goes, for the transports that follow redirects
// themselves.

// Whether `url` starts with `http://` or `https://`, in any letter case.
@(private, require_results)
has_http_scheme :: proc(url: string) -> bool {
	scheme, _, ok := support.split_once(url, "://")
	return ok && (support.eq_ignore_ascii_case(scheme, "http") || support.eq_ignore_ascii_case(scheme, "https"))
}

// The URL a redirect from `current` to `location` goes to: `location`
// resolved against `current` (RFC 3986, section 5.2). Not ok when it isn't an
// `http` or `https` URL. Returns memory from `allocator`.
@(private, require_results)
redirect_url :: proc(current, location: string, allocator := context.allocator) -> (url: string, ok: bool) {
	if has_http_scheme(location) {
		return strings.clone(location, allocator), true
	}
	if has_url_scheme(location) || !has_http_scheme(current) {
		return
	}

	scheme_end := strings.index(current, "://")
	scheme := current[:scheme_end]
	if strings.has_prefix(location, "//") {
		return strings.concatenate({scheme, ":", location}, allocator), true
	}

	authority_start := scheme_end + 3
	origin_end := len(current)
	if end := strings.index_any(current[authority_start:], "/?#"); end >= 0 {
		origin_end = authority_start + end
	}
	origin := current[:origin_end]
	path_end := strings.index_any(current, "?#")
	if path_end < 0 {
		path_end = len(current)
	}
	path_end = max(path_end, origin_end)
	if strings.has_prefix(location, "/") {
		path, suffix := split_url_path_suffix(location)
		return strings.concatenate({origin, remove_dot_segments(path, context.temp_allocator), suffix}, allocator),
			true
	}
	if strings.has_prefix(location, "?") {
		return strings.concatenate({current[:path_end], location}, allocator), true
	}
	if strings.has_prefix(location, "#") {
		fragment_start := strings.index_byte(current, '#')
		if fragment_start < 0 {
			fragment_start = len(current)
		}
		return strings.concatenate({current[:fragment_start], location}, allocator), true
	}

	current_path := current[origin_end:path_end]
	directory := "/"
	if last := strings.last_index_byte(current_path, '/'); last >= 0 {
		directory = current_path[:last + 1]
	}
	path, suffix := split_url_path_suffix(location)
	joined := strings.concatenate({directory, path}, context.temp_allocator)
	return strings.concatenate({origin, remove_dot_segments(joined, context.temp_allocator), suffix}, allocator), true
}

// Whether `value` starts with a scheme (a `:` before any `/`, `?` or `#`).
@(private = "file", require_results)
has_url_scheme :: proc(value: string) -> bool {
	index := strings.index_any(value, ":/?#")
	return index >= 0 && value[index] == ':'
}

// A URL reference's path, and its query and fragment. Both borrow `value`.
@(private = "file", require_results)
split_url_path_suffix :: proc(value: string) -> (path, suffix: string) {
	end := strings.index_any(value, "?#")
	if end < 0 {
		end = len(value)
	}
	return value[:end], value[end:]
}

// `path` without its `.` and `..` segments. Returns memory from `allocator`.
@(private, require_results)
remove_dot_segments :: proc(path: string, allocator := context.allocator) -> string {
	parts := strings.split(path, "/", context.temp_allocator)
	if !slice.contains(parts, ".") && !slice.contains(parts, "..") {
		return strings.clone(path, allocator)
	}
	has_trailing_slash :=
		strings.has_suffix(path, "/") || strings.has_suffix(path, "/.") || strings.has_suffix(path, "/..")
	segments := make([dynamic]string, context.temp_allocator)
	for part in parts {
		switch part {
		case "", ".":
		case "..":
			pop_safe(&segments)
		case:
			append(&segments, part)
		}
	}
	normalized := strings.builder_make(allocator)
	if strings.has_prefix(path, "/") {
		strings.write_byte(&normalized, '/')
	}
	for segment, i in segments {
		if i != 0 {
			strings.write_byte(&normalized, '/')
		}
		strings.write_string(&normalized, segment)
	}
	text := strings.to_string(normalized)
	if (has_trailing_slash && !strings.has_suffix(text, "/")) || text == "" {
		strings.write_byte(&normalized, '/')
	}
	return strings.to_string(normalized)
}
