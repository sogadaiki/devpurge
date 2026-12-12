# devpurge

## 空き容量に目標を設ける

`devpurge --free-to 200 -n` で、ホームのあるディスクの実空き、200 GBまでの不足分、整理候補を確認できます。実行は `devpurge --free-to 200`。候補をサイズ順で処理し、各項目の前に空きを測り直します。すでに目標以上ならすぐ終了します。数値は今回の実行だけに使い、1 GB は10億バイトです。

対象は再生成の条件を確認したGradleの変換キャッシュと、`worktree_auto=1` で許可したクリーンな作業コピーのうち、HEADが既定ブランチに統合済みのものに限ります。`--no-worktrees` を付けると変換キャッシュだけに絞れます。アーカイブの期限処理、ビルドの世代整理、ブランチ・隔離データの削除は行いません。実行時の終了コードは達成で0、計測・処理エラーで1、候補を処理しきっても不足なら2です。

通常の清掃でも処理した項目の容量とディスク全体の実空きの変化を別々に表示します。APFSの共有ブロックや他の処理で両者は変わります。JSONでは `free_bytes`、`goal_bytes`、`shortfall_bytes` を参照できます。未設定・不明は `null` です。

## 案件のデータ索引

「余白」の「データ索引」で、各案件の原本、納品物、一時的な出力やコピーについて、担当・理由・次に見直す条件を記録できます。Gitを使わない動画・ゲーム制作フォルダにも対応しています。ターミナルからは `devpurge index list . --json` で同じ記録を読めます。[作業後に索引を残す手順](docs/project-index.md)

## 案件別の作業コピーとブランチ

`devpurge workspaces project-a project-b` で、案件ごとの追加作業コピー、
ローカルブランチ、統合済みの整理候補、Git登録外のフォルダを確認できます。
個別一覧は `--details`、ブラウザで見るローカルレポートは `--html`、
Claude・Codexなどからの照会は `--json`。Macでは「余白」→「作業コピー」から同じ対象を確認・整理できます。
[比較・整理・復元の手順](docs/workspaces.md)

## 余白 — Macのメニューバーから整理する

「余白」は内蔵SSDの空きとメモリ負荷をメニューバーに表示する独立したmacOSアプリです。
開発ツールやシステム領域の占有量、案件別の増減、起動中のアプリを確認し、対象を選んで整理できます。
macOS 13以降、Xcode Command Line Tools、Python 3.9以降を使って `python3 headroom/install.py` でビルドし、
`open ~/Applications/余白.app` で起動します。[操作と計測範囲](headroom/README.md)

**Completed-build care (CLI0.9):** register build output roots to verify old
IPA/PCK/framework copies and generated imports. Preserve newest2 plus pinned
releases and every IPA/signed archive/source. Permanent automatic cleanup is
explicit opt-in, reused by existing unattended runs and post-build hooks.
See [build retention and proof rules](docs/build-care.md).

## Storage Studio

**AI cleanup assistant:** The app opens at 「AIで片付ける」. Codex proposes,
local checks verify, and you review exact targets before permanently reclaiming
regenerable caches/builds. Actual freed space and retained reasons are shown.
No new schedule. See [AI cleanup assistant](docs/cleanup-assistant.md).

Studio 0.20 also finds known Electron partition caches and installer/update
stores, distinguishes missing quarantine records, and verifies retained copies
file by file. CLI partition caches remain review-only. See
[System Data investigation and recovery](docs/system-data-recovery.md).

CLI 0.9.1 preserves `.cache/chrome-devtools-mcp`: it contains a persistent browser profile with login state and settings. It is report-only and denied by the deletion whitelist, including stale rows marked as caches.

**Render care:** Studio's 「レンダリングの片付け」 and `devpurge render-care`
reclaim identical Remotion temporary copies after original-file and activity
checks, with Codex classification and actual free-space readback. Optional
ten-minute care requires explicit setup. See [render care](docs/render-care.md).

