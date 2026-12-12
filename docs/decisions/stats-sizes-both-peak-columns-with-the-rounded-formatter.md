# `stats` sizes both peak columns with the rounded formatter (branch `stats-units`)

**Settled on the user's delegation 2026-11-10.**

- **PEAK P50 and PEAK MAX in `stats` use `roundSize`, the formatter `top` uses for PEAK.** Why: they
  used `formatSize`, which shows a size in the largest unit that divides it exactly, so a measured
  peak (never a round number) printed as raw kilobytes (`7320688K`) while another in the same row
  printed `9903M`. A measurement is shown rounded, one decimal under ten of a unit (`7.0G`, `756M`).
  `--json` is unchanged: `peak_p50`, `peak_max`, `peak_rss` and `rss` are bytes, now said in
  protocol.md. Alternatives: renaming the JSON keys with a `_bytes` suffix (breaks readers for a
  clearer name); keeping `formatSize` and rounding the peaks to a mebibyte first (a second rounding
  rule beside `roundSize`).

