# A stand-in for Claude Code's question picker (for tests; never a real agent).
# Draws the picker the way Claude Code 2.1.334 does (crates/core/tests/fixtures/question),
# reads keys in raw mode, and plays the agent's side: its registry entry (waiting / busy and
# statusUpdatedAt) and, once answered, the AskUserQuestion tool_use + tool_result in its log.
# Every byte it receives is appended to the record file. A question with "bar": true is drawn as
# Claude Code 2.1.337 draws a long or multi-line one: a dim `│` gutter beside its lines, in the
# picker and in the review (fixtures/question/bar-*.txt). With "ask": true in the config it draws and
# behaves as Claude Code 2.1.354 (fixtures/question/ask-*.txt): the `Ask` header, reverse video on the
# open tab, no chat row, and a lone multi-select question that submits with no review.
# Usage: python3 fake_picker.py <config.json>
import json, os, sys, termios, tty, time, select

cfg = json.load(open(sys.argv[1]))
fd = 0
tty.setraw(fd)
os.write(1, b"\x1b[?2004h")  # bracketed paste on, as Claude Code does
SEP = "─" * 90
HL, OFF = "\x1b[38;5;16m\x1b[48;5;153m", "\x1b[39m\x1b[49m"
BAR = "\x1b[2m│\x1b[0m"
ASK = cfg.get("ask", False)
stamp = 1000


def start_time():
    stat = open("/proc/self/stat").read()
    return stat[stat.rfind(")") + 1 :].split()[19]


def registry(status):
    e = {
        "pid": os.getpid(),
        "sessionId": cfg["session_id"],
        "name": "Fake",
        "cwd": "/home/user/my-app",
        "procStart": start_time(),
        "status": status,
        "statusUpdatedAt": stamp,
    }
    if status == "waiting":
        e["waitingFor"] = cfg.get("waiting_for", "input needed")
    tmp = cfg["registry"] + ".tmp"
    with open(tmp, "w") as f:
        json.dump(e, f)
    os.rename(tmp, cfg["registry"])


questions = cfg["questions"]
# Per tab: cursor, marks (options + Other), typed Other text, single-select choice.
tabs = [
    {"cursor": cfg.get("cursor", 0) if i == 0 else 0,
     "checked": [False] * (len(x["options"]) + 1), "other": "", "chosen": None}
    for i, x in enumerate(questions)
]
t = 0  # the open tab
screen_mode = "picker"  # picker | review | answered | declined
review_cursor = 0
keys_seen = 0
swapped = False
reasked = False


def cur():
    return tabs[t]


def qn():
    return questions[t]


def is_multi(i=None):
    return questions[t if i is None else i].get("multiSelect", False)


def labels(i=None):
    return [o["label"] for o in questions[t if i is None else i]["options"]]


def is_set():
    return len(questions) > 1


def done(i):
    s = tabs[i]
    return any(s["checked"]) if is_multi(i) else s["chosen"] is not None


def rows():
    # Options, then Other, then (multi) Next/Submit, then Chat (not in the Ask shape).
    r = [("choice", i) for i in range(len(labels()))] + [("other", None)]
    if is_multi():
        r.append(("advance", None))
    if not ASK:
        r.append(("chat", None))
    return r


def tab_row():
    heads = [x["header"] for x in questions]
    if not is_set() and not is_multi(0):
        return " ☐ " + heads[0]
    if not is_set():
        mark = ["☒" if (screen_mode == "review" or any(tabs[0]["checked"])) else "☐"]
    else:
        mark = ["☒" if done(i) else "☐" for i in range(len(questions))]
    segs = [m + " " + h for m, h in zip(mark, heads)] + ["✔ Submit"]
    # The open tab (✔ Submit on the review) has a background, one space either side, as
    # Claude Code draws it (fixtures/question/same-*.txt): `☒ Q1 <HL> ☐ Q2 <OFF> ☐ Q3`.
    lit = len(questions) if screen_mode == "review" else t
    if not is_set() or cfg.get("no_highlight"):
        lit = None
    out = "← "
    for i, seg in enumerate(segs):
        out += (HL + " " + seg + " " + OFF) if i == lit else (" " + seg + " ")
    return out + " →"


