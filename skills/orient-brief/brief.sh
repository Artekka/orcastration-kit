#!/usr/bin/env bash
# What `/orcastration-kit:orient-brief <ROW>` injects into the skill text before the session reads it:
# the row's brief and the board's live ORCHESTRATOR ACTIVE section. ALWAYS exits 0, because the skill
# loader aborts the whole skill on a non-zero exit; every failure prints a NO BRIEF / NO BANNER /
# FETCH FAILED line the session can act on instead.
# Accepted residual: the loader pastes the row into the injected command as text, so a row id holding a
# single quote could break out of its quoting before this script runs. Only the seat mints row ids, and
# the skill's `allowed-tools` makes any extra subcommand fail the permission check.
# Usage (by the skill): bash brief.sh [--read] <ROW>     Env: BRIEF_BRANCH overrides the default branch.
#   --read   the reader's start (orient-read): the brief is the CONTRACT, so a file that holds a builder's result
#            (a RULER line, a gate line, a verdict line) is REFUSED and none of it is printed.
#   --check <ROW>   the seat's hand-off check before a sha goes to a reader: same rule; exit 0 clean, 1 a result
#            line (file:line and its KIND printed, never its text), 2 no brief or a bad row.
#   --evidence-dir <ROW>   print the directory a verdict for this row is WRITTEN to: the "evidence dir:" key of the
#            project's ORCHESTRATION.md (kit default when absent), <row>/<YYYY>/<Month> filled in, trailing slash.
#            With the team key `work_layout: enforced`, a missing key or one equal to the kit default means the project's work folder (rows/<row>).
#   --verdict <ROW> <sha>  look for verdict-<first 12 of sha>.md under the SAME rule (dated parts globbed): exit 0 and
#            the path, 1 none (names the pattern and the host searched), 2 usage. One rule for the write and the look.
# The refusal prints only the file, the line number and the kind (ruler, verdict, gate, precheck, tests): a
# reader never sees the result it was kept from. A result line starts a line, after optional spaces and markdown
# marks (- * > # |), with RULER, VERDICT:, GATE GREEN/RED, PRECHECK GREEN/RED/INCOMPLETE, Tests N passed or
# Test Files N passed, in any case. A backtick-led line (a quoted output spec), a sentence that quotes a verdict and a format line
# (a VERDICT line whose whole result words are two or more, joined by "or", "/" or a comma: "Verdict: PASS (...) or DEVIATES (...)") pass on purpose. Builder evidence goes in <ROW>.evidence.md, a file this script never prints.
# Only --check, --evidence-dir and --verdict exit non-zero (2 on a bad row); the injected modes always exit 0.
mode=inject
case "${1:-}" in --read) mode=read; shift ;; --check) mode=check; shift ;; --evidence-dir) mode=evdir; shift ;; --verdict) mode=verdict; shift ;; esac
row="${1:-}"
# 0 = the injected modes (the loader drops the skill on a non-zero exit); 2 = the plain-command modes
fail_rc=0; [ "$mode" != inject ] && [ "$mode" != read ] && fail_rc=2
# The two PATH modes (--evidence-dir, --verdict) are called as E=$(brief.sh --evidence-dir R): a refusal sentence on stdout would become a
# folder name. Their refusal and usage text goes to stderr; stdout stays empty; the exit codes stay.
refuse() { if [ "$mode" = evdir ] || [ "$mode" = verdict ]; then echo "$1" >&2; else echo "$1"; fi; }
if ! [[ "$row" =~ ^[A-Za-z0-9][A-Za-z0-9._-]*$ ]]; then
  refuse "NO BRIEF: bad or missing row id (usage: /orcastration-kit:orient-brief <ROW>); tell the seat and fall back to /orcastration-kit:orient"
  exit "$fail_rc"
fi
if ! git rev-parse --git-dir >/dev/null 2>&1; then
  refuse "NO BRIEF: not inside a git repository; start the session in the project and run it again"
  exit "$fail_rc"
fi

