// Package mln_sys_winhttp has bindings to WinHTTP, Windows' HTTP client for
// services and libraries, which `load` finds as the program runs; on other
// systems the package is empty. Procedures keep their C names without the
// `WinHttp` prefix, as fields of `Api`, and constants theirs without `WINHTTP_`.
// Only what the HTTP transport of `engine` reaches is bound.
package mln_sys_winhttp
