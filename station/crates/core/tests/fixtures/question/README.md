Screens of Claude Code 2.1.334's question picker (`AskUserQuestion`), captured with
`tmux capture-pane -p -J` from a THROWAWAY session of our own on a private
`tmux -L` server. Every question, option and answer in them was invented for the capture
(fruits, colors, Q1/Q2). Each file is cut to start at the separator above the picker; the first
two lines are synthetic stand-ins for the screen above it (one looks like a row on purpose).
The session label at the end of the separator line (`demo-picker-sample`) was put in after the
capture, in place of the throwaway session's own name; otherwise each screen is as captured.

Sets (2026-12-02, Claude Code 2.1.334, a throwaway haiku session of
our own on a private `tmux -L` server, killed after; questions and answers invented for it):
`set3-*` is one 3-question set (Pet single-select, Snacks multi-select, Time single-select):
`set3-tab1` open, `set3-tab2` after Pet → Dog (Enter moves on; `☒ Pet`), `set3-tab2-next` with
Apple checked, typed `crackers, "salted"` and the cursor on the "Next" row, `set3-tab3`,
`set3-back-tab1` (Left back to Pet: `Dog ✔`, cursor on it), `set3-review` (all three, typed text
quoted), `set3-review-left` (Left from the review: `Morning ✔`). `set2-review-partial` is a 2-question set's review after Right past Q2 unanswered (`⚠`, only
Q1 listed). The
registry's `statusUpdatedAt` did not change between tabs, only when answered/declined.

`same-*` (same throwaway recipe) are `capture-pane -e` captures, color codes
kept: the open tab is drawn with a background (`48;5;153`), `✔ Submit` on the review; nothing else
on the tab row has one. A set whose tabs 1 and 2 share header and options (tab 2's question was
worded "Pick one again?"), tab 3 multi-select: `same-tab1`, `same-tab2`, `same-tab3-up` (Up
checked), `same-back-tab1` (Left twice from tab 3), `same-review`.

`bar-*` and `notes-review` (2026-12-04, Claude Code 2.1.337, a throwaway haiku session
of our own on a private `tmux -L` server at 171x42, killed after; every question and answer invented
for it) are `capture-pane -e` captures. 2.1.337 draws a dim `│` gutter (`ESC[2m│`) beside a LONG or
MULTI-LINE question: in the picker (`bar-tab1`, preview layout; `bar-tab3-newline`, a question with a
newline) and in the review (` │ ● q`, continuation ` │   …`): `bar-review` (a 2-question set, one long
question: the shape that failed on 2026-12-04), `bar-review-narrow` (the same review at 70 columns, the
long question wrapped), `bar-review-newline` (long + plain + newline questions), `bar-review-partial`
(`⚠`, a third tab skipped), `bar-review-typed` (two bar entries and a typed answer), `bar-multi-review`
(a single multi-select question's own review). `notes-review` has no gutter: short questions, one
answered by a note only (`→ (notes only)`).
`bar-review-blank` and `bar-tab2-blank` (a second throwaway of our own on 2.1.337, same recipe,
invented values): a question with a blank line between two paragraphs. The blank line is a bare bar,
` │` in the review and `│` in the picker. The review's last answer is typed text that itself holds `│`.

`ask-*` (2026-12-21, Claude Code 2.1.354, three throwaway haiku sessions of our own on a private
`tmux -L` server at 160, 70 and 46 columns, killed after; every question and answer invented for them)
are `capture-pane -e` captures of the new "Ask" shape. `ask-single-*` and `ask-multi-*`: one question
(`ask-multi-review-empty` is what Submit with nothing chosen shows). `ask-set-*`: a set of three, tab by tab
to its review. `ask-same-*`: two tabs with the same header and options; `-review-partial` has two tabs
unanswered. `ask-bar-*`: the `│` gutter (`ask-bar-review-lines`: a two-line typed answer, a header with a
colon). `ask-narrow-*` / `ask-tiny-*`: the tab bar (and the footer) wrapped. `ask-long-header*`: a header the
tab bar cuts. `ask-after-answer`: the chat after a set was submitted. The tool refuses previews on this
version, so there is no preview capture. `ask-mid-*` (50 to 60 columns): the footer starts with
`←/→ to switch` or `← to go back`. `ask-short-*` (12 rows): rows are hidden (`+3 more options`).
`ask-more-label` (18 rows, nothing hidden): an option whose own label reads `+2 more options`.
