# The event log

`~/Library/Application Support/Pulse/pulse.sqlite` (`PULSE_HOME` moves the folder; folder 0700, file 0600, SQLite
WAL). `SQLiteStore` is its only reader and writer.

| Table | Holds |
| --- | --- |
| `events` | Every event, numbered (`seq`) in the order it was written |
| `sessions`, `meta` | The sessions as last seen, and the last `seq` applied to them |
| `reviewed_turns` | 14 days of reviewed turns, searchable, at most 500 |
| `turn_changes` | What each turn changed, by session and the moment it ended |

- **Writers.** `pulse-hook`, one event a run, and the app, for what the person does in it (`pulse.*`). They wait for
  each other instead of failing: 40 hooks at once lose nothing.
- **Reading.** The app keeps the last `seq` it applied and reads past it, woken by a datagram on `pulse.sock`. An
  append never moves that cursor: only applying an event does.
- **Restart.** The snapshot is loaded and the events past it are replayed, so a crash loses nothing written.
- **Never stored.** Secrets are removed from text before it is written (`ContentSanitizer`).

What each vendor event becomes: [`vendor-formats.md`](vendor-formats.md).
