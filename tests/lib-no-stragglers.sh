# Sourced by the tests that start long-lived stand-ins (inplace-harness.sh, capped-run, multi-account). A test must leave nothing alive:
# a child of a killed parent is re-parented to init and runs out its whole sleep, and `scripts/run-all-suites.sh` lists it as a leftover.
# Every process the test starts inherits KIT_TEST_STRAGGLER_MARK; assert_no_stragglers (called at the END of the test's EXIT cleanup, after
# its own kills) waits for those processes to be gone, and fails the test, naming them, when one stays. It ends none itself.
KIT_TEST_STRAGGLER_MARK="$$-$RANDOM$RANDOM"; export KIT_TEST_STRAGGLER_MARK
straggler_pids() {  # the live, non-zombie processes that carry the mark, minus this shell (the list is read to its end first: the grep that makes it carries the mark too)
  local found f p
  [ -r /proc/self/environ ] || return 0
  found="$(grep -alzsx -- "KIT_TEST_STRAGGLER_MARK=$KIT_TEST_STRAGGLER_MARK" /proc/[0-9]*/environ 2>/dev/null | tr '\0' '\n')"
  while IFS= read -r f; do
    p="${f#/proc/}"; p="${p%/environ}"
    case "$p" in ''|*[!0-9]*|"$$") continue ;; esac
    [ -r "/proc/$p/cmdline" ] || continue
    printf '%s\n' "$p"
  done <<< "$found"
}
reap_stragglers() {  # KILL, by pid, every process that carries the mark (exactly what this test started, however it was orphaned); for a harness that cannot know each parent
  local q; for q in $(straggler_pids); do kill -KILL "$q" 2>/dev/null || true; done
}
check_stragglers() {  # waits for the processes to be gone (an event, with a safety count of 10 s); returns 1 after printing the FAIL line when any remain
  local left i=0 p out=""
  left="$(straggler_pids)"
  while [ -n "$left" ] && [ "$i" -lt 100 ]; do sleep 0.1; i=$((i+1)); left="$(straggler_pids)"; done
  [ -n "$left" ] || return 0
  for p in $left; do out="$out [$p ppid=$(ps -o ppid= -p "$p" 2>/dev/null | tr -d ' ') (parent: $(tr "\0" " " < "/proc/$(ps -o ppid= -p "$p" 2>/dev/null | tr -d ' ')/cmdline" 2>/dev/null | cut -c1-60)): $(tr '\0' ' ' < "/proc/$p/cmdline" 2>/dev/null | cut -c1-80)]"; done
  echo "FAIL stragglers: processes this test started are still alive after its cleanup:$out"
  return 1
}
assert_no_stragglers() { check_stragglers || exit 1; }   # for a test with its own cleanup trap: fail the test, ending nothing
