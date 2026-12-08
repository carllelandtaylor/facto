#!/bin/bash
# task-cd.sh — Pick a task directory from a list and cd into it
# Must be SOURCED (not executed): it changes the caller's directory.
#
# Usage:
#   source task-cd.sh           show the list: Up/Down (or k/j) to move,
#                               Enter to cd, q or Esc to cancel
#   source task-cd.sh <name>    cd straight to the one entry whose name
#                               contains <name> (case-insensitive)
#
# The list is, in a single repo: the main checkout and every task worktree;
# in a multi-repo workspace: the workspace root and every workspace task.
# The entry you are in now starts highlighted.
#
# Keys are read from stdin and the list is drawn on stderr, so the picker can
# be driven by piped input (the tests do this).

_tcd_helper="$(dirname "${BASH_SOURCE[0]}")/facto-helper.sh"

_tcd_cleanup() {
  unset _tcd_helper _tcd_names _tcd_paths _tcd_branches _tcd_ws _tcd_f _tcd_d
  unset _tcd_main _tcd_line _tcd_path _tcd_branch _tcd_cwd _tcd_sel _tcd_i _tcd_best
  unset _tcd_query _tcd_matches _tcd_rows _tcd_top _tcd_n _tcd_drawn _tcd_key _tcd_rest
  unset _tcd_width _tcd_label _tcd_done _tcd_cols
  unset -f _tcd_cleanup _tcd_add _tcd_draw _tcd_fit
}

_tcd_names=()
_tcd_paths=()
_tcd_branches=()
_tcd_add() { _tcd_names+=("$1"); _tcd_paths+=("$2"); _tcd_branches+=("$3"); }

# --- Collect the entries ---

