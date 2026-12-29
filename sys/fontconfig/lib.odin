// Package mln_sys_fontconfig has bindings to the system's fontconfig, which
// `load` finds as the program runs, on Linux; on other systems the package is
// empty. Procedures keep their C names without the `Fc` prefix, as fields of
// `Api`. Only what the font matcher of `engine` reaches is bound.
package mln_sys_fontconfig
