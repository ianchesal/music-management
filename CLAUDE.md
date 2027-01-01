# CLAUDE.md

This file provides guidance to Claude Code (claude.ai/code) when working with code in this repository.

## Repository Overview

This is a collection of music management tools for handling live show collections and media synchronization. The codebase consists of:

1. **Phish Collection Tools** (`bin/`): Python scripts for comparing, renaming, and merging Phish live show collections
2. **Sync Scripts** (`sync/`): Bash scripts that use rsync to synchronize music collections between local storage, NAS backup, and Plex media server
3. **ZSH Functions** (`zsh/functions/`): Audio conversion and metadata utilities
4. **Borg Backup** (`bin/borg-backup`, `systemd/`): Bash script and systemd units for nightly incremental backup of the music library to a local NAS using Borg. Retention: 30 daily + 4 weekly + 12 monthly.

5. **Video Normalize** (`bin/video-normalize`): Bash script that writes loudness-normalized (-16 LUFS) copies of videos into a single output directory

## Key Architecture Patterns

### Phish Collection Tools (`bin/`)

Four Python tools designed to work together as a pipeline when integrating new Phish downloads (a LivePhish torrent, or individual show zips) with an existing collection, plus a standalone tag normalizer:

- **`phish-intake`** — Batch entry point for the common tour-season workflow: unpack a batch of downloaded show archives (`.zip` or `.rar`), then run them through `phish-rename` and `phish-retag`. For each archive in the zips directory, if its contents already share one common top-level directory it's extracted into the collection as-is; if it holds loose files at the top level, a directory is created from the archive's own filename (the same convention you'd use naming it by hand) and the contents extracted into that. An archive whose name carries no recognizable date, or whose show (by directory name or by date) already exists in the collection, is skipped with a warning — nothing is guessed. An archive that fails to list or extract (corrupt, missing volume, password-protected) is reported, any partial extraction is removed, and the batch continues. RAR support shells out to the `unrar` binary (rars are skipped with a warning if it isn't installed); multi-volume sets (`Show.part1.rar`, `Show.part2.rar`, … or `Show.rar`, `Show.r00`, …) are extracted once from the first volume, the directory name drops any `.partN` suffix, and deletion removes every volume. After extraction, `phish-rename` and `phish-retag` are each run once (dry-run, then, on confirmation, `--execute`) over the whole collection — not per-archive, since both tools already skip directories that haven't changed. Finally, for each archive that was successfully extracted, you're asked whether to delete it. Pass `--yes` to skip all confirmation prompts (execute steps and archive deletion) for unattended batch runs.
- **`phish-rename`** — Queries livephish.com to rename show directories to `Phish-YYYY-MM-DD.Dot.Separated.Location.[LivePhishID]`. Matches any non-conforming directory with a date anywhere in its name (raw date dirs, or hand-named `Phish-YYYY-MM-DD.Location` dirs missing the `[ID]` suffix). livephish.com's search is fuzzy text matching, not a strict date filter, so search results are discarded if their actual show date doesn't match the requested date; if the directory name already carries location text, it's also cross-checked against the match. Anything that fails either check is skipped with a warning for manual review rather than renamed. When livephish.com has no release for the show at all, phish.net is queried (via its setlist page, not the paid API) purely to confirm the show and report its venue in the warning for manual research — it never drives a rename. Repeat runs skip a directory that hasn't changed (same name, same mtime) and previously came back "not found" or "location mismatch," avoiding a repeat network round trip; this skip never expires on its own (usage is bursty around tour season, so a calendar TTL wouldn't track anything real) — pass `--rescan` to force a fresh check, e.g. when you know livephish.com just added a release. Skip state lives in `$XDG_CACHE_HOME/phish-rename-state.json` (override with `--state`). Requires `requests` and `beautifulsoup4`.
- **`phish-compare`** — Read-only diagnostic: shows matched/unmatched shows, studio album cross-references, and undated items in both the existing collection and torrent.
- **`phish-merge`** — Performs the actual merge in up to four phases: (1) rsync backup to NAS, (2) copy torrent-only shows, (3) replace matched shows with canonical torrent copies, (4) rename existing-only shows to torrent naming style. Supports `--dry-run` and `--phase N`.
- **`phish-retag`** — Normalizes the album tag on every audio file in canonical show directories to `YYYY/MM/DD Venue, City, ST`, derived from the directory name, and normalizes the date tag to the show's date (`YYYY-MM-DD`). Venue/city boundaries resolve from existing tags when possible, falling back to livephish.com (jittered requests, results cached in `$XDG_CACHE_HOME/phish-retag.json`). Clean multi-set directories — distinct album tags differing only by a set marker (`I`-`V`) right after the date, with otherwise-matching venue text — get the marker converted to a `discnumber` tag and the album collapsed to the uniform format. Messier multi-set directories (contamination, missing markers, disagreeing venue text) are skipped with a warning. Only the album, discnumber, and date tags are touched. A directory whose files (count + newest mtime) haven't changed since the last run, and that was already fully correct (or unresolvable/anomalous), is skipped without opening any audio files; this skip never expires on its own (usage is bursty around tour season, so a calendar TTL wouldn't track anything real) — pass `--rescan` to force a fresh pass, e.g. after fixing a tag by hand. This scan-skip state lives in `$XDG_CACHE_HOME/phish-retag-state.json` (override with `--state`), separate from the location cache. Requires `mutagen`.

All five tools share the same date-extraction logic (duplicated per-script, not imported — these are standalone scripts).

Collection/intake paths resolve consistently across all five tools, in this order: explicit CLI argument > real environment variable > matching key in a `.env` file at the repo root (see `.env.example`) > hard-coded fallback (`phish-rename` has no fallback and requires one of the first three). The two env vars:
- `PHISH_COLLECTION_DIR` — the existing/sorted collection root. Fallback: `/data/media/Sorted/Unsorted/Music/Phish`. Used by all five tools.
- `PHISH_INTAKE_DIR` — the incoming-content root: the torrent directory for `phish-merge`/`phish-compare`, and the default zips directory for `phish-intake`. Fallback: `/data/torrents/Phish-Live.Phish.Project-2002-2026`.

A `.env` file is loaded only to fill in variables not already set in the real shell environment, and is git-ignored — copy `.env.example` to `.env` and fill in your paths to avoid typing them on every invocation.

Python deps: `pip install -r requirements.txt` (`requests`, `beautifulsoup4`, `mutagen`).

### Video Normalize (`bin/video-normalize`)
- Two-pass ffmpeg `loudnorm` per audio track; video, subtitles and chapters are stream-copied. Originals are never modified
- Output is flat: outputs keep the source file name, and an existing output is skipped with a warning
- Output directory order: `-o DIR` > `VIDEO_NORMALIZE_DIR` in the environment > the same key in `.env` > `/data/media/Sorted/OBS`
- Writes to a `.partial-*` file and renames on success, so an interrupted run never leaves a file that later runs would skip

### Sync Script Pattern
All sync scripts follow a common pattern:
- Configuration via `sync/config/global.conf` (environment-specific paths) and per-artist `*.conf` files
- Studio album exclusion via `*-excludes.txt` files
- Interactive confirmation prompts before execution (skippable with `-y`)
- Support for dry-run mode via `-n` flag
- Common rsync options with progress reporting
- Two-phase sync: full backup to NAS, filtered sync to Plex

### Audio Processing Functions
- `flac2alac`: Converts FLAC files to ALAC format with tag correction
- `flacinfo`: Displays metadata for FLAC/ALAC files in tabular format

## Common Development Commands

### Phish Tools
```bash
# Batch intake: unzip new show downloads, then rename + retag (prompts before each --execute)
bin/phish-intake /path/to/zips --collection /path/to/collection
bin/phish-intake --yes   # unattended, using PHISH_INTAKE_DIR / PHISH_COLLECTION_DIR

# Rename new downloads to canonical format (dry run first)
bin/phish-rename /data/torrents/Phish-Live.Phish.Project-2002-2026
bin/phish-rename /data/torrents/Phish-Live.Phish.Project-2002-2026 --execute

# Compare existing collection vs torrent
bin/phish-compare

# Merge torrent into existing collection
bin/phish-merge --dry-run
bin/phish-merge --execute --nas /mnt/nas/Phish-backup

# Run only a specific phase
bin/phish-merge --phase 4 --dry-run

# Normalize album tags (dry run resolves + caches; --execute applies)
bin/phish-retag
bin/phish-retag --execute
bin/phish-retag /some/other/collection --cache /tmp/cache.json
```

### Sync Scripts
```bash
# Unified sync command for all artists
./sync/music-sync phish              # Interactive sync with prompts
./sync/music-sync -n billy-strings   # Dry run preview
./sync/music-sync -y trey-anastasio  # Skip confirmation prompts
./sync/music-sync --help             # Show available artists and usage
```

### Video Normalize
```bash
bin/video-normalize /path/to/show.mkv /path/to/other.mp4
bin/video-normalize -o /some/dir < list.txt   # one path per line
```

### Borg Backup
```bash
# Run smoke test (uses temp dirs, safe anytime)
bin/borg-backup-test

# Check next scheduled run
systemctl list-timers borg-music-backup

# View last backup log
journalctl -u borg-music-backup.service -n 200

# List all archives
borg list /data/media-nas/Backups/borg

# One-time deployment (after cloning on a new machine)
# Edit ExecStart in systemd/borg-music-backup.service to match your checkout path
sudo cp systemd/borg-music-backup.{service,timer} /etc/systemd/system/
sudo systemctl daemon-reload
sudo systemctl enable --now borg-music-backup.timer
```

### Audio Functions (from zsh/functions/)
```bash
flac2alac "Artist Name" "Album Name"   # Convert FLAC to ALAC with corrected tags
flacinfo *.flac                         # Display track information
```

## Testing

The repo has two test suites. All tests must pass before merging.

### Bats Tests (sync scripts and video-normalize — 38 tests)
```bash
cd tests
bats *.bats                    # Run all 38 bats tests
bats sync-lib.bats            # Unit tests (19 tests)
bats music-sync.bats          # Integration tests (9 tests)
bats video-normalize.bats     # video-normalize tests (10 tests)
bats --verbose-run *.bats     # Verbose output for debugging
```

### Pytest Tests (Python bin/ tools — 327 tests)
```bash
pytest tests/                        # Run all Python tests
pytest tests/test_phish_rename.py    # Tests for phish-rename
pytest tests/test_phish_merge.py     # Tests for phish-merge
pytest tests/test_phish_retag.py     # Tests for phish-retag
pytest tests/test_phish_compare.py   # Tests for phish-compare
pytest tests/test_phish_intake.py    # Tests for phish-intake
pytest -v tests/                     # Verbose output
```

### Running All Tests
```bash
cd tests && bats *.bats && cd .. && pytest tests/
```

### Test Architecture
- **Bats tests** — Each test runs in isolated temporary directories; rsync and ssh commands are mocked for safety; tests use actual config files with test data
- **Pytest tests** — Pure Python unit tests; HTTP calls to livephish.com are mocked via `unittest.mock`; no external requests made during test runs

### Test Development Notes
- Bats tests use custom helper functions in `tests/test_helper.bash`
- Bats test configs use `TEST_TMP_DIR` paths so directories actually exist for validation
- Use `assert_rsync_called_with` and `assert_file_exists` helpers for common bats assertions
- Pytest tests load `bin/phish-rename`, `bin/phish-merge`, and `bin/phish-retag` as modules using `SourceFileLoader` (files have no `.py` extension)
- When adding new phish-merge, phish-rename, or phish-retag behavior, add pytest tests alongside; when adding sync-lib behavior, add bats tests

## Dependencies

Required external tools:
- `ffmpeg` and `ffprobe` — Audio processing and metadata extraction
- `rsync` — File synchronization
- `jq` — JSON processing for metadata parsing
- `ssh` — Remote server access for verification
- `python3` with `requests`, `beautifulsoup4`, and `mutagen` — Required by `bin/` tools (`pip install -r requirements.txt`)
- `unrar` — Needed by `phish-intake` only to unpack `.rar` downloads (`sudo apt-get install unrar`)
- `bats` — For running bats tests locally
- `pyenv` — For managing Python version
- `pytest` — For running Python tests locally
- `borg` 1.2+ — Incremental backup for music library (`sudo apt-get install borgbackup`)

## File Structure

- `bin/` — Phish collection Python tools and Borg backup scripts
  - `phish-intake` — Unpack new show downloads (zip/rar) and run them through phish-rename + phish-retag
  - `phish-rename` — Rename downloads to canonical LivePhish format
  - `phish-compare` — Compare existing collection vs torrent (read-only)
  - `phish-merge` — Merge torrent into existing collection
  - `phish-retag` — Normalize album tags to YYYY/MM/DD Venue, City, ST and date tags to YYYY-MM-DD
  - `borg-backup` — Incremental Borg backup: init, create, prune, compact
  - `borg-backup-test` — Smoke test helper using temp directories (safe to run anytime)
  - `video-normalize` — Write loudness-normalized copies of videos
- `sync/` — Music synchronization scripts and configurations
  - `config/` — Configuration files (global environment settings and per-artist configs)
  - `lib/` — Shared library functions (sync-lib.sh)
  - `music-sync` — Unified sync script for all artists
  - `*-excludes.txt` — Lists of studio albums/folders to exclude from live-only syncs
- `systemd/` — Systemd unit files for scheduled backup
  - `borg-music-backup.service` — Service that runs `bin/borg-backup`
  - `borg-music-backup.timer` — Nightly trigger (2am, persistent)
- `zsh/functions/` — Audio utility functions designed for zsh
- `tests/` — Test suite
  - `*.bats` — Bats tests for sync scripts and video-normalize
  - `test_phish_*.py` — Pytest tests for bin/ tools
  - `test_helper.bash` — Bats test utilities
- `requirements.txt` — Python dependencies for bin/ tools
- `.env.example` — Template for `.env` (git-ignored); copy to `.env` and set `PHISH_COLLECTION_DIR`/`PHISH_INTAKE_DIR`/`VIDEO_NORMALIZE_DIR`

## Important Notes

- Environment-specific paths are now configured in `sync/config/global.conf` for portability
- Scripts include interactive confirmation prompts to prevent accidental execution (can be skipped with `-y`)
- The codebase prioritizes live shows over studio releases for Plex synchronization
- Error handling uses `set -euo pipefail` in bash scripts for strict mode
- The `bin/` tools default to the owner's environment via `PHISH_COLLECTION_DIR`/`PHISH_INTAKE_DIR` (env var or `.env`), falling back to hard-coded paths — override with CLI flags for other setups
- `phish-rename` makes live HTTP requests to livephish.com; rate-limit awareness is built in (1-second delay between requests)
