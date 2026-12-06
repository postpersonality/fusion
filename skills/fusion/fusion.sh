#!/usr/bin/env bash
# fusion.sh — minimal multi-model fan-out harness (v1).
# Dumb pipe: fan / cross-verify / collect / cleanup. Orchestrator (any host) lives outside this script.
#
# A participant is "<kind>[:<model>]":
#   claude[:<model>]              -> claude -p [--model <model>]
#   codex                         -> codex exec --sandbox read-only   (model via ~/.codex/config.toml)
#   pi:<provider/id>[:<thinking>] -> pi -p --model <provider/id>[:<thinking>]  (read-only tool allowlist)
#   deepseek                      -> alias for pi:$FUSION_MODEL_DEEPSEEK (opencode-go/deepseek-v4-pro)
#   opencode:<model>, oc:<model>  -> deprecated aliases for pi:<model> (run through pi, note on stderr)
# Rosters are just participant lists, e.g.:
#   mixed:   claude codex deepseek
#   pi-only: pi:opencode-go/deepseek-v4-pro pi:mistral/zai-glm-5-3 pi:litellm/deepseek/deepseek-v4-pro
# ponytail: status.json built with printf, not jq — fine for v1.
set -uo pipefail

RUN_ROOT="${FUSION_RUN_ROOT:-$HOME/.fusion/runs}"
TIMEOUT="${FUSION_TIMEOUT:-300}"
SCRATCH="${FUSION_SCRATCH:-/tmp/fusion-scratch}"

_slug() { printf '%s' "$1" | tr '/:' '__'; }   # participant -> safe filename

# Exact-model guard before any pi call.
# `pi --model` resolves with fuzzy=true (dist/core/model-resolver.js: resolveCliModel), so an id
# that is missing inside a provider silently becomes a NEARER model (e.g. opencode-go/glm-5 ->
# glm-5.3-flash). A consensus member would then be a different model than the roster names, with
# no warning. Require a literal provider/id row from the catalog first.
_pi_check() {
  local base="$1"
  case "${base##*:}" in off|minimal|low|medium|high|xhigh|max) base="${base%:*}" ;; esac
  command -v pi >/dev/null 2>&1 || { echo "pi: CLI not installed (a pi participant needs it)" >&2; return 95; }
  case "$base" in */*) ;; *) echo "pi: model must be provider/id: '$base' (see: pi --list-models)" >&2; return 96 ;; esac
  pi --list-models "${base#*/}" </dev/null 2>/dev/null \
    | awk -v p="${base%%/*}" -v id="${base#*/}" '$1==p && $2==id {f=1} END {exit !f}' \
    || { echo "pi: model not available exactly: '$base' (see: pi --list-models)" >&2; return 96; }
}

