#!/usr/bin/env bash
# devpurge - Utility functions

# ── PATH normalization ────────────────────────────────────────────────────────
# Ensure core utilities (tr, du, find, sed, xargs) resolve to system binaries
# even if the user's $PATH has shadowing scripts earlier (e.g. ~/transcribe/tr
# overriding /usr/bin/tr). Sourced by all entry points (bin/devpurge, tests).
export PATH="/usr/bin:/bin:/usr/sbin:/sbin:${PATH}"

# ── Color constants ───────────────────────────────────────────────────────────
if [[ "${DEVPURGE_NO_COLOR:-}" == "1" ]] || [[ ! -t 1 ]]; then
  CLR_RESET=""
  CLR_BOLD=""
  CLR_RED=""
  CLR_GREEN=""
  CLR_YELLOW=""
  CLR_CYAN=""
  CLR_DIM=""
else
  CLR_RESET="\033[0m"
  CLR_BOLD="\033[1m"
  CLR_RED="\033[31m"
  CLR_GREEN="\033[32m"
  CLR_YELLOW="\033[33m"
  CLR_CYAN="\033[36m"
  CLR_DIM="\033[2m"
fi

DEVPURGE_VERSION="0.9.1"

_dp_storage_guard() {
  python3 -I -B "$(dirname "${BASH_SOURCE[0]}")/storage_guard.py" "$@" 2>/dev/null
}

# Sample the filesystem containing HOME. A failed probe is never zero free space.
_dp_free_bytes() {
  local sample
  sample=$(LC_ALL=C df -kP "$HOME" 2>/dev/null) || return 1
  printf '%s\n' "$sample" | LC_ALL=C awk '
    NR == 2 && $2 ~ /^[0-9]+$/ && $4 ~ /^[0-9]+$/ && $5 ~ /^[0-9]+%$/ { kb = $4; valid = 1 }
    END { if (!valid || NR != 2) exit 1; printf "%.0f", kb * 1024 }'
}

_dp_gb() {
  LC_ALL=C awk -v n="$1" 'BEGIN {printf "%.2f GB", n / 1000000000}'
}

_dp_print_headroom() {
  local free="${1:-}" target="${OPT_FREE_BYTES:-0}" remaining
  if [[ -z "$free" ]]; then
    dp_warn "  Disk free unavailable"
    return 0
  fi
  if [[ "$target" -gt 0 ]]; then
    remaining=$((target - free))
    [[ "$remaining" -ge 0 ]] || remaining=0
    dp_bold "  Disk free $(_dp_gb "$free")  ·  Goal $(_dp_gb "$target")  ·  Shortfall $(_dp_gb "$remaining")"
  else
    dp_bold "  Disk free $(_dp_gb "$free")"
  fi
}

# ── Print helpers ─────────────────────────────────────────────────────────────
dp_info() {
  printf "${CLR_CYAN}%s${CLR_RESET}\n" "$*"
}

dp_success() {
  printf "${CLR_GREEN}%s${CLR_RESET}\n" "$*"
}

dp_warn() {
  printf "${CLR_YELLOW}%s${CLR_RESET}\n" "$*"
}

dp_error() {
  printf "${CLR_RED}%s${CLR_RESET}\n" "$*" >&2
}

dp_bold() {
  printf "${CLR_BOLD}%s${CLR_RESET}\n" "$*"
}

dp_dim() {
  printf "${CLR_DIM}%s${CLR_RESET}\n" "$*"
}

# ── Unicode normalization ─────────────────────────────────────────────────────
# Normalize a string to NFC. Finder creates NFD names, git checkouts create
# NFC - visually identical Japanese paths can differ byte-wise on macOS.
# Used by duplicate detection AND protected-pattern matching (an NFD "証拠"
# must not slip past an NFC pattern).
_dp_nfc() {
  local s="$1" out
  out=$(printf '%s' "$s" | iconv -f UTF-8-MAC -t UTF-8 2>/dev/null || true)
  if [[ -n "$out" ]]; then
    printf '%s' "$out"
  else
    printf '%s' "$s"
  fi
}