def answer_text(i):
    s, ls = tabs[i], labels(i)
    if not is_multi(i):
        c = s["chosen"]
        return "" if c is None else (s["other"] if c == "other" else ls[c])
    parts = [ls[j] for j in range(len(ls)) if s["checked"][j]]
    o = s["other"]
    if o and s["checked"][-1]:
        if any(ch in o for ch in ' ",'):
            o = '"' + o.replace('"', '\\"') + '"'
        parts.append(o)
    return ", ".join(parts)


ST = "\x1b\\"


def link(text, st):
    # With "links": wrap the text in an OSC 8 hyperlink (tmux keeps it for capture-pane -e).
    if not cfg.get("links"):
        return text
    return f"\x1b]8;;file:///tmp/{text}{st}{text}\x1b]8;;{st}"


def ask_header():
    if not is_set():
        return "  \x1b[1mAsk \x1b[0m\x1b[38;5;248m· \x1b[39m" + questions[0]["header"]
    cells = [x["header"] + (" ✔" if done(i) else "") for i, x in enumerate(questions)] + ["Submit"]
    lit = len(questions) if screen_mode == "review" else t
    if cfg.get("no_highlight"):
        lit = None
    return "  \x1b[1mAsk\x1b[0m " + " ".join(
        f"\x1b[1;7m {c} \x1b[0m" if i == lit else f" {c} " for i, c in enumerate(cells))


def draw_ask():
    out = [ask_header(), ""]
    if screen_mode == "review":
        w = max(len(x["header"]) for x in questions) + 3
        for i, x in enumerate(questions):
            first, *more = (answer_text(i) or "Not answered").split("\n")
            out += ["  \x1b[1m" + (x["header"] + ":").ljust(w) + "\x1b[0m" + first]
            out += [" " * (w + 2) + m for m in more]
        out += [""]
        out += [("  ❯ " if review_cursor == 0 else "    ") + "1. Submit answers"]
        out += [("  ❯ " if review_cursor == 1 else "    ") + "2. Cancel"]
    else:
        s, multi, ls = cur(), is_multi(), labels()
        lines = qn()["question"].split("\n")
        out += ["  " + ((BAR + " " + l) if qn().get("bar") else l) for l in lines] + [""]
        for i, (kind, idx) in enumerate(rows()):
            mark = "  ❯ " if i == s["cursor"] else "    "
            box = ""
            if multi and kind != "advance":
                box = "[✔] " if s["checked"][idx if kind == "choice" else -1] else "[ ] "
            if kind == "choice":
                tick = " ✔" if not multi and s["chosen"] == idx else ""
                out.append(f"{mark}{i + 1}. {box}{ls[idx]}{tick}")
                d = qn()["options"][idx].get("description")
                if d:
                    out.append(("           " if multi else "       ") + d)
            elif kind == "other":
                first, *rest = (s["other"] or "Type something else").split("\n")
                tick = " ✔" if not multi and s["chosen"] == "other" else ""
                out.append(f"{mark}{i + 1}. {box}{first}{tick}")
                out += ["       " + l for l in rest]
            else:
                out.append(f"{mark}   " + ("Next" if is_set() else "Submit"))
    return out + ["", "  ↑/↓ to navigate · enter to select · esc to cancel", SEP + " Fake ─"]


