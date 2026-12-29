package mln_engine

// feature: sqlite-cache
@(require) import "core:fmt"
// feature: sqlite-cache
@(require) import "core:strings"
// feature: sqlite-cache
@(require) import "core:time"
// feature: sqlite-cache
@(require) import "mln:support"
// feature: sqlite-cache
@(require) import rusqlite "mln:third_party/rusqlite"

// Schema creation, migrations, and vacuuming for `Offline_Database`.

when HAS_CACHE_DATABASE {
	@(private)
	offline_database_initialize :: proc(self: ^Offline_Database) -> Database_Error {
		if self.db != nil {
			return nil
		}

		flags := rusqlite.Open_Flags{.Read_Only, .URI} if self.read_only else rusqlite.OPEN_FLAGS_DEFAULT
		connection, open_err := rusqlite.connection_open_with_flags(self.path, flags, self.allocator)
		database_error_from_error(open_err) or_return
		self.db = connection
		db := offline_database_db(self) or_return
		database_error_from_error(
			rusqlite.connection_busy_timeout(db, time.Duration(max(i32)) * time.Millisecond),
		) or_return
		database_error_from_error(exec(db, "PRAGMA foreign_keys = ON")) or_return
		if self.read_only {
			return nil
		}

		user_version := offline_database_pragma_i64(self, "PRAGMA user_version") or_return
		switch user_version {
		case 0, 1:
			// Newly created database, or old cache-only database; remove
			// old table if it exists.
			offline_database_remove_old_cache_table(self) or_return
			return offline_database_create_schema(self)
		case 2 ..= 6:
			if user_version == 2 {
				offline_database_migrate_to_version3(self) or_return
			}
			// 3: Removed migration, see below.
			if user_version <= 4 {
				offline_database_migrate_to_version5(self) or_return
			}
			if user_version <= 5 {
				offline_database_migrate_to_version6(self) or_return
			}
			// 6: Happy path; we're done
			return nil
		}
		// Downgrade: delete the database and try to reinitialize.
		offline_database_remove_existing(self) or_return
		return offline_database_initialize(self)
	}

	@(private = "file")
	offline_database_remove_old_cache_table :: proc(self: ^Offline_Database) -> Database_Error {
		offline_database_check_flags(self) or_return
		db := offline_database_db(self) or_return
		database_error_from_error(exec(db, "DROP TABLE IF EXISTS http_cache")) or_return
		if self.autopack {
			offline_database_vacuum(self) or_return
		}
		return nil
	}

	@(private = "file")
	offline_database_create_schema :: proc(self: ^Offline_Database) -> Database_Error {
		offline_database_check_flags(self) or_return

		offline_database_vacuum(self) or_return
		db := offline_database_db(self) or_return
		database_error_from_error(exec(db, "PRAGMA journal_mode = DELETE")) or_return
		database_error_from_error(exec(db, "PRAGMA synchronous = FULL")) or_return
		change :: proc(self: ^Offline_Database) -> Database_Error {
			db := offline_database_db(self) or_return
			database_error_from_error(exec(db, OFFLINE_DATABASE_SCHEMA)) or_return
			database_error_from_error(exec(db, CREATE_TILES_SIZE_INDEX_SQL)) or_return
			database_error_from_error(exec(db, CREATE_RESOURCES_SIZE_INDEX_SQL)) or_return
			return database_error_from_error(exec(db, "PRAGMA user_version = 6"))
		}
		offline_database_begin(self, .Deferred) or_return
		return offline_database_end(self, change(self))
	}

	@(private = "file")
	offline_database_migrate_to_version3 :: proc(self: ^Offline_Database) -> Database_Error {
		offline_database_check_flags(self) or_return
		offline_database_vacuum(self) or_return
		db := offline_database_db(self) or_return
		return database_error_from_error(exec(db, "PRAGMA user_version = 3"))
	}

	// No released database has schema version 4, so nothing migrates to it.

	@(private = "file")
	offline_database_migrate_to_version5 :: proc(self: ^Offline_Database) -> Database_Error {
		offline_database_check_flags(self) or_return
		db := offline_database_db(self) or_return
		database_error_from_error(exec(db, "PRAGMA journal_mode = DELETE")) or_return
		database_error_from_error(exec(db, "PRAGMA synchronous = FULL")) or_return
		return database_error_from_error(exec(db, "PRAGMA user_version = 5"))
	}

	@(private = "file")
	offline_database_migrate_to_version6 :: proc(self: ^Offline_Database) -> Database_Error {
		offline_database_check_flags(self) or_return
		change :: proc(self: ^Offline_Database) -> Database_Error {
			db := offline_database_db(self) or_return
			resources :: "ALTER TABLE resources ADD COLUMN must_revalidate INTEGER NOT NULL DEFAULT 0"
			database_error_from_error(exec(db, resources)) or_return
			tiles :: "ALTER TABLE tiles ADD COLUMN must_revalidate INTEGER NOT NULL DEFAULT 0"
			database_error_from_error(exec(db, tiles)) or_return
			return database_error_from_error(exec(db, "PRAGMA user_version = 6"))
		}
		offline_database_begin(self, .Deferred) or_return
		return offline_database_end(self, change(self))
	}

	// Ensures the current ambient-cache size indexes exist on a writable
	// database, dropping any earlier `tiles_size*` or `resources_size*`
	// versions. Keeping `user_version` at 6 avoids breaking earlier releases
	// and v6 sideloaded database merges; SQLite maintains these secondary
	// indexes transparently across writers.
	@(private)
	offline_database_ensure_size_indexes :: proc(self: ^Offline_Database) -> Database_Error {
		if self.read_only {
			return nil
		}
		existing := make([dynamic]string, context.temp_allocator)
		{
			conn := offline_database_db(self) or_return
			stmt, prepare_err := rusqlite.connection_prepare_cached(
				conn,
				"SELECT name FROM sqlite_master " +
				"WHERE type = 'index' AND (name GLOB 'tiles_size*' OR name GLOB 'resources_size*')",
			)
			database_error_from_error(prepare_err) or_return
			defer rusqlite.cached_statement_destroy(&stmt)
			rows, query_err := rusqlite.statement_query(&stmt)
			database_error_from_error(query_err) or_return
			defer rusqlite.rows_destroy(&rows)
			for {
				row, next_err := rusqlite.rows_next(&rows)
				database_error_from_error(next_err) or_return
				if row == nil {
					break
				}
				append(&existing, offline_database_row_get(row, string, 0, context.temp_allocator) or_return)
			}
		}

		has_tiles := false
		has_resources := false
		stale := make([dynamic]string, context.temp_allocator)
		for name in existing {
			switch name {
			case TILES_SIZE_INDEX:
				has_tiles = true
			case RESOURCES_SIZE_INDEX:
				has_resources = true
			case:
				append(&stale, name)
			}
		}
		if has_tiles && has_resources && len(stale) == 0 {
			return nil
		}

		db := offline_database_db(self) or_return
		for name in stale {
			escaped, _ := strings.replace_all(name, `"`, `""`, context.temp_allocator)
			database_error_from_error(exec(db, fmt.tprintf(`DROP INDEX IF EXISTS "%s"`, escaped))) or_return
		}
		if !has_tiles {
			database_error_from_error(exec(db, CREATE_TILES_SIZE_INDEX_SQL)) or_return
		}
		if !has_resources {
			database_error_from_error(exec(db, CREATE_RESOURCES_SIZE_INDEX_SQL)) or_return
		}
		return nil
	}

	@(private)
	offline_database_vacuum :: proc(self: ^Offline_Database) -> Database_Error {
		offline_database_check_flags(self) or_return
		auto_vacuum := offline_database_pragma_i64(self, "PRAGMA auto_vacuum") or_return
		if auto_vacuum == 2 {
			db := offline_database_db(self) or_return
			database_error_from_error(exec(db, "PRAGMA incremental_vacuum")) or_return
		} else {
			// A database without pages, such as a new one in memory, takes
			// the setting with its first table, and has nothing to vacuum.
			page_count := offline_database_pragma_i64(self, "PRAGMA page_count") or_return
			db := offline_database_db(self) or_return
			database_error_from_error(exec(db, "PRAGMA auto_vacuum = INCREMENTAL")) or_return
			if page_count != 0 {
				database_error_from_error(exec(db, "VACUUM")) or_return
			}
		}
		return nil
	}
}
