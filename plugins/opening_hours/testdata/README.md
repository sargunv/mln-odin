# opening_hours plugin goldens

`evaluate.txt` holds what `mln_opening_hours`' `IsOpenNowPlugin` returns, one
call per line: `<clock seconds> <0|1><TAB><schedule>`, or `<clock seconds>
!<TAB><schedule><TAB><error text>`; `\n`, `\t`, `\r` and `\\` are escaped. The
seconds include the edges of the schedules' dates, of chrono's dates and of
`i64`.

Written by a Rust program.