if _tcd_ws="$("$_tcd_helper" workspace-root 2>/dev/null)"; then
  _tcd_add "(workspace root)" "$_tcd_ws" ""
  for _tcd_f in "$_tcd_ws"/.facto/worktrees/*/task.json; do
    [[ -f "$_tcd_f" ]] || continue
    _tcd_d="${_tcd_f%/task.json}"
    _tcd_add "$(basename "$_tcd_d")" "$_tcd_d" "$(jq -r '.branch // ""' "$_tcd_f" 2>/dev/null)"
  done
elif git rev-parse --is-inside-work-tree &>/dev/null; then
  _tcd_main="$(cd "$(git rev-parse --path-format=absolute --git-common-dir)/.." && pwd -P)"
  _tcd_path=""
  _tcd_branch=""
  while IFS= read -r _tcd_line || [[ -n "$_tcd_path" ]]; do
    case "$_tcd_line" in
      "worktree "*) _tcd_path="${_tcd_line#worktree }" ;;
      "branch refs/heads/"*) _tcd_branch="${_tcd_line#branch refs/heads/}" ;;
      detached) _tcd_branch="(detached)" ;;
      "")
        if [[ -n "$_tcd_path" ]]; then
          if [[ "$_tcd_path" == "$_tcd_main" ]]; then
            _tcd_add "(main checkout)" "$_tcd_path" "$_tcd_branch"
          else
            _tcd_add "$(basename "$_tcd_path")" "$_tcd_path" "$_tcd_branch"
          fi
        fi
        _tcd_path=""
        _tcd_branch=""
        ;;
    esac
  done < <(git -C "$_tcd_main" worktree list --porcelain; echo)
else
  echo "Error: not inside a git repository or a Facto workspace."
  _tcd_cleanup; return 1
fi

if [[ ${#_tcd_names[@]} -le 1 ]]; then
  echo "No tasks to go to."
  _tcd_cleanup; return 1
fi

# --- cd by name ---

if [[ $# -gt 0 ]]; then
  _tcd_query="${1,,}"
  _tcd_matches=()
  for _tcd_i in "${!_tcd_names[@]}"; do
    if [[ "${_tcd_names[$_tcd_i],,}" == "$_tcd_query" ]]; then
      _tcd_matches=("$_tcd_i"); break
    fi
    [[ "${_tcd_names[$_tcd_i],,}" == *"$_tcd_query"* ]] && _tcd_matches+=("$_tcd_i")
  done
  if [[ ${#_tcd_matches[@]} -ne 1 ]]; then
    if [[ ${#_tcd_matches[@]} -eq 0 ]]; then
      echo "Error: no task matches '$1'. Tasks:"
    else
      echo "Error: more than one task matches '$1':"
    fi
    for _tcd_i in "${!_tcd_names[@]}"; do echo "  ${_tcd_names[$_tcd_i]}"; done
    _tcd_cleanup; return 1
  fi
  cd "${_tcd_paths[${_tcd_matches[0]}]}" || { _tcd_cleanup; return 1; }
  echo "Now in: $(pwd)"
  _tcd_cleanup; return 0
fi

# --- Pick from the list ---

# Start on the entry containing the current directory (the longest match).
_tcd_cwd="$(pwd -P)"
_tcd_sel=0
_tcd_best=0
for _tcd_i in "${!_tcd_paths[@]}"; do
  _tcd_path="${_tcd_paths[$_tcd_i]}"
  if [[ "$_tcd_cwd" == "$_tcd_path" || "$_tcd_cwd" == "$_tcd_path"/* ]] && [[ ${#_tcd_path} -gt $_tcd_best ]]; then
    _tcd_sel=$_tcd_i
    _tcd_best=${#_tcd_path}
  fi
done

_tcd_n=${#_tcd_names[@]}
_tcd_rows=$(( $(tput lines 2>/dev/null || echo 24) - 3 ))
[[ $_tcd_rows -ge 3 ]] || _tcd_rows=3
[[ $_tcd_rows -le $_tcd_n ]] || _tcd_rows=$_tcd_n
_tcd_top=0
_tcd_drawn=0
_tcd_width=0
for _tcd_i in "${!_tcd_names[@]}"; do
  [[ ${#_tcd_names[$_tcd_i]} -le $_tcd_width ]] || _tcd_width=${#_tcd_names[$_tcd_i]}
done

# _tcd_fit <max> <text> — <text> cut to at most <max> characters, ending in
# "…" when cut. Every drawn line must fit on one terminal row: the redraw moves
# the cursor up one row per line, so a line that wraps leaves stale rows behind.
_tcd_fit() {
  if [[ ${#2} -le $1 ]]; then
    printf '%s' "$2"
  elif [[ $1 -ge 1 ]]; then
    printf '%s…' "${2:0:$(($1 - 1))}"
  fi
}

_tcd_draw() {
  # Measured on every draw, so a resized terminal is picked up. One column is
  # left free: writing the last column makes some terminals wrap early.
  _tcd_cols=$(( $(tput cols 2>/dev/null || echo 80) - 1 ))
  [[ $_tcd_cols -ge 10 ]] || _tcd_cols=10
  # Keep the selection inside the visible window.
  if [[ $_tcd_sel -lt $_tcd_top ]]; then _tcd_top=$_tcd_sel; fi
  if [[ $_tcd_sel -ge $((_tcd_top + _tcd_rows)) ]]; then _tcd_top=$((_tcd_sel - _tcd_rows + 1)); fi
  # Move back up over the previous drawing and redraw in place.
  [[ $_tcd_drawn -eq 0 ]] || printf '\033[%dA' "$_tcd_drawn" >&2
  printf '\033[2K%s\n' "$(_tcd_fit "$_tcd_cols" "Go to which task? (Up/Down, Enter to go, q to cancel)")" >&2
  for ((_tcd_i = _tcd_top; _tcd_i < _tcd_top + _tcd_rows; _tcd_i++)); do
    _tcd_label="$(printf '%-*s  %s' "$_tcd_width" "${_tcd_names[$_tcd_i]}" "${_tcd_branches[$_tcd_i]}")"
    _tcd_label="$(_tcd_fit $((_tcd_cols - 2)) "$_tcd_label")"
    if [[ $_tcd_i -eq $_tcd_sel ]]; then
      printf '\033[2K\033[7m> %s\033[0m\n' "$_tcd_label" >&2
    else
      printf '\033[2K  %s\n' "$_tcd_label" >&2
    fi
  done
  _tcd_drawn=$((_tcd_rows + 1))
}

_tcd_done=""
while true; do
  _tcd_draw
  if ! IFS= read -rsn1 _tcd_key; then
    _tcd_done="cancel"; break
  fi
  case "$_tcd_key" in
    $'\033')
      _tcd_rest=""
      IFS= read -rsn2 -t 0.05 _tcd_rest || true
      case "$_tcd_rest" in
        "[A") [[ $_tcd_sel -eq 0 ]] || _tcd_sel=$((_tcd_sel - 1)) ;;
        "[B") [[ $_tcd_sel -eq $((_tcd_n - 1)) ]] || _tcd_sel=$((_tcd_sel + 1)) ;;
        "") _tcd_done="cancel"; break ;;
      esac
      ;;
    k) [[ $_tcd_sel -eq 0 ]] || _tcd_sel=$((_tcd_sel - 1)) ;;
    j) [[ $_tcd_sel -eq $((_tcd_n - 1)) ]] || _tcd_sel=$((_tcd_sel + 1)) ;;
    q|Q) _tcd_done="cancel"; break ;;
    "") _tcd_done="go"; break ;;
  esac
done

if [[ "$_tcd_done" != "go" ]]; then
  echo "Cancelled." >&2
  _tcd_cleanup; return 1
fi

cd "${_tcd_paths[$_tcd_sel]}" || { _tcd_cleanup; return 1; }
echo "Now in: $(pwd)"
_tcd_cleanup
