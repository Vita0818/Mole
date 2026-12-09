# Local build patches

`0006-gui-owned-job-lifetime.patch` binds GUI shell jobs to the native task
supervisor, including nested deadlines. App-list cache refresh is joined by
the visible scan and skipped for uninstall; Dock refresh joins the uninstall
operation and automatic Homebrew autoremove is disabled for the GUI. Neither
the session host nor GUI sudo helpers start an idle keepalive loop. Ordinary
CLI entrypoints keep the pinned behavior when the GUI marker is absent.

`process-group.c` retains its process-group leader, watches child/owner events
with kqueue and tracks descendant identities by PID and birth time. Successful
completion, cancellation, deadlines and owner death all run owned-child
cleanup before returning. The GUI closes its process scope and awaits both
direct jobs and the administrator host before replying to an app quit.

The `upstream/Mole` snapshot stays byte-for-byte pinned by `upstream.lock.json`.
`scripts/build-engine.py` recreates the source build copy and applies these
patches with zero fuzz before compiling Go or copying the shell engine.

- `0001-analyzer-read-coverage.patch` observes failed filesystem reads and
  nonzero `du` results. The GUI collector in `analyze_coverage.go` reports the
  affected paths. During GUI scans, caches without completeness metadata are
  neither reused nor populated. Ordinary CLI entrypoints leave the collector
  disabled and retain their original cache behavior.
- `0002-clean-file-selection.patch` adds one optional callback at the existing
  guarded candidate recorder. It does nothing without the GUI adapter. The
  adapter accepts candidates from `safe_clean` / `safe_remove`, and from
  single-target `safe_sudo_remove` only within an authorized GUI session. It
  keeps the overall cleanup run in dry-run mode, and lets only unchanged,
  explicitly selected paths reach the original safe removal helper. It does
  not execute package-manager cleanup or broad privileged find/delete bases.
- `0003-gui-disable-cache-side-effects.patch` blocks the disk cache accessor
  throughout GUI analysis, including progress metadata and forced refresh.
  Elevated read-only scans cannot create root-owned user cache directories or
  invalidate the user's CLI cache files. CLI cache behavior is unchanged.
- `0004-gui-uninstall-probe-performance.patch` wakes the Perl timeout
  supervisor on child exit in GUI commands, retaining deadlines, signal and
  terminal handling, descendant cleanup, and owner-death checks. A discovery
  hook lets `gui-apps.sh` share one Homebrew cask listing across the sequential
  app checks in a single command. Each ownership check still verifies its own
  app path. Post-removal Homebrew verification does not enter that hook and
  reads live state. The adapter disables analytics and auto-update for these
  read-only probes so `brew info` need not fetch unrelated public statistics.
  With no GUI environment or callback, the CLI behavior remains unchanged.
- `0005-gui-batch-plist-reads.patch` adds GUI read-only metadata prefetch at
  the existing complete/partial live-find boundary. `apps-native` parses the
  discovered bundles in one process and writes a private temporary index by
  device/inode. Every lookup rechecks the plist's device, inode, nanosecond
  mtime/ctime and size; mismatches, unreadable or malformed plists and symlinks
  use the original bounded parser. Nonmatching IDs can skip per-file parsing
  and case-fold processes; matching siblings keep the original record and
  fingerprint logic. Each root and each final execution check creates a new
  index. A fixed GUI read-only preview skips the redundant second sibling
  scan; real execution always keeps it, including when a preview flag is
  accidentally present. Ordinary CLI dry-run behavior remains unchanged.

`apps-native --list` is only the GUI's preliminary display inventory. Its
protection regexes are exported from the owning upstream helper at build time.
It never authorizes deletion; original application discovery, eligibility,
sibling checks and final identity validation still run for uninstall.

The shell callback preserves the original family guard's dynamic scope. The
adapter rechecks the selected identity and passes the physical parent and
target identities to the original removal function. Do not replace this with
direct `rm`, a second deletion-policy implementation, or an unbounded normal
`clean` dispatch.

The regression suite covers unreadable descendants, folded-directory partial
sizes, permission recovery, unchanged/new/unselected cleanup candidates,
changed identities, live guard refusals, and interrupted-operation output.
Keep the patches small and rebase them explicitly when updating the upstream
snapshot; a patch-application failure must stop the build.