if [ "$mode" = evdir ] || [ "$mode" = verdict ]; then
  # The "evidence dir:" key, from origin's copy of ORCHESTRATION.md else this checkout's, no fetch (a plain lookup).
  ob="${BRIEF_BRANCH:-$(git symbolic-ref -q --short refs/remotes/origin/HEAD 2>/dev/null | sed 's#^origin/##')}"; ob="${ob:-main}"
  orch="docs/orchestration/ORCHESTRATION.md"
  otext="$(git show "origin/$ob:$orch" 2>/dev/null || cat "$orch" 2>/dev/null)"
  evkey="$(printf '%s\n' "$otext" | sed -nE 's/^evidence dir:[[:space:]]*//p' | head -1 | sed -E 's/ {2,}.*//; s/ \(.*//; s/[[:space:]]+$//; s/^`//; s/`$//')"
  # The project's work folder (team key `work_layout: enforced`, default off, read from the same ORCHESTRATION.md text). With the key on, an
  # "evidence dir:" that is missing or IS the kit default (compared after ~, $HOME and ${HOME} are expanded, spaces and backticks cut,
  # trailing slashes dropped, <ROW> = <row>) counts as unset: the row folder is the helper's (work_find: the new folder, else the OLD scratch
  # folder of a row in flight, else the new one). Any other value wins as today. No lib-work.sh near this script (a project-local copy of
  # the skill) or any failure of the helper: today's rule, never an error.
  defkey='~/.orcastration-kit/scratch/<YYYY>/<Month>/<row>/'; wl_dir=""; wl_new=""
  kit_scripts="$(cd "$(dirname "${BASH_SOURCE[0]}")/../../scripts" 2>/dev/null && pwd -P)"
  for lib in "$kit_scripts/lib-work.sh" "${CLAUDE_PLUGIN_ROOT:-/nonexistent}/scripts/lib-work.sh"; do
    [ -r "$lib" ] || continue
    . "$lib"
    if work_layout_key_in <(printf '%s\n' "$otext"); then
      norm_ev() {
        local v="$1"; v="${v#"${v%%[![:space:]]*}"}"; v="${v%"${v##*[![:space:]]}"}"; v="${v#\`}"; v="${v%\`}"
        case "$v" in '~/'*) v="$HOME/${v#\~/}" ;; '$HOME/'*) v="$HOME/${v#\$HOME/}" ;; '${HOME}/'*) v="$HOME/${v#\$\{HOME\}/}" ;; esac
        while [ "${#v}" -gt 1 ] && [ "${v%/}" != "$v" ]; do v="${v%/}"; done
        printf '%s' "${v//<ROW>/<row>}"
      }
      if [ -z "$evkey" ] || [ "$(norm_ev "$evkey")" = "$(norm_ev "$defkey")" ]; then
        wl_dir="$(work_find row "$row" 2>/dev/null)" && wl_new="$(work_path row "$row" 2>/dev/null)" || { wl_dir=""; wl_new=""; }
        [ -n "$wl_dir" ] && evkey=""
      fi
    fi
    break
  done
  evkey="${evkey:-$defkey}"
  case "$evkey" in "~/"*) evkey="$HOME/${evkey#\~/}" ;; esac
  case "$evkey" in *"<row>"*|*"<ROW>"*) ;; *) evkey="${evkey%/}/<row>/" ;; esac   # a key without the row: append it once
  evkey="${evkey//<row>/$row}"; evkey="${evkey//<ROW>/$row}"; evkey="${evkey%/}/"
  if [ "$mode" = evdir ]; then
    if [ -n "$wl_dir" ]; then printf '%s/\n' "${wl_dir%/}"; exit 0; fi
    printf '%s\n' "${evkey//<YYYY>/$(date +%Y)}" | sed "s#<Month>#$(date +%B)#"
    exit 0
  fi
  sha="${2:-}"
  if ! [[ "$sha" =~ ^[0-9A-Fa-f]{7,40}$ ]]; then echo "usage: brief.sh --verdict <ROW> <sha> (7 to 40 hex characters)" >&2; exit 2; fi
  sha12="$(printf '%s' "${sha:0:12}" | tr 'A-F' 'a-f')"
  pat="${evkey//<YYYY>/*}"; pat="${pat//<Month>/*}verdict-$sha12"; [ "${#sha12}" -lt 12 ] && pat="$pat*"   # 7 to 11 characters: a prefix of the 12-character name
  pat="$pat.md"
  if [ -n "$wl_new" ]; then   # the layout is on: the helper's row folder first (it wins when both hold a verdict), then an archived folder, then the old scratch folders
    for wl_try in "$wl_new" "$wl_dir"; do
      [ -n "$wl_try" ] || continue
      newpat="${wl_try%/}/verdict-$sha12"; [ "${#sha12}" -lt 12 ] && newpat="$newpat*"; newpat="$newpat.md"
      if found="$(compgen -G "$newpat" | head -1)" && [ -n "$found" ]; then echo "$found"; exit 0; fi
    done
  fi
  if found="$(compgen -G "$pat" | head -1)" && [ -n "$found" ]; then echo "$found"; exit 0; fi
  echo "NO VERDICT for $row at $sha12: searched $pat on $(hostname 2>/dev/null || echo unknown) (a verdict on another machine is not searched); expected file verdict-$sha12.md in the folder --evidence-dir prints (a verdict-delta.txt or a file in another folder is not found)" >&2
  exit 1
