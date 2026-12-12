#!/usr/bin/env bash
# devpurge - Cleanup / deletion logic

CLEANUP_FREED_BYTES=0
CLEANUP_DELETED=0
CLEANUP_SKIPPED=0
CLEANUP_ERRORS=0
CLEANUP_LOG=()
CLEANUP_TRASH_DIR=""

# Dispose of a path: rm -rf by default, or move into ~/.Trash with --trash
# (recoverable until the Trash is emptied). Args: $1=path $2=id
_dp_dispose() {
  local path="$1" id="$2"
  if [[ "${OPT_TRASH:-0}" -eq 1 ]]; then
    if [[ -z "$CLEANUP_TRASH_DIR" ]]; then
      CLEANUP_TRASH_DIR="${HOME}/.Trash/devpurge-$(date +%Y%m%d-%H%M%S)"
    fi
    mkdir -p "$CLEANUP_TRASH_DIR" 2>/dev/null || return 1
    local dest="${CLEANUP_TRASH_DIR}/${id}-$(basename "$path")"
    if ! mv "$path" "$dest" 2>/dev/null; then
      # A cross-device mv can fail mid-copy; drop the partial destination so
      # the Trash never holds a half-copy masquerading as a backup
      rm -rf "$dest" 2>/dev/null
      return 1
    fi
  else
    if ! rm -rf "$path" 2>/dev/null; then
      # Some caches (e.g. dotslash) mark extracted directories read-only (0555).
      # Grant owner write only on non-symlink entries within the validated path.
      find "$path" ! -type l -exec chmod u+w {} + 2>/dev/null || true
      rm -rf "$path" 2>/dev/null
    fi
  fi
}

# Resolve a path's parent to its physical location (symlinks expanded).
# Prevents a symlinked intermediate directory (e.g. ~/.cache -> /Volumes/x)
# from smuggling a deletion outside the whitelist.
devpurge_resolve_physical() {
  local target="$1" parent base
  parent=$(dirname "$target")
  base=$(basename "$target")
  parent=$(cd -P "$parent" 2>/dev/null && pwd -P) || return 1
  printf '%s/%s' "${parent%/}" "$base"
}

