Screens of Claude Code 2.1.334's question picker (`AskUserQuestion`), captured with
`tmux capture-pane -p -J` from a THROWAWAY session of our own on a private
`tmux -L` server. Every question, option and answer in them was invented for the capture
(fruits, colors, Q1/Q2). Each file is cut to start at the separator above the picker; the first
two lines are synthetic stand-ins for the screen above it (one looks like a row on purpose).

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
