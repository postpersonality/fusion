#!/usr/bin/env bash
# tests/pi-adapter.sh — offline tests for the pi participant adapter. No model calls, no network.
#
# A stub `pi` earlier in PATH stands in for the CLI: it answers --list-models from a tiny fake
# catalog, and on a real call records argv, cwd and stdin. A throwaway git repo is the target,
# so the write-guard, the seal, the rotation and the spike worktree are exercised for real.
set -uo pipefail

HERE="$(cd "$(dirname "$0")" && pwd)"
SH="$(cd "$HERE/.." && pwd)/skills/fusion/fusion.sh"
[ -f "$SH" ] || { echo "error: $SH not found" >&2; exit 1; }

TMP="$(mktemp -d "${TMPDIR:-/tmp}/fusion-pi-test-XXXXXX")"
fails=0
cleanup() { chmod -R u+w "$TMP" 2>/dev/null; rm -rf "$TMP"; }
trap cleanup EXIT

ok()  { printf 'ok   %s\n' "$1"; }
bad() { printf 'FAIL %s\n' "$1"; fails=$((fails + 1)); }
is()  { if [ "$2" = "$3" ]; then ok "$1"; else bad "$1 (got: $2)"; fi; }
has() { case "$2" in *"$3"*) ok "$1" ;; *) bad "$1 (missing: $3)" ;; esac; }
hasnt() { case "$2" in *"$3"*) bad "$1 (unexpected: $3)" ;; *) ok "$1" ;; esac; }

# --- fixture: stub pi -------------------------------------------------------
BIN="$TMP/bin"; mkdir -p "$BIN"
cat >"$BIN/pi" <<'STUB'
#!/usr/bin/env bash
# Stand-in for the pi CLI. --list-models walks the fake catalog before any logging, so a
# rejected model leaves no call record at all.
set -u
case " $* " in
  *" --list-models "*)
    printf 'provider  model  context  max-out  thinking  images\n'
    printf 'stub      ok     1K       1K       no        no\n'
    exit 0 ;;
esac
if [ -n "${STUB_LOG:-}" ]; then
  {
    printf 'ARGV:'; printf ' %s' "$@"; printf '\n'
    printf 'PWD: %s\n' "$(pwd)"
    printf 'STDIN:\n'
    cat
    printf 'STDIN-END\n'
  } >>"$STUB_LOG"
else
  cat >/dev/null
fi
[ "${STUB_WRITE:-0}" = 1 ] && printf 'written by stub\n' >>"$(pwd)/tracked.txt"
[ "${STUB_FAIL:-0}" = 1 ] && exit 1
[ "${STUB_EMPTY:-0}" = 1 ] && exit 0
printf 'draft from stub\n\nVERDICT: verified (blockers=0)\n'
STUB
chmod +x "$BIN/pi"

# --- fixture: target repo ---------------------------------------------------
REPO="$TMP/repo"; mkdir -p "$REPO"
git -C "$REPO" init -q
printf 'tracked\n' >"$REPO/tracked.txt"
git -C "$REPO" -c user.email=t@example.com -c user.name=t add -A
git -C "$REPO" -c user.email=t@example.com -c user.name=t commit -qm init
REPO="$(cd "$REPO" && pwd -P)"

export PATH="$BIN:$PATH"
export FUSION_GUARD_REPO="$REPO" FUSION_SCRATCH="$TMP/scratch" FUSION_TIMEOUT=30 FUSION_RUN_ROOT="$TMP/runs"
unset FUSION_MODEL_DEEPSEEK 2>/dev/null || true

argv() { grep -m1 '^ARGV:' "$1" 2>/dev/null | sed 's/^ARGV:/ /;s/$/ /'; }
cwd_of() { grep -m1 '^PWD:' "$1" 2>/dev/null | sed 's/^PWD: //'; }

printf '\n== selftest: read-only allowlist, cwd=repo, prompt on stdin ==\n'
L="$TMP/l1"; out="$(STUB_LOG="$L" bash "$SH" selftest pi:stub/ok 2>&1)"
has "selftest pi:stub/ok passes" "$out" "PASS"
a="$(argv "$L")"
for f in '-p' '--no-session' '--no-skills' '--no-prompt-templates' '--no-mcp' '-na' \
         '--tools read,grep,find,ls' '--model stub/ok'; do
  has "argv carries $f" "$a" " $f "
done
is "participant cwd is the target repo" "$(cwd_of "$L")" "$REPO"
has "prompt was fed on stdin" "$(cat "$L" 2>/dev/null)" "Reply with exactly: OK"
has "host addendum suppressed with an empty append" "$a" " --append-system-prompt  "
hasnt "repo context files stay enabled" "$a" "--no-context-files"

printf '\n== exact-model guard: no fuzzy substitution ==\n'
L="$TMP/l2"; rm -f "$L"
out="$(STUB_LOG="$L" bash "$SH" selftest pi:stub/missing 2>&1)"
has "selftest pi:stub/missing fails" "$out" "FAIL"
if [ -s "$L" ]; then bad "rejected model still invoked pi"; else ok "rejected model never invoked pi"; fi
L="$TMP/l2b"; out="$(STUB_LOG="$L" bash "$SH" selftest pi:ok 2>&1)"
has "bare id without provider is rejected" "$out" "FAIL"

