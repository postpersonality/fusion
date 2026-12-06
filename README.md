# fusion

[![CI](https://github.com/malakhov-dmitrii/fusion/actions/workflows/ci.yml/badge.svg)](https://github.com/malakhov-dmitrii/fusion/actions/workflows/ci.yml)
[![License: MIT](https://img.shields.io/badge/License-MIT-yellow.svg)](LICENSE)

**A multi-model consensus planner for coding agents.** Claude, Codex, and DeepSeek (or any models you reach through [Pi](https://pi.dev) — GLM, Kimi, MiniMax…) each draft a plan **independently**, cross-verify one another ("idiot-test"), and **must reach consensus** before a single plan is emitted. The output is a plan — fusion never touches your code.

> **Status: v0.1, experimental.** Participants dispatch through `claude`, `codex` and `pi`. The Pi adapter is verified on a live Mistral-hosted model — exact-model check, read-only tool allowlist (a participant asked to write a file reported that it had no write or shell tool, and the write guard stayed clean), prompt on stdin — and the full `/fusion` cycle runs end-to-end. Claude, Codex and the consensus mechanism are unchanged from v0.1. It's young — flags and ergonomics will change — but the core mechanism is the point, not a finished product.

## Why

One frontier model has one set of blind spots. Three different model *families*, forced to debate and agree, cover for each other — the "fusion beats frontier" idea, applied to planning instead of answers. fusion makes the disagreement explicit and refuses to emit a plan until the models actually converge (or escalates the fork to you).

This is not a marginal quality bump. A single agent routinely hallucinates specifics — a flag, an API, a cost number — believes its own fiction, and ships something that does not work. The cross-verify rotation and the hard consensus gate exist to catch exactly that. fusion's own design and plan (in [`docs/`](docs/design)) were built this way, and the process caught real errors a solo agent had already written down as fact: a fabricated cost figure, a transport that did not survive a spike, a "read-only writes" contradiction, a missing `.gitignore`. That gap — between a grounded plan and confident fiction — is the whole point.

## How it works

```
brief (raw repo context, not a Claude summary)
   │
   ▼
fan ──► claude   ┐
        codex    │ each drafts a full plan, independently, challenging
        deepseek ┘ "don't build it / simpler / depends on future / scenarios"
   │
   ▼
cross-verify  (rotation — nobody grades themselves)
   claude → codex's plan,  codex → deepseek's,  deepseek → claude's
   each re-checks every claim INSTRUMENTALLY (grep/read/counter-example)
   │
   ▼
consensus gate  (hard: all agree on material axes, no majority override)
   split survives → spike the assumption → re-discuss → operator breaks the tie
   │
   ▼
synthesize  → plan.md  (+ debate.md: who proposed what, how it resolved)
```

Two invariants make it trustworthy:
- **Hard consensus gate.** No plan is emitted until every available model agrees on the material axes (architecture, approach, key assumptions). A 2-of-3 majority never overrides a dissenter; an unresolved fork goes to you (`decision: operator_decision`), never silently averaged.
- **Write isolation.** Planning is read-only. A git guard snapshots your repo before and after every fan; if a model mutates a tracked file, the run stops (`write_leak: true`).

See a real run in [`examples/selftest-plan.md`](examples/selftest-plan.md).

## Quickstart

```bash
git clone https://github.com/malakhov-dmitrii/fusion fusion && cd fusion
./install.sh                 # detects Claude Code / Codex / Pi, links the skill
# authenticate the providers in your roster (below), then:
/fusion <task> --dir <path-to-your-repo>
```

## Installing with your coding agent

Point your agent at this and it can install fusion itself:

> Clone `https://github.com/malakhov-dmitrii/fusion`, run `./install.sh` from the repo root, then read `README.md` →
> "Providers & auth" and make sure the CLIs for my chosen roster are authenticated.
> Default roster is `claude codex deepseek`. Confirm `/fusion` is available and report back.

## Requirements & providers

You only need the CLIs for the models in your roster.

| Participant | CLI | Auth | Smoke test |
|---|---|---|---|
| Claude | [`claude`](https://docs.claude.com/claude-code) | Claude Code login or `ANTHROPIC_API_KEY` | `claude -p "say OK"` |
| Codex / GPT | [`codex`](https://developers.openai.com/codex/cli) | `codex login` (ChatGPT) or `OPENAI_API_KEY` | `codex exec "say OK"` |
| GLM / Kimi / DeepSeek / MiniMax… | [`pi`](https://pi.dev) | `pi auth login <provider>`, or the provider's own API key | `pi -p --model mistral/deepseek-v4-1-flash-1017 "say OK"` |

`git`, `bash`, `shasum` are assumed. If a participant's CLI is missing or unauthenticated, fusion drops it and runs `degraded` (and labels the output as such — it won't pretend two models are three).

## Models & rosters

Everything is configured by environment variables — no config files:

| Var | Meaning | Default |
|---|---|---|
| `FUSION_ROSTER` | participant list | `claude codex deepseek` |
| `FUSION_MODEL_DEEPSEEK` | exact Pi model id (`provider/id`, optional `:thinking`) for the `deepseek` alias | `opencode-go/deepseek-v4-pro` |
| `FUSION_MODEL_CLAUDE` | `--model` for `claude` | CLI default |
| `FUSION_TIMEOUT` | per-call timeout (s) | `300` |
| `FUSION_GUARD_REPO` | repo the write-guard watches | `$PWD` |
| `FUSION_SCRATCH` | scratch dir for model writes | `/tmp/fusion-scratch` |
| `FUSION_RUN_ROOT` | root for run artifacts (kept out of the target repo) | `$HOME/.fusion/runs` |

Set these in your shell profile (`~/.zshrc` / `~/.bashrc`) for a default roster, or prefix one run: `FUSION_ROSTER="…" /fusion …`.

A participant is `claude[:model]` · `codex` · `pi:<provider/id>[:thinking]` · `deepseek` (alias). The id must be exactly what `pi --list-models` prints, provider included: `pi --model` resolves fuzzily and would otherwise quietly run a model your roster never named. `opencode:<model>` and `oc:<model>` still run, as deprecated aliases for `pi:<model>`. So you can run a **fully Pi-only** ensemble of three different families:

```bash
pi --list-models                    # the exact ids your accounts expose
export FUSION_ROSTER="pi:opencode-go/deepseek-v4-pro pi:mistral/zai-glm-5-3 pi:litellm/deepseek/deepseek-v4-pro"
```

## Usage

```
/fusion <task> --dir <target-repo> [--depth lite|full]
```

Or drive the harness directly (no host needed):

```bash
bash skills/fusion/fusion.sh fan draft prompt.txt runs/r1 claude codex deepseek
bash skills/fusion/fusion.sh cross-verify codex runs/r1/draft/codex.md runs/r1
bash skills/fusion/fusion.sh collect runs/r1
bash skills/fusion/fusion.sh --help
```

Artifacts land in `${FUSION_RUN_ROOT:-$HOME/.fusion/runs}/<repo>-<timestamp>/` — deliberately outside the target repo, so a participant browsing the code cannot read its own or a sibling run's drafts: a `*-plan.md` (the consensus plan, with ranked assumptions and explicit operator-unknowns) and a `*-debate.md` (the trail).

## Works in Claude Code, Codex and Pi

The harness is plain bash + CLI adapters, so the orchestrator host is interchangeable. `install.sh` links the skill into `~/.claude/skills/` (Claude Code, invoked as `/fusion`), `~/.codex/skills/` (Codex reads `SKILL.md`) and/or `~/.pi/agent/skills/` (Pi, invoked as `/skill:fusion`). The only host-specific step is the operator interview — `AskUserQuestion` in Claude Code, a plain text question elsewhere (and Pi has no sub-agents, so `SKILL.md` runs each evidence gatherer through `fusion.sh fan`). A Pi participant's system prompt is not extended by the host's global `APPEND_SYSTEM.md` addendum, so a host-specific instruction cannot reshape a draft; the target repo's `AGENTS.md`/`CLAUDE.md` still load.

Claude Code can also load the repo as a plugin (the `.claude-plugin/plugin.json` manifest) via a plugin marketplace; the `install.sh` symlink is just the simplest path.

## Limitations (read these)

- **Plan-only.** fusion writes plans, never code. Hand the plan to an executor (e.g. `forge`, `improve execute`).
- **Batch, not interactive.** A full run is multiple models × rounds — expect minutes, not seconds.
- **Costs more than one model.** Several models × rounds — reach for it when being wrong is expensive (architecture, migrations, irreversible or hard-to-reverse calls), not for quick edits.
- **Provider drift.** CLI flags and quotas change. Codex in particular has a usage quota and a strict `config.toml` (a bad `service_tier` will break `codex exec`).

## Internals & design

The full design, the decision log, and the implementation plan (themselves produced and reviewed *through fusion*) live in [`docs/design/`](docs/design).

## License

MIT © Dmitrii Malakhov
