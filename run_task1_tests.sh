#!/usr/bin/env bash
set -a
[ -f .env.worktree ] && . ./.env.worktree
set +a
exec mix test "$@"
