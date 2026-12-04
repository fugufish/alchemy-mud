

<!-- maestro:begin v=0.2.0 h=4a0a21a6 rules=worktrees,mcp-over-bash,dispatch,routing,model-rotation,roles,testing,workflow,finish,tracker,task-tree,report-bug,ports,multiplexer (managed by /maestro:configure; edits inside are replaced) -->
## Working with Maestro

### Worktrees

Start every task, feature or bug in its own worktree with a controller session via `start_work` or `maestro start`. Do not work in the main checkout. Use `create_worktree` and `remove_worktree` to manage worktrees.

### MCP tools

Prefer Maestro MCP tools over Bash or the CLI: `start_work`, `create_worktree`, `remove_worktree` for worktrees; `dispatch`, `wait`, `answer`, `resume`, `stop`, `status` for runs; `issue_*` for issues; `ports` for ports. Fall back only when no MCP tool covers the job or the server is unavailable.

### Dispatch

From the worktree, call `dispatch`, then `wait` with pending run IDs until none remain. Use `inbox` and `answer` for questions, `send` for corrections, `resume` to continue, `stop` to end, and `status` and `costs` to inspect runs. Use native subagents only for read-only exploration under one minute.

### Routing

Omit `--tier` unless the plan names a tier or model, or to escalate after a weak result. Tag reviews `reviews: <run_id>` to prefer another runtime.

### Model rotation

Roles rotate across their configured models; do not pin `--model`. Billing mode shapes cost reports.

### Roles

Use this project's roles: `analyst`, `architect`, `dev`, `explorer`, `merge-queue`, `pm`, `po`, `qa`, `reviewer`, `tech-writer`, `triager`, `ux-designer`. Review each diff with `git diff` and the `reviewer` role.

### Testing

Run the full suite with `mix test`. Before the PR, dispatch `qa` on the cheapest cloud tier to run it once.

### Feature workflow

Use `/maestro:idea` → `/maestro:prd` → `/maestro:feature-start`; run `/maestro:ux-review` before the PRD.

### Finish

Use `/maestro:pull-request` (`pr_create`), then `pr_watch` and `pr_merge` with its gates. Notify the starter, then call `remove_worktree` on your own branch last.

### Tracker

Track tasks, bugs and features with `issue_create`, `issue_get`, `issue_search` and `issue_update` or `maestro issue`. Dispatch `triager` to file tickets; dispatch `pm` with `prioritise epic <ref>` for each ref in `needsPriority`.

### Task tree

For multi-step work, use `task_tree_create`, `task_add` and `task_update`.

### Maestro bugs

Report bugs in Maestro itself with `/maestro:report-bug` instead of the project tracker.

### Dynamic ports

Each worktree gets assigned ports for db, mud, web. In a worktree, read `<NAME>_PORT` from the environment or `.env.worktree` at the root. Never hard-code a default port. If a service has no assigned port, get one with the `ports` MCP tool or `maestro ports <service>` before starting it.

### Multiplexer

Worktrees open as `herdr` workspaces. Use the configured multiplexer only.
<!-- maestro:end -->
