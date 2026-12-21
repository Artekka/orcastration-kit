# A stand-in for Claude Code's question picker (for tests; never a real agent).
# Draws the picker the way Claude Code 2.1.334 does (crates/core/tests/fixtures/question),
# reads keys in raw mode, and plays the agent's side: its registry entry (waiting / busy and
# statusUpdatedAt) and, once answered, the AskUserQuestion tool_use + tool_result in its log.
# Every byte it receives is appended to the record file.
# Usage: python3 fake_picker.py <config.json>
import json, os, sys, termios, tty, time, select

cfg = json.load(open(sys.argv[1]))
fd = 0
tty.setraw(fd)
os.write(1, b"\x1b[?2004h")  # bracketed paste on, as Claude Code does
SEP = "─" * 90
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
q = questions[0]
multi = q.get("multiSelect", False)
labels = [o["label"] for o in q["options"]]
# Row model: options, then Other, then (multi) Submit, then Chat.
cursor = cfg.get("cursor", 0)
checked = [False] * (len(labels) + 1)
other = ""
screen_mode = "picker"  # picker | review | answered
review_cursor = 0
keys_seen = 0
swapped = False


def rows():
    r = [("choice", i) for i in range(len(labels))] + [("other", None)]
    if multi:
        r.append(("advance", None))
    r.append(("chat", None))
    return r


def tab_row():
    heads = [x["header"] for x in questions]
    if len(questions) == 1 and not multi:
        return " ☐ " + heads[0]
    mark = "☒" if (screen_mode == "review" or any(checked)) else "☐"
    return "←  " + "  ".join(mark + " " + h for h in heads) + "  ✔ Submit  →"


def answer_text():
    parts = [labels[i] for i in range(len(labels)) if checked[i]]
    if other and (checked[-1] or not multi):
        t = other
        if multi and any(c in t for c in ' ",'):
            t = '"' + t.replace('"', '\\"') + '"'
        parts.append(t)
    return ", ".join(parts)


def draw():
    out = ["fake agent (not Claude Code)", "❯ an earlier prompt", "", SEP, tab_row(), ""]
    if screen_mode == "answered":
        out = ["fake agent", "● Answered Claude's questions:", "  ⎿  · done", ""]
    elif screen_mode == "review":
        out += ["Review your answers", "", " ● " + q["question"], "   → " + answer_text(), ""]
        out += [("❯ " if review_cursor == 0 else "  ") + "1. Submit answers"]
        out += [("❯ " if review_cursor == 1 else "  ") + "2. Cancel", SEP]
    else:
        out += [q["question"], ""]
        n = 0
        for i, (kind, idx) in enumerate(rows()):
            mark = "❯ " if i == cursor else "  "
            box = ""
            if multi and kind in ("choice", "other"):
                box = "[✔] " if checked[idx if kind == "choice" else -1] else "[ ] "
            if kind == "choice":
                n += 1
                out.append(f"{mark}{n}. {box}{labels[idx]}")
                d = q["options"][idx].get("description")
                if d:
                    out.append(("         " if multi else "     ") + d)
            elif kind == "other":
                n += 1
                text = other or ("Type something" if multi else "Type something.")
                first, *rest = text.split("\n")
                out.append(f"{mark}{n}. {box}{first}")
                out += ["     " + l for l in rest]
            elif kind == "advance":
                out.append(f"{mark}   Submit")
            else:
                n += 1
                out += [SEP, f"{mark}{n}. Chat about this"]
        out += ["", "Enter to select · ↑/↓ to navigate · Esc to cancel"]
    os.write(1, b"\x1b[2J\x1b[H" + "\r\n".join(out).encode())


def answered():
    global screen_mode, stamp
    screen_mode = "answered"
    tid = "toolu_fake_" + str(int(time.time() * 1000))
    use = {"type": "assistant", "uuid": "a-" + tid, "sessionId": cfg["session_id"],
           "message": {"role": "assistant", "content": [
               {"type": "tool_use", "id": tid, "name": "AskUserQuestion",
                "input": {"questions": questions}}]}}
    res = {"type": "user", "uuid": "u-" + tid, "sessionId": cfg["session_id"],
           "message": {"role": "user", "content": [
               {"type": "tool_result", "tool_use_id": tid,
                "content": "answered: " + answer_text()}]}}
    with open(cfg["log"], "a") as f:
        f.write(json.dumps(use) + "\n" + json.dumps(res) + "\n")
    stamp += 1
    registry("busy")


def swap():
    # Mid-sequence: the agent's question is replaced by another one (still waiting).
    global q, stamp, swapped, questions
    # Same header, layout, labels and cursor: only the question text differs, so the screen
    # still looks answerable by the old plan.
    swapped = True
    questions = [dict(questions[0], question="A different question, same options?")]
    q = questions[0]
    stamp += 1
    registry("waiting")


def key(k):
    global cursor, other, screen_mode, review_cursor, keys_seen
    keys_seen += 1
    if screen_mode == "review":
        if k == "up":
            review_cursor = 0
        elif k == "down":
            review_cursor = 1
        elif k == "enter" and review_cursor == 0:
            answered()
        return
    r = rows()
    kind, idx = r[cursor]
    if k == "up":
        cursor = cursor - 1 if cursor > 0 else len(r) - 2  # wraps to the row above Chat
    elif k == "down":
        cursor = min(cursor + 1, len(r) - 1)  # stops on Chat
    elif k == "enter":
        if kind == "chat":
            screen_mode = "answered"  # left the picker
        elif multi and kind == "choice":
            checked[idx] = not checked[idx]
        elif multi and kind == "other" and other:
            checked[-1] = not checked[-1]
        elif multi and kind == "advance":
            screen_mode = "review"
        elif not multi and (kind == "choice" or other):
            if kind == "choice":
                checked[idx] = True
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
            if screen_mode == "picker" and rows()[cursor][0] == "other":
                other += text
                if multi:
                    checked[-1] = True
            keys_seen += 1
        elif buf[:3] in (b"\x1b[A", b"\x1bOA"):
            buf = buf[3:]
            key("up")
        elif buf[:3] in (b"\x1b[B", b"\x1bOB"):
            buf = buf[3:]
            key("down")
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
    draw()
