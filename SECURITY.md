# Security

## Reporting

Found something? Open a [private security advisory](../../security/advisories/new), or email the maintainer listed in `git log`. Please don't file public issues for vulnerabilities.

## What fusion does and doesn't touch

- **No secrets are stored.** fusion shells out to `claude`, `codex`, and `pi`; authentication is entirely theirs (their login or `*_API_KEY` env). fusion never reads, writes, or logs credentials.
- **Planning is read-only.** During `fan`/`cross-verify`, a git guard snapshots the target repo before and after each call. If a tracked file changes, the run stops (`write_leak: true`). A Pi participant is started with a read-only tool allowlist (`--tools read,grep,find,ls`), no MCP tools and an ephemeral session, so `bash`/`edit`/`write` and extension tools are never declared either.
- **Participants are not steered by the host.** A Pi participant gets an empty `--append-system-prompt`, which suppresses the host's global `APPEND_SYSTEM.md` addendum, so a host-specific instruction cannot reshape a draft. The target repo's `AGENTS.md`/`CLAUDE.md` still load. Limits: the agent directory's own `AGENTS.md`/`CLAUDE.md`, extensions and the host's usual environment still reach a participant — this is instruction hygiene, not a sandbox.
- **Spikes are isolated.** `spike` runs in a throwaway `git worktree` that is always removed; write access is confined to that worktree, never your working tree.
- **Prompts include repo content.** The brief sends real file excerpts to the model providers in your roster. Don't point fusion at a repo whose contents you can't send to those providers, and review your roster before running on sensitive code.
