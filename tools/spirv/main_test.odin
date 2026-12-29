#+test
#+private file
package mln_tools_spirv

import "core:testing"

import "mln:support/testkit"

// The packs checked in are those of their programs' GLSL and layouts.
@(test)
plugin_modules_match_their_sources :: proc(t: ^testing.T) {
	testkit.begin(t)
	targets, err := pack_targets(context.temp_allocator)
	if !testing.expectf(t, err == nil, "%v", err) do return
	testing.expect(t, len(targets) > len(plugin_packs))
	for target in targets {
		reason, stale := pack_staleness(testkit.repo_root(), target).?
		testing.expectf(t, !stale, "%s %s: run `mise run gen`", target.path, reason)
	}
}

@(test)
port__spirv__a_run_needs_a_root_and_no_unknown_argument :: proc(t: ^testing.T) {
	testkit.begin(t)
	options, ok := parse_args({"--check", "--rebuild", "--root", "dir"})
	testing.expect(t, ok)
	testing.expect_value(t, options, Options{root = "dir", check = true, rebuild = true})
	for args in ([?][]string{{}, {"--check"}, {"--root"}, {"--root", "dir", "--clean"}}) {
		_, ok = parse_args(args)
		testing.expectf(t, !ok, "%v", args)
	}
}
