package mln_tools_wgsl_test

// See run.odin. On Windows a program can't start another with the pipes that
// Chrome's DevTools protocol takes.

Stats :: struct {
	programs: int,
	shaders:  int,
	failed:   int,
}

@(require_results)
run :: proc(chrome: string, filter: string) -> (stats: Stats, err: Maybe(string)) {
	return {}, "Chrome can't be driven here on Windows"
}
