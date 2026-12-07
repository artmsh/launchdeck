# LaunchDeck

A native macOS app for browsing, editing and controlling launchd jobs — user agents,
global agents/daemons, and the read-only system ones — plus the current user’s crontab, the
macOS autostart (login item) database, and systemd services on remote Linux hosts over SSH.

```
swift test                      # core tests
./packaging/bundle.sh release   # -> LaunchDeck.app
open LaunchDeck.app
```

## Why the state model looks like this

Most launchd GUIs (and most mental models) treat a job as on/off. It isn't. There are
**four independent facts**, and the interesting bugs live in the gaps between them:

| Fact | Source of truth | Moved by |
|---|---|---|
| **on disk** | a `.plist` in a search directory | editing files |
| **bootstrapped** | `launchctl list` / `print <domain>` | `bootstrap` / `bootout` |
| **disabled** | the override database, `launchctl print-disabled <domain>` | `enable` / `disable` |
| **login-item enabled** | `sfltool dumpbtm` | **System Settings only** |

The fourth is the one no `launchctl` command reports at all: a job can be bootstrapped, not
overridden, and still switched off in System Settings › General › Login Items & Extensions —
so it never comes back at login and nothing in `launchctl`'s output says why.

At the `launchctl` level, `bootstrap`/`bootout` do **not** touch the override database and
`enable`/`disable` do **not** load or unload anything. LaunchDeck shows both facts separately,
but its user-facing Enable/Disable actions deliberately move both axes: Disable writes the
override and unloads; Enable clears the override and loads the plist from disk.

The plist's legacy `Disabled` key is **not** the source of truth (hasn't been since ~10.10);
the app warns when it sees one.

Underneath all four there is a state the UI must be able to say: **unknown**. If an enumeration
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

A reload in the **local system domain** takes a different route and deliberately gives that
retry up (the remote `sudo -n` path keeps it — see *Remote hosts*): it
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
and operation-argument construction live there and are unit-tested (318 tests in 56 suites at
the time of writing). The app target is views plus one `@Observable` model.

Backends are siblings, not a generalisation. `Job` models launchd's state space and `SystemdUnit`
models systemd's; a row is a `ServiceRef` union of the two, and what a list row draws is a
`ServiceSummary` each backend *computes*. It is deliberately not a protocol each backend must
satisfy: a protocol requirement (`var isEnabled: Bool`) forces a backend to answer a question it
may have no answer to, which is the present-and-empty sin at field granularity. Merging the two
state enums instead would have given launchd cases it can never produce (`failed`, `masked`) and
forced `static`/`linked` — the *majority* of rows on a stock Linux box — into an enabled/disabled
tri-state that would be lying about most of the list.

`launchctl` sits behind the `LaunchctlRunning` protocol. Its output format is **not
contractual**, so parsers are tested against fixtures captured from a real machine
(`Tests/LaunchDeckCoreTests/Fixtures/`) — recapture them when a macOS release breaks parsing.
`launchctl print` output is shown in the UI as raw text only; nothing is parsed out of it.

## Appearance

LaunchDeck forces dark. `AppDelegate.applicationDidFinishLaunching` sets
`NSApp.appearance = NSAppearance(named: .darkAqua)` (via `Theme.applyAppAppearance()`), and
`ContentView` carries `.preferredColorScheme(.dark)` as belt and braces. The app looks the same
whether macOS is set to Light, Dark or Auto, and there is no runtime toggle.

That is a deliberate trade, not an oversight. The design language (`DESIGN.md`) is dark-only, and
every colour in it is measured against the `#101010` canvas: `DesignTokens` carries the WCAG
contrast maths and `DesignTokenTests` asserts the floors (AA for every text token, ≥6.0:1 for
every status token, and `unknown` strictly the loudest entry in the status palette). A half-ported
light mode would render that status palette at ratios nobody measured — on an app whose whole
value is a status colour you can trust, that is worse than not offering the mode. Forcing dark
also gives up the sidebar's vibrancy material: the window is opaque over the desktop.