# _run <participant> <promptfile>  — dispatch one model call, answer to stdout.
# Δ2 isolation (corrected): a drafter NEEDS live repo read-access to go read the code it
# wants — the brief can't pre-include everything. So every participant runs WITH the repo as
# its working dir (claude/codex inherit cwd=repo; pi runs with cwd=$repo). Isolation is
# achieved instead by keeping run ARTIFACTS OUT of the repo working tree (the orchestrator
# sets RUN to an out-of-repo private root, e.g. ~/.fusion/runs/$TS): a participant browsing
# the repo sees all the code but NO run's drafts — not its own (blind-first) and not a
# concurrent sibling fusion's (no cross-run echo as fake corroboration). NOTE: this removes
# the accidental-exploration vector; a model already holding an absolute path to a sibling
# run could still read it. Hard guarantee = sandbox-exec/containers (deferred).
_run() {
  local participant="$1" pfile="$2"
  local kind="${participant%%:*}" model=""
  [ "$participant" != "$kind" ] && model="${participant#*:}"
  local prompt; prompt="$(cat "$pfile")"
  local repo="${FUSION_GUARD_REPO:-$PWD}"
  case "$kind" in
    claude)   claude -p ${FUSION_CLAUDE_EFFORT:+--effort "$FUSION_CLAUDE_EFFORT"} ${model:+--model "$model"} "$prompt" </dev/null ;;
    codex)    codex exec --sandbox read-only --skip-git-repo-check "$prompt" </dev/null ;;
    deepseek|pi|opencode|oc)
              [ "$kind" = deepseek ] && model="${FUSION_MODEL_DEEPSEEK:-opencode-go/deepseek-v4-pro}"
              case "$kind" in opencode|oc) echo "note: '$kind:' is deprecated, runs through pi" >&2 ;; esac
              [ -n "$model" ] || { echo "pi participant needs a model: pi:<provider/id>[:thinking]" >&2; return 98; }
              _pi_check "$model" || return $?
              # read-only planning: an allowlist of read tools replaces the built-ins, so bash/edit/
              # write/codemode and extension tools are never declared; --no-mcp drops MCP tools too.
              # --no-session keeps run turns out of the user's session store (no --continue pickup);
              # --no-skills/--no-prompt-templates prevent the fusion skill from being loaded inside a
              # participant (recursion); -na ignores trust-gated project-local resources. The prompt
              # goes on stdin, so a brief larger than the argc limit still works.
              # An empty --append-system-prompt is the one supported per-invocation way to skip the
              # discovered agent-dir APPEND_SYSTEM.md: a host's global addendum would otherwise steer
              # every draft (observed: a participant answered a host-specific output-format demand).
              # The target repo's AGENTS.md/CLAUDE.md still load — repo instructions are wanted.
              ( cd "$repo" || exit 97
                exec pi -p --no-session --no-skills --no-prompt-templates --no-mcp -na \
                  --tools read,grep,find,ls --append-system-prompt '' --model "$model" ) <"$pfile" ;;
    *) echo "unknown participant kind: $kind" >&2; return 99 ;;
  esac
}

# signature of target repo's tracked state — detect write-leaks from participants
_repo_sig() { git -C "${FUSION_GUARD_REPO:-$PWD}" status --porcelain 2>/dev/null | shasum | awk '{print $1}'; }

# fan <role> <promptfile> <dir> <participant...>  — parallel, write-guarded, status.json
cmd_fan() {
  local role="$1" prompt="$2" dir="$3"; shift 3
  mkdir -p "$dir/$role" "$SCRATCH"
  local sig_before sig_after leak=false p slug
  sig_before="$(_repo_sig)"
  for p in "$@"; do
    slug="$(_slug "$p")"
    ( timeout "$TIMEOUT" bash "$0" _run "$p" "$prompt" \
        >"$dir/$role/$slug.md" 2>"$dir/$role/$slug.err"
      echo "$?" >"$dir/$role/$slug.exit" ) &
  done
  wait
  # Δ2 seal-before-share: the instant the round ends, freeze each draft (read-only + a shasum
  # manifest) BEFORE any later stage can show it to another participant — a tamper-evident
  # record that no draft was revised after glimpsing a sibling's.
  : >"$dir/$role/SEALED.manifest"
  for p in "$@"; do
    slug="$(_slug "$p")"
    [ -f "$dir/$role/$slug.md" ] || continue
    shasum "$dir/$role/$slug.md" >>"$dir/$role/SEALED.manifest" 2>/dev/null || true
    chmod a-w "$dir/$role/$slug.md" 2>/dev/null || true
  done
  sig_after="$(_repo_sig)"
  if [ "$sig_before" != "$sig_after" ]; then
    leak=true
    echo "WRITE-LEAK: target repo mutated during fan — a participant wrote tracked files" >&2
  fi
  _status "$dir" "$role" "$leak" "$@"
  [ "$leak" = true ] && return 3 || return 0
}

# cross-verify <verifier-participant> <target-plan-file> <dir> — idiot-test one plan
cmd_cross_verify() {
  local verifier="$1" target="$2" dir="$3"
  mkdir -p "$dir/cross"
  local vslug; vslug="$(_slug "$verifier")"
  local base; base="$(basename "$target" .md)"
  local pf="$dir/cross/prompt-$vslug-on-$base.txt"
  {
    echo "Ты — кросс-верификатор. Автор плана ниже НЕКОМПЕТЕНТЕН: перепроверь ИНСТРУМЕНТАЛЬНО"
    echo "(grep/read/контрпример, не «перечитал и согласен»). Оси проверки:"
    echo "correctness · completeness · assumptions · contradictions · missed-risks."
    echo "Формат КАЖДОЙ находки ровно: [BLOCKER|MAJOR|MINOR] <axis> @<секция> — <суть> — <пруф>."
    echo "Последняя строка ровно: VERDICT: verified|issues-found|blocked (blockers=<N>)."
    echo "--- ПЛАН: ---"
    cat "$target"
  } >"$pf"
  ( timeout "$TIMEOUT" bash "$0" _run "$verifier" "$pf" \
      >"$dir/cross/$vslug-on-$base.md" 2>"$dir/cross/$vslug-on-$base.err"
    echo "$?" >"$dir/cross/$vslug-on-$base.exit" )
}

