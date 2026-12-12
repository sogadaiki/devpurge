#!/usr/bin/env bash
# devpurge - Scan logic

# Results array: "ID|PATH|TIER|DESC|SIZE_HUMAN|SIZE_BYTES|META"
# META: worktree handling instructions ("remove:<repo>" / "prune:<repo>"), else empty
SCAN_RESULTS=()
SCAN_TOTAL_BYTES=0
SCAN_REVIEW_BYTES=0
WT_COUNT=0
RV_COUNT=0
BR_COUNT=0
# Roots of worktrees marked deletable (project scan skips inside these)
DEVPURGE_WT_ROOTS=()

# Measure a path in KB (accurate, no human-format rounding).
# du exits non-zero on partially unreadable trees but still prints a total;
# never propagate that failure (callers run under set -e). head -1 guards
# against newline-containing paths splitting du's output into extra lines.
_dp_size_kb() {
  du -sk "$1" 2>/dev/null | head -1 | cut -f1 || true
}

# Append a scan result and update totals.
# Args: $1=id $2=path $3=tier $4=desc $5=size_kb
_dp_add_result() {
  local id="$1" path="$2" tier="$3" desc="$4" size_kb="$5"
  if [[ "$tier" == dev ]] && ! _dp_cache_idle "$path"; then
    tier=review
    desc="$desc (active, reserved for updates or status unknown)"
  fi
  # '|' is the field separator; strip it from names derived from paths
  desc="${desc//|/_}"
  local size_bytes=$((size_kb * 1024))
  local size_human
  size_human=$(bytes_to_human "$size_bytes")

  SCAN_RESULTS+=("${id}|${path}|${tier}|${desc}|${size_human}|${size_bytes}|")
  if [[ "$tier" == "review" ]]; then
    SCAN_REVIEW_BYTES=$((SCAN_REVIEW_BYTES + size_bytes))
  else
    SCAN_TOTAL_BYTES=$((SCAN_TOTAL_BYTES + size_bytes))
  fi
}

