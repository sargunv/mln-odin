#+test
#+private file
package mln_engine

import "core:testing"

import "mln:support/testkit"

expect_redirect :: proc(t: ^testing.T, current, location: string, expected: Maybe(string), loc := #caller_location) {
	url := testkit.maybe(redirect_url(current, location, context.temp_allocator))
	testing.expectf(t, url == expected, "%s: %v", location, url, loc = loc)
}

@(test)
storage__redirect__tests__a_location_resolves_against_the_current_url :: proc(t: ^testing.T) {
	testkit.begin(t)
	current := "https://tiles.localhost:8443/styles/v1/style.json?key=1#top"
	expect_redirect(t, current, "https://other.localhost/a", "https://other.localhost/a")
	expect_redirect(t, current, "HTTP://other.localhost/a", "HTTP://other.localhost/a")
	expect_redirect(t, current, "//cdn.localhost/b", "https://cdn.localhost/b")
	expect_redirect(t, current, "/root.json", "https://tiles.localhost:8443/root.json")
	expect_redirect(t, current, "/a/../b/./c.json?x#y", "https://tiles.localhost:8443/b/c.json?x#y")
	expect_redirect(t, current, "next.json", "https://tiles.localhost:8443/styles/v1/next.json")
	expect_redirect(t, current, "../up.json", "https://tiles.localhost:8443/styles/up.json")
	expect_redirect(t, current, "?key=2", "https://tiles.localhost:8443/styles/v1/style.json?key=2")
	expect_redirect(t, current, "#bottom", "https://tiles.localhost:8443/styles/v1/style.json?key=1#bottom")
	expect_redirect(t, current, "ftp://files.localhost/a", nil)
	expect_redirect(t, current, "mailto:someone@tiles.localhost", nil)
}

@(test)
storage__redirect__tests__a_relative_location_needs_an_http_current_url :: proc(t: ^testing.T) {
	testkit.begin(t)
	expect_redirect(t, "file:///a/b.json", "c.json", nil)
	expect_redirect(t, "no-scheme", "/c.json", nil)
	expect_redirect(t, "http://host.localhost", "c.json", "http://host.localhost/c.json")
	expect_redirect(t, "http://host.localhost?q", "c.json", "http://host.localhost/c.json")
}

@(test)
storage__redirect__tests__dot_segments_are_removed_from_a_path :: proc(t: ^testing.T) {
	testkit.begin(t)
	cases := [?][2]string {
		{"/a/b/c", "/a/b/c"},
		{"/a/./b", "/a/b"},
		{"/a/../b", "/b"},
		{"/../a", "/a"},
		{"/a/b/..", "/a/"},
		{"/a/.", "/a/"},
		{"/..", "/"},
		{"a/../b", "b"},
		{"/a//b/../c", "/a/c"},
	}
	for c in cases {
		testing.expect_value(t, remove_dot_segments(c[0], context.temp_allocator), c[1])
	}
}
