// Package mln_sys_curl has bindings to the system's libcurl, which `load` finds
// as the program runs, on Linux; on other systems the package is empty.
// Procedures keep their C names without the `curl_` prefix, as fields of `Api`,
// and constants theirs without `CURLE_`, `CURLOPT_` and `CURLMOPT_`. Only what
// the HTTP transport of `engine` reaches is bound, and none newer than libcurl
// 7.68.0 (`curl_multi_wakeup`), but for the options that say so.
package mln_sys_curl
