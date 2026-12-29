package mln_third_party_httpmock

import "base:runtime"
import "core:sync"
import "core:testing"

// A registered mock. Its server owns it: a `^Mock` is valid until
// `mock_server_destroy`. A request that several mocks match goes to the one
// registered first.
Mock :: struct {
	request:  When, // Owned: every string and slice.
	response: Then, // Owned: every string and slice.
	// Requests the mock answered, counted before its delay and response.
	calls:    int, // atomic
}

// How many requests the mock has matched. A request is counted before its
// response is sent, so once a client has the response it is counted.
mock_calls :: proc(m: ^Mock) -> int {
	return sync.atomic_load_explicit(&m.calls, .Seq_Cst)
}

// Fails the test unless the mock has matched exactly `count` requests. Returns
// whether it had.
mock_assert_calls :: proc(t: ^testing.T, m: ^Mock, count: int, loc := #caller_location) -> bool {
	return testing.expectf(
		t,
		mock_calls(m) == count,
		"the mock matched %d requests, not %d",
		mock_calls(m),
		count,
		loc = loc,
	)
}

// Fails the test unless the mock has matched exactly one request. Returns
// whether it had.
mock_assert :: proc(t: ^testing.T, m: ^Mock, loc := #caller_location) -> bool {
	return mock_assert_calls(t, m, 1, loc)
}

// Copies `request` and `response` into a new mock in `allocator`.
@(private)
mock_create :: proc(request: When, response: Then, allocator: runtime.Allocator) -> ^Mock {
	m := new(Mock, allocator)
	m.request = When {
		method               = clone_string(request.method, allocator),
		path                 = clone_string(request.path, allocator),
		query_params         = clone_query_params(request.query_params, allocator),
		query_params_missing = clone_strings(request.query_params_missing, allocator),
		headers              = clone_headers(request.headers, allocator),
		headers_missing      = clone_strings(request.headers_missing, allocator),
	}
	m.response = Then {
		status  = response.status,
		headers = clone_headers(response.headers, allocator),
		body    = clone_string(response.body, allocator),
		delay   = response.delay,
	}
	return m
}

// Frees `m` and everything it owns, from the allocator `mock_create` used.
@(private)
mock_destroy :: proc(m: ^Mock, allocator: runtime.Allocator) {
	delete(m.request.method, allocator)
	delete(m.request.path, allocator)
	destroy_query_params(m.request.query_params, allocator)
	destroy_strings(m.request.query_params_missing, allocator)
	destroy_headers(m.request.headers, allocator)
	destroy_strings(m.request.headers_missing, allocator)
	destroy_headers(m.response.headers, allocator)
	delete(m.response.body, allocator)
	free(m, allocator)
}

// A copy of `s` in `allocator`. The copy of an empty string owns nothing.
@(private = "file")
clone_string :: proc(s: string, allocator: runtime.Allocator) -> string {
	if len(s) == 0 {
		return ""
	}
	bytes := make([]u8, len(s), allocator)
	copy(bytes, s)
	return string(bytes)
}

@(private = "file")
clone_strings :: proc(list: []string, allocator: runtime.Allocator) -> []string {
	if len(list) == 0 {
		return nil
	}
	cloned := make([]string, len(list), allocator)
	for s, i in list {
		cloned[i] = clone_string(s, allocator)
	}
	return cloned
}

@(private = "file")
clone_headers :: proc(headers: []Header, allocator: runtime.Allocator) -> []Header {
	if len(headers) == 0 {
		return nil
	}
	cloned := make([]Header, len(headers), allocator)
	for h, i in headers {
		cloned[i] = {clone_string(h.name, allocator), clone_string(h.value, allocator)}
	}
	return cloned
}

@(private = "file")
clone_query_params :: proc(params: []Query_Param, allocator: runtime.Allocator) -> []Query_Param {
	if len(params) == 0 {
		return nil
	}
	cloned := make([]Query_Param, len(params), allocator)
	for p, i in params {
		cloned[i] = {clone_string(p.name, allocator), clone_string(p.value, allocator)}
	}
	return cloned
}

@(private = "file")
destroy_strings :: proc(list: []string, allocator: runtime.Allocator) {
	for s in list {
		delete(s, allocator)
	}
	delete(list, allocator)
}

@(private = "file")
destroy_headers :: proc(headers: []Header, allocator: runtime.Allocator) {
	for h in headers {
		delete(h.name, allocator)
		delete(h.value, allocator)
	}
	delete(headers, allocator)
}

@(private = "file")
destroy_query_params :: proc(params: []Query_Param, allocator: runtime.Allocator) {
	for p in params {
		delete(p.name, allocator)
		delete(p.value, allocator)
	}
	delete(params, allocator)
}
