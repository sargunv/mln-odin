#+build windows
#+test
#+private file
package mln_support

import "core:testing"
import "mln:support/testkit"

@(test)
port__path__roots_of_windows :: proc(t: ^testing.T) {
	testkit.begin(t)
	cases := [?]struct {
		path, root: string,
		absolute:   bool,
	} {
		{`C:\a\b`, `C:\`, true},
		{"c:/", "c:/", true},
		{"C:a", "C:", false},
		{"/a", "/", false},
		{`\\server\share\a`, `\\server\share\`, true},
		{"//server/share", "//server/share", true},
		{"//server/", "/", false},
		{`\\?\C:\a`, `\\?\C:\`, true},
		{"a/b", "", false},
		{"", "", false},
	}
	for c in cases {
		testing.expect_value(t, path_root(c.path), c.root)
		testing.expect_value(t, path_is_absolute(c.path), c.absolute)
	}
}

@(test)
port__path__parts_of_windows_paths :: proc(t: ^testing.T) {
	testkit.begin(t)
	cases := [?]struct {
		path, parent: string,
		has_parent:   bool,
		name:         string,
	} {
		{`C:\maps\a.db`, `C:\maps`, true, "a.db"},
		{"C:/a.db/", "C:/", true, "a.db"},
		{`C:\`, "", false, ""},
		{"C:a", "C:", true, "a"},
		{`\\server\share\a`, `\\server\share\`, true, "a"},
		{`\\server\share`, "", false, ""},
		{`a\b`, "a", true, "b"},
	}
	for c in cases {
		parent, has_parent := path_parent(c.path)
		testing.expect_value(t, parent, c.parent)
		testing.expect_value(t, has_parent, c.has_parent)
		name, _ := path_file_name(c.path)
		testing.expect_value(t, name, c.name)
	}
	testing.expect_value(t, path_join(`C:\a\`, "b", context.temp_allocator), `C:\a\b`)
	testing.expect_value(t, path_join(`C:\a`, "b", context.temp_allocator), `C:\a/b`)
	testing.expect_value(t, path_join(`C:\a`, `D:\b`, context.temp_allocator), `D:\b`)
	testing.expect(t, path_equal(`C:\a\b`, "C:/a/./b"))
	testing.expect(t, !path_equal(`C:\a`, `D:\a`))
}