def draw():
    out = ["fake agent (not Claude Code)", "❯ an earlier prompt", "", SEP, tab_row(), ""]
    if screen_mode == "answered":
        out = ["fake agent", "● Answered Claude's questions:", "  ⎿  · done", ""]
    elif screen_mode == "declined":
        out = ["fake agent", "● Declined to answer Claude's questions:", ""]
    elif ASK:
        out = out[:4] + draw_ask()
    elif screen_mode == "review":
        out += ["Review your answers", ""]
        if not all(done(i) for i in range(len(questions))):
            out += ["⚠ Some questions are unanswered", ""]
        for i, x in enumerate(questions):
            if done(i) or not is_set():
                first, *more = x["question"].split("\n")
                if x.get("bar"):
                    out += [" " + BAR + " ● " + first] + [" " + BAR + "   " + m for m in more]
                else:
                    out += [" ● " + first] + ["   " + m for m in more]
                out += ["   → " + answer_text(i)]
        out += [""]
        out += [("❯ " if review_cursor == 0 else "  ") + "1. Submit answers"]
        out += [("❯ " if review_cursor == 1 else "  ") + "2. Cancel", SEP]
    else:
        s, multi, ls = cur(), is_multi(), labels()
        lines = qn()["question"].split("\n")
        out += [(BAR + " " + l) if qn().get("bar") else l for l in lines] + [""]
        n = 0
        for i, (kind, idx) in enumerate(rows()):
            mark = "❯ " if i == s["cursor"] else "  "
            box = ""
            if multi and kind in ("choice", "other"):
                box = "[✔] " if s["checked"][idx if kind == "choice" else -1] else "[ ] "
            if kind == "choice":
                n += 1
                tick = " ✔" if not multi and s["chosen"] == idx else ""
                out.append(f"{mark}{n}. {box}{link(ls[idx], ST)}{tick}")
                d = qn()["options"][idx].get("description")
                if d:
                    out.append(("         " if multi else "     ") + link(d, "\x07"))
            elif kind == "other":
                n += 1
                text = s["other"] or ("Type something" if multi else "Type something.")
                first, *rest = text.split("\n")
                tick = " ✔" if not multi and s["chosen"] == "other" and not rest else ""
                out.append(f"{mark}{n}. {box}{first}{tick}")
                out += ["     " + l for l in rest]
            elif kind == "advance":
                last = t == len(questions) - 1
                out.append(f"{mark}   " + ("Submit" if last else "Next"))
            else:
                n += 1
                out += [SEP, f"{mark}{n}. Chat about this"]
        out += ["", "Enter to select · ↑/↓ to navigate · Esc to cancel"]
    os.write(1, b"\x1b[2J\x1b[H" + "\r\n".join(out).encode())


def finish(status_text):
    global stamp
    tid = "toolu_fake_" + str(int(time.time() * 1000))
    use = {"type": "assistant", "uuid": "a-" + tid, "sessionId": cfg["session_id"],
           "message": {"role": "assistant", "content": [
               {"type": "tool_use", "id": tid, "name": "AskUserQuestion",
                "input": {"questions": questions}}]}}
    res = {"type": "user", "uuid": "u-" + tid, "sessionId": cfg["session_id"],
           "message": {"role": "user", "content": [
               {"type": "tool_result", "tool_use_id": tid, "content": status_text}]}}
    with open(cfg["log"], "a") as f:
        f.write(json.dumps(use) + "\n" + json.dumps(res) + "\n")
    stamp += 1
    registry("busy")


def answered():
    global screen_mode
    screen_mode = "answered"
    finish("answered: " + "; ".join(answer_text(i) for i in range(len(questions))))


def open_tab(i):
    # Revisiting a tab puts the cursor on its single-select choice.
    global t, screen_mode
    t, screen_mode = i, "picker"
    c = tabs[t]["chosen"]
    if c is not None:
        tabs[t]["cursor"] = len(labels()) if c == "other" else c


def advance():
    global screen_mode
    if t < len(questions) - 1:
        open_tab(t + 1)
    else:
        screen_mode = "review"


def swap():
    # Mid-sequence: the agent's question is replaced by another one (still waiting).
    global stamp, swapped
    # Same header, layout, labels and cursor: only the question text differs, so the screen
    # still looks answerable by the old plan.
    swapped = True
    questions[t] = dict(questions[t], question="A different question, same options?")
    stamp += 1
    registry("waiting")


