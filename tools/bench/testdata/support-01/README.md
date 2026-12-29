# Goldens of the scenarios' support

What tools/bench's own `support` modules give for the inputs that a Rust program, which is not in this tree, draws:

- `random.txt`: the first values of `Random` by seed: `next_u64`, the bits of
  `range(-3.5, 10.0)` and `below(1000)`, four times.
- `sight.txt`: what a `Sight` of drawn frames declares.
- `network.txt`: a `Network`'s counts, whether it is idle and the answers it
  gave, after each frame of a drawn script of requests, cancellations and
  changes of profile that changed any.
- `server.txt`: the style and answers of a `Server` over a snapshot whose
  `street` is `plain-gzip.pmtiles` and `world` `many-entries-gzip.pmtiles`,
  served as tiles and as an archive, with the FNV-1a hash of each body; and `Fixtures::tile` of `street`.