Two rules make the palette reviewable rather than decorative, and both are greps:

```
grep -rn 'Theme\.primary' Sources/LaunchDeck/ | wc -l                              # must be 1
grep -rnE '\.(green|blue|orange|red|purple|yellow)\b|\.secondary\b|\.quaternary\b|\.bar\b|Color\(red:|#[0-9a-fA-F]{6}' \
  Sources/LaunchDeck/ | grep -v 'Theme.swift'                                      # must be empty
```

The first is the **one-emerald rule**: `#00d992` reaches exactly one call site, the `.running`
branch of `Theme.statusColor(_:)`. Not the sidebar, not Save, not link text, not the status-bar
check mark, not a switch, not the text caret — the sidebar, the list and the detail pane are on
screen at the same instant, and a second emerald destroys the one signal this app sells. The
second says every view consumes `Theme.*`: `Sources/LaunchDeck/Theme.swift` is the only file in
the app target holding a colour, a font size, a radius or a spacing constant, and the values it
maps come from `Sources/LaunchDeckCore/DesignTokens.swift`, which is Foundation-only and tested.

What the theme deliberately does **not** touch:

* **Authorization surfaces.** `NSApp.appearance` is process-scoped, and the
  `osascript … with administrator privileges` prompt is drawn by SecurityAgent in another process.
  An app that restyled its own auth prompt would teach users to trust a look instead of a system
  dialog.
* **Destructive controls.** Unload, Disable, Kill-and-restart and every systemd `stop`/`disable`
  keep `role: .destructive` and their system-drawn `confirmationDialog`, which the theme never
  recolours — the dialog's destructive button is drawn by the system, in the system's red.
  There is no emerald-filled primary button style: a green Save beside Unload reads as *this one
  is safe*.
* **Segmented pickers, `ContentUnavailableView` and the Follow switch**, which stay native —
  replacing them costs keyboard and VoiceOver behaviour for a cosmetic gain.

State is never carried by colour alone: all seven `ServiceHealth` cases have distinct SF Symbols
plus help and accessibility text, and `.unknown` additionally renders a literal `UNKNOWN` chip.

To revert: `git revert` the theme commit. There is no setting to change.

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

## Autostart items

**Autostart Items** lists the macOS Background Task Management database — the records behind
System Settings › General › Login Items & Extensions — read with `/usr/bin/sfltool dumpbtm`.
Each record is joined onto the launchd job it points at (by plist path first, by stripped
identifier second), and a job whose BTM record says *disabled* gets a callout in its detail
pane saying so. That join is the whole point: it is the one explanation for "bootstrapped,
not overridden, still never runs at login" that `launchctl` cannot give.