# Last-resort guard before any destructive operation.
# Blocks empty/relative paths, /, $HOME itself, and traversal sequences.
devpurge_rm_guard() {
  local target="$1"
  [[ -z "$target" ]] && return 1
  [[ "$target" != /* ]] && return 1
  case "$target" in
    "/"|"/."|"$HOME"|"$HOME/") return 1 ;;
    *"/.."*|*"../"*|*"/../"*) return 1 ;;
  esac
  # Refuse to act on paths that are themselves symlinks (rm -rf would follow
  # the entry name; deleting through a link can escape the whitelist)
  if [[ -L "$target" ]]; then
    return 1
  fi
  return 0
}

# Record what a worktree pointed at BEFORE it disappears, so it can be
# recreated with `git -C <repo> worktree add <path> <branch>` (or <sha> when
# detached). Log lives outside ~/Library/Logs, which devpurge itself purges.
# Args: $1=worktree path $2=main repo path
_dp_log_worktree_removal() {
  local wt="$1" repo="$2" branch sha
  branch=$(git -C "$wt" rev-parse --abbrev-ref HEAD 2>/dev/null) || return 1
  sha=$(git -C "$wt" rev-parse HEAD 2>/dev/null) || return 1
  mkdir -p "$DEVPURGE_LOG_DIR" || return 1
  DEVPURGE_REMOVAL_RECORD=$(printf '%s\t%s\t%s\t%s\t%s' "$(date +%s)" "$repo" "$wt" "$branch" "$sha")
  printf '%s\n' "$DEVPURGE_REMOVAL_RECORD" >> "${DEVPURGE_LOG_DIR}/removed-worktrees-$(date +%Y%m%d).tsv"
}

# Only completed operations belong in weekly deletion totals. The pre-removal
# record above remains available even if git refuses or the process stops.
_dp_log_worktree_result() {
  printf '%s\t%s\n' "$DEVPURGE_REMOVAL_RECORD" "$1" \
    >> "${DEVPURGE_LOG_DIR}/worktree-removal-results-$(date +%Y%m%d).tsv"
}

# A scan is a snapshot. Recheck ignored data, branch backup and age immediately
# before removal as git's own dirty check cannot protect newly ignored files.
_dp_worktree_removal_ready() (
  local wt="$1" repo="$2" default_branch lock_path
  default_branch=$(_dp_default_branch "$repo") || exit 1
  lock_path=$(git -C "$wt" rev-parse --git-path locked 2>/dev/null) || exit 1
  [[ -e "$lock_path" ]] && exit 1
  SCAN_RESULTS=(); WT_COUNT=0; RV_COUNT=0; DEVPURGE_WT_ROOTS=()
  SCAN_TOTAL_BYTES=0; SCAN_REVIEW_BYTES=0
  _dp_classify_worktree "$repo" "$default_branch" "$wt" 0 0 \
    "$(date +%s)" "$((DEVPURGE_WORKTREE_AGE_DAYS * 86400))" >/dev/null || exit 1
  [[ ${#DEVPURGE_WT_ROOTS[@]} -eq 1 ]]
)

# Remove a git worktree via git itself (never rm -rf).
# Args: $1=worktree path $2=main repo path
_dp_remove_worktree() {
  local wt="$1" repo="$2"
  [[ -d "$repo/.git" || -f "$repo/.git" ]] || return 1
  _dp_log_worktree_removal "$wt" "$repo" || return 1
  # git refuses dirty/locked worktrees without --force; we never pass --force
  if git -C "$repo" worktree remove "$wt" 2>/dev/null; then
    _dp_log_worktree_result removed
  else
    _dp_log_worktree_result failed
    return 1
  fi
}

# Delete selected cache directories
# Args: $1 = "all" to delete everything in SCAN_RESULTS,
#        or comma-separated IDs like "A01,A04,D02"
devpurge_cleanup() {
  local selection="$1"
  local free_now home_device item_device
  CLEANUP_FREE_BEFORE=$(_dp_free_bytes) || CLEANUP_FREE_BEFORE=""
  if [[ "${OPT_FREE_BYTES:-0}" -gt 0 ]]; then
    home_device=$(stat -f %d "$HOME" 2>/dev/null) || home_device=""
  fi
  CLEANUP_FREED_BYTES=0
  CLEANUP_DELETED=0
  CLEANUP_SKIPPED=0
  CLEANUP_ERRORS=0
  CLEANUP_LOG=()

  printf "\n"
  dp_info "Cleaning up..."
  printf "\n"

  local entry
  for entry in "${SCAN_RESULTS[@]+"${SCAN_RESULTS[@]}"}"; do
    [[ -z "$entry" ]] && continue
    local id path tier desc size_human size_bytes meta
    IFS='|' read -r id path tier desc size_human size_bytes meta <<< "$entry"

    # Review tier is report-only: never deleted, regardless of selection
    if [[ "$tier" == "review" ]]; then
      CLEANUP_LOG+=("${id}|SKIP|0|${desc}|Review tier (never auto-deleted)")
      continue
    fi

    # Check if this ID is selected
    if [[ "$selection" != "all" ]]; then
      if [[ ",$selection," != *",$id,"* ]]; then
        CLEANUP_LOG+=("${id}|SKIP|0|${desc}|Not selected")
        CLEANUP_SKIPPED=$((CLEANUP_SKIPPED + 1))
        continue
      fi
    fi

    if [[ "${OPT_FREE_BYTES:-0}" -gt 0 ]]; then
      if [[ -z "$CLEANUP_FREE_BEFORE" ]] || ! free_now=$(_dp_free_bytes); then
        dp_error "  Disk free unavailable. Stopping cleanup."
        CLEANUP_ERRORS=$((CLEANUP_ERRORS + 1))
        break
      fi
      [[ "$free_now" -lt "$OPT_FREE_BYTES" ]] || break
      case "$tier:$meta:$path" in
        dev::"$HOME"/.gradle/caches/*/transforms) ;;
        worktree:remove:*) [[ "${DEVPURGE_WORKTREE_AUTO:-0}" == 1 ]] || continue ;;
        *) continue ;;
      esac
      item_device=$(stat -f %d "$path" 2>/dev/null) || item_device=""
      if [[ -z "$home_device" || "$home_device" != "$item_device" ]]; then
        CLEANUP_SKIPPED=$((CLEANUP_SKIPPED + 1))
        continue
      fi
    fi

    # ── Protected patterns: legal material etc. is never deleted ─────────────
    if devpurge_is_protected "$path"; then
      dp_error "  BLOCKED: $path matches a protected pattern"
      CLEANUP_LOG+=("${id}|BLOCKED|0|${desc}|Protected pattern")
      CLEANUP_ERRORS=$((CLEANUP_ERRORS + 1))
      continue
    fi

    if [[ "$tier" != "archive" ]] && devpurge_is_archive_path "$path"; then
      CLEANUP_SKIPPED=$((CLEANUP_SKIPPED + 1))
      CLEANUP_LOG+=("${id}|SKIP|0|${desc}|Archive is governed by its own retention policy")
      continue
    fi

    # Archive is a separately opted-in policy; never whitelist/rm its root.
    if [[ "$tier" == "archive" ]]; then
      local archive_output archive_deleted archive_bytes archive_kept archive_errors
      local archive_args=(--expected "${meta#archive:}" --summary)
      if [[ "$path" != "${DEVPURGE_ARCHIVE_ROOT:-}" || "$meta" != archive:* ]]; then
        CLEANUP_ERRORS=$((CLEANUP_ERRORS + 1)); continue
      fi
      [[ "${OPT_TRASH:-0}" -eq 0 ]] || archive_args+=(--trash)
      if archive_output=$(devpurge_archive_expire "${archive_args[@]}"); then
        IFS='|' read -r archive_deleted archive_bytes archive_kept archive_errors <<< "$archive_output"
        CLEANUP_DELETED=$((CLEANUP_DELETED + archive_deleted))
        CLEANUP_FREED_BYTES=$((CLEANUP_FREED_BYTES + archive_bytes))
        CLEANUP_LOG+=("${id}|OK|${archive_bytes}|${desc}|${archive_deleted} files expired; journal retained")
        dp_success "  Archive: ${archive_deleted} files processed"
      else
        CLEANUP_ERRORS=$((CLEANUP_ERRORS + 1))
        CLEANUP_LOG+=("${id}|FAIL|0|${desc}|Archive retained or partial; inspect archive journal")
      fi
      continue
    fi

    # ── Branch entries: delete merged branches via git, log SHAs first ───────
    if [[ "$tier" == "branch" ]]; then
      local br_default="${meta#branches:}"
      printf "  Deleting merged branches (%s)..." "$(basename "$path")"
      if devpurge_delete_merged_branches "$path" "$br_default"; then
        printf " ${CLR_GREEN}%d deleted${CLR_RESET}\n" "$DELETED_BRANCH_COUNT"
        CLEANUP_LOG+=("${id}|OK|0|${desc}|${DELETED_BRANCH_COUNT} branches deleted (SHAs logged)")
        CLEANUP_DELETED=$((CLEANUP_DELETED + 1))
      else
        printf " ${CLR_RED}failed${CLR_RESET}\n"
        CLEANUP_LOG+=("${id}|FAIL|0|${desc}|Branch cleanup failed")
        CLEANUP_ERRORS=$((CLEANUP_ERRORS + 1))
      fi
      continue
    fi

    # ── Worktree entries: handled by git, not rm ─────────────────────────────
    if [[ "$tier" == "worktree" ]]; then
      local action="${meta%%:*}"
      local repo="${meta#*:}"

      # Unattended runs (-y, e.g. cron) never remove worktrees unless opted in
      # via worktree_auto=1 in ~/.devpurgerc (or DEVPURGE_WORKTREE_AUTO=1).
      # Pruning stale records is metadata-only and always allowed.
      if [[ "$action" != "prune" && "${OPT_YES:-0}" -eq 1 && "${DEVPURGE_WORKTREE_AUTO:-0}" != "1" ]]; then
        dp_dim "  Skipping worktree (unattended run, set worktree_auto=1 to enable): $desc"
        CLEANUP_LOG+=("${id}|SKIP|0|${desc}|Worktree skipped in unattended mode")
        CLEANUP_SKIPPED=$((CLEANUP_SKIPPED + 1))
        continue
      fi

      case "$path" in
        "$HOME"/*) ;;
        *)
          dp_error "  BLOCKED: worktree $path is not under \$HOME"
          CLEANUP_LOG+=("${id}|BLOCKED|0|${desc}|Not under HOME")
          CLEANUP_ERRORS=$((CLEANUP_ERRORS + 1))
          continue
          ;;
      esac

      if [[ "$action" == "prune" ]]; then
        printf "  Pruning stale worktree records (%s)..." "$(basename "$repo")"
        if git -C "$repo" worktree prune 2>/dev/null; then
          printf " ${CLR_GREEN}done${CLR_RESET}\n"
          CLEANUP_LOG+=("${id}|OK|0|${desc}|Pruned")
          CLEANUP_DELETED=$((CLEANUP_DELETED + 1))
        else
          printf " ${CLR_RED}failed${CLR_RESET}\n"
          CLEANUP_LOG+=("${id}|FAIL|0|${desc}|git worktree prune failed")
          CLEANUP_ERRORS=$((CLEANUP_ERRORS + 1))
        fi
        continue
      fi

      if ! _dp_worktree_removal_ready "$path" "$repo"; then
        CLEANUP_LOG+=("${id}|SKIP|0|${desc}|Worktree no longer eligible")
        CLEANUP_SKIPPED=$((CLEANUP_SKIPPED + 1))
        continue
      fi
      printf "  Removing %-6s %s..." "$size_human" "$desc"
      if [[ "${OPT_TRASH:-0}" -eq 1 ]]; then
        # Trash mode bypasses git's delete-time recheck; re-verify cleanliness
        # ourselves right before moving (state may have changed since scan)
        if ! git -C "$path" status --porcelain >/dev/null 2>&1 || \
           [[ -n "$(git -C "$path" status --porcelain 2>/dev/null | head -1)" ]]; then
          printf " ${CLR_RED}skipped (no longer clean)${CLR_RESET}\n"
          CLEANUP_LOG+=("${id}|SKIP|0|${desc}|Worktree changed since scan")
          CLEANUP_SKIPPED=$((CLEANUP_SKIPPED + 1))
          continue
        fi
        # Move the worktree away, then prune the stale record
        if _dp_log_worktree_removal "$path" "$repo" && _dp_dispose "$path" "$id" \
           && git -C "$repo" worktree prune 2>/dev/null; then
          _dp_log_worktree_result trashed
          printf " ${CLR_GREEN}moved to Trash${CLR_RESET}\n"
          CLEANUP_LOG+=("${id}|OK|${size_bytes}|${desc}|Worktree moved to Trash")
          CLEANUP_FREED_BYTES=$((CLEANUP_FREED_BYTES + ${size_bytes%.*}))
          CLEANUP_DELETED=$((CLEANUP_DELETED + 1))
        else
          printf " ${CLR_RED}failed${CLR_RESET}\n"
          CLEANUP_LOG+=("${id}|FAIL|0|${desc}|Trash move failed")
          CLEANUP_ERRORS=$((CLEANUP_ERRORS + 1))
        fi
        continue
      fi
      if _dp_remove_worktree "$path" "$repo"; then
        printf " ${CLR_GREEN}done${CLR_RESET}\n"
        CLEANUP_LOG+=("${id}|OK|${size_bytes}|${desc}|Worktree removed")
        CLEANUP_FREED_BYTES=$((CLEANUP_FREED_BYTES + ${size_bytes%.*}))
        CLEANUP_DELETED=$((CLEANUP_DELETED + 1))
      else
        printf " ${CLR_RED}failed${CLR_RESET}\n"
        CLEANUP_LOG+=("${id}|FAIL|0|${desc}|git worktree remove refused (dirty/locked?)")
        CLEANUP_ERRORS=$((CLEANUP_ERRORS + 1))
      fi
      continue
    fi

    # ── Regular entries: whitelist + guards, then rm -rf ─────────────────────
    if ! devpurge_path_allowed "$path"; then
      dp_error "  BLOCKED: $path is not on the whitelist"
      CLEANUP_LOG+=("${id}|BLOCKED|0|${desc}|Path not whitelisted")
      CLEANUP_ERRORS=$((CLEANUP_ERRORS + 1))
      continue
    fi

    # Safety: verify path is absolute and under $HOME (system tier exempt)
    if [[ "$tier" != "system" ]]; then
      case "$path" in
        "$HOME"/*)
          ;;
        *)
          dp_error "  BLOCKED: $path is not under \$HOME"
          CLEANUP_LOG+=("${id}|BLOCKED|0|${desc}|Not under HOME")
          CLEANUP_ERRORS=$((CLEANUP_ERRORS + 1))
          continue
          ;;
      esac
    fi

    if ! devpurge_rm_guard "$path"; then
      dp_error "  BLOCKED: $path failed the safety guard"
      CLEANUP_LOG+=("${id}|BLOCKED|0|${desc}|Failed rm guard")
      CLEANUP_ERRORS=$((CLEANUP_ERRORS + 1))
      continue
    fi

    # Re-verify the physical path (symlinked parent dirs must not escape)
    local phys_path
    if ! phys_path=$(devpurge_resolve_physical "$path"); then
      dp_error "  BLOCKED: $path could not be resolved"
      CLEANUP_LOG+=("${id}|BLOCKED|0|${desc}|Unresolvable path")
      CLEANUP_ERRORS=$((CLEANUP_ERRORS + 1))
      continue
    fi
    if [[ "$phys_path" != "$path" ]]; then
      local phys_ok=1
      devpurge_path_allowed "$phys_path" || phys_ok=0
      if [[ "$tier" != "system" ]]; then
        case "$phys_path" in
          "$HOME"/*) ;;
          *) phys_ok=0 ;;
        esac
      fi
      if [[ "$phys_ok" -eq 0 ]]; then
        dp_error "  BLOCKED: $path resolves outside the whitelist ($phys_path)"
        CLEANUP_LOG+=("${id}|BLOCKED|0|${desc}|Symlinked parent escapes whitelist")
        CLEANUP_ERRORS=$((CLEANUP_ERRORS + 1))
        continue
      fi
    fi

    if _dp_contains_exclusion "$path" || ! _dp_cache_idle "$phys_path"; then
      CLEANUP_LOG+=("${id}|SKIP|0|${desc}|Cache in use, updating or activity unknown")
      CLEANUP_SKIPPED=$((CLEANUP_SKIPPED + 1))
      continue
    fi
    if [[ "$path" == "$HOME/.gradle/caches/"* || "$phys_path" == "$HOME/.gradle/caches/"* ]]; then
      if [[ "$path" != "$phys_path" ]] || ! _dp_gradle_ready "$path"; then
        CLEANUP_LOG+=("${id}|SKIP|0|${desc}|Gradle active or rebuild not verified")
        CLEANUP_SKIPPED=$((CLEANUP_SKIPPED + 1))
        continue
      fi
    fi

    # Guard shared dependency dirs: skip if another worktree/main repo symlinks here
    if [[ "$tier" == "project" && "$(basename "$path")" == "node_modules" ]] \
       && declare -F _dp_find_symlink_referent >/dev/null; then
      local nm_repo nm_ref
      if nm_repo=$(_dp_git_main_repo "$(dirname "$path")"); then
        nm_ref=$(_dp_find_symlink_referent "$nm_repo" "$path")
        if [[ -n "$nm_ref" ]]; then
          dp_warn "  SKIPPED: $path is referenced by symlink ($nm_ref)"
          CLEANUP_LOG+=("${id}|SKIP|0|${desc}|Referenced by symlink (${nm_ref})")
          CLEANUP_SKIPPED=$((CLEANUP_SKIPPED + 1))
          continue
        fi
      fi
    fi

    # Delete (or move to Trash with --trash; system tier always deletes)
    printf "  Deleting %-6s %s..." "$size_human" "$desc"

    local dispose_ok=0
    if [[ "$tier" == "system" ]]; then
      rm -rf "$path" 2>/dev/null && dispose_ok=1
    else
      _dp_dispose "$path" "$id" && dispose_ok=1
    fi

    if [[ "$dispose_ok" -eq 1 ]]; then
      printf " ${CLR_GREEN}done${CLR_RESET}\n"
      CLEANUP_LOG+=("${id}|OK|${size_bytes}|${desc}|Deleted")
      CLEANUP_FREED_BYTES=$((CLEANUP_FREED_BYTES + ${size_bytes%.*}))
      CLEANUP_DELETED=$((CLEANUP_DELETED + 1))
    else
      printf " ${CLR_RED}failed${CLR_RESET}\n"
      CLEANUP_LOG+=("${id}|FAIL|0|${desc}|Permission denied or locked")
      CLEANUP_ERRORS=$((CLEANUP_ERRORS + 1))
    fi
  done
}

# Print cleanup summary
devpurge_cleanup_summary() {
  local delta sign=""
  CLEANUP_FREE_AFTER=$(_dp_free_bytes) || CLEANUP_FREE_AFTER=""
  printf "\n"
  dp_dim "  ─────────────────────────────────────────────────────────────────"
  dp_bold "  Cleanup complete"
  printf "\n"
  if [[ "${OPT_TRASH:-0}" -eq 1 ]]; then
    dp_success "  Moved to Trash: $(bytes_to_human $CLEANUP_FREED_BYTES)"
    dp_dim "  (space is freed when you empty the Trash: ${CLEANUP_TRASH_DIR:-~/.Trash})"
  else
    dp_success "  Removed (scan size) $(_dp_gb "$CLEANUP_FREED_BYTES")"
  fi
  _dp_print_headroom "$CLEANUP_FREE_AFTER"
  if [[ -n "${CLEANUP_FREE_BEFORE:-}" && -n "$CLEANUP_FREE_AFTER" ]]; then
    delta=$((CLEANUP_FREE_AFTER - CLEANUP_FREE_BEFORE))
    [[ "$delta" -le 0 ]] || sign="+"
    dp_dim "  Disk free change ${sign}$(_dp_gb "$delta") (all activity on this volume)"
  fi
  printf "  Deleted: %d items\n" "$CLEANUP_DELETED"

  if [[ $CLEANUP_SKIPPED -gt 0 ]]; then
    printf "  Skipped: %d items\n" "$CLEANUP_SKIPPED"
  fi

  if [[ $CLEANUP_ERRORS -gt 0 ]]; then
    dp_warn "  Errors:  $CLEANUP_ERRORS items (permission denied or blocked)"
  fi

  printf "\n"
}
