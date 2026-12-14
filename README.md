# Orbit

[![Download Orbit for macOS](docs/assets/download-macos.svg)](https://github.com/rathodkunj2005/orbit/releases/latest/download/Orbit-macOS.zip)

**Apple Silicon (M1 or later) · macOS 14+ · [Release notes](https://github.com/rathodkunj2005/orbit/releases/latest)**


Orbit is a native SwiftUI cleanup app for macOS 14 or later. Scan folders, explore a sunburst map, organize files by project or kind, compare duplicates, batch review files, schedule cleanup, and ask an AI advisor through your existing Codex or Claude Code CLI login.

## Run

Click **Download for macOS** above, unzip **Orbit-macOS.zip**, move **Orbit.app** to Applications, and open it. On its first launch, Orbit scans your startup disk and saves every completed directory to a local SQLite catalog. Later launches immediately restore the saved map. An interrupted scan resumes its remaining directories (or stays paused while you review a restored cleanup queue); a completed scan stays available until you choose to refresh it. **Scan folder** (⌘O) is available when you want to narrow the scan or inspect another volume.

macOS may ask for folder access. Unreadable locations are reported in the window; **Review access** lists the paths and errors. To include protected folders, enable Orbit in System Settings → Privacy & Security → Full Disk Access, then rescan. Launching another window does not restart an existing scan. The scheduled-cleanup helper runs without starting a disk scan.

You can also run from source with Xcode command line tools:

```sh
swift run Orbit
```

Build a standalone app and ZIP beside the checkout:

```sh
./build-app.sh
```

The release targets Apple Silicon and uses an **ad hoc signature**. It is **not signed with an Apple Developer ID or notarized by Apple**. macOS may block its first launch. Review [Apple’s first-open guidance](https://support.apple.com/en-us/102445) before deciding whether to allow it through System Settings → Privacy & Security.

To verify the downloaded ZIP, download `SHA256SUMS.txt` from the [release page](https://github.com/rathodkunj2005/orbit/releases/latest), place it beside the ZIP, and run:

```sh
shasum -a 256 -c SHA256SUMS.txt
```

Building on an Intel Mac produces an Intel binary; the prebuilt release is Apple Silicon only.

The disk summary reports physical used/free/capacity separately from the logical file-size map. Sparse VM images, cloud placeholders, hard links and APFS clones can make logical totals differ from occupied space. Version 0.4.1 removes hidden filesystem mirror paths from existing indexes without restarting the scan and compacts the repaired cache.

## Explore and clean up

- Click map segments or folder names to drill down. Use the back button or ⌘[ to return.
- Search matches file names recursively beneath the current folder. Large files means at least 100 MB; old files means modified more than 90 days ago.
- Right-click an item to reveal it in Finder or queue it. Parent folder selections replace their queued descendants.
- Known system, application, home-root and credential paths show a red **Protected** label and cannot be selected for cleanup. Other personal folders still require your judgment; rebuildable candidates have a specific explanation.
- Cleanup choices survive app restarts. Failed items stay in review with an inline reason. **Update selected metadata** rechecks those items without rescanning the disk; review again before confirming. Successfully trashed items are removed from the queue and AI selection.
- Open **Cleanup queue** (⇧⌘K), review each full path, then confirm **Move to Trash**. Queued folders include all their contents. You can queue items while scanning. Confirmed cleanup stops the scanner, revalidates items, moves them to Trash, and updates the saved catalog without starting another full scan.
- Removed files can be restored through Finder's Trash until it is emptied. Orbit never empties Trash. Moving files to Trash does not immediately reclaim disk space.
- Export the current folder's recursive file list as CSV using the share button or ⇧⌘E.
- Use row checkboxes and **Select visible** to select up to 300 displayed items, then **Queue selected** for batch cleanup. Protected items are excluded. Search and grouping help narrow the batch.
- Group by **Project** or **Kind**. Project detection uses marker names (`.git`, `package.json`, `Package.swift`, `pyproject.toml`, `Cargo.toml`, Maven, Gradle, Go and Xcode projects), without reading their contents. The nearest detected project owns a file; dependencies do not become separate projects.
- **Cleanup candidates** highlights rebuildable dependencies, bytecode, known build output and older installers, each with a reason. It is a review suggestion, not a guarantee of safety. Source code, Git history and arbitrary old documents are not labeled disposable.
- **Find duplicates** compares the largest 10,000 files in the current folder, explicitly reads their contents, groups equal-size files by streamed SHA-256 hashes, excludes hard links and checks for changes. It can download cloud placeholders. Every matching copy is shown; keep at least one copy per match group. Nothing is automatically selected or deleted.
- Right-click **Quick Look** for native file preview.
- Rescan the disk with ⌘R. Inside a folder, **Refresh folder** refreshes only that subtree. Stop a scan with the Stop scan button or ⌘period; committed progress remains saved and resumes on the next launch.

## Accounting and access

Sizes are logical file lengths, including hidden files. They do not represent physical allocated blocks or guaranteed reclaimable storage. APFS clones, compression, sparse files, hard links, snapshots and purgeable space can make disk usage differ. Symlinks are skipped to prevent cycles and traversal outside the selected tree. Unreadable items are counted in the scan status. The scanner reads metadata only. Duplicate comparison and Quick Look read file contents when requested. There are no third-party dependencies or analytics. Optional AI advice sends the previewed metadata through your chosen CLI.

The automatic startup scan traverses `/`, prioritizing your user files. It skips `/System/Volumes` to avoid traversing the APFS data volume twice, and excludes `/Volumes`, `/dev`, `/Network` and `/net` so launch does not crawl mounted remote disks or device trees. Explicit folder scans can target external or mounted network volumes. Symlinks are skipped. Partial results represent only the files read so far; stopping preserves those real partial results. The full index lives on disk. Each map loads at most 800 nodes; file browsing queries at most 300 matches at a time. Foundation temporary objects are drained per directory and per entry. SQLite uses WAL transactions and an 8 MB page cache per connection. Scanning is cancellable and runs on a background task.

Cleanup rejects the scan root, system and application directories, Library paths, the current home folder and its ancestors, and changed or symlinked paths. File size, type and modification time are checked again before moving items to Trash. Folder metadata cannot detect every change to descendants; rescan before cleaning a folder that is actively changing. Partial failures leave failed items in the queue and report the reason.

## Saved scans and performance

Catalogs are stored under `~/Library/Application Support/Orbit/Scans`, one per scanned root. They contain metadata, directory totals, project roots, access failures, and pending directories. Catalog files have permissions `0600`. A directory transaction either commits completely or rolls back, so restarting repeats at most an interrupted directory, not the whole disk. Scan timestamps are visible in the window; cached results are not live filesystem monitoring. Refresh a folder when its contents change.

Cleanup updates cached totals and removes trashed paths from the index immediately. CSV export streams the complete catalog through a separate reader connection rather than materializing the file list in memory. Scheduled folder batches are limited to 100,000 files per job. Duplicate comparison is limited to the largest 10,000 files per comparison.

## Scheduled cleanup

In the review queue, enable **Schedule this cleanup**, choose a date, then explicitly confirm. This creates a macOS LaunchAgent under `~/Library/LaunchAgents/dev.kunj.orbit.<id>.plist`. It invokes Orbit's headless `--run-schedules` worker even when the UI is closed. Keep the packaged app at the same path; moving it invalidates registered executable paths. No agent is installed until you confirm a real schedule.

Schedules are fixed snapshots of files, including files currently inside queued folders. New files are never swept in. Each scheduled file is checked for its inode, path, type, size and modification time before a Trash move. Replaced, changed or protected files are skipped and the result is recorded. Empty parent directories remain. The scheduler does not guarantee reclaimable bytes; Trash still needs to be emptied manually.

Jobs run while your user is logged in. macOS runs missed calendar jobs after sleep, but a logged-out session or a powered-off Mac can miss a run. Review job results and cancel pending jobs in **Scheduled cleanup**. Cancelling cannot undo files already moved; restore them from Trash instead. Schedule records live in `~/Library/Application Support/Orbit/schedules.json`, with file permissions `0600`. A shared file lock prevents the UI and helper from changing the schedule store concurrently.

## CLI AI advisor

Install and sign in to Codex CLI or Claude Code CLI in Terminal. Orbit searches `.local/bin`, Homebrew, `/usr/local/bin`, `.bun/bin`, the Codex app resource directory and its inherited `PATH`. It invokes the executable directly, without a shell, and uses its existing login. Orbit never reads, copies or stores tokens. API-key environment variables are removed from the child process.

**AI advisor** is an actionable cleanup planner. Choose cleanup opportunities, largest files, or your current selection, then describe the result you want. It receives up to 50 items, including whole generated folders such as `node_modules`, with opaque IDs, names, sizes, kinds, dates, project names and candidate reasons. Full paths and contents are omitted. **Build Plan** sends this metadata through your existing CLI account. Workers have a three-minute timeout and support cancellation.

The model returns typed `queue`, `inspect` or `keep` proposals referring only to known input IDs. Unknown IDs, unknown actions and duplicates are rejected. Queue proposals start checked; inspect proposals can be checked after inspection; keep proposals cannot be checked in the planner. Each row has a native preview and a local full path. **Select in Browser** makes the chosen files an actual browser selection. **Review & Move to Trash** revalidates metadata and opens the native review queue; the final Trash confirmation is still required. Rebuild the plan to refine it with your previous plan as context. The CLI never directly executes file operations.

Codex runs ephemeral, read-only, without user config, MCP configuration, shell tools, unified execution or multi-agent support. Claude Code runs print mode with safe mode, no built-in tools, no MCP servers, no session persistence and no interactive approvals. CLI versions must support the flags shown in `Advisor.swift`; incompatible versions report an error rather than falling back to broader permissions. Worker scratch files are removed after the call. Your CLI may retain its own operational logs.

This version does not implement direct cloud-provider APIs, APFS snapshot removal, purgeable-space removal, uninstallation, RAM/process optimization or a historical timeline of scans. Saved current scans and interrupted progress are persisted. Cloud files are visible through mounted folders; logical sizes can include placeholders. AI CLI authentication does not authorize direct cloud storage APIs. This is a working local cleanup app, not complete DaisyDisk feature parity or a benchmarked performance replacement.

## Validation

```sh
swift test
```

Tests cover saved-scan reopening, interrupted directory resume, transactional rollback, bounded map size, exact timestamp round-trips, targeted folder refresh, cleanup without a full rescan, validated AI plans and native queue/selection, as well as real temporary-folder scans, size totals, hidden files, symlink cycles, empty and missing roots, cancellation, cleanup boundaries, queue deduplication, filtering, navigation, batch actions, project classification, duplicate hashing, schedule persistence and validation, and CLI worker behavior using fake executables. Scheduled execution uses an injected Trash operation in tests, so no test moves user files to Trash.

Design and feature reference: [DaisyDisk technical specifications](https://daisydiskapp.com/specs/). Orbit is an independent implementation.

## Publishing a release

The release workflow tests and packages a download whenever a version tag is pushed. Update the bundle version in `build-app.sh`, add notes in `docs/releases/vX.Y.Z.md`, and push the matching tag:

```sh
git tag vX.Y.Z
git push origin vX.Y.Z
```

The workflow uploads `Orbit-macOS.zip` and `SHA256SUMS.txt`. The README button always points to the latest published release. For a local build inside the checkout, use `ORBIT_OUTPUT_DIR=dist ./build-app.sh`; compiler intermediates can be placed elsewhere with `ORBIT_BUILD_DIR`.
