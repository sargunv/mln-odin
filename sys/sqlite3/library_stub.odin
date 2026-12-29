#+build !darwin
package mln_sys_sqlite3

import "core:c"
import "core:reflect"
import "core:strings"
import "core:sync"

import "mln:support"
import "mln:sys/platform"

// The SQLite that the program finds as it runs. `library_darwin.odin` says what
// each procedure does.

when ODIN_OS == .Windows {
	// Windows 10 and later have it.
	@(private = "file", rodata)
	library_names := [?]string{"winsqlite3.dll"}
} else {
	// The second is of the package for developers.
	@(private = "file", rodata)
	library_names := [?]string{"libsqlite3.so.0", "libsqlite3.so"}
}

// The library's functions, by their names there after `sqlite3_`.
@(private = "file")
Function :: enum {
	libversion,
	libversion_number,
	threadsafe,
	mutex_alloc,
	mutex_free,
	errstr,
	open_v2,
	close,
	extended_result_codes,
	busy_timeout,
	errcode,
	errmsg,
	changes,
	last_insert_rowid,
	get_autocommit,
	db_filename,
	next_stmt,
	prepare_v3,
	finalize,
	reset,
	clear_bindings,
	step,
	stmt_busy,
	bind_parameter_count,
	bind_null,
	bind_int64,
	bind_double,
	bind_text64,
	bind_blob64,
	bind_zeroblob,
	column_count,
	column_name,
	column_type,
	column_int64,
	column_double,
	column_blob,
	column_text,
	column_bytes,
}

@(private = "file")
Library :: struct {
	once:      sync.Once,
	// These are written under `once`. All of the functions are there, or none
	// and `problem` says why, in memory of the process.
	functions: [Function]rawptr,
	problem:   string,
}

@(private = "file")
library: Library

// Readies the library: "", or why the system has none. The first call looks for
// it, and it then stays loaded.
@(require_results)
load :: proc() -> (problem: string) {
	sync.once_do(&library.once, proc() {
		library.functions, library.problem = find_functions()
	})
	return library.problem
}

// The functions of the first of `library_names` that loads and has them all.
@(private = "file")
find_functions :: proc() -> (functions: [Function]rawptr, problem: string) {
	first_problem: string
	names: for name in library_names {
		handle, why := platform.library_open(name)
		if handle == nil {
			first_problem = first_problem if first_problem != "" else why
			continue
		}
		for &address, function in functions {
			symbol := strings.concatenate({"sqlite3_", reflect.enum_string(function)}, context.temp_allocator)
			address, _ = platform.library_symbol(handle, symbol)
			if address == nil {
				first_problem = strings.concatenate({name, " has no ", symbol}, context.temp_allocator)
				functions = {}
				platform.library_close(handle)
				continue names
			}
		}
		return functions, ""
	}
	return {}, strings.clone(first_problem, support.process_allocator())
}

libversion :: proc "c" () -> cstring {
	return (proc "c" () -> cstring)(library.functions[.libversion])()
}

libversion_number :: proc "c" () -> c.int {
	return (proc "c" () -> c.int)(library.functions[.libversion_number])()
}

threadsafe :: proc "c" () -> c.int {
	return (proc "c" () -> c.int)(library.functions[.threadsafe])()
}

mutex_alloc :: proc "c" (kind: c.int) -> ^Mutex {
	return (proc "c" (_: c.int) -> ^Mutex)(library.functions[.mutex_alloc])(kind)
}

mutex_free :: proc "c" (mutex: ^Mutex) {
	(proc "c" (_: ^Mutex))(library.functions[.mutex_free])(mutex)
}

errstr :: proc "c" (code: Result) -> cstring {
	return (proc "c" (_: Result) -> cstring)(library.functions[.errstr])(code)
}

open_v2 :: proc "c" (filename: cstring, db: ^^Sqlite, flags: Open_Flags, vfs: cstring) -> Result {
	return (proc "c" (_: cstring, _: ^^Sqlite, _: Open_Flags, _: cstring) -> Result)(library.functions[.open_v2])(
		filename,
		db,
		flags,
		vfs,
	)
}

close :: proc "c" (db: ^Sqlite) -> Result {
	return (proc "c" (_: ^Sqlite) -> Result)(library.functions[.close])(db)
}

extended_result_codes :: proc "c" (db: ^Sqlite, onoff: c.int) -> Result {
	return (proc "c" (_: ^Sqlite, _: c.int) -> Result)(library.functions[.extended_result_codes])(db, onoff)
}

busy_timeout :: proc "c" (db: ^Sqlite, ms: c.int) -> Result {
	return (proc "c" (_: ^Sqlite, _: c.int) -> Result)(library.functions[.busy_timeout])(db, ms)
}

errcode :: proc "c" (db: ^Sqlite) -> Result {
	return (proc "c" (_: ^Sqlite) -> Result)(library.functions[.errcode])(db)
}

errmsg :: proc "c" (db: ^Sqlite) -> cstring {
	return (proc "c" (_: ^Sqlite) -> cstring)(library.functions[.errmsg])(db)
}

changes :: proc "c" (db: ^Sqlite) -> c.int {
	return (proc "c" (_: ^Sqlite) -> c.int)(library.functions[.changes])(db)
}

last_insert_rowid :: proc "c" (db: ^Sqlite) -> i64 {
	return (proc "c" (_: ^Sqlite) -> i64)(library.functions[.last_insert_rowid])(db)
}

get_autocommit :: proc "c" (db: ^Sqlite) -> c.int {
	return (proc "c" (_: ^Sqlite) -> c.int)(library.functions[.get_autocommit])(db)
}

