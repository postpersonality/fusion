# Changelog

All notable changes to this project are documented here.
Format follows [Keep a Changelog](https://keepachangelog.com/en/1.1.0/); versions follow [SemVer](https://semver.org/).

## [Unreleased]

### Changed
- Participant adapter: OpenCode → Pi. `pi:<provider/id>[:thinking]` runs `pi -p` with the target
  repo as its working directory, the prompt on stdin, and a read-only tool allowlist
  (`--tools read,grep,find,ls`); `deepseek` is now an alias for `pi:$FUSION_MODEL_DEEPSEEK`.
- `opencode:<model>` and `oc:<model>` keep working as deprecated aliases (they run through Pi and
  say so on stderr), so rosters written for v0.1 still run.
- `RUN_ROOT` defaults to `$HOME/.fusion/runs` instead of the in-repo `.fusion/runs`, matching the
  Δ2 rule that run artifacts never live in the target repo.

### Added
- Exact-model guard before every Pi call. `pi --model` resolves fuzzily, so a missing id inside a
  provider silently becomes a nearer model and a consensus member would not be the model the
  roster names; an id absent from `pi --list-models` now fails as `not available exactly`.
- `tests/pi-adapter.sh`: offline Pi adapter tests driven by a stub `pi` — read-only allowlist and
  cwd, prompt on stdin, reject-before-any-call, thinking suffix, a missing `pi` CLI, error and
  empty answers, a 3-member run with its coverage denominator, sealed read-only drafts, write-leak
  detection, spike worktree.
- `install.sh` links the skill into `~/.pi/agent/skills` when Pi is the host, so Pi runs the
  playbook as `/skill:fusion`; the CLI checklist reports `pi` instead of `opencode`.
- CI runs the offline adapter tests and checks the Pi host link as well.
- A plan participant's Pi call carries an empty `--append-system-prompt`, which suppresses the
  host's global `APPEND_SYSTEM.md` addendum: a host-specific output-format demand cannot reshape a
  draft. Target-repo `AGENTS.md`/`CLAUDE.md` still load. Verified on a live model: the participant
  answered the task and reported only its read tools, with no host-specific demand. The agent
  directory's own context files, extensions and environment still reach a participant.

## [0.1.0] — 2026-06-15

First public cut. Experimental.

### Added
- `fusion.sh` harness: `fan` (parallel, write-guarded), `cross-verify` (structured idiot-test), `spike` (isolated git worktree), `collect`, `selftest`, `cleanup`.
- Host-agnostic adapters: `claude[:model]`, `codex`, `opencode:<model>`, `deepseek` — so an all-opencode roster (GLM + Kimi + DeepSeek) works with no Claude or Codex.
- `SKILL.md` playbook with a hard consensus gate (no majority override) and operator tie-break.
- `install.sh` for Claude Code and Codex; MIT license; design docs; a real run example.

### Known gaps
- ROI vs a single model is not yet measured (baseline A/B pending — see `docs/`).
- `SKILL.md` cross-verify quality varies by provider; treat a missing `VERDICT:` line as inconclusive.