fi
# optional spaces and marks (- + * > # |): "- Tests ...", "> **GATE GREEN**". A LIST NUMBER ("5. Gate green; ...") is an acceptance
# item, not a result, so only a numbered VERDICT line with a result word after it refuses (PN below).
P='^[[:space:]*>#|+-]*'
PN="${P}[0-9]+[.)][[:space:]]+[[:space:]*>#|+-]*"


# Origin first: a plain cat of this checkout misses a brief the seat pushed after this checkout last rebased.
# BRIEF_NO_FETCH=1 (read-handoff.sh, a read-only check): no fetch; the brief comes from the last fetched origin copy, else this checkout.
if [ -z "${BRIEF_NO_FETCH:-}" ]; then
  git fetch -q origin 2>/dev/null || { sleep 2; git fetch -q origin 2>/dev/null; } || echo "FETCH FAILED: origin may be stale"
fi
branch="${BRIEF_BRANCH:-$(git symbolic-ref -q --short refs/remotes/origin/HEAD 2>/dev/null | sed 's#^origin/##')}"
branch="${branch:-main}"

rel="docs/orchestration/briefs/$row.md"
if text="$(git show "origin/$branch:$rel" 2>/dev/null)"; then src="origin/$branch"
elif text="$(cat "$rel" 2>/dev/null)"; then src="this checkout"
else text=""; src=""; fi
# "Not found" names every place and the machine it looked (a search of one folder once read as "no brief").
nobrief="NO BRIEF for $row (not on origin/$branch at $rel, not in this checkout at $PWD/$rel; host $(hostname 2>/dev/null || echo unknown)): tell the seat and fall back to /orcastration-kit:orient"
hits=""
kind_hits() {  # <kind> <ERE>: "<line> <kind>" for every line of the contract that matches, any case
  printf '%s\n' "$text" | LC_ALL=C grep -niE -e "$2" | sed -E "s/^([0-9]+):.*/\1 $1/"
}
if [ -n "$src" ]; then
  hits="$( { kind_hits ruler "${P}RULER"
             # A format line is passed: TWO OR MORE WHOLE result words (PASS, DEVIATES, BROKEN, FAIL; "passes", "FAILED", "bypassed" are not
             # words of the set) with ONLY a comma, a space, "or" or "/" between neighbours (a parenthesized remark in between is dropped first) ("Verdict: PASS (...) or DEVIATES (...)",
             # "PASS/DEVIATES/BROKEN"). One result word, "Verdict: PASS (1 note)" included, or two words with other text between
             # them ("Verdict: PASS, no part BROKEN"), is a verdict and is refused. A format line also ENDS at its last result word or that
             # word's closing paren (one trailing . : or ; is allowed): text after it ("Verdict: DEVIATES, BROKEN in part C") makes it a verdict. KNOWN GAP (kept, not fixed): the text INSIDE
             # a remark is not read, so "Verdict: PASS (A, C) / DEVIATES (B, G)", "DEVIATES (B MEDIUM), FAIL (G LOW)" and "PASS (1 note), PASS (r2)" pass as format lines.
             printf '%s\n' "$text" | LC_ALL=C grep -niE -e "${P}VERDICT[*_]*:|${PN}VERDICT[*_]*:[[:space:]*_]*(PASS|DEVIATES|BROKEN|FAIL)" |
               awk '{ n = $0; sub(/:.*/, "", n); u = toupper($0); sub(/^[0-9]+:/, "", u); k = 0; base = 0; rest = u
                      while (match(rest, /(PASS|DEVIATES|BROKEN|FAIL)/)) {
                        st = base + RSTART; en = st + RLENGTH - 1; base = en; rest = substr(u, en + 1)
                        if (substr(u, st - 1, 1) ~ /[A-Z]/ || substr(u, en + 1, 1) ~ /[A-Z]/) continue
                        k++; ws[k] = st; we[k] = en }
                      ok = (k >= 2)
                      for (i = 1; ok && i < k; i++) { g = substr(u, we[i] + 1, ws[i + 1] - we[i] - 1)
                        while (gsub(/\([^()]*\)/, "", g)) ;   # a parenthesized remark between two words is not part of the join
                        if (!(g ~ /^[ ,]*((OR|\/)[ ,]*)?$/)) ok = 0 }
                      t = substr(u, we[k] + 1)   # the END rule: after the last result word only its own closing-paren remark and spaces may follow
                      if (match(t, /^[ ]*\([^()]*\)/)) t = substr(t, RLENGTH + 1)
                      if (ok && !(t ~ /^[.:;]?[ \t\r]*$/)) ok = 0
                      if (!ok) print n " verdict" }'
             # "GATE GREEN" is a result as it stands; the colon form "Gate: GREEN" is also an instruction in older briefs ("Gate: RED
             # and mid-row, run ..."), so it refuses only when GREEN or RED ends the line or is followed by ( [ at full on scoped or a sha
             kind_hits gate "${P}(✅|❌)? *(PRECHECK )?GATE +(GREEN|RED)|${P}(✅|❌)? *(PRECHECK )?GATE: +(GREEN|RED)([[:space:]]*($|[(\[])|[[:space:]]+(at|full|on|scoped)([^A-Za-z]|$)|[[:space:]]+[0-9a-f]{7,40}([^0-9a-f]|$))"
             kind_hits precheck "${P}(gate-auto: *)?PRECHECK +(GREEN|RED|INCOMPLETE)"
             kind_hits tests "${P}Tests?:? +[0-9][0-9,]* (passed|failed)|${P}Test Files +[0-9][0-9,]* (passed|failed)"; } | sort -n -k1,1 -u )"
