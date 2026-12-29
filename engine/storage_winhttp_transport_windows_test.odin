#+build windows
#+test
#+private file
package mln_engine

import "core:testing"

import "mln:support/testkit"

@(test)
port__storage__winhttp_transport__the_environment_names_a_proxy :: proc(t: ^testing.T) {
	testkit.begin(t)
	Case :: struct {
		all, https, http, no: string,
		proxy, bypass:        string,
	}
	@(static) current: Case
	cases := []Case {
		{},
		{all = "http://proxy.example:8080/", proxy = "proxy.example:8080"},
		{https = "proxy.example:3128", http = "http://other.example", proxy = "proxy.example:3128"},
		{all = "socks5://proxy.example:1080", http = "HTTP://user:p%40ss@proxy.example", proxy = "proxy.example"},
		{all = "http://"},
		{
			http = "http://[::1]:80",
			no = "localhost, .example.com,10.*,",
			proxy = "[::1]:80",
			bypass = "localhost;*.example.com;10.*",
		},
	}
	for c in cases {
		current = c
		proxy, bypass, ok := environment_proxy(proc(name: string) -> string {
			switch name {
			case "ALL_PROXY":
				return current.all
			case "HTTPS_PROXY":
				return current.https
			case "HTTP_PROXY":
				return current.http
			case "NO_PROXY":
				return current.no
			}
			return ""
		})
		testing.expect_value(t, ok, c.proxy != "")
		testing.expect_value(t, proxy, c.proxy)
		testing.expect_value(t, bypass, c.bypass)
	}
}

@(test)
port__storage__winhttp_transport__a_request_names_the_path_and_query :: proc(t: ^testing.T) {
	testkit.begin(t)
	testing.expect_value(t, request_target("http://host/a/b?c=d/e"), "/a/b?c=d/e")
	testing.expect_value(t, request_target("http://host"), "/")
	testing.expect_value(t, request_target("http://host?c=d#e"), "/?c=d")
	testing.expect_value(t, request_target("http://host/a#b?c"), "/a")
	testing.expect_value(t, request_target("http://host#/a"), "/")
}
