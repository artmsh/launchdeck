# LaunchDeck

A native macOS app for browsing, editing and controlling launchd jobs — user agents,
global agents/daemons, and the read-only system ones.

```
swift test                      # 74 tests
./packaging/bundle.sh release   # -> LaunchDeck.app
open LaunchDeck.app
```

## Why the state model looks like this

Most launchd GUIs (and most mental models) treat a job as on/off. It isn't. There are
**three independent facts**, and the interesting bugs live in the gaps between them:

| Fact | Source of truth | Moved by |
|---|---|---|
| **on disk** | a `.plist` in a search directory | editing files |
| **bootstrapped** | `launchctl list` / `print <domain>` | `bootstrap` / `bootout` |
| **disabled** | the override database, `launchctl print-disabled <domain>` | `enable` / `disable` |

`bootstrap`/`bootout` do **not** touch the override database. `enable`/`disable` do **not**
load or unload anything. So the detail pane shows two separate controls rather than one
toggle, because one toggle would have to lie about which axis it moves.

The plist's legacy `Disabled` key is **not** the source of truth (hasn't been since ~10.10);
the app warns when it sees one.

The browse list is the **union** of plists on disk and jobs launchd has loaded — jobs
genuinely exist in either set without the other. "On disk but never bootstrapped" gets its
own badge, because it is the single most common real defect and it looks like nothing at all
in `launchctl list`.

## Domains are not directories

Both `~/Library/LaunchAgents` and `/System/Library/LaunchAgents` resolve to `gui/<uid>`;
both `LaunchDaemons` directories resolve to `system`. The app always passes fully qualified
targets (`gui/501/com.example.job`) — an implicit target resolves against the caller's domain
and quietly hits the wrong job.

## Three privilege tiers

- `~/Library/…` — plain file writes.
- `/Library/…` — one `osascript … with administrator privileges` prompt per write; the file
  is staged in a temp file, then moved and `chown root:wheel`/`chmod 644`ed in one step.
- `/System/Library/…` — **read-only even for root** (SIP). Shown, never offered for edit.

Necessarily **not sandboxed**: the App Sandbox blocks both reading `/Library` and spawning
`launchctl`, which is the whole function of the app.

## Editor

Text-primary, not a parse/re-serialise round trip. `PropertyListSerialization` would
normalise formatting, reorder keys and drop XML comments — rewriting parts of the file the
user never touched. The parsed dictionary feeds validation only; the bytes shown are the
bytes written (atomically, preserving mode).

**Saving a loaded job's plist does nothing on its own** — launchd holds the definition it was
bootstrapped with and never re-reads the file. Saving a bootstrapped job therefore offers
"Save and reload" (`bootout` + `bootstrap`), because "Save only" would leave the UI claiming
a change that has not taken effect.

### Validation checks that earn their place

- exactly one of `Program` / `ProgramArguments`; argv[0] absolute (launchd's cwd is `/` and
  there is no shell `PATH`, so a relative path never resolves), existing, executable
- **parent directory of `StandardOutPath`/`StandardErrorPath` exists and is writable** —
  launchd does not create it and discards the output *silently*. This is why a job can look
  healthy with a permanently empty log file.
- `Label` matches the filename stem
- both `StartInterval` and `StartCalendarInterval` set; calendar dict-vs-array shape and
  field ranges
- no start condition at all (`RunAtLoad`/`KeepAlive`/`StartInterval`/… all absent → never runs)
- no `PATH` in `EnvironmentVariables` — launchd supplies only `/usr/bin:/bin:/usr/sbin:/sbin`,
  so Homebrew and `~/.local/bin` tools are not found

Run against all 906 plists on a stock macOS 26 install: 906 parse, 18 carry real errors
(mostly Apple agents pointing at binaries that no longer ship on Apple Silicon).

## Logs

Two sources per job, both worth having:

- `tail -F` on the declared out/err paths. `-F` not `-f`: the file often does not exist yet
  and gets rotated underneath the tail.
- `log stream` filtered to launchd's own commentary for the label. When a job fails to spawn
  its own log file stays empty and the only explanation ("bad ownership/permissions",
  "Service could not initialize") lives here.

## Guard

Booting out `com.apple.*` / `com.openssh.*` jobs can break a login session, so those require
an explicit confirmation instead of a single click.

## Structure

`LaunchDeckCore` has zero AppKit/SwiftUI imports — all parsing, state modelling, validation
and operation-argument construction live there and are unit-tested. The app target is views
plus one `@Observable` model.

`launchctl` sits behind the `LaunchctlRunning` protocol. Its output format is **not
contractual**, so parsers are tested against fixtures captured from a real machine
(`Tests/LaunchDeckCoreTests/Fixtures/`) — recapture them when a macOS release breaks parsing.
`launchctl print` output is shown in the UI as raw text only; nothing is parsed out of it.
