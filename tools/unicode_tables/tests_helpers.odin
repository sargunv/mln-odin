#+test
package mln_tools_unicode_tables

// What the tests share. They read the UCD files the tool reads, and compare
// what it makes with the tables of testdata/ (README.md there), and the
// engine's with those of mln-rs under `upstream/`.

import "core:os"
import "core:strconv"
import "core:strings"
import "core:testing"
import "mln:support/testkit"

// The environment variable that points the tests at a UCD directory (one
// directory per version, as the tool reads); by default they read the one that
// `build.sh gen` fills.
UCD_DIR_ENV :: "MLN_UCD_DIR"

// The environment variable that points the tests at another directory of
// goldens, such as one of every entry.
GOLDEN_DIR_ENV :: "MLN_UNICODE_TABLES_GOLDEN"

// The directory of the UCD files. Returns memory from the temp allocator.
ucd_dir :: proc() -> string {
	if dir := os.get_env(UCD_DIR_ENV, context.temp_allocator); dir != "" {
		return dir
	}
	path, _ := os.join_path({testkit.repo_root(), "target/ucd"}, context.temp_allocator)
	return path
}

// The text of the UCD file `name` of Unicode `version`, from `context.allocator`.
// A file that can't be read fails the test, saying how to download it.
read_ucd :: proc(t: ^testing.T, version, name: string, loc := #caller_location) -> (text: string, ok: bool) {
	dir := ucd_dir()
	path, _ := os.join_path({dir, version, name}, context.temp_allocator)
	data, err := os.read_entire_file_from_path(path, context.allocator)
	if err != nil {
		testing.expectf(
			t,
			false,
			"could not read %s (%s): run `sh tools/unicode_tables/fetch_ucd.sh %s`, or set %s",
			path,
			os.error_string(err),
			dir,
			UCD_DIR_ENV,
			loc = loc,
		)
		return "", false
	}
	return string(data), true
}

// A table of a golden file: its entry count and the entries it holds (all of
// them, or a sample), by index.
Golden_Table :: struct {
	count:   int,
	entries: map[int]string,
}

// The tables of the golden file `name` (`unicode_bidi.txt`), by table name,
// from `context.allocator`.
read_golden :: proc(
	t: ^testing.T,
	name: string,
	loc := #caller_location,
) -> (
	tables: map[string]Golden_Table,
	ok: bool,
) {
	path: string
	if dir := os.get_env(GOLDEN_DIR_ENV, context.temp_allocator); dir != "" {
		path, _ = os.join_path({dir, name}, context.temp_allocator)
	} else {
		path = testkit.package_file(strings.concatenate({"testdata/", name}, context.temp_allocator))
	}
	data, err := os.read_entire_file_from_path(path, context.allocator)
	if err != nil {
		testing.expectf(t, false, "could not read the golden %s: %s", path, os.error_string(err), loc = loc)
		return nil, false
	}
	tables = make(map[string]Golden_Table)
	current: Golden_Table
	current_name := ""
	text := string(data)
	for line in strings.split_lines_iterator(&text) {
		if line == "" || strings.has_prefix(line, "#") {
			continue
		}
		if strings.has_prefix(line, "table ") {
			fields := strings.fields(line, context.temp_allocator)
			count, count_ok := 0, false
			if len(fields) == 3 {
				count, count_ok = strconv.parse_int(fields[2])
			}
			if !count_ok {
				testing.expectf(t, false, "%s: bad line %q", path, line, loc = loc)
				return nil, false
			}
			if current_name != "" {
				tables[current_name] = current
			}
			current_name = fields[1]
			current = {count, make(map[int]string)}
			continue
		}
		space := strings.index_byte(line, ' ')
		index, index_ok := strconv.parse_int(line[:max(space, 0)])
		if current_name == "" || space < 0 || !index_ok {
			testing.expectf(t, false, "%s: bad line %q", path, line, loc = loc)
			return nil, false
		}
		current.entries[index] = line[space + 1:]
	}
	if current_name != "" {
		tables[current_name] = current
	}
	return tables, true
}

// Checks that the table `name` of `golden` has as many entries as `rows`,
// and that each entry it holds equals the row of its index.
expect_golden :: proc(
	t: ^testing.T,
	golden: map[string]Golden_Table,
	name: string,
	rows: []string,
	loc := #caller_location,
) {
	table, found := golden[name]
	if !found {
		testing.expectf(t, false, "the golden has no table %s", name, loc = loc)
		return
	}
	testing.expectf(
		t,
		table.count == len(rows),
		"%s: %d entries, the Rust table has %d",
		name,
		len(rows),
		table.count,
		loc = loc,
	)
	checked := 0
	for index, want in table.entries {
		if index >= len(rows) {
			testing.expectf(t, false, "%s[%d]: missing, the Rust table has %q", name, index, want, loc = loc)
			continue
		}
		testing.expectf(
			t,
			rows[index] == want,
			"%s[%d]: %q, the Rust table has %q",
			name,
			index,
			rows[index],
			want,
			loc = loc,
		)
		checked += 1
	}
	testing.expectf(t, checked > 0, "%s: the golden holds no entries", name, loc = loc)
}

// The hexadecimal literals (`0x0621`) of `text` after the first `from`.
hex_literals :: proc(text, from: string) -> []string {
	out := make([dynamic]string)
	at := strings.index(text, from)
	if at < 0 {
		return out[:]
	}
	rest := text[at:]
	for {
		i := strings.index(rest, "0x")
		if i < 0 {
			break
		}
		n := i + 2
		for n < len(rest) &&
		    (rest[n] >= '0' && rest[n] <= '9' ||
				    rest[n] >= 'a' && rest[n] <= 'f' ||
				    rest[n] >= 'A' && rest[n] <= 'F') {
			n += 1
		}
		append(&out, rest[i:n])
		rest = rest[n:]
	}
	return out[:]
}