# ── Size conversion ───────────────────────────────────────────────────────────
# Convert human-readable size (e.g. "1.2G", "450M", "12K") to bytes for sorting.
# DEPRECATED for scan totals: du -sh rounding makes this lossy (±50MB at G scale).
# Scans must use _dp_size_kb (du -sk) instead. Kept for display-string parsing only.
size_to_bytes() {
  local size="$1"
  local num unit
  num=$(echo "$size" | sed 's/[^0-9.]//g')
  unit=$(echo "$size" | sed 's/[0-9.]//g' | tr '[:lower:]' '[:upper:]')

  case "$unit" in
    T|TB) echo "$num * 1099511627776" | bc 2>/dev/null || echo 0 ;;
    G|GB) echo "$num * 1073741824" | bc 2>/dev/null || echo 0 ;;
    M|MB) echo "$num * 1048576" | bc 2>/dev/null || echo 0 ;;
    K|KB) echo "$num * 1024" | bc 2>/dev/null || echo 0 ;;
    B|"") echo "${num%.*}" ;;
    *)    echo 0 ;;
  esac
}

# Format bytes to human-readable
bytes_to_human() {
  local bytes="$1"
  if [[ "$bytes" -ge 1073741824 ]]; then
    printf "%.1fG" "$(echo "$bytes / 1073741824" | bc -l 2>/dev/null)"
  elif [[ "$bytes" -ge 1048576 ]]; then
    printf "%.0fM" "$(echo "$bytes / 1048576" | bc -l 2>/dev/null)"
  elif [[ "$bytes" -ge 1024 ]]; then
    printf "%.0fK" "$(echo "$bytes / 1024" | bc -l 2>/dev/null)"
  else
    printf "%dB" "$bytes"
  fi
}

# ── Confirm prompt ────────────────────────────────────────────────────────────
dp_confirm() {
  local prompt="${1:-Continue?}"
  local response
  printf "${CLR_BOLD}%s [y/N] ${CLR_RESET}" "$prompt"
  read -r response
  case "$response" in
    [yY]|[yY][eE][sS]) return 0 ;;
    *) return 1 ;;
  esac
}

# ── URL encode (for Twitter intent) ──────────────────────────────────────────
urlencode() {
  local string="$1"
  local length=${#string}
  local encoded=""
  local c
  for (( i = 0; i < length; i++ )); do
    c="${string:i:1}"
    case "$c" in
      [a-zA-Z0-9.~_-]) encoded+="$c" ;;
      ' ') encoded+="%20" ;;
      *) encoded+=$(printf '%%%02X' "'$c") ;;
    esac
  done
  printf '%s' "$encoded"
}

# ── Tier display name ────────────────────────────────────────────────────────
tier_label() {
  case "$1" in
    ai)       printf "${CLR_CYAN}AI-Era${CLR_RESET}" ;;
    dev)      printf "${CLR_GREEN}DevTool${CLR_RESET}" ;;
    caution)  printf "${CLR_YELLOW}Caution${CLR_RESET}" ;;
    project)  printf "${CLR_BOLD}Project${CLR_RESET}" ;;
    system)   printf "${CLR_RED}System${CLR_RESET}" ;;
    worktree) printf "${CLR_CYAN}Worktree${CLR_RESET}" ;;
    branch)   printf "${CLR_CYAN}Branch${CLR_RESET}" ;;
    archive)  printf "${CLR_YELLOW}Archive${CLR_RESET}" ;;
    review)   printf "${CLR_DIM}Review${CLR_RESET}" ;;
    *)        printf "%s" "$1" ;;
  esac
}

tier_label_plain() {
  case "$1" in
    ai)       printf "AI-Era" ;;
    dev)      printf "DevTool" ;;
    caution)  printf "Caution" ;;
    project)  printf "Project" ;;
    system)   printf "System" ;;
    worktree) printf "Worktree" ;;
    branch)   printf "Branch" ;;
    archive)  printf "Archive" ;;
    review)   printf "Review" ;;
    *)        printf "%s" "$1" ;;
  esac
}
