---
name: day-summary
description: Summarize what the user did today (or a given date) from pi sessions, Claude Code sessions, git commit history, and zsh shell history. Use when asked "what did I do today", "summarize my day", or similar recap requests.
---

# Day summary

Run the bundled script to collect raw activity facts:

```bash
bash scripts/day-summary.sh [repo-dir ...] [YYYY-MM-DD]
```

- Default repo dirs are read from `repos.conf` next to this skill (one path per line, `#` comments, `~` expanded). Edit that file to change or add folders.
- Any `repo-dir` arguments override the config file.
- `[YYYY-MM-DD]`: optional date, defaults to today.

The script prints five labeled sections: PI SESSIONS, CLAUDE SESSIONS, GIT, SHELL HISTORY, TICKETS. Read its output, then write a short 3-4 sentence recap of the day in third person / impersonal style ("Worked on X...", "Today focused on Y..."), like a standup note. Start the recap with the ticket list from the TICKETS section in square brackets, space-separated with slashes: `[CSS2-181 / CSS2-121]`. If TICKETS says "(no tickets detected)", omit the bracket prefix entirely. Ticket keys are inferred from git branch names, commit messages, and ticket-like tokens typed in sessions; treat them as hints, not ground truth. Name the specific technologies and tools involved where the data shows them (e.g. Kubernetes, k9s, PostgreSQL/PostGIS, pygeoapi, psql, Make, specific languages or frameworks inferred from repos and commands). Cover which repos/projects were touched, key commits if any, and main themes. Do not dump the raw script output; condense it. If a section is empty, say nothing about it.