**Ended jobs:** Studio can inspect orphaned Remotion browsers and manually close
only those with disconnected controllers and stopped render servers.
No forced termination or schedule. See [manual job recovery](docs/job-recovery.md).

Open **devpurge Studio.app** for a dedicated Mac window, daily care, diagnosis
and recovery. Build/install locally with `python3 scripts/install-studio-app.py`
(macOS12+, Swift toolchain and Python3.9+). The app lives in `~/Applications/`,
bundles its UI/engine source and uses your existing Python. No external browser,
terminal, cloud account or source checkout is needed to use the installed app.

`devpurge studio` opens a local dashboard for understanding AI development storage:
project/application size, Python environments, temporary data, growth, reviewed
cleanup, production-completion records and Trash restoration. `devpurge diagnose`
emits diagnostic JSON. Python 3.9+; no frontend dependencies or cloud service.

See [Storage Studio workflows and safety boundaries](docs/storage-studio.md).

> Purge hidden dev caches on macOS. Reclaim GBs from Claude Code, Codex, Cursor, node_modules, stale git worktrees, uv, Playwright, and 70+ more.

[![License: MIT](https://img.shields.io/badge/License-MIT-blue.svg)](LICENSE)
[![Cleaned with devpurge](https://img.shields.io/badge/cleaned_with-devpurge-00cc88)](https://github.com/sogadaiki/devpurge)

---

## Why devpurge?

Your Mac's "System Data" keeps growing. GUI cleaners are catching up on AI-era tools, but none of them understand a *developer's* disk: stale git worktrees from agentic coding sessions, monorepo node_modules, Codex/Claude runtime caches — and none of them can run from cron.

**devpurge** finds development caches and stale worktrees. Personal files remain report-only by default. The optional archive-retention policy below permanently expires files only inside an explicitly configured archive.

```
$ devpurge -n

  devpurge v0.4.0
  Purge hidden dev caches on macOS

  #     Tier      Size      Description
  ──    ────────  ────────  ───────────────────────────────────
  A11   AI-Era    3.3G      Codex CLI runtime cache
  W12   Worktree  1.9G      worktree: my-app-feature-x (merged, clean, idle 7d+)
  D28   DevTool   1.6G      pnpm content-addressable store
  A04   AI-Era    1.6G      uv Python cache
  X01   Project   1.3G      .next cache (web)
  N07   Project   1.1G      node_modules (web)
  E01   DevTool   127M      App cache: Claude/Code Cache

  Total reclaimable: 43.8G

  Review — large data devpurge will NOT delete (your call)
  V01   59.8G     Downloads folder (check old files yourself)
  R05   1.9G      worktree: my-app-wip (dirty (uncommitted changes))
```

## Real Results

- v0.3.0: **45GB recovered** on one machine — 221GB used down to 176GB
- v0.4.0: **43.8GB found reclaimable** on an already-maintained machine (22.4GB of it was stale git worktrees no other tool detects)

## Install

### Homebrew (recommended)

```bash
brew tap sogadaiki/devpurge
brew install devpurge
```

### curl

```bash
curl -fsSL https://raw.githubusercontent.com/sogadaiki/devpurge/main/install.sh | bash
```

### Manual

```bash
git clone https://github.com/sogadaiki/devpurge.git ~/.devpurge
ln -sf ~/.devpurge/bin/devpurge /usr/local/bin/devpurge
```

## Usage

```bash
# Scan only (dry run) — see what's there without deleting
devpurge -n

# Interactive cleanup — scan, review, confirm, delete
devpurge

# Recoverable cleanup — move to ~/.Trash instead of deleting
devpurge --trash

# Auto-confirm + generate share text
devpurge -y -s

# Where did my disk go? (read-only overview of $HOME)
devpurge --discover

# Machine-readable output for scripts
devpurge --json | jq '.total_reclaimable_bytes'

# AI-era caches only
devpurge --ai-only

# Include everything (Notion, Discord, Slack, AI models, etc.)
devpurge -a

# System-level scan (OS memory state and Adobe components remain review-only)
sudo devpurge -n

# Exclude specific paths (also skips everything under them)
devpurge --exclude ~/Projects/my-app/node_modules
```

### Options

| Flag | Description |
|------|-------------|
| `-n, --dry-run` | Scan only, don't delete anything |
| `--free-to GB` | Stop once the home volume has this much free space. Use a positive whole number of decimal GB. Supports `-n`, `--json`, `--no-worktrees`, exclusions and `-y`. |
| `-a, --all` | Include caution-level caches |
| `-y, --yes` | Skip confirmation prompt |
| `-s, --share` | Generate shareable summary after cleanup |
| `--trash` | Move to `~/.Trash` instead of deleting (recoverable) |
| `--json` | Print scan results as JSON and exit |
| `--discover` | Show largest items under `$HOME` (read-only) and exit |
| `--exclude PATH` | Exclude path and everything under it (repeatable) |
| `--ai-only` | AI-era caches only |
| `--no-worktrees` | Skip git worktree detection |
| `--no-color` | Disable colored output |
| `-v, --version` | Show version |
| `-h, --help` | Show help |

## Cache Tiers

### Archive retention (v0.7.0, explicit opt-in)

```ini
# ~/.devpurgerc — enable only for a designated temporary archive
archive_root=~/Desktop/アーカイブ
archive_days=10
archive_auto=1
```

```bash
devpurge archive --dry-run       # read-only count/reasons; no state writes
devpurge archive --track         # register arrivals after moving files here
devpurge archive --touch ~/Desktop/アーカイブ/case  # extend before reuse
devpurge archive --expire        # expire eligible files only
```

Ordinary `devpurge` / `devpurge -y` runs register new arrivals and include eligible archive files as `Archive` rows. Expiry requires **both ten complete days of observed residence and ten days since observed use/change**. Unknown historical arrival starts at first registration; old modification dates and date-like folder names do not backdate it. Deletion happens on the next cleanup after the threshold, not at an exact daily timer. Existing schedules are unchanged.

File access/modification/change timestamps, Spotlight last-use metadata and current open files inform retention. Before resuming archived material, agents should use `--touch`; not every application records every read. File protection patterns, exclusions, secrets, Git directories, `.devpurge-keep` subtrees, links and open files remain protected. Generic cache/duplicate scans skip the configured archive, so their reads or deletions cannot bypass its timer. A folder can contain both expired files and retained files; its root is never removed.

The archive uses Python 3 and macOS metadata tools. It is separate from the 30-day quarantine: opted-in expiry is permanent, while normal `--trash` moves eligible files to Trash. `-n`, `--json`, `--discover` do not write its state; `--ai-only` and `sudo` skip archive processing. State and per-file attempt/success logs live under `~/Library/Application Support/devpurge/archive/`.

See [the retention contract](docs/archive-retention.md) and the shared [archive-cleanup skill](skills/archive-cleanup/SKILL.md).

### Protected patterns (v0.5.0 — the "never touch" guarantee)

Paths containing 証拠 / 裁判 / 訴訟 / 準備書面 / 判決 / 原本 / 契約書 etc. are **structurally protected**: devpurge refuses to delete or quarantine them under any tier, any flag, any mode. Add your own with `protect=SUBSTRING` in `~/.devpurgerc`. Built for people who keep litigation evidence next to disposable dev artifacts — the tool must know the difference.

### Quarantine (v0.5.0 — recoverable AI-triage staging)

```bash
devpurge quarantine ~/old-experiment "superseded by v2"   # move, don't delete
devpurge quarantine --list                                # see what's held
devpurge quarantine --restore Q003                        # full undo
```

Quarantined items retain their manifest and can be restored until the user confirms permanent deletion in Studio. `quarantine_days=N` (default 30) is a review reminder, not an automatic deletion deadline; even `quarantine --expire` only reports. Studio revalidates supported project audit proofs and includes verified copies in **AIで片付ける**. Unknown, changed, protected or active data stays held. See [project quarantine](docs/quarantine-disposal-design.md).

### Branch (v0.5.0)

Local branches fully merged into the default branch, deleted with `git branch -d` only (git refuses anything unmerged). Branches named in worktree restoration logs are retained. Every deleted branch's SHA is logged to `~/Library/Application Support/devpurge/logs/` first — restore any branch with `git branch <name> <sha>`.

### Worktree (v0.4.0, squash-aware since v0.5.0, push-aware since v0.6.0)

Agentic coding (Codex, Claude Code, etc.) leaves behind git worktrees — full checkouts with their own node_modules. devpurge finds every worktree of every repo in your project directories and classifies it:

- **merged + named branch + clean + idle 7d+** → removable, via `git worktree remove` (never `rm -rf`)
- **squash-merged + clean + idle** → also removable — `git cherry` patch-equivalence catches branches that agentic tools (Codex etc.) squash-merged, which look "unmerged" to naive ancestor checks
- **unmerged but pushed + clean + idle** (v0.6.0) → also removable — every commit is on `origin/<branch>` and the local branch ref is kept, so `git worktree add <path> <branch>` brings it back. Abandoned agent lanes no longer pile up forever
- **stale records** → `git worktree prune`
- **unpushed / detached / dirty / locked / recently active / contains `.env*`** → *reported only, never touched*

Every removable worktree must also pass the **one-of-a-kind guard**: gitignored files are inspected and anything that is not regenerable (node_modules, `.next`/`.open-next`/`dist`/`build`, `.godot`, `*.tsbuildinfo`, `next-env.d.ts`, `.refresh.lock`, caches, `.DS_Store`…) — a client's original ZIP, a local DB, generated audio — demotes the worktree to review. IPA/PCK files, signed archives/dSYMs, source snapshots, device-save backups, local databases and Godot export credentials stay protected even inside these generated directories. Build-copy cleanup requires the separate verified build-care policy; a `build/` parent alone never permits removal of these inputs. Inspection failure also stays in review. Eligibility is checked again immediately before removal.

Each removal attempt is logged (epoch, repo, path, branch, SHA) to `~/Library/Application Support/devpurge/logs/removed-worktrees-*.tsv` before it happens. `worktree-removal-results-*.tsv` adds the result (`removed`, `trashed`, or `failed`); weekly totals count confirmed successes only. Restore with `git -C <repo> worktree add <path> <branch>`, or `git -C <repo> worktree add -b <branch> <path> <sha>` if that branch was manually removed later. Automatic branch cleanup preserves refs named in the worktree restoration logs.

Unattended runs (`-y`, e.g. cron) skip worktree removal entirely unless you opt in with `worktree_auto=1`. Idle threshold configurable via `worktree_age_days=N` in `~/.devpurgerc`.

The CLI checks open files and symlinks from the same repository’s registered checkouts, including links to files inside nested build projects. The link scan skips Git internals and dependency or import caches. An incomplete check holds the worktree. Use `exclude=` for dependencies outside this scope.

Idle age means the HEAD commit timestamp, not the last time an editor opened the checkout. Lock ongoing work with `git worktree lock <path>` or exclude its path. Push status uses locally cached `origin/<branch>` refs; the scan does not fetch.

### Review (v0.4.0 new — reported, NEVER deleted)

Large user data that a cleanup tool has no business deleting, but that you should know about: Downloads, Movies, screen recordings on the Desktop, AI session histories (`~/.codex/sessions`, `~/.claude/projects`), browser-automation profiles, Time Machine local snapshots. devpurge shows them with sizes and lets *you* decide.

Three detectors live here (v0.5.0, reworked in v0.6.0):

- **Identical copies**: byte-identical files ≥10MB (SHA-256, any name) across your user dirs — a cheap first+last-MB fingerprint means same-size files are only fully hashed when they really look alike. Skips the same repo file seen through multiple git worktrees
- **Older versions**: explicit version siblings in one folder — `foo.mp4` / `foo-v2.mp4` / `foo_final.mp4` / `foo (1).zip` / `foo 2.png` / `資料のコピー.pdf` — everything but the newest by modification time is listed. Identical copies at the same relative path in linked worktrees count once; different contents or separate repositories remain separate. Bare `_1`/`_2` suffixes are deliberately ignored (camera splits and numbered series are not versions)
- **Stale files**: files ≥100MB not *opened* in 90+ days (`stale_days=N`), via Spotlight's `kMDItemLastUsedDate` — a real "did I ever look at this again" signal, not just mtime

The optional weekly script (`scripts/triage-weekly.sh`) reports the scan, recent confirmed worktree removals and quarantine deadlines. When Claude authentication, quota or output fails, it falls back to a factual summary and labels AI analysis as unavailable. Neither path deletes or quarantines files. Test without posting with `DEVPURGE_TRIAGE_DRY=1 bash scripts/triage-weekly.sh`; the resulting draft is saved to `/tmp/devpurge-triage/report.md`. Runtime logs live in `~/Library/Application Support/devpurge/logs/`.

The same weekly run saves a private `project-storage-review.json` in that log directory. It lists render workspaces, talkhead composites, generated trailer media, `state-before-*` rollback folders, and the existing game build review rows. It records whether a known render lock is in use and reports unreadable sizes as unknown. The report stays local and contains no cleanup actions. Run `python3 lib/project_storage_review.py` for a fresh local report.

### AI-Era

Claude Desktop VM bundles, Claude Code CLI/plugin/debug caches, Codex CLI runtime cache, Gemini CLI temp sessions, Cursor, Codeium, Kiro, uv, Playwright, Puppeteer, Bun.

### Standard Dev Tools

Gradle cleanup measures each version’s `transforms` separately. It requires a matching local Gradle distribution, cached dependencies, recognized metadata and an idle environment. The dependency store stays available. Active Chrome and npx caches, ShipIt and updater folders stay in review.

npm (+npx), pnpm store, Yarn, Homebrew, Chrome (browser cache + Service Workers + IndexedDB + component cache), VS Code (extensions + bytecode cache), pip, Poetry, Cargo, Gradle, Maven, Xcode (DerivedData, archives, simulator caches), Go, Deno, Composer, TypeScript ATA, Electron, electron-builder, SwiftPM, JetBrains, Android build cache, Adobe media cache, system logs, and more.

Plus three auto-detectors that catch what static lists miss:

- **Misc caches**: anything ≥10MB in `~/Library/Caches` not already targeted
- **Electron app caches**: `Cache` / `Code Cache` / `GPUCache` / `DawnCache` inside any app's Application Support (catches new AI IDEs the day you install them)
- **Container caches**: sandboxed app caches in `~/Library/Containers/*/Data/Library/Caches`

### Project

node_modules and `.next` in your project folders (scans 5 levels deep — monorepo `apps/*`, `workers/*` included). Recoverable with `npm install` / `npm run build`.

### Caution (use `--all`)

Notion, Discord, Slack, Adobe Fonts/CoreSync, Filmora, Steam, Zoom, Chatwork, Telegram — plus things that are *safe* but expensive to re-download: Whisper / Hugging Face / Ollama / LM Studio models, Chrome on-device AI models, Cypress binaries, Gradle wrapper dists, Xcode device symbols.

### System (`sudo devpurge`)

System diagnostics logs, software update cache, installer caches and legacy
support locations. Inspect the dry run before selecting targets: size alone
does not prove they are disposable. Sleep recovery images, active swap files,
Premiere/Media Encoder models and codecs, and installed CEP extensions are
report-only. devpurge never changes hibernation settings or purges live memory.

## vs CleanMyMac / DevCleaner / npkill / kondo

| Feature | devpurge | CleanMyMac | DevCleaner | npkill/kondo |
|---------|----------|------------|------------|--------------|
| Stale git worktree detection | **Yes** | No | No | No |
| AI-era caches (Claude/Codex/Cursor/uv/…) | Yes | Partial | Yes | No |
| Auto-detect new Electron/AI apps | **Yes** | No | No | No |
| node_modules / .next auto-scan (monorepo) | Yes | No | No | Yes |
| Review tier (reports, refuses to delete user data) | **Yes** | No | No | No |
| Recoverable deletion | `--trash` | Trash | — | No |
| JSON output / cron-safe CLI | **Yes** | No | No | Partial |
| Free & open source, zero deps, zero telemetry | **Yes** | No ($40/yr) | Free (GUI) | Yes |

**What devpurge deliberately does NOT do**: mail attachments, language files, duplicate finders, "smart" scans of your documents. Dev caches only. Personal data is never touched — the Review tier exists precisely so the tool can inform without acting.

## AI-Native Usage

devpurge is designed to be **driven by an AI agent**, not just a human at a terminal. The division of labor:

- **devpurge (deterministic layer)** decides what is *provably* safe: whitelisted caches, git-verified merged worktrees, `git branch -d`-safe branches. It also *refuses* what no tool should decide: protected patterns, review-tier data.
- **Your AI agent (judgment layer)** reads `devpurge --json`, investigates the `review`-tier gray zone with real evidence — `git ls-remote` (is the branch backed up on origin?), `git ls-files --others -i --exclude-standard` (are the gitignored leftovers regenerable or one-of-a-kind?), your dev logs / notes / session history (was this work superseded?), Spotlight's `kMDItemLastUsedDate` (did a human ever open it again?) — and disposes via `devpurge quarantine <path> "<reason>"`.
- **Quarantine (safety layer)** makes AI misjudgment cheap: everything is restorable for 30 days, and protected patterns are refused even here.

```bash
devpurge --json | your-agent   # candidates in, judgments out
devpurge quarantine ~/old-thing "superseded by v2 per dev log 2026-07-01"
devpurge quarantine --restore Q003   # the undo that makes bold AI judgment safe
```

The contract in one line: **the AI may be bold because the tool makes boldness reversible.**

## Config File

Create `~/.devpurgerc`:

```
# Keep active project dependencies (path + everything under it)
exclude=~/Desktop/development/my-app/node_modules

# Days a merged worktree must be idle before it's removable (default 7)
worktree_age_days=14

# Allow worktree removal in unattended (-y) runs (default: skip)
worktree_auto=1
```

CLI `--exclude` flags are merged with config file entries.

## Safety

- Static targets are limited to a hardcoded whitelist
- Dynamic scans (node_modules, misc/Electron/Container caches) are restricted to `$HOME` and whitelisted path patterns
- Worktrees are removed via `git worktree remove` — git itself refuses dirty/locked trees; devpurge never passes `--force`
- Review tier is structurally excluded from deletion (not just by default — the cleanup code refuses it)
- Final guard before every `rm -rf`: blocks empty paths, `/`, `$HOME` itself, traversal, and symlinks
- `--trash` moves to `~/.Trash` for full recoverability
- Permission errors are skipped, not forced
- Interactive confirmation by default (use `--yes` to skip)
- Dry run mode (`--dry-run`) for safe scanning

## Share Your Results

After cleanup, use `--share` to generate a ready-to-post summary:

```
I just purged 43.8GB of hidden dev caches with devpurge

Stale git worktrees: 22.4GB
Codex runtime: 3.3GB
uv Python: 1.6GB
+ 30 more

Your Mac is hoarding AI-era bloat. Check yours:
https://github.com/sogadaiki/devpurge
#devpurge
```

## Requirements

- macOS (any version with Bash 3.2+)
- Python 3.9+ for storage checks and the Python subcommands. Git and lsof are required for worktree eligibility.

## License

MIT