printf '\n== thinking suffix is passed through, checked without it ==\n'
L="$TMP/l3"; out="$(STUB_LOG="$L" bash "$SH" selftest pi:stub/ok:high 2>&1)"
has "selftest pi:stub/ok:high passes" "$out" "PASS"
has "argv keeps the thinking suffix" "$(argv "$L")" " --model stub/ok:high "

printf '\n== a pi error or an empty answer is not a success ==\n'
out="$(STUB_FAIL=1 bash "$SH" selftest pi:stub/ok 2>&1)"
has "nonzero pi exit fails selftest" "$out" "FAIL"
out="$(STUB_EMPTY=1 bash "$SH" selftest pi:stub/ok 2>&1)"
has "empty pi answer fails selftest" "$out" "FAIL"
out="$(PATH=/usr/bin:/bin bash "$SH" selftest pi:stub/ok 2>&1)"
has "missing pi CLI fails selftest" "$out" "FAIL"
err="$(PATH=/usr/bin:/bin bash "$SH" _run pi:stub/ok "$TMP/p.txt" 2>&1 >/dev/null)"; rc=$?
is "missing pi CLI exit code is distinct" "$rc" "95"
has "missing pi CLI explains itself on stderr" "$err" "CLI not installed"

printf '\n== consensus pipeline: pi + deepseek + deprecated oc alias ==\n'
RUN="$TMP/run"; mkdir -p "$RUN"; printf 'draft a plan\n' >"$RUN/p.txt"
L="$TMP/l4"
STUB_LOG="$L" FUSION_MODEL_DEEPSEEK=stub/ok bash "$SH" fan draft "$RUN/p.txt" "$RUN" \
  pi:stub/ok deepseek opencode:stub/ok >/dev/null 2>"$TMP/fan.err"
is "fan exit code" "$?" "0"
sj="$(cat "$RUN/status.json")"
has "write_leak false" "$sj" '"write_leak":false'
has "coverage requested=3 ok=3" "$sj" '"coverage":{"requested":3,"ok":3,"timeout":0,"error":0,"degraded":false}'
is "SEALED.manifest has one line per draft" "$(wc -l <"$RUN/draft/SEALED.manifest" | tr -d ' ')" "3"
for f in pi_stub_ok deepseek opencode_stub_ok; do
  if [ -w "$RUN/draft/$f.md" ]; then bad "draft $f.md still writable after seal"; else ok "draft $f.md sealed read-only"; fi
done
has "opencode: alias warns it is deprecated" "$(cat "$RUN/draft/opencode_stub_ok.err")" "deprecated"
has "deepseek alias ran the overridden model" "$(argv "$L")" " --model stub/ok "

L="$TMP/l5"
STUB_LOG="$L" bash "$SH" cross-verify pi:stub/ok "$RUN/draft/deepseek.md" "$RUN" >/dev/null 2>&1
is "cross-verify exit" "$?" "0"
is "cross-verify exit file" "$(cat "$RUN/cross/pi_stub_ok-on-deepseek.exit")" "0"
is "cross verdict is the last line" \
  "$(tail -n 1 "$RUN/cross/pi_stub_ok-on-deepseek.md")" "VERDICT: verified (blockers=0)"
has "verifier saw the plan" "$(cat "$L")" "--- ПЛАН: ---"
bash "$SH" collect "$RUN" >/dev/null 2>&1
has "collect carries the denominator" "$(cat "$RUN/aggregate.md")" '"requested":3'

printf '\n== write-guard still stops a participant that writes ==\n'
out="$(STUB_WRITE=1 bash "$SH" fan leak "$RUN/p.txt" "$RUN" pi:stub/ok 2>&1)"; rc=$?
is "leak fan exit" "$rc" "3"
has "status.json records the leak" "$(cat "$RUN/status.json")" '"write_leak":true'
git -C "$REPO" checkout -- tracked.txt 2>/dev/null || true

printf '\n== spike: write-enabled, isolated worktree, removed afterwards ==\n'
L="$TMP/l6"; out="$(STUB_LOG="$L" bash "$SH" spike "assert the stub runs" "$RUN" pi:stub/ok 2>&1)"
has "spike prints a VERDICT line" "$out" "VERDICT:"
hasnt "spike does not restrict tools" "$(argv "$L")" "--tools"
case "$(cwd_of "$L")" in
  "$REPO") bad "spike ran in the target repo instead of a worktree" ;;
  *fusion-spike*) ok "spike ran in a throwaway worktree" ;;
  *) bad "spike cwd unexpected: $(cwd_of "$L")" ;;
esac
is "worktree removed after the spike" "$(git -C "$REPO" worktree list | wc -l | tr -d ' ')" "1"

printf '\n== harness hygiene ==\n'
bash -n "$SH" 2>/dev/null && ok "bash -n" || bad "bash -n"
usage="$(bash "$SH" --help 2>&1)"
has "usage lists fan" "$usage" "fan <role>"
has "usage documents the pi grammar" "$usage" "pi:<provider/id>"

printf '\n'
if [ "$fails" -eq 0 ]; then echo "PASS — all pi adapter checks"; exit 0; fi
echo "FAIL — $fails check(s) failed"; exit 1