# collect <run-dir> — concat artifacts into aggregate.md
cmd_collect() {
  local dir="$1" out="$1/aggregate.md" f n
  n="$(ls "$dir"/*/*.md 2>/dev/null | wc -l | tr -d ' ')"
  { echo "# Aggregate — $dir"
    echo "coverage: $n artifact(s) included$([ -f "$dir/status.json" ] && printf ' · status.json: %s' "$(grep -o '"coverage":{[^}]*}' "$dir/status.json" 2>/dev/null)")"
    echo
    for f in "$dir"/*/*.md; do
      [ -f "$f" ] || continue
      echo "## $f"; echo '```'; cat "$f"; echo '```'; echo
    done
  } >"$out"
  echo "$out"
}

# cleanup [--all] — remove orphan fusion worktrees + scratch
cmd_cleanup() {
  git worktree list 2>/dev/null | awk '/fusion-spike/{print $1}' | while read -r w; do
    git worktree remove --force "$w" 2>/dev/null || true
  done
  rm -rf "$SCRATCH" 2>/dev/null || true
  echo "cleanup done"
}

# spike <hypothesis> <dir> [participant]  — test an assumption in a throwaway git worktree
# (write-enabled but isolated; the worktree is always removed). Prints a VERDICT line.
cmd_spike() {
  local hyp="$1" dir="$2" participant="${3:-deepseek}"
  mkdir -p "$dir/spikes"
  local slug; slug="$(printf '%s' "$hyp" | tr -c 'a-zA-Z0-9' '_' | cut -c1-48)"
  local out="$dir/spikes/$slug.md" repo wt rc
  repo="$(git -C "${FUSION_GUARD_REPO:-$PWD}" rev-parse --show-toplevel 2>/dev/null || true)"
  wt="$(mktemp -d "${TMPDIR:-/tmp}/fusion-spike-XXXXXX")"
  [ -n "$repo" ] && git -C "$repo" worktree add --detach -q "$wt" HEAD 2>/dev/null || true
  local prompt="Проверь гипотезу ИНСТРУМЕНТАЛЬНО в этой изолированной рабочей копии (можно создавать throwaway-код, запускать команды). Гипотеза: $hyp. Последняя строка ровно: VERDICT: confirmed|refuted|inconclusive — <evidence>."
  local kind="${participant%%:*}" model="" m
  [ "$participant" != "$kind" ] && model="${participant#*:}"
  ( cd "$wt" || exit 97
    case "$kind" in
      claude)      timeout "$TIMEOUT" claude -p ${model:+--model "$model"} "$prompt" ;;
      codex)       timeout "$TIMEOUT" codex exec --sandbox workspace-write "$prompt" ;;
      deepseek|pi|opencode|oc)
        m="$model"; [ "$kind" = deepseek ] && m="${FUSION_MODEL_DEEPSEEK:-opencode-go/deepseek-v4-pro}"
        [ -n "$m" ] || { echo "spike: pi participant needs a model: pi:<provider/id>" >&2; exit 98; }
        _pi_check "$m" || exit $?
        # write-enabled on purpose: the spike owns a throwaway worktree, and tools stay default.
        timeout "$TIMEOUT" pi -p --no-session --no-skills --no-prompt-templates --no-mcp -na \
          --model "$m" <<<"$prompt" ;;
      *) echo "spike: unknown participant $participant" >&2; exit 99 ;;
    esac
  ) >"$out" 2>"$dir/spikes/$slug.err"; rc=$?
  echo "$rc" >"$dir/spikes/$slug.exit"
  [ -n "$repo" ] && git -C "$repo" worktree remove --force "$wt" 2>/dev/null || true
  rm -rf "$wt"
  grep -E '^VERDICT:' "$out" 2>/dev/null || echo "VERDICT: inconclusive — no verdict line (exit $rc)"
}

# selftest [participant]  — cleanup + a trivial fan smoke; prints PASS/FAIL, exit 0 on PASS
cmd_selftest() {
  local participant="${1:-codex}" dir
  dir="$(mktemp -d "${TMPDIR:-/tmp}/fusion-selftest-XXXXXX")"
  cmd_cleanup >/dev/null 2>&1 || true
  printf 'Reply with exactly: OK\n' >"$dir/p.txt"
  cmd_fan selftest "$dir/p.txt" "$dir" "$participant" >/dev/null 2>&1 || true
  local slug ex bytes; slug="$(_slug "$participant")"
  ex="$(cat "$dir/selftest/$slug.exit" 2>/dev/null || echo 99)"
  bytes="$(wc -c <"$dir/selftest/$slug.md" 2>/dev/null || echo 0)"
  rm -rf "$dir"
  if [ "$ex" = 0 ] && [ "${bytes:-0}" -gt 0 ]; then
    echo "PASS — $participant: exit 0, ${bytes} bytes"; return 0
  fi
  echo "FAIL — $participant: exit $ex, ${bytes} bytes"; return 1
}

_usage() {
  cat <<'USAGE'
fusion.sh — minimal multi-model fan-out harness

  fan <role> <promptfile> <dir> <participant...>   run participants in parallel (write-guarded)
  cross-verify <verifier> <target-plan> <dir>      idiot-test one plan
  spike <hypothesis> <dir> [participant]           test an assumption in a throwaway worktree
  collect <dir>                                    concat run artifacts into aggregate.md
  selftest [participant]                           smoke the harness; PASS/FAIL
  cleanup                                          remove orphan worktrees + scratch

  participant = claude[:model] | codex | pi:<provider/id>[:thinking] | deepseek
                (opencode:<model> and oc:<model> still work — deprecated aliases for pi:<model>)
USAGE
}

# _status <dir> <role> <leak> <participant...>
# Coverage-denominator discipline: status.json carries a `coverage` block so no consumer can
# read "ok" without "requested". `degraded` is computed mechanically (ok<2 families = not a
# real fusion). A bare ok-count is never quotable; it always travels with its denominator.
_status() {
  local dir="$1" role="$2" leak="${3:-false}"; shift 3
  local sf="$dir/status.json" p slug ex st first=1
  local requested=$# ok=0 timeout=0 error=0 degraded
  { printf '{"run_dir":"%s","role":"%s","write_leak":%s,"participants":{' "$dir" "$role" "$leak"
    for p in "$@"; do
      slug="$(_slug "$p")"
      ex="$(cat "$dir/$role/$slug.exit" 2>/dev/null || echo 99)"
      case "$ex" in 0) st=ok; ok=$((ok+1)) ;; 124) st=timeout; timeout=$((timeout+1)) ;; *) st=error; error=$((error+1)) ;; esac
      [ $first -eq 1 ] || printf ','; first=0
      printf '"%s":{"exit":%s,"status":"%s"}' "$p" "$ex" "$st"
    done
    [ "$ok" -lt 2 ] && degraded=true || degraded=false
    printf '},"coverage":{"requested":%d,"ok":%d,"timeout":%d,"error":%d,"degraded":%s}}' \
      "$requested" "$ok" "$timeout" "$error" "$degraded"
  } >"$sf"
  cat "$sf"
}

main() {
  local cmd="${1:-help}"; shift || true
  case "$cmd" in
    _run)         _run "$@" ;;
    fan)          cmd_fan "$@" ;;
    cross-verify) cmd_cross_verify "$@" ;;
    spike)        cmd_spike "$@" ;;
    collect)      cmd_collect "$@" ;;
    selftest)     cmd_selftest "$@" ;;
    cleanup)      cmd_cleanup "$@" ;;
    help|-h|--help) _usage ;;
    *) _usage >&2; exit 1 ;;
  esac
}
main "$@"
