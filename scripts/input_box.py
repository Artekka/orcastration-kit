#!/usr/bin/env python3
"""What is typed and unsent in the Claude CLI input box of a captured tmux pane (`capture-pane -p -e`).

The box, as Claude Code 2.1.322 draws it (the version the kit is tested on, see docs/GETTING-STARTED.md): a rule of "─" at column 0, the input lines, a second rule. The first line starts
with the prompt mark ("❯" or, in shell mode, "!") and a no-break space; later lines are indented two spaces. A box taller
than the CLI allows scrolls: its top rule reads "─── ↑ 31 more ───" and the first line has no mark. The placeholder and
the ghost suggestion are drawn DIM (SGR 2); typed text never is.

stdin: the capture. Exit 0 and the first 80 characters on stdout = unsent text; 10 = the box is empty; 11 = no input box
on the screen (a dialog, a shell, not the CLI). 10 and 11 are not 1 or 2 so a crashed interpreter reads as neither.
"""

import re
import sys

EMPTY, NO_BOX = 10, 11
# A rule starts and ends in "─" and holds a long run of it: a scrolled box has only "─── " before its "↑ N more".
RULE_LINE = re.compile(r"(?=.*─{10})───.*─$")
# SGR (group 1 = its parameters), any other CSI, or an OSC string such as a hyperlink.
ESCAPE = re.compile(r"\x1b\[([0-9;]*)m|\x1b\[[0-?]*[ -/]*[@-~]|\x1b\][^\x07\x1b]*(?:\x07|\x1b\\)")


def cells(capture):
    """The screen as lines of (character, dim, inverse). Style carries across lines, as in tmux's output."""
    dim = inverse = False
    lines = []
    for raw in capture.split("\n"):
        line, at = [], 0
        for m in ESCAPE.finditer(raw):
            line += [(c, dim, inverse) for c in raw[at : m.start()]]
            at = m.end()
            if m.group(1) is None:
                continue
            codes = [int(p or 0) for p in m.group(1).split(";")]
            i = 0
            while i < len(codes):
                code = codes[i]
                if code in (38, 48, 58):  # a color: its "2;r;g;b" or "5;n" are not styles
                    i += 5 if codes[i + 1 : i + 2] == [2] else 3
                    continue
                if code == 0:
                    dim = inverse = False
                elif code == 2:
                    dim = True
                elif code == 22:
                    dim = False
                elif code == 7:
                    inverse = True
                elif code == 27:
                    inverse = False
                i += 1
        line += [(c, dim, inverse) for c in raw[at:]]
        lines.append(line)
    return lines


def text_of(line):
    return "".join(c for c, _, _ in line)


def unsent(capture):
    """The unsent text ("" for an empty box), or None when the screen holds no input box."""
    lines = cells(capture)
    rules = [i for i, line in enumerate(lines) if RULE_LINE.match(text_of(line).rstrip())]
    if len(rules) < 2:
        return None
    top, bottom = rules[-2], rules[-1]
    box = lines[top + 1 : bottom]
    if not box:
        return None
    first = text_of(box[0])
    marked = first[:1] in ("❯", "!") and (len(first) == 1 or first[1].isspace())
    if not marked and not re.search(r"↑ \d+ more", text_of(lines[top])):
        return None
    box[0] = box[0][2:] if marked else box[0]
    shown = [cell for line in box for cell in line + [(" ", False, False)] if not cell[1]]
    ink = [cell for cell in shown if not cell[0].isspace()]
    # A focused pane draws the cursor as one inverse cell over the first character of the dim placeholder.
    has_dim = any(d and not c.isspace() for line in box for c, d, _ in line)
    if has_dim and len(ink) == 1 and ink[0][2]:
        return ""
    return " ".join("".join(c for c, _, _ in shown).split())


def main():
    text = unsent(sys.stdin.buffer.read().decode("utf-8", "replace"))
    if text is None:
        return NO_BOX
    if not text:
        return EMPTY
    sys.stdout.buffer.write(("".join(c for c in text if c.isprintable())[:80] + "\n").encode("utf-8"))
    return 0


if __name__ == "__main__":
    sys.exit(main())