def reask():
    # The same question asked again (the agent went busy and back): the screen looks exactly as
    # before, only the registry stamp moved on.
    global stamp, reasked
    reasked = True
    stamp += 1
    registry("waiting")


def key(k):
    global screen_mode, review_cursor, keys_seen
    keys_seen += 1
    if screen_mode == "review":
        if k == "up":
            review_cursor = 0
        elif k == "down":
            review_cursor = 1
        elif k == "left" and is_set():
            open_tab(len(questions) - 1)
        elif k == "enter" and review_cursor == 0:
            answered()
        elif k == "enter" and review_cursor == 1:
            screen_mode = "declined"
            finish("declined")
        return
    if screen_mode != "picker":
        return
    s, multi = cur(), is_multi()
    r = rows()
    kind, idx = r[s["cursor"]]
    if k == "up":
        # Wraps above Chat; in the Ask shape onto the own-text row.
        s["cursor"] = s["cursor"] - 1 if s["cursor"] > 0 else (len(labels()) if ASK else len(r) - 2)
    elif k == "down":
        s["cursor"] = min(s["cursor"] + 1, len(r) - 1)  # stops on Chat
    elif k == "right" and is_set():
        advance()
    elif k == "left" and is_set() and t > 0:
        open_tab(t - 1)
    elif k == "enter":
        if kind == "chat":
            screen_mode = "answered"  # left the picker
        elif multi and kind == "choice":
            s["checked"][idx] = not s["checked"][idx]
        elif multi and kind == "other" and s["other"]:
            s["checked"][-1] = not s["checked"][-1]
        elif multi and kind == "advance":
            if is_set():
                advance()
            elif ASK and done(0):
                answered()
            else:
                screen_mode = "review"
        elif not multi and (kind == "choice" or s["other"]) and cfg.get("stall_enters", 0) > 0:
            cfg["stall_enters"] -= 1  # the terminal swallows this Enter: nothing moves on
        elif not multi and (kind == "choice" or s["other"]):
            s["chosen"] = idx if kind == "choice" else "other"
            if is_set():
                advance()
            else:
                answered()
    elif k.startswith("digit"):
        pass  # recorded only: the bridge must never send one


registry("waiting")
with open(cfg["ready"], "w") as f:
    f.write(str(os.getpid()))
draw()
buf = b""
deadline = time.time() + cfg.get("limit", 30)
rec = open(cfg["record"], "ab", buffering=0)
while time.time() < deadline:
    r, _, _ = select.select([fd], [], [], 0.05)
    if not r:
        continue
    data = os.read(fd, 65536)
    rec.write(data)
    buf += data
    while buf:
        if buf.startswith(b"\x1b[200~"):
            end = buf.find(b"\x1b[201~")
            if end < 0:
                break
            text = buf[6:end].decode()
            buf = buf[end + 6 :]
            if screen_mode == "picker" and rows()[cur()["cursor"]][0] == "other":
                cur()["other"] += text
                if is_multi():
                    cur()["checked"][-1] = True
            keys_seen += 1
        elif buf[:3] in (b"\x1b[A", b"\x1bOA"):
            buf = buf[3:]
            key("up")
        elif buf[:3] in (b"\x1b[B", b"\x1bOB"):
            buf = buf[3:]
            key("down")
        elif buf[:3] in (b"\x1b[C", b"\x1bOC"):
            buf = buf[3:]
            key("right")
        elif buf[:3] in (b"\x1b[D", b"\x1bOD"):
            buf = buf[3:]
            key("left")
        elif buf[:1] in (b"\r", b"\n"):
            buf = buf[1:]
            key("enter")
        elif buf[:1].isdigit():
            buf = buf[1:]
            key("digit")
        elif buf[:1] == b"\x1b" and len(buf) < 3:
            break
        else:
            buf = buf[1:]
        if cfg.get("swap_after") and keys_seen >= cfg["swap_after"] and not swapped:
            swap()
        if cfg.get("reask_after") and keys_seen >= cfg["reask_after"] and not reasked:
            reask()
    draw()
