package mln_third_party_httpmock

import "core:time"

// A request or response header: its name and value.
Header :: struct {
	name:  string,
	value: string,
}

// A query parameter: its name and value, both form-urlencoded-decoded.
Query_Param :: struct {
	name:  string,
	value: string,
}

// What a request must be for a mock to answer it. An empty field requires
// nothing.
//
//	When{method = "GET", path = "/a", query_params = {{"k", "v"}}, headers = {{"X-A", "1"}}, headers_missing = {"X-B"}}
//
// `mock_server_mock` copies it, so its strings and slices may be temporary.
When :: struct {
	// Compared ASCII-case-insensitively.
	method:               string,
	// The request target's path, without its query, compared byte for byte
	// (still percent-encoded, as the client sent it).
	path:                 string,
	// Each must appear in the request's query with exactly this value, once the
	// query is form-urlencoded-decoded (`+` is a space, `%XX` a byte; a query
	// that decodes to invalid UTF-8 compares as raw bytes).
	query_params:         []Query_Param,
	// No parameter of the query has one of these names.
	query_params_missing: []string,
	// Each must appear on the request with exactly this value; names compare
	// ASCII-case-insensitively.
	headers:              []Header,
	// The request carries no header of one of these names
	// (ASCII-case-insensitively).
	headers_missing:      []string,
}

// How a mock answers.
//
//	Then{status = 200, headers = {{"ETag", `"v1"`}}, body = "hello", delay = 100 * time.Millisecond}
//
// `mock_server_mock` copies it, so its strings and slices may be temporary.
Then :: struct {
	// 0 is 200.
	status:  int,
	// Sent in this order, with their names as written. The server adds
	// `content-length` (except to a 1xx, 204 or 304) and `date` unless these
	// name them.
	headers: []Header,
	// Any bytes (`string(bytes)` for a `[]u8`). A HEAD request, or a 1xx, 204
	// or 304 status, gets none.
	body:    string,
	// How long the server waits, once the request has matched and been counted,
	// before it answers. The wait ends without an answer, and the connection
	// closes, when the client closes the connection or the server is destroyed.
	delay:   time.Duration,
}
