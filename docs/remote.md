## Remote API

A phone or a dashboard can watch marshal through a small HTTP API: the daemon's status, its jobs
and each job's log. The API only reads. Nothing can be run, killed or changed through it; to do
that from another machine, ssh to the host and run `marshal` there.

**Turning it on.** It is off until `config.json` in marshal's home says

```json
{"remote": {"enabled": true}}
```

and the daemon starts again: `marshal restart` keeps every job. `remote` takes three keys, each
optional: `enabled` (default `false`), `port` (default `7177`) and `bind`, the IPv4 address it
listens on (default `127.0.0.1`). Any other key is a config error. The daemon reads `config.json`
only when it starts, so turning the API off works the same way: set `enabled` to `false`, or
remove `remote`, and restart. While it is on, `daemon.log` says
`marshal: remote API listening on 127.0.0.1:7177`. If the port is taken, the daemon says so in
`daemon.log` and runs without the API.

**From another machine, through ssh.** By default the API listens on `127.0.0.1` only, so nothing
else on the network can reach it. To use it from another machine, forward the port over ssh:

```sh
ssh -N -L 7177:localhost:7177 my-mac
curl -H "Authorization: Bearer $(ssh my-mac marshal remote token)" http://localhost:7177/v1/status
```

ssh does the authentication and encrypts the traffic.

**On the LAN.** `"bind": "0.0.0.0"` (or one of the machine's own addresses) makes the API listen on
the network:

```json
{"remote": {"enabled": true, "bind": "0.0.0.0"}}
```

This is plain HTTP, and anyone on the same network can read it, token included. That is acceptable
only because the API is read-only: use it on a network you trust, and run `marshal remote rotate` if
the token may have been seen. Only on such a bind is the API advertised by Bonjour, as
`_marshal._tcp` under the Mac's computer name with the TXT record `v=1`. The daemon runs `dns-sd -R`
for this itself and stops it when the daemon ends or restarts. On loopback nothing is advertised.

**The token.** Every request carries `Authorization: Bearer <token>`. A missing or wrong token gets
`401 {"error":"unauthorized"}`. The token is 128 random bits written as 26 lower-case base32
characters, kept in `remote-token` in marshal's home with mode 0600; it is made when the API first
starts. `marshal remote token` prints it, making it first if there is none. `marshal remote rotate`
makes a new one, and the old one is refused from the next request on. Neither command needs the
daemon to be running.

| GET | Answers |
| --- | --- |
| `/v1/status` | `{"version", "host", "memory": {"budget_bytes", "counted_bytes", "held_bytes", "reserved_bytes", "measured_bytes", "nominated_bytes"}, "pressure", "available_bytes", "swap_used_bytes", "disk_free_bytes", "containment", "paused", "reservation", "jobs": {"running", "queued"}}` |
| `/v1/jobs` | `{"jobs": [Job…]}`: the running jobs, then the ones not started, each by id, then the most recently ended, newest first |
| `/v1/jobs/<id>` | one `Job`, or `404 {"error":"no such job"}` |
| `/v1/jobs/<id>/log?from=<offset>&max=<bytes>` | `{"from", "next", "done", "text"}`: the log's bytes starting at `from`. `max` is 65536 if not given and at most 1 MiB. To follow the log, ask again with `from=next`. `done` turns true once the job has ended and `next` has reached the log's end. A job not started yet gets 200 with empty text; a job that started but whose log file has been deleted gets `404 {"error":"log removed"}` |

On `/v1/status`:

- `pressure` is the machine's memory pressure: `normal`, `warn`, `critical` or `unknown`.
- `available_bytes` is the machine's available memory, or `null` where it was not read.
- `counted_bytes` is what is counted against the budget: what running jobs use and the pooled room
  kept for the rest of what they hold.
- `held_bytes` is what running jobs hold: each job's reservation or its measured memory, whichever
  is larger.
- `reservation` is the owner reservation standing, `{"owner", "until", "left_s", "mem_bytes", "alone"}`, or `null`; `mem_bytes` is the share of the budget it is for, `null` for the whole machine, and `alone` is true where no other owner's job starts while it stands (`reserve --alone`).

A `Job` is `{"id", "level", "state", "owner", "kind", "description", "dir", "why", "resv_bytes",
"resv_from", "measured_bytes", "peak_bytes", "borrower", "preempted", "preemptions", "evictions",
"exclusive", "external", "submitted", "started", "ended", "elapsed_s", "deadline_s", "outcome",
"exit"}`. Every field is present, and `null` where marshal does not know it.

- `level` is `critical`, `urgent`, `normal` or `low`.
- `state` is `queued`, `held`, `waiting`, `running`, `stopping` or `ended`.
- `why` is `ls`'s WHY: why a waiting job has not started.
- `resv_bytes` is the job's reservation, and `resv_from` where it came from: `given`, `learned`,
  `parent`, `default` or `external`.
- `measured_bytes` and `peak_bytes` are its memory now and at most.
- `borrower` means the job started while a job ahead of it waited, so it may be preempted.
- `preempted` means it has been preempted or evicted at least once; `preemptions` and `evictions` count how
  often. Stopped three times in all, it borrows no more and is not preempted again.
- `outcome` is set once the job has ended: `exit`, `signal`, `killed`, `timeout`, `quiet`,
  `evicted`, `oom`, `lost` or `cancelled`.
- `exit` is the status `marshal wait` exits with (`143` for a kill, `124` for a timeout).

Times are RFC 3339 in UTC. A log's `text` has U+FFFD where the bytes are not UTF-8, and its offsets
count the raw log's bytes. A character that would be cut in two at the end of a piece is left whole
for the next piece.

Errors are always `{"error": "…"}`: a path that is not the API's is `404`, any method other than
GET or HEAD is `405`, and a bad `from` or `max` is `400`. A request's line and headers may hold at
most 8 KiB and must arrive within 5 seconds.
