package mln_third_party_rusqlite

import "base:runtime"

import "mln:sys/sqlite3"

// A prepared statement handle, and the statement cache's key for it.
@(private)
Raw_Statement :: struct {
	ptr:                 ^sqlite3.Stmt, // Owned; nil for a statement of no SQL, or once finalized.
	// Owned by the connection's allocator; "" for a statement outside the
	// cache.
	statement_cache_key: string,
}

// Finalizes the statement and frees its cache key; returns
// `sqlite3_finalize`'s result, the error of its last step if that failed.
// Leaves the zero value.
@(private)
raw_statement_finalize :: proc(stmt: ^Raw_Statement, allocator: runtime.Allocator) -> sqlite3.Result {
	r := sqlite3.finalize(stmt.ptr) // finalizing NULL is a no-op
	delete(stmt.statement_cache_key, allocator)
	stmt^ = {}
	return r
}
