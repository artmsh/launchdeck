# LaunchDeck

A native macOS app for browsing, editing and controlling launchd jobs — user agents,
global agents/daemons, and the read-only system ones — plus the current user’s crontab.

```
swift test                      # core tests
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

At the `launchctl` level, `bootstrap`/`bootout` do **not** touch the override database and
`enable`/`disable` do **not** load or unload anything. LaunchDeck shows both facts separately,
but its user-facing Enable/Disable actions deliberately move both axes: Disable writes the
override and unloads; Enable clears the override and loads the plist from disk.

The plist's legacy `Disabled` key is **not** the source of truth (hasn't been since ~10.10);
the app warns when it sees one.

There is a fourth state the UI must be able to say: **unknown**. If a `launchctl` enumeration
fails — or succeeds but parses to nothing, which means the output format moved under us — that
domain is left *absent* from the state map rather than recorded as empty. Recording it empty
would render every daemon on the machine as a confident "Not loaded", which is the worst
possible wrong answer in the one filter this app exists to make trustworthy.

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
a change that has not taken effect. `bootout` returns before launchd has finished tearing the
service down, so the follow-up `bootstrap` is retried with backoff on the two transient errors
(EIO, "operation already in progress") and on nothing else.

A **system-domain** reload takes a different route and deliberately gives that retry up: it
issues `bootout; bootstrap` as one `runPrivilegedSequence`, because authorization does not
cache between `osascript` processes and the separate form cost three password prompts (six if
the retry fired). One prompt with no retry beats a retry that cannot re-prompt.

Validation **errors do not block saving** — only text that fails to parse as a plist does. A
file that already had an error before you opened it would otherwise be uneditable in the app,
and those are exactly the files that need fixing.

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

"Run now" is `kickstart -k`, which kills any in-flight process before starting a new one. On a
job that is mid-run that aborts real work, so it confirms first when the job has a live pid.

## Verified against live launchd

`swift test` covers the pure layer; these were checked against the real system, because the
unit tests cannot:

- `bootstrap` on an override-disabled service **is** refused (`Bootstrap failed: 5:
  Input/output error`) — the pre-emption and its wording are correct, not assumed.
- `bootstrap` / `bootout` / `enable` / `disable` / `kickstart -k` all exercised end-to-end on a
  throwaway agent, including 10 back-to-back bootout→bootstrap cycles.
- the `osascript do shell script` argv chain, including paths containing spaces and
  apostrophes. Only the literal `with administrator privileges` phrase is unexercised — it
  raises a GUI authorization prompt.

## Structure

`LaunchDeckCore` has zero AppKit/SwiftUI imports — all parsing, state modelling, validation
and operation-argument construction live there and are unit-tested. The app target is views
plus one `@Observable` model.

`launchctl` sits behind the `LaunchctlRunning` protocol. Its output format is **not
contractual**, so parsers are tested against fixtures captured from a real machine
(`Tests/LaunchDeckCoreTests/Fixtures/`) — recapture them when a macOS release breaks parsing.
`launchctl print` output is shown in the UI as raw text only; nothing is parsed out of it.

## Crontab

Choose **User Crontab** to view, create, or edit the current user’s complete crontab.
The text editor preserves comments, environment assignments, and cron schedules such as
`@reboot`. Comment out a job with `#` to disable it, or remove its line to delete it.
Saving an empty definition clears all scheduled entries. Saves take effect without a reload.

LaunchDeck reads with `/usr/bin/crontab -l` and installs a private temporary file through
`crontab`, which validates the definition before replacing the installed schedule. Failed
reads are shown as errors; only the explicit “no crontab” response opens a new empty definition.
Failed saves retain your edits. Before saving, LaunchDeck checks for external changes and
refuses to overwrite a changed definition. This is a best-effort check: the command provides
no atomic compare-and-swap. Unsaved drafts survive switching sidebar sections; Reload asks
before discarding them.

This section manages only the current user’s crontab, not root’s or `/etc/crontab`. Cron
does not provide the per-job runtime state and log metadata available for launchd jobs.