_dp_cache_idle() {
  case "$1" in
    "$HOME"/Library/Caches/*.ShipIt|"$HOME"/Library/Caches/*-updater) return 1 ;;
    "$HOME"/.npm/_npx|"$HOME"/Library/Caches/Google/Chrome) _dp_storage_guard idle "$1" ;;
    *) return 0 ;;
  esac
}

# Generic project-artifact scanner (node_modules, .next, etc.)
# Args: $1=dir_name_to_find $2=id_prefix $3=desc_template ("%s" = repo name)
_dp_scan_project_dirs() {
  local target_name="$1" id_prefix="$2" desc_template="$3"
  local search_dirs=(Desktop Documents Projects Developer src repos code dev workspace work .codex/worktrees)
  local count=0
  local now_epoch
  now_epoch=$(date +%s)

  for dir_name in "${search_dirs[@]}"; do
    local search_path="${HOME}/${dir_name}"
    [[ -d "$search_path" ]] || continue

    while IFS= read -r found_path; do
      [[ -z "$found_path" ]] && continue

      if devpurge_is_excluded "$found_path"; then
        continue
      fi

      # Skip artifacts inside worktrees already marked for removal
      local wt_root skip_wt=0
      for wt_root in "${DEVPURGE_WT_ROOTS[@]+"${DEVPURGE_WT_ROOTS[@]}"}"; do
        [[ -z "$wt_root" ]] && continue
        if [[ "$found_path" == "$wt_root"/* ]]; then
          skip_wt=1
          break
        fi
      done
      [[ "$skip_wt" -eq 1 ]] && continue

      local size_kb
      size_kb=$(_dp_size_kb "$found_path")
      # Skip if less than 1MB
      [[ -z "$size_kb" || "$size_kb" -lt 1024 ]] && continue

      count=$((count + 1))
      local id
      id=$(printf "%s%02d" "$id_prefix" "$count")

      local repo_name desc
      repo_name=$(basename "$(dirname "$found_path")")
      # shellcheck disable=SC2059
      desc=$(printf "$desc_template" "$repo_name")

      # kondo-style staleness hint: how long since the project itself moved
      local proj_mtime idle_days
      proj_mtime=$(stat -f %m "$(dirname "$found_path")" 2>/dev/null || echo 0)
      if [[ "$proj_mtime" -gt 0 ]]; then
        idle_days=$(( (now_epoch - proj_mtime) / 86400 ))
        if [[ "$idle_days" -ge 30 ]]; then
          desc="${desc} - project idle ${idle_days}d"
        fi
      fi

      local item_tier="project"
      if [[ "$target_name" == "node_modules" ]] && declare -F _dp_find_symlink_referent >/dev/null; then
        local nm_repo nm_ref
        if nm_repo=$(_dp_git_main_repo "$(dirname "$found_path")"); then
          nm_ref=$(_dp_find_symlink_referent "$nm_repo" "$found_path")
          if [[ -n "$nm_ref" ]]; then
            item_tier="review"
            desc="${desc} - referenced by symlink ($(basename "$(dirname "$nm_ref")"))"
          fi
        fi
      fi

      _dp_add_result "$id" "$found_path" "$item_tier" "$desc" "$size_kb"

      printf "\r  Scanning %s: %-6s  %s" "$target_name" "$(bytes_to_human $((size_kb * 1024)))" "$desc"
    done < <(find "$search_path" -maxdepth 5 -name "$target_name" -type d -prune 2>/dev/null)
  done
  return 0
}

# Single-pass project-artifact scanner: finds all regenerable build/dependency
# dirs in one pruned traversal (faster and avoids double-counting e.g.
# .next/standalone/node_modules).
_dp_scan_all_project_dirs() {
  local search_dirs=(Desktop Documents Projects Developer src repos code dev workspace work .codex/worktrees)
  local c_nm=0 c_next=0 c_on=0 c_tb=0 c_sk=0 c_nx=0 c_pc=0 c_pt=0
  local now_epoch
  now_epoch=$(date +%s)

  local dir_name
  for dir_name in "${search_dirs[@]}"; do
    local search_path="${HOME}/${dir_name}"
    [[ -d "$search_path" ]] || continue

    local found_path
    while IFS= read -r found_path; do
      [[ -z "$found_path" ]] && continue

      if devpurge_is_excluded "$found_path"; then
        continue
      fi

      # Skip artifacts inside worktrees already marked for removal
      local wt_root skip_wt=0
      for wt_root in "${DEVPURGE_WT_ROOTS[@]+"${DEVPURGE_WT_ROOTS[@]}"}"; do
        [[ -z "$wt_root" ]] && continue
        if [[ "$found_path" == "$wt_root"/* ]]; then
          skip_wt=1
          break
        fi
      done
      [[ "$skip_wt" -eq 1 ]] && continue

      local size_kb
      size_kb=$(_dp_size_kb "$found_path")
      # Skip if less than 1MB
      [[ -z "$size_kb" || "$size_kb" -lt 1024 ]] && continue

      local target_name repo_name id desc
      target_name=$(basename "$found_path")
      repo_name=$(basename "$(dirname "$found_path")")
      case "$target_name" in
        node_modules)  c_nm=$((c_nm + 1));     id=$(printf "N%02d" "$c_nm");   desc="node_modules (${repo_name})" ;;
        .next)         c_next=$((c_next + 1)); id=$(printf "X%02d" "$c_next"); desc=".next cache (${repo_name})" ;;
        .open-next)    c_on=$((c_on + 1));     id=$(printf "ON%02d" "$c_on");  desc=".open-next build (${repo_name})" ;;
        .turbo)        c_tb=$((c_tb + 1));     id=$(printf "TB%02d" "$c_tb");  desc=".turbo cache (${repo_name})" ;;
        .svelte-kit)   c_sk=$((c_sk + 1));     id=$(printf "SK%02d" "$c_sk");  desc=".svelte-kit cache (${repo_name})" ;;
        .nuxt)         c_nx=$((c_nx + 1));     id=$(printf "NX%02d" "$c_nx");  desc=".nuxt cache (${repo_name})" ;;
        .parcel-cache) c_pc=$((c_pc + 1));     id=$(printf "PC%02d" "$c_pc");  desc=".parcel-cache (${repo_name})" ;;
        .pytest_cache) c_pt=$((c_pt + 1));     id=$(printf "PT%02d" "$c_pt");  desc=".pytest_cache (${repo_name})" ;;
        *) continue ;;
      esac

      local proj_mtime idle_days
      proj_mtime=$(stat -f %m "$(dirname "$found_path")" 2>/dev/null || echo 0)
      if [[ "$proj_mtime" -gt 0 ]]; then
        idle_days=$(( (now_epoch - proj_mtime) / 86400 ))
        if [[ "$idle_days" -ge 30 ]]; then
          desc="${desc} - project idle ${idle_days}d"
        fi
      fi

      local item_tier="project"
      if [[ "$target_name" == "node_modules" ]] && declare -F _dp_find_symlink_referent >/dev/null; then
        local nm_repo nm_ref
        if nm_repo=$(_dp_git_main_repo "$(dirname "$found_path")"); then
          nm_ref=$(_dp_find_symlink_referent "$nm_repo" "$found_path")
          if [[ -n "$nm_ref" ]]; then
            item_tier="review"
            desc="${desc} - referenced by symlink ($(basename "$(dirname "$nm_ref")"))"
          fi
        fi
      fi

      _dp_add_result "$id" "$found_path" "$item_tier" "$desc" "$size_kb"

      printf "\r  Scanning %s: %-6s  %s" "$target_name" "$(bytes_to_human $((size_kb * 1024)))" "$desc"
    done < <(find "$search_path" -maxdepth 5 \
      \( -name "node_modules" -o -name ".next" -o -name ".open-next" \
         -o -name ".turbo" -o -name ".svelte-kit" -o -name ".nuxt" \
         -o -name ".parcel-cache" -o -name ".pytest_cache" \) \
      -type d -prune 2>/dev/null)
  done
  return 0
}

# Check whether a path is already covered by a static target (parent or child)
_dp_is_covered() {
  local candidate="$1"
  shift
  local covered
  for covered in "$@"; do
    [[ -z "$covered" ]] && continue
    if [[ "$candidate" == "$covered" || "$candidate" == "$covered"/* || "$covered" == "$candidate"/* ]]; then
      return 0
    fi
  done
  return 1
}

# Auto-detect ~/Library/Caches entries not covered by static targets
_dp_scan_misc_caches() {
  [[ -d "${HOME}/Library/Caches" ]] || return 0

  # Collect already-targeted cache paths
  local covered_caches=()
  local entry
  for entry in "${DEVPURGE_PATHS[@]}"; do
    local _cp
    IFS='|' read -r _ _cp _ _ <<< "$entry"
    case "$_cp" in
      "${HOME}/Library/Caches/"*) covered_caches+=("$_cp") ;;
    esac
  done

  local misc_count=0
  local cache_dir
  for cache_dir in "${HOME}/Library/Caches"/*/; do
    [[ -d "$cache_dir" ]] || continue
    cache_dir="${cache_dir%/}"

    if devpurge_is_excluded "$cache_dir"; then
      continue
    fi

    if _dp_is_covered "$cache_dir" "${covered_caches[@]+"${covered_caches[@]}"}"; then
      # A child of this dir is statically targeted; still surface uncovered
      # siblings one level down (e.g. Caches/Google/AndroidStudio next to
      # the covered Caches/Google/Chrome)
      local child
      for child in "$cache_dir"/*/; do
        [[ -d "$child" ]] || continue
        child="${child%/}"
        if _dp_is_covered "$child" "${covered_caches[@]+"${covered_caches[@]}"}"; then
          continue
        fi
        if devpurge_is_excluded "$child"; then
          continue
        fi
        local child_kb
        child_kb=$(_dp_size_kb "$child")
        [[ -z "$child_kb" || "$child_kb" -lt 10240 ]] && continue
        misc_count=$((misc_count + 1))
        _dp_add_result "$(printf "M%02d" "$misc_count")" "$child" "dev" \
          "Cache: $(basename "$cache_dir")/$(basename "$child")" "$child_kb"
      done
      continue
    fi

    local size_kb
    size_kb=$(_dp_size_kb "$cache_dir")
    # Skip if less than 10MB (only show meaningful cache dirs)
    [[ -z "$size_kb" || "$size_kb" -lt 10240 ]] && continue

    misc_count=$((misc_count + 1))
    local misc_id
    misc_id=$(printf "M%02d" "$misc_count")
    _dp_add_result "$misc_id" "$cache_dir" "dev" "Cache: $(basename "$cache_dir")" "$size_kb"
  done
  return 0
}

# Auto-detect Electron/Chromium disk caches inside Application Support
# (Cache, Code Cache, GPUCache, DawnCache variants - pure disk caches, safe)
_dp_scan_electron_caches() {
  local as_dir="${1:-${HOME}/Library/Application Support}"
  [[ -d "$as_dir" ]] || return 0

  # Collect statically-targeted App Support paths to avoid double listing
  local covered=()
  local entry
  for entry in "${DEVPURGE_PATHS[@]}"; do
    local _cp
    IFS='|' read -r _ _cp _ _ <<< "$entry"
    case "$_cp" in
      "${as_dir}/"*) covered+=("$_cp") ;;
    esac
  done

  local el_count=0
  local app_dir cache_name
  for app_dir in "$as_dir"/*/; do
    [[ -d "$app_dir" ]] || continue
    app_dir="${app_dir%/}"

    for cache_name in "Cache" "Code Cache" "GPUCache" "DawnCache" "DawnGraphiteCache" "DawnWebGPUCache"; do
      local cache_path="${app_dir}/${cache_name}"
      [[ -d "$cache_path" ]] || continue

      if _dp_is_covered "$cache_path" "${covered[@]+"${covered[@]}"}"; then
        continue
      fi
      if devpurge_is_excluded "$cache_path"; then
        continue
      fi

      local size_kb
      size_kb=$(_dp_size_kb "$cache_path")
      # Skip if less than 10MB
      [[ -z "$size_kb" || "$size_kb" -lt 10240 ]] && continue

      el_count=$((el_count + 1))
      local el_id
      el_id=$(printf "E%02d" "$el_count")
      _dp_add_result "$el_id" "$cache_path" "dev" "App cache: $(basename "$app_dir")/${cache_name}" "$size_kb"

      printf "\r  Scanning app caches: %-6s  %s" "$(bytes_to_human $((size_kb * 1024)))" "$(basename "$app_dir")"
    done

    # Partition stores also contain login/offline data. Discover only named
    # disk-cache children of known Electron apps, and keep CLI runs review-only.
    case "${app_dir##*/}" in
      Claude|Code|Cursor|Slack|discord|Notion) ;;
      *) continue ;;
    esac
    [[ ! -L "$app_dir" && ! -L "$app_dir/Partitions" ]] || continue
    local partition
    for partition in "$app_dir/Partitions"/*; do
      [[ -d "$partition" && ! -L "$partition" ]] || continue
      for cache_name in "Cache" "Code Cache" "GPUCache" "DawnCache" "DawnGraphiteCache" "DawnWebGPUCache"; do
        cache_path="$partition/$cache_name"
        [[ -d "$cache_path" && ! -L "$cache_path" ]] || continue
        devpurge_is_excluded "$cache_path" && continue
        size_kb=$(_dp_size_kb "$cache_path")
        [[ -z "$size_kb" || "$size_kb" -lt 10240 ]] && continue
        el_count=$((el_count + 1))
        el_id=$(printf "E%02d" "$el_count")
        _dp_add_result "$el_id" "$cache_path" "review" "Partition cache (close app and verify in Studio): ${app_dir##*/}/${partition##*/}/$cache_name" "$size_kb"
      done
    done
  done
  return 0
}