fi

if [ "$mode" = check ]; then
  [ -n "$src" ] || { echo "$nobrief"; exit 2; }
  if [ -n "$hits" ]; then
    while IFS= read -r h; do echo "$rel:${h%% *}: ${h#* } line"; done <<< "$hits"
    echo "contract REFUSED: $(printf '%s\n' "$hits" | wc -l | tr -d ' ') result line(s) in $rel (from $src); move them to ${rel%.md}.evidence.md"
    exit 1
  fi
  echo "contract clean: $rel ($(printf '%s\n' "$text" | wc -l | tr -d ' ') lines, from $src, no result line)"
  exit 0
fi

echo "=== BRIEF ($row) ==="
if [ -z "$src" ]; then
  echo "$nobrief"
elif [ "$mode" = read ] && [ -n "$hits" ]; then
  first="${hits%%$'\n'*}"
  echo "CONTRACT REFUSED: $rel (from $src) line ${first%% *} is a ${first#* } line; the contract must not hold results; send it to the seat and read nothing past it"
else
  printf '%s\n' "$text"
fi

echo
echo "=== BOARD BANNER ==="
# From the live ORCHESTRATOR ACTIVE heading (never a superseded one) to the next heading of any depth (`## `,
# `### ` …), and at most 6000 characters: a board that keeps old rows or older seats' handover notes under
# the banner would otherwise hand every builder that history as if it were current. Regex-only awk:
# no dollar-digit tokens anywhere near a skill.
board="$(git show "origin/$branch:docs/orchestration/AGENT_BOARD.md" 2>/dev/null || cat docs/orchestration/AGENT_BOARD.md 2>/dev/null)"
banner="$(printf '%s\n' "$board" \
  | awk '/^##+ /{ if (on) exit; if (/ORCHESTRATOR ACTIVE/ && !/[Ss][Uu][Pp][Ee][Rr][Ss][Ee][Dd][Ee][Dd]/) on=1 } on { n += length + 1; if (n > 6000) { print "[banner cut at 6000 characters; the rest is on the board]"; exit } print }' \
  | head -60)"
if [ -n "$banner" ]; then
  printf '%s\n' "$banner"
else
  echo "NO BANNER: no live ORCHESTRATOR ACTIVE section on the board, so there is no seat. Ask the human."
fi

# The remote branches that hold a commit the brief names (a brief, a resume file and a board row once named an old tip while another
# row had taken the work on under another branch), with the date of each branch's last commit. Hex words of 7 to 40 characters that
# are commits in this checkout, the first 5; at most 10 lines. No fetch beyond the one above. Any git error prints nothing and never
# changes the exit code (this script always exits 0 here).
if [ -n "$src" ] && ! { [ "$mode" = read ] && [ -n "$hits" ]; }; then
  held="$( { n=0
    for w in $(printf '%s\n' "$text" | LC_ALL=C grep -oE '(^|[^0-9A-Za-z])[0-9a-f]{7,40}([^0-9A-Za-z]|$)' | LC_ALL=C grep -oE '[0-9a-f]{7,40}' | awk '!s[$0]++'); do
      full="$(git rev-parse -q --verify "$w^{commit}" 2>/dev/null)" || continue
      [ -n "$full" ] || continue
      n=$((n+1)); [ "$n" -gt 5 ] && break
      git for-each-ref --contains "$full" --format='%(refname:short) %(committerdate:short)' refs/remotes/origin 2>/dev/null \
        | LC_ALL=C grep -v '^origin/HEAD ' | sed "s#^#${w:0:10} #"
    done; } 2>/dev/null | head -10 )"
  if [ -n "$held" ]; then
    echo
    echo "=== BRANCHES HOLDING THE SHAS THE BRIEF NAMES ==="
    printf '%s\n' "$held"
  fi
fi
exit 0