It is **read-only**. `sfltool`'s own verb list is `csinfo|dumpbtm|archive|clear|resetbtm|
resetlist|list|list-info` — there is no per-item enable/disable verb, only whole-database
resets — and `SMAppService` registers a calling app's *own* bundled services and nothing else.
Beyond the missing API: the BTM bit records a human's consent decision, and flipping it from
outside that pane is functionally the persistence behaviour macOS classifies as malware. The
one action offered is a deep link into the Settings pane.

`sfltool dumpbtm` has been measured on this machine both returning 1024 lines in ~2 s and
hanging past 90 s with zero bytes on both streams, with no configuration change in between. So
it runs on its own lane with a hard 20-second deadline and is never awaited by a refresh or a
mutation, and a timeout, a failure or a dump that parses to nothing renders as **unknown** with
the reason named — never as an empty list. A snapshot only exists when at least one record
parsed; "read it and there was nothing" is not representable.

## Remote hosts

A host is an `~/.ssh/config` alias and a display name. Nothing else: no hostname, user, port or
key fields, because ssh already resolves all of that and a second copy here would be a silently
divergent source of truth for connection parameters.

Authentication is your agent and your keys. There is no password path at all — no `sshpass`, no
askpass helper, no pty (so nothing on the far side can prompt), no Keychain entry — and no
`StrictHostKeyChecking` override: an unknown host key surfaces as a failure telling you to run
`ssh <alias>` in Terminal and accept it, because silently accepting a changed key from a GUI is
the exact failure ssh exists to prevent. Privileged operations use `sudo -n` or a root login;
a host whose sudo wants a password is used read-only and says so.

Adding a host runs a real handshake first — `id`, `uname`, `command -v systemctl`, and a
quoting round trip whose reply must come back byte-identical — and every fact the app then
shows about that host came from that round trip. A key the probe never reported is *unknown*,
and unknown fails the host rather than half-populating it.

Connections are multiplexed (`ControlMaster=auto`, `ControlPersist=60`, socket under
`~/Library/Caches/LaunchDeck/cm`, mode 0700): measured against a live host, five round trips
cost 1.079 s unmultiplexed and 0.117 s through a warm master. If the socket path would reach
`sun_path`'s 104 bytes, multiplexing is dropped **entirely** rather than half-configured —
handed a too-long `ControlPath`, ssh refuses to run the command at all instead of falling back.

An unreachable host renders `—` next to every one of its sections, never `0`, and its
previously-loaded rows stay on screen rather than being replaced by a confident empty list.

Remote plist editing and remote crontab are out of scope: `PlistStore`'s atomicity story (temp
file → `replaceItemAt` → mode preservation) has no remote equivalent that can be verified from
here, and a non-atomic remote write can leave a manager a truncated definition.

The remote privileged path keeps the bootout/bootstrap retry that the local system domain gives
up. The trade there is a retry for one authorization prompt — over SSH there is no prompt to
save, because `sudo -n` never asks, so there is nothing to trade and the retry stays.

## systemd services

A remote host's **systemd services** section lists `--type=service`, system scope only, with
the scope flag passed explicitly on every single invocation: an implicit scope resolves against
the caller's manager, and `dbus.service` exists in both.

The two axes are the same shape as launchd's. `enable`/`disable` move only the unit-file
symlinks and `start`/`stop` only the runtime; `--now` is the composite that moves both, and it
is one invocation so it is also one `sudo -n` and one failure to report. Enable/Disable is
**hidden**, with the reason as help text, for every unit-file state that cannot honestly be
moved by it — `static`, `linked`, `alias`, `indirect`, `generated`, `transient`, `masked` —
rather than shown in a false position. `mask`, `unmask` and `daemon-reload` are not offered:
a mask survives package upgrades and blocks dependency-driven starts, which needs a stronger
gate than exists anywhere else in this app. Definitions are read-only: `systemctl cat`
concatenates a fragment *plus every drop-in*, so there is no single file to write back, and on
NixOS the fragments live in `/nix/store` where a "successful" edit is a lie the next rebuild
erases.

Enumeration is three commands, because no one of them is complete: `list-units` has runtime
state but only for loaded units, `list-unit-files` has every installed unit and no runtime
state, and `show` has everything but must be asked by name. **The third command mutates the
host**: asking `systemctl show` about a unit that has a file but is not loaded causes systemd
to load it into memory. `systemctl status` does the same, so it is idiomatic — but it is this
app changing what it measures, and an app whose thesis is honesty has to say so out loud. It is
kept because without it roughly a third of the units on a stock box have no `ActiveState` at
all and would have to render unknown, gutting the one filter this app exists for.

Output is parsed from the columnar `--plain --no-legend` form rather than `--output=json`:
JSON landed in systemd v246, which excludes RHEL 8, Debian 10 and Ubuntu 18.04. Every state
word carries both an *unrecognised* case (a word we have no case for) and an *absent* case
(systemd said nothing); both render as unknown with the raw word in the tooltip, and nothing
defaults. Timestamps stay raw strings — they are in the remote host's locale and timezone, and
parsing them to a `Date` would silently reinterpret them in this Mac's.

A zero-row parse is treated as a failure, not as a host with no services: the floor in the
captured fixtures is 101 rows, so zero means the output format moved under us.

## License

Apache-2.0, see [LICENSE](LICENSE).