db_filename :: proc "c" (db: ^Sqlite, db_name: cstring) -> cstring {
	return (proc "c" (_: ^Sqlite, _: cstring) -> cstring)(library.functions[.db_filename])(db, db_name)
}

next_stmt :: proc "c" (db: ^Sqlite, stmt: ^Stmt) -> ^Stmt {
	return (proc "c" (_: ^Sqlite, _: ^Stmt) -> ^Stmt)(library.functions[.next_stmt])(db, stmt)
}

prepare_v3 :: proc "c" (
	db: ^Sqlite,
	sql: [^]u8,
	n_byte: c.int,
	flags: Prepare_Flags,
	stmt: ^^Stmt,
	tail: ^[^]u8,
) -> Result {
	return (proc "c" (_: ^Sqlite, _: [^]u8, _: c.int, _: Prepare_Flags, _: ^^Stmt, _: ^[^]u8) -> Result)(
		library.functions[.prepare_v3],
	)(
		db,
		sql,
		n_byte,
		flags,
		stmt,
		tail,
	)
}

finalize :: proc "c" (stmt: ^Stmt) -> Result {
	return (proc "c" (_: ^Stmt) -> Result)(library.functions[.finalize])(stmt)
}

reset :: proc "c" (stmt: ^Stmt) -> Result {
	return (proc "c" (_: ^Stmt) -> Result)(library.functions[.reset])(stmt)
}

clear_bindings :: proc "c" (stmt: ^Stmt) -> Result {
	return (proc "c" (_: ^Stmt) -> Result)(library.functions[.clear_bindings])(stmt)
}

step :: proc "c" (stmt: ^Stmt) -> Result {
	return (proc "c" (_: ^Stmt) -> Result)(library.functions[.step])(stmt)
}

stmt_busy :: proc "c" (stmt: ^Stmt) -> c.int {
	return (proc "c" (_: ^Stmt) -> c.int)(library.functions[.stmt_busy])(stmt)
}

bind_parameter_count :: proc "c" (stmt: ^Stmt) -> c.int {
	return (proc "c" (_: ^Stmt) -> c.int)(library.functions[.bind_parameter_count])(stmt)
}

bind_null :: proc "c" (stmt: ^Stmt, index: c.int) -> Result {
	return (proc "c" (_: ^Stmt, _: c.int) -> Result)(library.functions[.bind_null])(stmt, index)
}

bind_int64 :: proc "c" (stmt: ^Stmt, index: c.int, value: i64) -> Result {
	return (proc "c" (_: ^Stmt, _: c.int, _: i64) -> Result)(library.functions[.bind_int64])(stmt, index, value)
}

bind_double :: proc "c" (stmt: ^Stmt, index: c.int, value: f64) -> Result {
	return (proc "c" (_: ^Stmt, _: c.int, _: f64) -> Result)(library.functions[.bind_double])(stmt, index, value)
}

bind_text64 :: proc "c" (
	stmt: ^Stmt,
	index: c.int,
	data: [^]u8,
	n: u64,
	destructor: Destructor,
	encoding: u8,
) -> Result {
	return (proc "c" (_: ^Stmt, _: c.int, _: [^]u8, _: u64, _: Destructor, _: u8) -> Result)(
		library.functions[.bind_text64],
	)(
		stmt,
		index,
		data,
		n,
		destructor,
		encoding,
	)
}

bind_blob64 :: proc "c" (stmt: ^Stmt, index: c.int, data: rawptr, n: u64, destructor: Destructor) -> Result {
	return (proc "c" (_: ^Stmt, _: c.int, _: rawptr, _: u64, _: Destructor) -> Result)(
		library.functions[.bind_blob64],
	)(
		stmt,
		index,
		data,
		n,
		destructor,
	)
}

bind_zeroblob :: proc "c" (stmt: ^Stmt, index: c.int, n: c.int) -> Result {
	return (proc "c" (_: ^Stmt, _: c.int, _: c.int) -> Result)(library.functions[.bind_zeroblob])(stmt, index, n)
}

column_count :: proc "c" (stmt: ^Stmt) -> c.int {
	return (proc "c" (_: ^Stmt) -> c.int)(library.functions[.column_count])(stmt)
}

column_name :: proc "c" (stmt: ^Stmt, index: c.int) -> cstring {
	return (proc "c" (_: ^Stmt, _: c.int) -> cstring)(library.functions[.column_name])(stmt, index)
}

column_type :: proc "c" (stmt: ^Stmt, index: c.int) -> Datatype {
	return (proc "c" (_: ^Stmt, _: c.int) -> Datatype)(library.functions[.column_type])(stmt, index)
}

column_int64 :: proc "c" (stmt: ^Stmt, index: c.int) -> i64 {
	return (proc "c" (_: ^Stmt, _: c.int) -> i64)(library.functions[.column_int64])(stmt, index)
}

column_double :: proc "c" (stmt: ^Stmt, index: c.int) -> f64 {
	return (proc "c" (_: ^Stmt, _: c.int) -> f64)(library.functions[.column_double])(stmt, index)
}

column_blob :: proc "c" (stmt: ^Stmt, index: c.int) -> rawptr {
	return (proc "c" (_: ^Stmt, _: c.int) -> rawptr)(library.functions[.column_blob])(stmt, index)
}

column_text :: proc "c" (stmt: ^Stmt, index: c.int) -> [^]u8 {
	return (proc "c" (_: ^Stmt, _: c.int) -> [^]u8)(library.functions[.column_text])(stmt, index)
}

column_bytes :: proc "c" (stmt: ^Stmt, index: c.int) -> c.int {
	return (proc "c" (_: ^Stmt, _: c.int) -> c.int)(library.functions[.column_bytes])(stmt, index)
}
