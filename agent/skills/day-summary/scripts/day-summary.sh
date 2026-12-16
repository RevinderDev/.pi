#!/usr/bin/env bash
# Collect today's (or a given date's) activity from pi sessions, Claude Code
# sessions, git repos, and zsh history. Prints five labeled sections.
set -euo pipefail

# Default repo dirs come from repos.conf next to this script (one path per
# line, '#' comments, '~' expanded). Override by passing repo dirs as args.
SKILL_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
CONF="$SKILL_DIR/repos.conf"

DATE="$(date +%F)"
REPOS=()
for arg in "$@"; do
  if [[ "$arg" =~ ^[0-9]{4}-[0-9]{2}-[0-9]{2}$ ]]; then
    DATE="$arg"
  else
    REPOS+=("${arg/#\~/$HOME}")
  fi
done
if [[ ${#REPOS[@]} -eq 0 && -f "$CONF" ]]; then
  while read -r line; do
    line="${line%%#*}"
    line="${line#"${line%%[![:space:]]*}"}"
    line="${line%"${line##*[![:space:]]}"}"
    [[ -z "$line" ]] && continue
    REPOS+=("${line/#\~/$HOME}")
  done < "$CONF"
fi

# Session dir names encode the cwd path: '/' -> '-'. Keep only sessions whose
# project slug falls under one of the scanned repo dirs.
SLUGS=()
for base in "${REPOS[@]}"; do
  s="${base#/}"
  SLUGS+=("${s//\//-}")
done

in_scope() {
  local proj="$1"
  while [[ "$proj" == -* ]]; do proj="${proj#-}"; done
  local s
  for s in "${SLUGS[@]}"; do
    [[ "$proj" == "$s"* ]] && return 0
  done
  return 1
}

PI_SESSIONS_DIR="$HOME/.pi/agent/sessions"
CLAUDE_PROJECTS_DIR="$HOME/.claude/projects"
ZSH_HISTORY="$HOME/.zsh_history"

# --- PI SESSIONS -------------------------------------------------------------
echo "== PI SESSIONS ($DATE) =="
if [[ -d "$PI_SESSIONS_DIR" ]]; then
  find "$PI_SESSIONS_DIR" -name '*.jsonl' -newermt "$DATE" ! -newermt "$DATE +1 day" 2>/dev/null |
  while read -r f; do
    proj="${f#$PI_SESSIONS_DIR/}"; proj="${proj%%/*}"
    in_scope "$proj" || continue
    jq -r --arg d "$DATE" '
      select(.type == "message")
      | select(.timestamp | startswith($d))
      | select(.message.role == "user")
      | .message.content
      | if type == "array" then map(select(.type == "text") | .text) | join(" ") else . end
      | select(length > 0)
    ' "$f" 2>/dev/null | while read -r msg; do
      [[ "$msg" =~ ^[[:space:]]*$ ]] && continue
      msg="${msg//$'\n'/ }"
      echo "[$proj] ${msg:0:300}"
    done
  done | sort -u
else
  echo "(no pi sessions directory)"
fi

# --- CLAUDE SESSIONS ---------------------------------------------------------
echo
echo "== CLAUDE SESSIONS ($DATE) =="
if [[ -d "$CLAUDE_PROJECTS_DIR" ]]; then
  find "$CLAUDE_PROJECTS_DIR" -name '*.jsonl' -newermt "$DATE" ! -newermt "$DATE +1 day" 2>/dev/null |
  while read -r f; do
    proj="${f#$CLAUDE_PROJECTS_DIR/}"; proj="${proj%%/*}"
    in_scope "$proj" || continue
    jq -r --arg d "$DATE" '
      select(.type == "user")
      | select(.timestamp? // "" | startswith($d))
      | select(.promptSource == "typed" or .origin.kind == "human" or .promptSource == null)
      | .message.content
      | if type == "array" then map(select(.type == "text") | .text) | join(" ") else . end
      | select(type == "string")
      | select(length > 0)
    ' "$f" 2>/dev/null | while read -r msg; do
      [[ "$msg" =~ ^[[:space:]]*$ ]] && continue
      case "$msg" in
        "<"*) continue ;;  # skip tool-result / system-injected XML blocks
      esac
      msg="${msg//$'\n'/ }"
      echo "[$proj] ${msg:0:300}"
    done
  done | sort -u
else
  echo "(no claude projects directory)"
fi

# --- GIT ---------------------------------------------------------------------
echo
echo "== GIT ($DATE) =="
EMAIL="$(git config user.email 2>/dev/null || true)"
shopt -s nullglob
for base in "${REPOS[@]}"; do
for dir in "$base"/*/; do
  [[ -d "$dir/.git" ]] || continue
  repo="${dir%/}"
  name="$(basename "$repo")"
  log="$(git -C "$repo" log --all --no-merges --since="$DATE 00:00" --until="$DATE 23:59:59" \
        ${EMAIL:+--author="$EMAIL"} --pretty=format:'  %h %s' 2>/dev/null || true)"
  branch="$(git -C "$repo" branch --show-current 2>/dev/null || true)"
  dirty="$(git -C "$repo" status --porcelain 2>/dev/null | wc -l | tr -d ' ')"
  if [[ -n "$log" || "$dirty" != "0" ]]; then
    echo "REPO: $name (branch: ${branch:-detached}, uncommitted files: $dirty)"
    [[ -n "$log" ]] && echo "$log"
  fi
done
done

# --- SHELL HISTORY -----------------------------------------------------------
echo
echo "== SHELL HISTORY ($DATE) =="
if [[ -f "$ZSH_HISTORY" ]]; then
  start="$(date -d "$DATE 00:00" +%s)"
  end="$(date -d "$DATE 23:59:59" +%s)"
  # extended history lines: ": <epoch>:<elapsed>;<cmd>"
  awk -F': ' -v start="$start" -v end="$end" '
    /^: [0-9]+:[0-9]+;/ {
      epoch = substr($2, 1, index($2, ":") - 1)
      cmd = substr($0, index($0, ";") + 1)
      if (epoch + 0 >= start && epoch + 0 <= end) print cmd
    }
  ' "$ZSH_HISTORY" |
  awk '!seen[$0]++' |
  grep -viE '^(cd |ls|ll|la|pwd|clear|exit|pi$|pi |claude$)' || true
else
  echo "(no zsh history)"
fi

# --- TICKETS -----------------------------------------------------------------
# Jira-style keys (e.g. CSS2-181) from branches and commits active on $DATE,
# plus ticket-looking tokens typed in pi/Claude user messages that day.
# Scans nested repos too (find maxdepth 3), unlike the GIT section above.
echo
echo "== TICKETS ($DATE) =="
filter_tickets() {
  grep -oE '[A-Z][A-Z0-9]{1,9}-[0-9]{1,6}' |
    grep -vE '^(UTF|ISO|SHA|DNS|HTTP|HTTPS|OSC|GPT|GLM|PG|WAW|Z0|OK|SW|MSN|HEAD|PL|IEC)-' |
    sort -u
}
{
  while read -r gitdir; do
    repo="${gitdir%/.git}"
    # repos configure their own work email; global may be a personal address
    repo_email="$(git -C "$repo" config user.email 2>/dev/null || true)"
    # repo qualifies if it has my commits on $DATE or files touched that day
    # (uncommitted work still counts)
    has_commit=no
    if git -C "$repo" log --all --no-merges --since="$DATE 00:00" --until="$DATE 23:59:59" \
      ${repo_email:+--author="$repo_email"} --pretty=%H 2>/dev/null | grep -q .; then
      has_commit=yes
    fi
    touched="$(find "$repo" -path "$repo/.git" -prune -o \
      -newermt "$DATE" ! -newermt "$DATE +1 day" -print -quit 2>/dev/null || true)"
    [[ "$has_commit" == yes || -n "$touched" ]] || continue
    # current branch, plus local branches whose tip commit is from $DATE
    git -C "$repo" branch --show-current 2>/dev/null
    git -C "$repo" for-each-ref refs/heads --format='%(refname:short) %(committerdate:short)' 2>/dev/null |
      awk -v d="$DATE" '$2 == d {print $1}'
    # commit messages from $DATE
    git -C "$repo" log --all --no-merges --since="$DATE 00:00" --until="$DATE 23:59:59" \
      ${repo_email:+--author="$repo_email"} --pretty='%s%n%b' 2>/dev/null
  done < <(find "${REPOS[@]}" -maxdepth 3 -name .git 2>/dev/null) |
    filter_tickets || true
  if [[ -d "$PI_SESSIONS_DIR" ]]; then
    find "$PI_SESSIONS_DIR" -name '*.jsonl' -newermt "$DATE" ! -newermt "$DATE +1 day" 2>/dev/null |
    while read -r f; do
      proj="${f#$PI_SESSIONS_DIR/}"; proj="${proj%%/*}"
      in_scope "$proj" || continue
      jq -r --arg d "$DATE" '
        select(.type == "message")
        | select(.timestamp | startswith($d))
        | select(.message.role == "user")
        | .message.content
        | if type == "array" then map(select(.type == "text") | .text) | join(" ") else . end
        | select(type == "string")
      ' "$f" 2>/dev/null
    done | filter_tickets || true
  fi
  if [[ -d "$CLAUDE_PROJECTS_DIR" ]]; then
    find "$CLAUDE_PROJECTS_DIR" -name '*.jsonl' -newermt "$DATE" ! -newermt "$DATE +1 day" 2>/dev/null |
    while read -r f; do
      proj="${f#$CLAUDE_PROJECTS_DIR/}"; proj="${proj%%/*}"
      in_scope "$proj" || continue
      jq -r --arg d "$DATE" '
        select(.type == "user")
        | select(.timestamp? // "" | startswith($d))
        | .message.content
        | if type == "array" then map(select(.type == "text") | .text) | join(" ") else . end
        | select(type == "string")
      ' "$f" 2>/dev/null
    done | filter_tickets || true
  fi
} | sort -u | grep . || echo "(no tickets detected)"
