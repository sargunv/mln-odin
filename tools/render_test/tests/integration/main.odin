#+test
// The integration tests, in one binary rather than one per file: each binary
// links the renderer and every backend, which makes many large ones.
//
// - suite.odin: the runs of the suites that the tests share.
// - jobs.odin: `--jobs` against a run in one process.
// - layer_round_trip.odin: every test style's layers cross to the worker codec
//   as they went in.
// - render_tests.odin: every render and query test of the suites.
// - self_check.odin: every test of the suites with its expected image or result
//   as its render (`--self-check`).
package mln_tools_render_test_tests_integration