# Auto-detect sandboxed app caches (~/Library/Containers/<id>/Data/Library/Caches)
_dp_scan_container_caches() {
  local ct_dir="${HOME}/Library/Containers"
  [[ -d "$ct_dir" ]] || return 0

  local ct_count=0
  local container
  for container in "$ct_dir"/*/; do
    [[ -d "$container" ]] || continue
    container="${container%/}"

    local cache_path="${container}/Data/Library/Caches"
    [[ -d "$cache_path" ]] || continue

    if devpurge_is_excluded "$cache_path"; then
      continue
    fi

    local size_kb
    size_kb=$(_dp_size_kb "$cache_path")
    # Skip if less than 10MB
    [[ -z "$size_kb" || "$size_kb" -lt 10240 ]] && continue

    ct_count=$((ct_count + 1))
    local ct_id
    ct_id=$(printf "K%02d" "$ct_count")
    _dp_add_result "$ct_id" "$cache_path" "dev" "Container cache: $(basename "$container")" "$size_kb"
  done
  return 0
}

# Report-only review targets: large user data devpurge will never delete
_dp_scan_review_targets() {
  local entry
  for entry in "${DEVPURGE_REVIEW_PATHS[@]}"; do
    local id path tier desc
    IFS='|' read -r id path tier desc <<< "$entry"

    [[ -e "$path" ]] || continue
    if devpurge_is_excluded "$path"; then
      continue
    fi

    local size_kb
    size_kb=$(_dp_size_kb "$path")
    # Only report review items of 100MB or more
    [[ -z "$size_kb" || "$size_kb" -lt 102400 ]] && continue

    _dp_add_result "$id" "$path" "review" "$desc" "$size_kb"
  done

  # Screen recordings sitting on the Desktop
  if [[ -d "${HOME}/Desktop" ]]; then
    local rec_kb=0 rec_count=0
    local f
    while IFS= read -r f; do
      [[ -z "$f" ]] && continue
      local fkb
      fkb=$(_dp_size_kb "$f")
      [[ -z "$fkb" ]] && continue
      rec_kb=$((rec_kb + fkb))
      rec_count=$((rec_count + 1))
    done < <(find "${HOME}/Desktop" -maxdepth 1 \( -name "画面収録*.mov" -o -name "Screen Recording*.mov" \) 2>/dev/null)

    if [[ "$rec_count" -gt 0 && "$rec_kb" -ge 102400 ]]; then
      RV_COUNT=$((RV_COUNT + 1))
      _dp_add_result "$(printf "R%02d" "$RV_COUNT")" "${HOME}/Desktop/*.mov" "review" \
        "Screen recordings on Desktop (${rec_count} files)" "$rec_kb"
    fi
  fi

  # Unknown large directories under ~/.cache (50MB+): report-only so profiles
  # or runtime state are never deleted blindly.
  if [[ -d "${HOME}/.cache" ]]; then
    local dot_covered=() dc_entry dc_path
    for dc_entry in "${DEVPURGE_PATHS[@]}" "${DEVPURGE_REVIEW_PATHS[@]}"; do
      IFS='|' read -r _ dc_path _ _ <<< "$dc_entry"
      case "$dc_path" in
        "${HOME}/.cache/"*) dot_covered+=("$dc_path") ;;
      esac
    done
    local dc_min_kb="${DEVPURGE_REVIEW_DOTCACHE_MIN_KB:-51200}"
    local dc_dir dc_kb
    for dc_dir in "${HOME}/.cache"/*/; do
      [[ -d "$dc_dir" && ! -L "${dc_dir%/}" ]] || continue
      dc_dir="${dc_dir%/}"
      devpurge_is_excluded "$dc_dir" && continue
      _dp_is_covered "$dc_dir" "${dot_covered[@]+"${dot_covered[@]}"}" && continue
      dc_kb=$(_dp_size_kb "$dc_dir")
      [[ -z "$dc_kb" || "$dc_kb" -lt "$dc_min_kb" ]] && continue
      RV_COUNT=$((RV_COUNT + 1))
      _dp_add_result "$(printf "R%02d" "$RV_COUNT")" "$dc_dir" "review" \
        "Uncovered ~/.cache dir: $(basename "$dc_dir")" "$dc_kb"
    done
  fi

  # Oversized Application Support directories (5GB+): surface major app/project
  # data debt without hardcoding project names or touching app data.
  if [[ -d "${HOME}/Library/Application Support" ]]; then
    local as_covered=("${HOME}/Library/Application Support/devpurge")
    local as_entry as_path
    for as_entry in "${DEVPURGE_PATHS[@]}" "${DEVPURGE_REVIEW_PATHS[@]}"; do
      IFS='|' read -r _ as_path _ _ <<< "$as_entry"
      case "$as_path" in
        "${HOME}/Library/Application Support/"*) as_covered+=("$as_path") ;;
      esac
    done
    local as_min_kb="${DEVPURGE_REVIEW_APPSUPPORT_MIN_KB:-5242880}"
    local as_dir as_kb
    for as_dir in "${HOME}/Library/Application Support"/*/; do
      [[ -d "$as_dir" && ! -L "${as_dir%/}" ]] || continue
      as_dir="${as_dir%/}"
      devpurge_is_excluded "$as_dir" && continue
      _dp_is_covered "$as_dir" "${as_covered[@]+"${as_covered[@]}"}" && continue
      as_kb=$(_dp_size_kb "$as_dir")
      [[ -z "$as_kb" || "$as_kb" -lt "$as_min_kb" ]] && continue
      RV_COUNT=$((RV_COUNT + 1))
      _dp_add_result "$(printf "R%02d" "$RV_COUNT")" "$as_dir" "review" \
        "Large Application Support data: $(basename "$as_dir")" "$as_kb"
    done
  fi

  # Time Machine local snapshots (space is reclaimed by macOS on demand)
  local snap_count
  snap_count=$(tmutil listlocalsnapshots / 2>/dev/null | grep -c "com.apple.TimeMachine" || true)
  if [[ "${snap_count:-0}" -gt 0 ]]; then
    RV_COUNT=$((RV_COUNT + 1))
    SCAN_RESULTS+=("$(printf "R%02d" "$RV_COUNT")|local APFS snapshots|review|Time Machine local snapshots (${snap_count}) - thin: tmutil thinlocalsnapshots / 999999999999 4|-|0|")
  fi
  return 0
}

_dp_gradle_ready() {
  local path="$1"
  devpurge_is_excluded "$path" && return 1
  devpurge_is_protected "$path" && return 1
  _dp_contains_exclusion "$path" && return 1
  _dp_storage_guard gradle "$path" "${DEVPURGE_PROTECT_PATTERNS[@]+"${DEVPURGE_PROTECT_PATTERNS[@]}"}"
}

_dp_scan_gradle() {
  local path size_kb tier version desc
  for path in "$HOME"/.gradle/caches/*/transforms; do
    [[ -d "$path" && ! -L "$path" ]] || continue
    version="${path%/*}"
    version="${version##*/}"
    [[ "$version" =~ ^[0-9]+(\.[0-9]+){1,2}$ ]] || continue
    devpurge_is_excluded "$path" && continue
    size_kb=$(_dp_size_kb "$path")
    [[ -n "$size_kb" && "$size_kb" -ge 1024 ]] || continue
    tier=dev
    desc="Gradle ${version} transforms"
    if ! _dp_gradle_ready "$path"; then
      tier=review
      desc="$desc (in use or rebuild not verified)"
    fi
    _dp_add_result "D08-${version//./-}" "$path" "$tier" "$desc" "$size_kb"
  done
  return 0
}

