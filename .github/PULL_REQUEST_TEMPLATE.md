<!--
Open or align on an issue before sending behavioral or API pull requests.
Read REVIEW.md and .github/CONTRIBUTING.md alongside:
- https://github.com/libtmux/.github/blob/HEAD/AI_POLICY.md
- https://github.com/libtmux/.github/blob/HEAD/WRITING.md
Use N/A where a prompt does not apply (docs-only, lockfile bump, pure refactor).
-->

Closes #

### 1. Owner and boundary

- Rule changed and Swift target or type that owns it:
- Sibling entry points checked (subprocess/`ControlSession`, `LibTmux`/`LibTmuxMCP`/`TmuxWorkspace`, trait-off/`YAMLWorkspaces`, or `N/A`):
- Why this belongs here (owner fix, boundary adapter, or single-PR ownership transfer):

### 2. Failure before the fix (`N/A` for docs, lockfile bumps, or pure refactors)

- Baseline (`<base>` commit, or `<pre_fix_head>` SHA if fixing a defect introduced in this PR):
- Failing input or command and observed failure before the fix:

### 3. Verification and tool disclosure

- Checks run (plus production-only revert check for behavioral fixes, and `tmux -V` tested, or `N/A`):
- Capability or workaround files updated (`capabilities.json`, `Examples/`, or `None`):
- Tool use:
