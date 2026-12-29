# regex plugin goldens

`evaluate.txt` holds what `mln_regex`'s `RegexMatchPlugin` and
`RegexReplacePlugin` return, one call per line, its fields separated by tabs:
`match <text> <pattern> <0|1>` or `match <text> <pattern> ! <error text>`;
`replace <text> <pattern> <replacement> = <result>` or `replace <text>
<pattern> <replacement> ! <error text>`; `\n`, `\t`, `\r` and `\\` are escaped.

Written by a Rust program.
