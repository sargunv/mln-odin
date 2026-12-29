package mln_third_party_rusqlite

import "base:runtime"
import "core:strings"

import "mln:support"
import "mln:sys/sqlite3"

// A statement checked out of the connection's cache. `cached_statement_destroy`
// returns it to the cache.
Cached_Statement :: struct {
	// Its handle is nil once discarded.
	using statement: Statement,
}

// The connection's prepared statement for `sql` (with surrounding whitespace
// trimmed), prepared on first use with SQLITE_PREPARE_PERSISTENT. The
// statement leaves the cache until `cached_statement_destroy` returns it;
// asking for the same SQL meanwhile prepares another. Fails like
// `connection_prepare`.
connection_prepare_cached :: proc(conn: ^Connection, sql: string) -> (stmt: Cached_Statement, err: Error) {
	return statement_cache_get(&conn.cache, conn, sql)
}

// Returns the statement to the cache with its bindings cleared, finalizing the
// least recently returned one when the cache is full, or a statement of the
// same SQL already back in it. Does nothing for a statement that was returned.
cached_statement_destroy :: proc(stmt: ^Cached_Statement) {
	if stmt.conn == nil {
		return
	}
	conn := stmt.conn
	raw := stmt.stmt
	stmt^ = {}
	if raw.ptr != nil {
		// Rows reset the statement when they are destroyed; reset it here
		// too, so a forgotten `rows_destroy` can't leave a read open in the
		// cache.
		sqlite3.reset(raw.ptr)
	}
	statement_cache_stmt(&conn.cache, raw, conn.allocator)
}

// Finalizes the statement instead of returning it to the cache.
cached_statement_discard :: proc(stmt: ^Cached_Statement) {
	statement_destroy(&stmt.statement)
}

// An LRU cache of prepared statements by SQL text.
// Cell: single-thread.
@(private)
Statement_Cache :: struct {
	entries: [STATEMENT_CACHE_DEFAULT_CAPACITY]Statement_Cache_Entry,
	clock:   u64, // the `used` stamp of the latest insertion
}

@(private = "file")
Statement_Cache_Entry :: struct {
	stmt: Raw_Statement, // Owned; empty when `stmt.ptr` is nil.
	used: u64,
}

@(private = "file")
statement_cache_get :: proc(
	cache: ^Statement_Cache,
	conn: ^Connection,
	sql: string,
) -> (
	stmt: Cached_Statement,
	err: Error,
) {
	trimmed := support.trim(sql)
	for &entry in cache.entries {
		if entry.stmt.ptr != nil && entry.stmt.statement_cache_key == trimmed {
			raw := entry.stmt
			entry = {}
			return Cached_Statement{Statement{conn, raw}}, nil
		}
	}
	prepared := connection_prepare_with_flags(conn, trimmed, {.Persistent}) or_return
	prepared.stmt.statement_cache_key = strings.clone(trimmed, conn.allocator)
	return Cached_Statement{prepared}, nil
}

// Returns `stmt` to the cache; takes ownership of it.
@(private = "file")
statement_cache_stmt :: proc(cache: ^Statement_Cache, stmt: Raw_Statement, allocator: runtime.Allocator) {
	stmt := stmt
	if stmt.ptr == nil {
		raw_statement_finalize(&stmt, allocator) // frees the key of a statement of no SQL
		return
	}
	sqlite3.clear_bindings(stmt.ptr)
	cache.clock += 1
	slot: ^Statement_Cache_Entry
	for &entry in cache.entries {
		if entry.stmt.ptr != nil && entry.stmt.statement_cache_key == stmt.statement_cache_key {
			slot = &entry // replaced, as the LRU cache replaces a key's value
			break
		}
		if slot == nil || slot.stmt.ptr != nil && (entry.stmt.ptr == nil || entry.used < slot.used) {
			slot = &entry
		}
	}
	raw_statement_finalize(&slot.stmt, allocator)
	slot^ = {stmt, cache.clock}
}

// Finalizes every cached statement.
@(private)
statement_cache_flush :: proc(cache: ^Statement_Cache, allocator: runtime.Allocator) {
	for &entry in cache.entries {
		raw_statement_finalize(&entry.stmt, allocator)
		entry = {}
	}
}