# Scan all paths and populate SCAN_RESULTS
# Args: $1 = "all" to include caution tier, "ai" for AI-only, "" for ai+dev
devpurge_scan() {
  local mode="${1:-default}"
  SCAN_RESULTS=()
  SCAN_TOTAL_BYTES=0
  SCAN_REVIEW_BYTES=0
  WT_COUNT=0
  RV_COUNT=0
  BR_COUNT=0
  DEVPURGE_WT_ROOTS=()

  dp_info "Scanning cache directories..."
  printf "\n"

  if [[ "${OPT_FREE_BYTES:-0}" -gt 0 ]]; then
    _dp_scan_gradle
    if [[ "${DEVPURGE_WORKTREE_AUTO:-0}" == 1 && "${DEVPURGE_SKIP_WORKTREES:-0}" != 1 ]]; then
      devpurge_scan_worktrees
    fi
    _dp_sort_results
    return 0
  fi

  local count=0
  local total=${#DEVPURGE_PATHS[@]}

  local entry
  for entry in "${DEVPURGE_PATHS[@]}"; do
    local id path tier desc
    IFS='|' read -r id path tier desc <<< "$entry"

    count=$((count + 1))

    # Filter by mode
    if [[ "$mode" == "ai" && "$tier" != "ai" ]]; then
      continue
    fi
    if [[ "$mode" == "default" && "$tier" == "caution" ]]; then
      continue
    fi

    if devpurge_is_excluded "$path"; then
      continue
    fi

    if [[ ! -d "$path" ]]; then
      continue
    fi

    local size_kb
    size_kb=$(_dp_size_kb "$path")

    # Skip if essentially empty (less than 4KB)
    [[ -z "$size_kb" || "$size_kb" -lt 4 ]] && continue

    _dp_add_result "$id" "$path" "$tier" "$desc" "$size_kb"

    # Progress indicator
    printf "\r  [%d/%d] Found: %-6s  %s" "$count" "$total" "$(bytes_to_human $((size_kb * 1024)))" "$desc"
  done

  printf "\r%-80s\r" " "

  if [[ "$mode" != "ai" ]]; then
    _dp_scan_gradle
  fi

  # Stale git worktree detection (before project scan so artifacts inside
  # removable worktrees are not double-counted)
  if [[ "$mode" != "ai" && "${DEVPURGE_SKIP_WORKTREES:-}" != "1" ]]; then
    devpurge_scan_worktrees
    printf "\r%-80s\r" " "
  fi

  # Scan project build artifacts in project directories (single pruned pass)
  if [[ "$mode" != "ai" && "${DEVPURGE_SKIP_NODE_MODULES:-}" != "1" ]]; then
    _dp_scan_all_project_dirs
    printf "\r%-80s\r" " "
  fi

  # Auto-detect caches not covered by static targets
  if [[ "$mode" != "ai" && "${DEVPURGE_SKIP_MISC_CACHES:-}" != "1" ]]; then
    _dp_scan_misc_caches
    _dp_scan_electron_caches
    printf "\r%-80s\r" " "
    _dp_scan_container_caches
  fi

  # Report-only review targets
  if [[ "$mode" != "ai" && "${DEVPURGE_IS_ROOT:-0}" != "1" && "${DEVPURGE_SKIP_BUILD_CARE:-}" != "1" ]]; then
    local build_copy_row
    local build_copy_args=(scan --rows)
    local build_copy_exclude
    for build_copy_exclude in "${DEVPURGE_EXCLUDES[@]+"${DEVPURGE_EXCLUDES[@]}"}"; do
      build_copy_args+=(--exclude "$build_copy_exclude")
    done
    while IFS= read -r build_copy_row; do
      [[ -z "$build_copy_row" ]] || SCAN_RESULTS+=("$build_copy_row")
    done < <(python3 "${DEVPURGE_DIR:-$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)}/lib/build_care.py" "${build_copy_args[@]}")
  fi
  if [[ "$mode" != "ai" && "${DEVPURGE_SKIP_REVIEW:-}" != "1" ]]; then
    _dp_scan_review_targets
    printf "\r%-80s\r" " "
  fi

  # Duplicate candidates and stale unused files (report-only)
  if [[ "$mode" != "ai" && "${DEVPURGE_SKIP_DUPES:-}" != "1" ]]; then
    _dp_scan_duplicates
    _dp_scan_versions
    _dp_scan_stale_unused
    printf "\r%-80s\r" " "
  fi

  # Scan system-level paths (root only)
  if [[ "${DEVPURGE_IS_ROOT:-0}" == "1" ]]; then
    local sys_count=0
    local sys_total=${#DEVPURGE_SYSTEM_PATHS[@]}

    for entry in "${DEVPURGE_SYSTEM_PATHS[@]}"; do
      local id path tier desc
      IFS='|' read -r id path tier desc <<< "$entry"

      sys_count=$((sys_count + 1))

      if devpurge_is_excluded "$path"; then
        continue
      fi

      # Check if path exists (file or directory)
      if [[ ! -e "$path" ]]; then
        continue
      fi

      local size_kb
      size_kb=$(_dp_size_kb "$path")

      # Skip if less than 1MB
      [[ -z "$size_kb" || "$size_kb" -lt 1024 ]] && continue

      _dp_add_result "$id" "$path" "$tier" "$desc" "$size_kb"

      printf "\r  [S%d/%d] Found: %-6s  %s" "$sys_count" "$sys_total" "$(bytes_to_human $((size_kb * 1024)))" "$desc"
    done
    printf "\r%-80s\r" " "
  fi

  # Sort results by size (descending)
  if [[ "$mode" != "ai" ]] && declare -F devpurge_scan_archive >/dev/null; then
    devpurge_scan_archive
  fi
  _dp_sort_results
}

_dp_sort_results() {
  if [[ ${#SCAN_RESULTS[@]} -gt 0 ]]; then
    local sorted=()
    local line
    while IFS= read -r line; do
      sorted+=("$line")
    done < <(printf '%s\n' "${SCAN_RESULTS[@]}" | sort -t'|' -k6 -rn)
    SCAN_RESULTS=("${sorted[@]}")
  fi
}
