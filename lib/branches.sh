#!/usr/bin/env bash
# devpurge - Merged branch cleanup
#
# Deletes local branches that are fully merged into the default branch, via
# `git branch -d` only (git refuses anything unmerged). Every deleted branch
# is logged with its SHA so it can be restored with `git branch <name> <sha>`.

DEVPURGE_LOG_DIR="${DEVPURGE_LOG_DIR:-${HOME}/Library/Application Support/devpurge/logs}"

# List branches of a repo that are merged into the default branch and safe to
# delete (not the default itself, not protected names, not checked out anywhere).
# Output: one branch name per line.
_dp_merged_branches() {
  local repo="$1" default_branch="$2"

  # Branches checked out in the main repo or any worktree
  local checked_out
  checked_out=$(git -C "$repo" worktree list --porcelain 2>/dev/null | awk '/^branch /{sub("refs/heads/",""); print $2}')

  # Worktree cleanup promises to keep its branch for restoration. A later
  # branch-cleanup pass (including one in this same run) must respect that.
  local retained log_file
  retained=$(
    for log_file in "${DEVPURGE_LOG_DIR}"/removed-worktrees-*.tsv; do
      [[ -f "$log_file" ]] || continue
      awk -F '\t' -v repo="$repo" '$2 == repo {print $4}' "$log_file"
    done
  )

  local branch
  while IFS= read -r branch; do
    [[ -z "$branch" ]] && continue
    case "$branch" in
      main|master|develop|"$default_branch") continue ;;
    esac
    local is_out=0
    local co
    while IFS= read -r co; do
      [[ "$branch" == "$co" ]] && { is_out=1; break; }
    done <<< "${checked_out}"$'\n'"${retained}"
    [[ "$is_out" -eq 1 ]] && continue
    printf '%s\n' "$branch"
  done < <(git -C "$repo" for-each-ref refs/heads --format='%(refname:short)' --merged "$default_branch" 2>/dev/null)
}

# List local branches that are not --merged into default_branch, not checked out,
# not protected/retained, and whose upstream tracking ref is [gone] (typical after
# GitHub Squash & Merge + remote branch deletion). Report-only; never auto-deleted.
_dp_gone_unmerged_branches() {
  local repo="$1" default_branch="$2"

  local checked_out
  checked_out=$(git -C "$repo" worktree list --porcelain 2>/dev/null | awk '/^branch /{sub("refs/heads/",""); print $2}')

  local merged_list
  merged_list=$(git -C "$repo" for-each-ref refs/heads --format='%(refname:short)' --merged "$default_branch" 2>/dev/null)

  local retained log_file
  retained=$(
    for log_file in "${DEVPURGE_LOG_DIR}"/removed-worktrees-*.tsv; do
      [[ -f "$log_file" ]] || continue
      awk -F '\t' -v repo="$repo" '$2 == repo {print $4}' "$log_file"
    done
  )

  local line branch track
  while IFS=$'\t' read -r branch track; do
    [[ -z "$branch" ]] && continue
    [[ "$track" == *"[gone]"* ]] || continue
    case "$branch" in
      main|master|develop|"$default_branch") continue ;;
    esac
    local skip=0 item
    while IFS= read -r item; do
      [[ -n "$item" && "$branch" == "$item" ]] && { skip=1; break; }
    done <<< "${checked_out}"$'\n'"${merged_list}"$'\n'"${retained}"
    [[ "$skip" -eq 1 ]] && continue
    printf '%s\n' "$branch"
  done < <(git -C "$repo" for-each-ref refs/heads --format=$'%(refname:short)\t%(upstream:track)' 2>/dev/null)
}

# Scan one repo for deletable merged branches; append a summary entry.
# Args: $1 = repo path
_dp_scan_repo_branches() {
  local repo="$1"
  local default_branch
  default_branch=$(_dp_default_branch "$repo") || return 0

  local count
  count=$(_dp_merged_branches "$repo" "$default_branch" | grep -c . || true)
  if [[ -n "$count" && "$count" -gt 0 ]]; then
    BR_COUNT=$((BR_COUNT + 1))
    local id
    id=$(printf "G%02d" "$BR_COUNT")
    SCAN_RESULTS+=("${id}|${repo}|branch|merged branches: ${count} ($(basename "$repo")) - restorable via log|-|0|branches:${default_branch}")
  fi

  local gone_count
  gone_count=$(_dp_gone_unmerged_branches "$repo" "$default_branch" | grep -c . || true)
  if [[ -n "$gone_count" && "$gone_count" -gt 0 ]]; then
    RV_COUNT=$((RV_COUNT + 1))
    local rid
    rid=$(printf "R%02d" "$RV_COUNT")
    SCAN_RESULTS+=("${rid}|${repo}|review|stale branches ([gone] upstream, likely squash-merged): ${gone_count} ($(basename "$repo"))|-|0|")
  fi
  return 0
}

# Cleanup handler: delete all merged branches of a repo, logging SHAs first.
# Args: $1 = repo path, $2 = default branch
# Sets DELETED_BRANCH_COUNT.
devpurge_delete_merged_branches() {
  local repo="$1" default_branch="$2"
  DELETED_BRANCH_COUNT=0

  mkdir -p "$DEVPURGE_LOG_DIR" || return 1
  local log_file="${DEVPURGE_LOG_DIR}/deleted-branches-$(date +%Y%m%d).tsv"

  local branch
  while IFS= read -r branch; do
    [[ -z "$branch" ]] && continue
    local sha
    sha=$(git -C "$repo" rev-parse "refs/heads/${branch}" 2>/dev/null)
    [[ -z "$sha" ]] && continue

    # Log BEFORE deleting so a mid-run failure never loses the restore info
    printf '%s\t%s\t%s\t%s\n' "$(date +%s)" "$repo" "$branch" "$sha" >> "$log_file"

    if git -C "$repo" branch -d "$branch" >/dev/null 2>&1; then
      DELETED_BRANCH_COUNT=$((DELETED_BRANCH_COUNT + 1))
    fi
  done < <(_dp_merged_branches "$repo" "$default_branch")

  return 0
}
