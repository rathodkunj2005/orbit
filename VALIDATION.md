# Validation

51 automated tests cover scan accounting, hidden files and symlinks, resumable catalogs, saved-scan reopening, rollback, bounded map loading, exact timestamp persistence, folder-only refresh, cleanup without a full rescan, hover geometry, schedule validation, duplicate hashing, actionable AI plans, mirror-index repair, durable selections, protected VM and credential paths, and failed-cleanup recovery. Tests use isolated filesystem fixtures; no user files are moved to Trash.

Run `swift test` on macOS with Swift 6 or later. GitHub Actions also builds and verifies the packaged app.

A controlled local benchmark used 50,000 generated 16-byte files in 500 folders, with warm filesystem caches. The headless scanner completed in 1.998 seconds at 18.2 MiB peak RSS; saved-map loading took 10.6–11.1 milliseconds at 9.2 MiB peak RSS. An abrupt process exit followed by resume produced exactly 50,000 files and 800,000 logical bytes. This is a scanner microbenchmark, not a whole-Mac performance or reliability guarantee.

The UI loads at most 800 map nodes and 300 file-list results per page. The complete metadata catalog is persisted locally and can use significant disk space on large filesystems. Cached results are timestamped rather than continuously monitored.

The current release has an ad hoc signature and is not Apple-notarized. Production-scale reliability across all supported macOS versions remains an ongoing validation task.

Version 0.4.1 excludes the hidden filesystem mirror roots, migrates existing startup catalogs in a transaction, and compacts the repaired cache. Physical capacity/usage is shown independently of logical file sizes. File-list queries run away from the main thread; selection changes reuse the loaded presentation. Nearest-project lookup uses indexed ancestor keys rather than scanning every project for each row.
