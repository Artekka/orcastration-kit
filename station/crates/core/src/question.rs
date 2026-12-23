//! An agent's open question (Claude Code's `AskUserQuestion` picker), read from its terminal
//! screen, and the key-by-key plan that answers it.
//!
//! **Why the screen.** While the picker is open, Claude Code writes NOTHING about it to the
//! session log (the `tool_use` and its `tool_result` are written together, after the answer),
//! and the registry only says `waiting` / `"input needed"`. So the question exists only on the
//! pane's screen: [`parse_screen`] reads it from `capture-pane -p -J` text. The card shows what
//! the screen shows: in the preview layout only the focused option's preview, and no
//! descriptions.
//!
//! **Same question** = [`fingerprint`]: the tab headers, the question text, the option labels
//! (never the typed "Type something" row, never check marks) and the registry's
//! `statusUpdatedAt` (it changes on every waiting↔busy flip, so a re-asked identical question
//! is a different question). The bridge recomputes it from the live screen and registry before
//! EVERY key.
//!
//! **Keys** ([`plan`]): arrows from the observed `❯`, one row at a time, never digits (a digit
//! answers a single-select question at once), never onto "Chat about this" (it leaves the
//! picker). "Type something" text is one literal paste. After each key, the next screen must
//! show exactly the predicted change ([`Expect`]) or nothing more is sent.
//!
//! Screen shapes (Claude Code 2.1.334), separator line `────…` above the tab row:
//! ```text
//!  ☐ Fruit                                   ← single-select, one question
//! ←  ☐ Colors  ✔ Submit  →                    ← multi-select or several questions
//! Which colors?
//! ❯ 1. [ ] Red                                ← multi-select rows carry [ ] / [✔]
//!          warm                               ← description (indented)
//!   4. [ ] Type something                     ← "Type something." in single-select
//!      Submit                                 ← "Next" when another tab follows
//! ────
//!   5. Chat about this
//! Enter to select · ↑/↓ to navigate · Esc to cancel
//! ```
//! Preview layout (single-select with a preview): a box `┌ │ └` right of the rows holds the
//! focused option's preview; no descriptions, no "Type something" row, an unnumbered "Chat
//! about this". After the last tab: "Review your answers", ` ● <question>` / `   → <answer>`,
//! optionally `⚠ Some questions are unanswered`, then `1. Submit answers` / `2. Cancel`.
//!
//! **Sets.** Several questions = several tabs; the open tab is marked by color only (a
//! background on its header, `✔ Submit` on the review), so the screen is read with its color
//! codes (`capture-pane -e`) and [`parse_screen`] keeps which tab is highlighted
//! ([`Picker::open_tab`]): two tabs may carry the same header, question and options, and only
//! the highlight tells them apart. Without it a set is not answered. A tab already answered shows
//! `☒` in the tab row, and when revisited its chosen single-select row reads `Dog ✔`. In a set,
//! single-select Enter (and multi-select's "Next", or "Submit" on the last tab) moves to the next
//! tab or the review screen; the registry stamp does not change between tabs. Each card click
//! answers ONE tab ([`Expect::Advanced`]: the plan ends when the screen moved on); the review
//! screen is its own card ([`question_of_review`]) and only its "Submit answers" click sends the
//! set. "Cancel" there declines every question: it is never pressed.
//!
//! **The "Ask" shape** (seen on Claude Code 2.1.354; fixtures `ask-*`). Both shapes are read, so
//! agents on older versions keep working. Everything sits two columns further right:
//! ```text
//!   Ask · Fruit                               ← one question (single- or multi-select)
//!   Ask  Pet ✔   Snacks   Submit              ← a set: `✔` = answered, open tab in REVERSE video
//!
//!   Which pet?                                ← same `│` gutter when long or multi-line
//!
//!   ❯ 1. Cat
//!        quiet
//!     2. Type something else                  ← always the last numbered row; no chat row
//!
//!   ↑/↓ to navigate · enter to select · esc to cancel
//! ```
//! The tab bar and the footer wrap in a narrow terminal, and the footer's wording follows the
//! focused row. There are no previews (the tool refuses them). Every tab's multi-select row is
//! "Next", the last one included. A lone multi-select question's "Submit" submits at once
//! ([`Picker::submits_directly`]): no review follows. A set's review has the Submit tab lit and one
//! `Header:  answer` line per tab (the headers, not the question texts), `Not answered` for a
//! tab without `✔`. The same screen follows a lone multi-select question submitted with nothing
//! chosen (never by the bridge); it is no card.
//!
//! **Answered** means the log shows it: a new result that is no error, for this same question
//! ([`call_asks`]). A screen without a picker is never proof.

use serde::{Deserialize, Serialize};

/// The row that leaves the picker for a chat; never selected.
pub const CHAT_ROW: &str = "Chat about this";
/// The empty "Type something" row (single-select ends with a period; "else" in the Ask shape).
const OTHER_EMPTY: [&str; 3] = ["Type something.", "Type something", "Type something else"];
/// The review screen's title and its warning.
const REVIEW_TITLE: &str = "Review your answers";
const REVIEW_UNANSWERED: &str = "⚠";
/// The Ask shape's review line of a question without an answer.
const ASK_UNANSWERED: &str = "Not answered";
/// Why a review with the warning is never submitted.
pub const UNANSWERED_REASON: &str =
    "The agent's screen says a question is still unanswered; it isn't submitted from here.";
/// Why a set's tab is not answered when the screen doesn't show which tab is open.
pub const OPEN_TAB_UNKNOWN: &str =
    "Can't tell which of the questions is open on the agent's screen; answer in its terminal.";
/// Why an option isn't picked when another one reads the same.
pub const SAME_LABEL: &str =
    "Two options read the same on the agent's screen; answer in its terminal.";
/// Shown on the card in the preview layout.
pub const PREVIEW_LAYOUT_NOTE: &str = "Other options' details aren't shown in this layout.";
/// The preview box's text when the focused option has none.
const NO_PREVIEW: &str = "No preview available";

/// One option of the question, as the screen shows it.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct QOption {
    pub label: String,
    /// Its description; `None` in the preview layout (not shown there) or when it has none.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub description: Option<String>,
}

/// An open question as the card shows it (`Status.question`, set by the bridge).
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct Question {
    /// Every tab header, in order (more than one: a multi-question set).
    pub tabs: Vec<String>,
    /// The question on screen now.
    pub text: String,
    pub multi_select: bool,
    pub options: Vec<QOption>,
    /// The picker offers "Type something" (own text).
    pub other: bool,
    /// The preview layout: only the focused option's preview is readable.
    pub preview_layout: bool,
    /// The focused option's label and its preview (preview layout only).
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub preview: Option<(String, String)>,
    /// See the module doc; echoed back in [`Answer::fingerprint`].
    pub fingerprint: String,
    /// Per tab: answered already (`☒`). Empty when unknown.
    #[serde(default, skip_serializing_if = "Vec::is_empty")]
    pub tabs_answered: Vec<bool>,
    /// A set's open tab (the highlighted header); `None` when the screen doesn't show it.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub open_tab: Option<usize>,
    /// A set's review screen: (question, answer) as the screen lists them (the Ask shape lists
    /// the tab header instead of the question). `text` and `options`
    /// are then empty; its answer is the bare "Submit answers" click.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub review: Option<Vec<(String, String)>>,
    /// The review screen warns that a question is unanswered (it can't be submitted from here).
    #[serde(default, skip_serializing_if = "std::ops::Not::not")]
    pub unanswered: bool,
}

impl Question {
    /// More than one question (a set): answered one tab per click, then the review.
    pub fn is_set(&self) -> bool {
        self.tabs.len() > 1
    }
    /// The set's review screen.
    pub fn is_review(&self) -> bool {
        self.review.is_some()
    }
}

/// The human's answer, from the card's Submit.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct Answer {
    /// The question it answers ([`Question::fingerprint`]).
    pub fingerprint: String,
    /// Chosen option labels (single-select: at most one).
    #[serde(default)]
    pub picks: Vec<String>,
    /// "Type something" text, pasted literally.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub other: Option<String>,
}

/// What happened to one answer.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
#[serde(tag = "status", rename_all = "snake_case")]
pub enum AnswerResult {
    /// The keys went in and the log shows the question's result.
    Answered,
    /// One tab of a set is filled in and the screen moved to the next tab or the review;
    /// nothing was submitted.
    TabDone,
    /// No key was sent; `reason` is one plain sentence.
    Refused { reason: String },
    /// Keys were sent, then something stopped or the log never showed the result. `screen` is
    /// what the terminal showed last (the picker part), for the human to check.
    Uncertain { reason: String, screen: String },
}

/// Why `a` can't answer `q` (shape only), or `None`. "Same question" is NOT checked here: the
/// bridge does that once, against the live screen ([`same_question`]).
pub fn answer_problem(q: &Question, a: &Answer) -> Option<String> {
    if q.is_set() && !q.is_review() && q.open_tab.is_none() {
        return Some(OPEN_TAB_UNKNOWN.into());
    }
    if q.is_review() {
        if q.unanswered {
            return Some(UNANSWERED_REASON.into());
        }
        if !a.picks.is_empty() || a.other.is_some() {
            return Some("The review screen takes no choices.".into());
        }
        return None;
    }
    if let Some(t) = &a.other {
        if !q.other {
            return Some("This question has no \"type something\" choice.".into());
        }
        if t.trim().is_empty() {
            return Some("The typed answer is empty.".into());
        }
        if let Some(p) = crate::wire::send_text_problem(t) {
            return Some(p);
        }
    }
    let mut seen = Vec::new();
    for p in &a.picks {
        if !q.options.iter().any(|o| &o.label == p) {
            return Some(format!("\"{p}\" isn't one of the options."));
        }
        if seen.contains(&p) {
            return Some(format!("\"{p}\" is chosen twice."));
        }
        // A narrow terminal wraps long labels: two can read the same up to the wrap.
        if q.options.iter().filter(|o| &o.label == p).count() > 1 {
            return Some(SAME_LABEL.into());
        }
        seen.push(p);
    }
    let n = a.picks.len() + usize::from(a.other.is_some());
    if n == 0 {
        return Some("Nothing is chosen yet.".into());
    }
    if !q.multi_select && n > 1 {
        return Some("This question takes one answer.".into());
    }
    None
}

/// What kind of row a picker line is.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum RowKind {
    /// One of the question's options.
    Choice,
    /// "Type something" (its label is the typed text once there is some).
    Other,
    /// Multi-select's unnumbered "Next" / "Submit".
    Advance,
    /// "Chat about this": never selected.
    Chat,
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Row {
    pub kind: RowKind,
    pub label: String,
    /// `[ ]` / `[✔]` (multi-select rows).
    pub checked: Option<bool>,
    /// Indented lines under it: a description, or the rest of multi-line typed text.
    pub detail: Vec<String>,
    /// A revisited set tab's single-select choice (`Dog ✔`; the mark is not in `label`).
    pub chosen: bool,
}

impl Row {
    /// The "Type something" row still empty.
    pub fn other_empty(&self) -> bool {
        self.kind == RowKind::Other && OTHER_EMPTY.contains(&self.label.as_str())
    }
    /// The typed text shown (label + continuation lines).
    fn typed(&self) -> String {
        std::iter::once(self.label.as_str())
            .chain(self.detail.iter().map(String::as_str))
            .collect::<Vec<_>>()
            .join("\n")
    }
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Picker {
    pub tabs: Vec<String>,
    /// Per tab: `☒` (answered).
    pub tabs_answered: Vec<bool>,
    /// The highlighted (open) tab; `None` when the text carries no color or it is unclear.
    pub open_tab: Option<usize>,
    pub text: String,
    pub rows: Vec<Row>,
    /// The `❯` row; `None` when unclear.
    pub cursor: Option<usize>,
    pub multi_select: bool,
    pub preview_layout: bool,
    pub preview: Option<String>,
    /// A lone multi-select question's "Submit" submits at once, with no review after it (the
    /// Ask shape).
    pub submits_directly: bool,
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Review {
    pub tabs: Vec<String>,
    /// Per tab: `☒` (answered).
    pub tabs_answered: Vec<bool>,
    /// (question, answer) pairs.
    pub entries: Vec<(String, String)>,
    pub unanswered: bool,
    /// 0 = "Submit answers", 1 = "Cancel"; `None` when unclear.
    pub cursor: Option<usize>,
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub enum Screen {
    Picker(Picker),
    Review(Review),
}

impl Screen {
    pub fn tabs(&self) -> &[String] {
        match self {
            Screen::Picker(p) => &p.tabs,
            Screen::Review(r) => &r.tabs,
        }
    }
}

/// A line of `capture-pane -e` text without its color codes.
struct Line {
    text: String,
    /// Per char: it had a background color.
    bg: Vec<bool>,
    /// Per char: it was in reverse video.
    rev: Vec<bool>,
}

/// Read one line. `reverse`: reverse video at the line's start, left as it is at its end
/// (tmux carries a style over a line break). Plain text passes through unchanged, unmarked.
fn unstyle(l: &str, reverse: &mut bool) -> Line {
    let mut text = String::with_capacity(l.len());
    let mut bg = Vec::new();
    let mut rev = Vec::new();
    let mut on = false;
    let mut chars = l.chars().peekable();
    while let Some(c) = chars.next() {
        if c != '\u{1b}' {
            text.push(c);
            bg.push(on);
            rev.push(*reverse);
            continue;
        }
        match chars.next() {
            // CSI: ESC [ params final; only SGR (`m`) changes the background (below).
            Some('[') => {}
            // OSC (`ESC ] 8 ; ; URL ST` hyperlinks pass through `-e`), and the other string
            // sequences: dropped up to their end, BEL or `ESC \`. Their text stays.
            Some(']' | 'P' | 'X' | '^' | '_') => {
                while let Some(c) = chars.next() {
                    if c == '\u{7}' || c == '\u{1b}' && chars.next_if_eq(&'\\').is_some() {
                        break;
                    }
                }
                continue;
            }
            // Character-set designation: ESC ( B and the like, one more char.
            Some('(' | ')' | '*' | '+') => {
                chars.next();
                continue;
            }
            // Any other two-char sequence (ESC =, ESC 7 …).
            _ => continue,
        }
        let mut params = String::new();
        let mut fin = None;
        for c in chars.by_ref() {
            if c.is_ascii_alphabetic() || c == '~' {
                fin = Some(c);
                break;
            }
            params.push(c);
        }
        if fin != Some('m') {
            continue;
        }
        let ps: Vec<u32> = params.split(';').map(|p| p.parse().unwrap_or(0)).collect();
        let mut i = 0;
        while i < ps.len() {
            match ps[i] {
                0 | 27 => *reverse = false,
                7 => *reverse = true,
                _ => {}
            }
            match ps[i] {
                0 | 49 => on = false,
                40..=47 | 100..=107 => on = true,
                48 => on = true,
                _ => {}
            }
            // 38/48 carry their color as 5;n or 2;r;g;b: skip it.
            if matches!(ps[i], 38 | 48 | 58) {
                i += match ps.get(i + 1) {
                    Some(5) => 2,
                    Some(2) => 4,
                    _ => 0,
                };
            }
            i += 1;
        }
    }
    Line { text, bg, rev }
}

/// Which segment of a tab row (its `☐`/`☒` tabs, then `✔ Submit`) has a background: its index
/// (`tabs.len()` = the review's `✔ Submit`), or `None` unless exactly one has.
fn highlighted(text: &str, bg: &[bool]) -> Option<usize> {
    let chars: Vec<char> = text.chars().collect();
    let starts: Vec<usize> = (0..chars.len())
        .filter(|&i| matches!(chars[i], '☐' | '☒' | '✔') && chars.get(i + 1) == Some(&' '))
        .collect();
    let lit: Vec<usize> = (0..starts.len())
        .filter(|&k| {
            let end = starts.get(k + 1).copied().unwrap_or(chars.len());
            (starts[k]..end).any(|i| bg.get(i) == Some(&true) && !chars[i].is_whitespace())
        })
        .collect();
    match lit.as_slice() {
        [one] => Some(*one),
        _ => None,
    }
}

fn is_separator(l: &str) -> bool {
    !l.is_empty() && l.chars().all(|c| c == '─')
}

/// Tab headers of a tab row with their `☒` (answered) marks, or `None` when `l` isn't one.
fn tab_row(l: &str) -> Option<Vec<(String, bool)>> {
    let body = if let Some(rest) = l.strip_prefix('←') {
        rest.trim_end().strip_suffix('→')?
    } else if l.starts_with(" ☐ ") || l.starts_with(" ☒ ") {
        l
    } else {
        return None;
    };
    let tabs: Vec<(String, bool)> = body
        .split("  ")
        .map(str::trim)
        .filter_map(|t| {
            t.strip_prefix("☐ ")
                .map(|h| (h, false))
                .or_else(|| t.strip_prefix("☒ ").map(|h| (h, true)))
                .map(|(h, done)| (h.trim().to_owned(), done))
        })
        .collect();
    (!tabs.is_empty()).then_some(tabs)
}

/// The Ask shape's header.
struct AskHeader {
    /// (header, `✔`) per question.
    tabs: Vec<(String, bool)>,
    /// A set's lit cell (`tabs.len()` = "Submit"); `None` when not exactly one is lit.
    lit: Option<usize>,
    /// It is a set's tab bar, not one question's `Ask · Header`.
    bar: bool,
    /// The first line after it.
    end: usize,
}

/// The Ask shape's header at line `i`, or `None` when it isn't one. A set's tab bar runs to the
/// next blank line: ` Header ` or ` Header ✔ ` cells, one space between them, the last "Submit".
fn ask_header(lines: &[Line], i: usize) -> Option<AskHeader> {
    let first = lines[i].text.trim_end();
    if let Some(h) = first.strip_prefix("  Ask · ") {
        let h = h.trim();
        return (!h.is_empty()).then(|| AskHeader {
            tabs: vec![(h.to_owned(), false)],
            lit: None,
            bar: false,
            end: i + 1,
        });
    }
    if !first.starts_with("  Ask  ") {
        return None;
    }
    let mut cells: Vec<(String, bool)> = Vec::new(); // text, lit
    let mut end = i;
    while let Some(l) = lines.get(end).filter(|l| !l.text.trim().is_empty()) {
        // After "  Ask " (or a wrapped line's indent) every cell starts with its own space.
        let skip = if end == i { 6 } else { 2 };
        let chars: Vec<char> = l.text.chars().collect();
        if chars.iter().take(2).any(|c| *c != ' ') {
            return None;
        }
        let mut at = skip;
        while at < chars.len() {
            if chars[at] == ' ' {
                at += 1;
                continue;
            }
            // A cell's text ends where two spaces follow (its own and the gap).
            let mut to = at;
            while to < chars.len()
                && !(chars[to] == ' ' && chars.get(to + 1).is_none_or(|c| *c == ' '))
            {
                to += 1;
            }
            let lit = (at..to).any(|k| l.rev[k]);
            cells.push((chars[at..to].iter().collect(), lit));
            at = to;
        }
        end += 1;
    }
    let (last, _) = cells.last()?;
    // One question never has a tab bar here: with one, what its Submit does would be a guess.
    if last != "Submit" || cells.len() < 3 {
        return None;
    }
    let mut lit = (0..cells.len()).filter(|&k| cells[k].1);
    let lit = lit.next().filter(|_| lit.next().is_none());
    cells.pop();
    let tabs = cells
        .into_iter()
        .map(|(t, _)| match t.strip_suffix(" ✔") {
            Some(h) => (h.trim().to_owned(), true),
            None => (t, false),
        })
        .collect();
    Some(AskHeader {
        tabs,
        lit,
        bar: true,
        end,
    })
}

/// Where the Ask shape's footer starts in `lines`: after a blank line, at the picker's indent,
/// key hints ending in "esc to cancel" (wrapped when narrow). The narrower the terminal, the more
/// hints are dropped from the front, so any of them can come first (seen at 36 to 110 columns).
fn ask_footer(lines: &[&str]) -> Option<usize> {
    const HINTS: [&str; 5] = [
        "  ↑/↓ to ",
        "  ←/→ to ",
        "  ← to ",
        "  enter to ",
        "  space to ",
    ];
    (1..lines.len()).find(|&i| {
        lines[i - 1].trim().is_empty()
            && HINTS.iter().any(|h| lines[i].starts_with(h))
            && lines[i..]
                .iter()
                .take_while(|l| !l.trim().is_empty() && !l.starts_with('─'))
                .flat_map(|l| l.split_whitespace())
                .collect::<Vec<_>>()
                .join(" ")
                .ends_with("esc to cancel")
    })
}

/// A terminal too short for every row says so under the rows: `  +2 more options`, `  +1 more option`.
/// At the picker's indent: an option's own label has its number before it, a description or a
/// wrapped label is further right.
fn rows_hidden(l: &str) -> bool {
    l.strip_prefix("  +")
        .and_then(|r| {
            r.strip_suffix(" more options")
                .or_else(|| r.strip_suffix(" more option"))
        })
        .is_some_and(|n| !n.is_empty() && n.chars().all(|c| c.is_ascii_digit()))
}

/// The Ask shape's picker or review below its header `h`.
fn parse_ask(h: AskHeader, lines: &[&str]) -> Option<Screen> {
    let rest = &lines[h.end..];
    // A picker (and a review) must end at its footer.
    let body = &rest[..ask_footer(rest)?];
    // Hidden rows could hold marks, or be what an arrow lands on: never answered from here.
    if body.iter().any(|l| rows_hidden(l)) {
        return None;
    }
    // Two columns further right than the older shape, which the row readers know.
    let body: Vec<&str> = body
        .iter()
        .map(|l| match l.strip_prefix("  ") {
            Some(l) => Some(l),
            None => l.is_empty().then_some(*l),
        })
        .collect::<Option<_>>()?;
    let first = body.iter().position(|l| !l.is_empty())?;
    let n = h.tabs.len();
    let (tabs, answered): (Vec<String>, Vec<bool>) = h.tabs.into_iter().unzip();
    if let Some(r) = parse_ask_review(&tabs, h.bar.then_some(&answered), &body[first..]) {
        // A set's review has the Submit tab lit.
        return (!h.bar || h.lit == Some(n)).then_some(Screen::Review(r));
    }
    if h.lit == Some(n) {
        return None;
    }
    parse_picker(tabs, answered, &body[first..], false).map(|mut p| {
        p.open_tab = h.lit;
        p.submits_directly = !h.bar;
        Screen::Picker(p)
    })
}

/// The Ask shape's review: one `Header:  answer` line per tab, in tab order (an answer's further
/// lines are indented under it), then the two rows. Anything else: `None`. `answered`: the tabs'
/// `✔` marks (a lone question has none: its answer line tells).
fn parse_ask_review(
    tabs: &[String],
    answered: Option<&Vec<bool>>,
    body: &[&str],
) -> Option<Review> {
    let mut entries: Vec<(String, String)> = Vec::new();
    let mut rows: Vec<(bool, &str)> = Vec::new();
    for l in body.iter().filter(|l| !l.is_empty()) {
        if let Some((focused, Some(n), label)) = row_line(l) {
            if n as usize != rows.len() + 1 {
                return None;
            }
            rows.push((focused, label));
            continue;
        }
        if !rows.is_empty() {
            return None;
        }
        if l.starts_with(' ') {
            let e = entries.last_mut()?;
            e.1.push('\n');
            e.1.push_str(l.trim());
            continue;
        }
        let tab = tabs.get(entries.len())?;
        // The tab bar cuts a long header (`A rather long…`); this line has it whole.
        let header = match tab.strip_suffix('…') {
            Some(cut) if l.starts_with(cut) => &l[..l.find(":  ")?],
            _ => tab.as_str(),
        };
        let a = l.strip_prefix(header)?.strip_prefix(':')?;
        if !(a.is_empty() || a.starts_with(' ')) {
            return None;
        }
        entries.push((header.to_owned(), a.trim().to_owned()));
    }
    let [(submit, "Submit answers"), (cancel, "Cancel")] = rows.as_slice() else {
        return None;
    };
    if entries.len() != tabs.len() {
        return None;
    }
    // A tab's `✔` decides, not the words "Not answered" (they could be typed).
    let tabs_answered = match answered {
        Some(marks) => marks.clone(),
        None => entries.iter().map(|(_, a)| a != ASK_UNANSWERED).collect(),
    };
    Some(Review {
        unanswered: tabs_answered.contains(&false),
        tabs: tabs.to_vec(),
        tabs_answered,
        entries,
        cursor: match (submit, cancel) {
            (true, false) => Some(0),
            (false, true) => Some(1),
            _ => None,
        },
    })
}

/// `❯ 3. Cherry` / `  2. [ ] Y` / `❯    Submit` / `  Chat about this` → (focused, number, rest).
fn row_line(l: &str) -> Option<(bool, Option<u32>, &str)> {
    let (focused, rest) = if let Some(r) = l.strip_prefix("❯ ") {
        (true, r)
    } else {
        (false, l.strip_prefix("  ")?)
    };
    let digits: String = rest.chars().take_while(char::is_ascii_digit).collect();
    if !digits.is_empty()
        && let Some(after) = rest[digits.len()..].strip_prefix(". ")
    {
        return Some((focused, digits.parse().ok(), after.trim_end()));
    }
    let t = rest.trim();
    // Unnumbered rows: multi-select's Next/Submit (3 more spaces), preview layout's chat.
    let advance = rest.starts_with("   ") && (t == "Next" || t == "Submit");
    (advance || t == CHAT_ROW).then_some((focused, None, t))
}

fn unstyle_all(screen: &str) -> Vec<Line> {
    let mut reverse = false;
    screen.lines().map(|l| unstyle(l, &mut reverse)).collect()
}

/// The picker's header (either shape): the LAST one right under a separator.
fn header_line(styled: &[Line], lines: &[&str]) -> Option<usize> {
    (1..lines.len()).rev().find(|&i| {
        is_separator(lines[i - 1])
            && (tab_row(lines[i]).is_some() || ask_header(styled, i).is_some())
    })
}

/// Read the picker or review screen from a pane's text (`capture-pane -p -J`), or `None` when
/// no question picker is on screen.
pub fn parse_screen(screen: &str) -> Option<Screen> {
    // Color codes (`capture-pane -e`) only say which tab is open; the rest reads the text.
    let styled = unstyle_all(screen);
    let lines: Vec<&str> = styled.iter().map(|l| l.text.trim_end()).collect();
    let t = header_line(&styled, &lines)?;
    if let Some(h) = ask_header(&styled, t) {
        return parse_ask(h, &lines);
    }
    let (tabs, tabs_answered): (Vec<String>, Vec<bool>) = tab_row(lines[t])?.into_iter().unzip();
    let open_tab = highlighted(&styled[t].text, &styled[t].bg).filter(|&i| i < tabs.len());
    let body: Vec<&str> = lines[t + 1..]
        .iter()
        .copied()
        .take_while(|l| !l.trim_start().starts_with("Enter to select"))
        .collect();
    let first = body.iter().position(|l| !l.trim().is_empty())?;
    if body[first].trim() == REVIEW_TITLE {
        return parse_review(tabs, tabs_answered, &body[first + 1..]).map(Screen::Review);
    }
    // A picker must end at its footer.
    if t + 1 + body.len() >= lines.len() {
        return None;
    }
    parse_picker(tabs, tabs_answered, &body[first..], true).map(|mut p| {
        p.open_tab = open_tab;
        Screen::Picker(p)
    })
}

fn parse_review(tabs: Vec<String>, tabs_answered: Vec<bool>, body: &[&str]) -> Option<Review> {
    let mut r = Review {
        tabs,
        tabs_answered,
        entries: Vec::new(),
        unanswered: false,
        cursor: None,
    };
    let mut submit_seen = false;
    for &l in body {
        if is_separator(l) {
            break;
        }
        // Claude Code 2.1.337 draws a dim gutter beside a long or multi-line question: ` │ ● q`,
        // then ` │   more of q`, a bare ` │` for a blank line in it. Read ONLY there: a
        // bar anywhere else is unexpected.
        if let Some(rest) = l
            .strip_prefix(" │")
            .filter(|r| r.is_empty() || r.starts_with(' '))
        {
            if let Some(q) = rest.strip_prefix(" ● ") {
                r.entries.push((q.trim().to_owned(), String::new()));
                continue;
            }
            let t = rest.trim();
            match r.entries.last_mut() {
                // More of the question (empty: its blank line): never an answer (`→`), never
                // after one started or after "Submit answers".
                Some(e) if e.1.is_empty() && !submit_seen && !t.starts_with('→') => {
                    e.0.push('\n');
                    e.0.push_str(t);
                    continue;
                }
                _ => return None,
            }
        }
        let t = l.trim();
        if t.starts_with(REVIEW_UNANSWERED) {
            r.unanswered = true;
        } else if let Some(q) = l.strip_prefix(" ● ") {
            r.entries.push((q.trim().to_owned(), String::new()));
        } else if let Some(a) = l.trim_start().strip_prefix("→ ") {
            let e = r.entries.last_mut()?;
            e.1 = a.to_owned();
        } else if let Some((focused, Some(n), label)) = row_line(l) {
            match (n, label) {
                (1, "Submit answers") => submit_seen = true,
                (2, "Cancel") => {}
                _ => return None,
            }
            if focused {
                if r.cursor.is_some() {
                    r.cursor = None;
                    return Some(r); // two focus marks: unclear
                }
                r.cursor = Some(n as usize - 1);
            }
        } else if !t.is_empty() && !r.entries.is_empty() && !submit_seen {
            // A wrapped line: of the question until its answer starts, then of the answer.
            let e = r.entries.last_mut()?;
            let into = if e.1.is_empty() { &mut e.0 } else { &mut e.1 };
            into.push('\n');
            into.push_str(t);
        }
    }
    submit_seen.then_some(r)
}

/// `previews`: this shape can have the preview layout.
fn parse_picker(
    tabs: Vec<String>,
    tabs_answered: Vec<bool>,
    body: &[&str],
    previews: bool,
) -> Option<Picker> {
    // The preview box column, if any: where `┌` sits on the first row line.
    let split = body.iter().filter(|_| previews).find_map(|l| {
        row_line(l)?;
        l.chars().position(|c| c == '┌')
    });
    // The box starts on the first row line: the question text above it is never cut.
    let first_row = body.iter().position(|l| row_line(l).is_some()).unwrap_or(0);
    let (left, right): (Vec<String>, Vec<String>) = body
        .iter()
        .enumerate()
        .map(|(i, l)| match split.filter(|_| i >= first_row) {
            Some(c) => {
                let left: String = l.chars().take(c).collect();
                let right: String = l.chars().skip(c).collect();
                (left.trim_end().to_owned(), right)
            }
            None => (l.to_string(), String::new()),
        })
        .unzip();
    let preview = split.and_then(|_| {
        let inner: Vec<String> = right
            .iter()
            .skip_while(|r| !r.starts_with('┌'))
            .skip(1)
            .take_while(|r| !r.starts_with('└'))
            .map(|r| {
                r.trim_end()
                    .trim_start_matches('│')
                    .trim_end_matches('│')
                    .trim_end()
                    .strip_prefix(' ')
                    .unwrap_or_default()
                    .to_owned()
            })
            .collect();
        let text = inner.join("\n").trim_end().to_owned();
        (!text.is_empty() && text != NO_PREVIEW).then_some(text)
    });
    let mut text: Vec<&str> = Vec::new();
    let mut rows: Vec<Row> = Vec::new();
    let mut focus: Vec<usize> = Vec::new();
    for l in &left {
        if is_separator(l) {
            continue;
        }
        if let Some((focused, num, rest)) = row_line(l) {
            let (checked, label) = if let Some(r) = rest.strip_prefix("[ ] ") {
                (Some(false), r)
            } else if let Some(r) = rest.strip_prefix("[✔] ") {
                (Some(true), r)
            } else {
                (None, rest)
            };
            // A revisited set tab marks its single-select choice `Dog ✔`.
            let (chosen, label) = match label.trim_end().strip_suffix(" ✔") {
                Some(l) if checked.is_none() => (true, l),
                _ => (false, label),
            };
            let kind = if label == CHAT_ROW {
                RowKind::Chat
            } else if num.is_none() {
                RowKind::Advance
            } else {
                RowKind::Choice
            };
            if focused {
                focus.push(rows.len());
            }
            rows.push(Row {
                kind,
                label: label.trim().to_owned(),
                checked,
                detail: Vec::new(),
                chosen,
            });
            continue;
        }
        let t = l.trim();
        if t.is_empty() {
            continue;
        }
        match rows.last_mut() {
            // The question, without the dim `│ ` gutter of a long or multi-line one.
            // A bare `│` is a blank line of the question.
            None => text.push(match t.strip_prefix("│ ") {
                Some(q) if l.starts_with("│ ") => q.trim_start(),
                _ if l == "│" => "",
                _ => t,
            }),
            // Indented continuation: a description or more typed text.
            Some(r) if l.starts_with("     ") && r.kind != RowKind::Chat => {
                r.detail.push(t.to_owned());
            }
            // The preview layout's "Notes: press n …" sits right of the rows: cut away above.
            Some(_) => {}
        }
    }
    if text.is_empty() || !rows.iter().any(|r| r.kind == RowKind::Choice) {
        return None;
    }
    // The list layout's last numbered row before "Chat about this" is "Type something".
    if split.is_none()
        && let Some(i) = rows.iter().rposition(|r| r.kind == RowKind::Choice)
    {
        rows[i].kind = RowKind::Other;
    }
    let multi_select = rows
        .iter()
        .filter(|r| r.kind == RowKind::Choice)
        .all(|r| r.checked.is_some());
    // Two focus marks (the preview layout keeps a dim one on the option while "Chat about this"
    // is focused): it is the chat row if that is one of them, else unclear.
    let cursor = match focus.as_slice() {
        [one] => Some(*one),
        many => many
            .iter()
            .copied()
            .find(|&i| rows[i].kind == RowKind::Chat),
    };
    Some(Picker {
        tabs,
        tabs_answered,
        open_tab: None,
        text: text.join("\n"),
        rows,
        cursor,
        multi_select,
        preview_layout: split.is_some(),
        preview,
        submits_directly: false,
    })
}

/// The labels of the question's own options, in screen order.
pub fn option_labels(p: &Picker) -> Vec<&str> {
    p.rows
        .iter()
        .filter(|r| r.kind == RowKind::Choice)
        .map(|r| r.label.as_str())
        .collect()
}

/// "Same question" (module doc). `status_updated_at`: the registry's `statusUpdatedAt`.
pub fn fingerprint(p: &Picker, status_updated_at: Option<u64>) -> String {
    // In a set, WHICH tab is open is part of it: two tabs may read the same.
    let open = if p.tabs.len() > 1 {
        format!(
            "\nopen:{}",
            p.open_tab.map_or("-".into(), |i| i.to_string())
        )
    } else {
        String::new()
    };
    format!(
        "tabs:{}{open}\nq:{}\nopts:{}\nreg:{}",
        p.tabs.join(US),
        words(&p.text),
        option_labels(p).join(US),
        reg_text(status_updated_at)
    )
}

/// Separators inside a fingerprint (never in screen text).
const US: &str = "\u{1f}";
const RS: &str = "\u{1e}";

/// Text with its whitespace runs made single spaces (the terminal re-wraps on resize).
fn words(t: &str) -> String {
    t.split_whitespace().collect::<Vec<_>>().join(" ")
}

fn reg_text(v: Option<u64>) -> String {
    v.map_or_else(|| "-".to_owned(), |v| v.to_string())
}

/// The card's view of a picker screen.
pub fn question_of(p: &Picker, status_updated_at: Option<u64>) -> Question {
    let focused = p.cursor.map(|i| &p.rows[i]);
    Question {
        tabs: p.tabs.clone(),
        text: p.text.clone(),
        multi_select: p.multi_select,
        options: p
            .rows
            .iter()
            .filter(|r| r.kind == RowKind::Choice)
            .map(|r| QOption {
                label: r.label.clone(),
                description: (!p.preview_layout && !r.detail.is_empty())
                    .then(|| r.detail.join(" ")),
            })
            .collect(),
        other: p.rows.iter().any(|r| r.kind == RowKind::Other),
        preview_layout: p.preview_layout,
        preview: match (focused, &p.preview) {
            (Some(r), Some(t)) if r.kind == RowKind::Choice => Some((r.label.clone(), t.clone())),
            _ => None,
        },
        fingerprint: fingerprint(p, status_updated_at),
        tabs_answered: p.tabs_answered.clone(),
        open_tab: p.open_tab,
        review: None,
        unanswered: false,
    }
}

/// A set's review screen as the card shows it: its answer is the bare "Submit answers" click.
pub fn question_of_review(r: &Review, status_updated_at: Option<u64>) -> Question {
    Question {
        tabs: r.tabs.clone(),
        text: REVIEW_TITLE.into(),
        multi_select: false,
        options: Vec::new(),
        other: false,
        preview_layout: false,
        preview: None,
        fingerprint: review_fingerprint(r, status_updated_at),
        tabs_answered: r.tabs_answered.clone(),
        open_tab: None,
        review: Some(r.entries.clone()),
        unanswered: r.unanswered,
    }
}

/// "Same review": the tabs, every (question, answer) line, the warning and the registry stamp.
pub fn review_fingerprint(r: &Review, status_updated_at: Option<u64>) -> String {
    let entries: Vec<String> = r
        .entries
        .iter()
        .map(|(q, a)| format!("{}{US}{}", words(q), words(a)))
        .collect();
    format!(
        "tabs:{}\nreview:{}\nunanswered:{}\nreg:{}",
        r.tabs.join(US),
        entries.join(RS),
        r.unanswered,
        reg_text(status_updated_at)
    )
}

/// Is `s` (a fresh screen) still the question with `fp`? A set's review: exactly the reviewed
/// answers ([`review_fingerprint`]). A single question's review: same tabs, it lists exactly
/// that one question, and the same registry stamp (the labels aren't shown there).
pub fn same_question(s: &Screen, fp: &str, status_updated_at: Option<u64>) -> bool {
    match s {
        Screen::Picker(p) => fingerprint(p, status_updated_at) == fp,
        Screen::Review(r) if r.tabs.len() > 1 => review_fingerprint(r, status_updated_at) == fp,
        Screen::Review(r) => {
            let [(q, _)] = r.entries.as_slice() else {
                return false;
            };
            let head = format!("tabs:{}\nq:{}\nopts:", r.tabs.join(US), words(q));
            fp.starts_with(&head) && fp.ends_with(&format!("\nreg:{}", reg_text(status_updated_at)))
        }
    }
}

/// Did an `AskUserQuestion` call with this `input` (pretty JSON, `truncated` when cut) ask what
/// `s` shows? The tab headers must be the call's, in order, and the question on screen one of its
/// questions. Spaces don't count: the terminal wraps, also inside long words. A cut input is
/// no longer JSON: then the first header and a lone question's text must be in it.
pub fn call_asks(s: &Screen, input: &str, truncated: bool) -> bool {
    fn bare(t: &str) -> String {
        t.split_whitespace().collect()
    }
    // The tab bar cuts a long header: `A rather long…`.
    fn header_is(shown: &str, real: &str) -> bool {
        let (shown, real) = (bare(shown), bare(real));
        match shown.strip_suffix('…') {
            Some(cut) => real.starts_with(cut),
            None => real == shown,
        }
    }
    let tabs = s.tabs();
    let text = match s {
        Screen::Picker(p) => Some(p.text.as_str()),
        Screen::Review(_) => None,
    };
    if truncated {
        let input = input
            .replace("\\n", " ")
            .replace("\\t", " ")
            .replace("\\\"", "\"")
            .replace("\\\\", "\\");
        let input = bare(&input);
        let has = |t: &str| input.contains(bare(t).trim_end_matches('…'));
        return tabs.first().is_some_and(|h| has(h)) && (tabs.len() > 1 || text.is_none_or(has));
    }
    let Ok(v) = serde_json::from_str::<serde_json::Value>(input) else {
        return false;
    };
    let asked: Vec<(&str, &str)> = v["questions"]
        .as_array()
        .into_iter()
        .flatten()
        .map(|q| {
            let get = |k: &str| q[k].as_str().unwrap_or_default();
            (get("header"), get("question"))
        })
        .collect();
    asked.len() == tabs.len()
        && asked.iter().zip(tabs).all(|((h, _), t)| header_is(t, h))
        && text.is_none_or(|t| asked.iter().any(|(_, q)| bare(q) == bare(t)))
}

/// Whitespace-insensitive text equality (the terminal wraps long typed text).
fn same_words(a: &str, b: &str) -> bool {
    a.split_whitespace().eq(b.split_whitespace())
}

/// A key the bridge may press. Only these: never a digit, never text.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Key {
    Up,
    Down,
    Enter,
}

impl Key {
    /// The tmux `send-keys` key name.
    pub fn tmux_name(self) -> &'static str {
        match self {
            Key::Up => "Up",
            Key::Down => "Down",
            Key::Enter => "Enter",
        }
    }
}

/// What the next screen must show after a step.
#[derive(Debug, Clone, PartialEq, Eq)]
pub enum Expect {
    /// The picker with `❯` on this row.
    Cursor(usize),
    /// The picker with this row's mark flipped to this value.
    Checked(usize, bool),
    /// The "Type something" row showing the pasted text.
    Typed(usize),
    /// The review screen.
    Review,
    /// The review screen with `❯` on this row.
    ReviewCursor(usize),
    /// A set's tab is done: the screen shows another open tab of these `tabs` than `from`, or
    /// their review. Nothing more is pressed for this click.
    Advanced { tabs: Vec<String>, from: usize },
    /// No picker any more (the answer went in).
    Gone,
}

/// The plan's next move.
#[derive(Debug, Clone, PartialEq, Eq)]
pub enum Step {
    Key(Key, Expect),
    /// Paste the "Type something" text (one literal paste), then expect it on screen.
    Paste(Expect),
    /// The last key was the submitting one: nothing more to do.
    Done,
    /// Stop, sending nothing more; one plain sentence why.
    Stop(String),
}

/// Has `s` reached what `e` predicted?
pub fn reached(s: Option<&Screen>, e: &Expect, a: &Answer) -> bool {
    match (e, s) {
        (Expect::Gone, None) => true,
        (Expect::Cursor(i), Some(Screen::Picker(p))) => p.cursor == Some(*i),
        (Expect::Checked(i, v), Some(Screen::Picker(p))) => {
            p.rows.get(*i).and_then(|r| r.checked) == Some(*v) && p.cursor == Some(*i)
        }
        (Expect::Typed(i), Some(Screen::Picker(p))) => p.rows.get(*i).is_some_and(|r| {
            a.other
                .as_deref()
                .is_some_and(|t| same_words(&r.typed(), t))
        }),
        (Expect::Review, Some(Screen::Review(_))) => true,
        (Expect::ReviewCursor(i), Some(Screen::Review(r))) => r.cursor == Some(*i),
        (Expect::Advanced { tabs, .. }, Some(Screen::Review(r))) => &r.tabs == tabs,
        (Expect::Advanced { tabs, from }, Some(Screen::Picker(p))) => {
            &p.tabs == tabs && p.open_tab.is_some_and(|j| j != *from)
        }
        _ => false,
    }
}

/// One arrow toward row `to`, or `None` when already there. Never onto the chat row.
fn toward(p: &Picker, at: usize, to: usize) -> Option<Step> {
    if at == to {
        return None;
    }
    let next = if to > at { at + 1 } else { at - 1 };
    if p.rows[next].kind == RowKind::Chat {
        return Some(Step::Stop(
            "The next row is \"Chat about this\"; stopped.".into(),
        ));
    }
    let key = if to > at { Key::Down } else { Key::Up };
    Some(Step::Key(key, Expect::Cursor(next)))
}

/// The next step to answer with `a`, from screen `s` (already checked to be the same
/// question). `pasted`: the "Type something" text went in already (never pasted twice).
pub fn plan(s: &Screen, a: &Answer, pasted: bool) -> Step {
    let p = match s {
        Screen::Review(r) => return plan_review(r, a),
        Screen::Picker(p) => p,
    };
    // In a set, the submitting key of a tab only moves on to the next tab or the review.
    let set = p.tabs.len() > 1;
    let open = match (set, p.open_tab) {
        (false, _) => 0,
        (true, Some(i)) => i,
        (true, None) => return Step::Stop(OPEN_TAB_UNKNOWN.into()),
    };
    let done = || {
        if set {
            Expect::Advanced {
                tabs: p.tabs.clone(),
                from: open,
            }
        } else {
            Expect::Gone
        }
    };
    let Some(at) = p.cursor else {
        return Step::Stop("Can't tell which row is selected on the agent's screen.".into());
    };
    if p.rows[at].kind == RowKind::Chat {
        // Leave the chat row upward: the row above it is a choice, never the chat row.
        return match at.checked_sub(1) {
            Some(up) if p.rows[up].kind != RowKind::Chat => Step::Key(Key::Up, Expect::Cursor(up)),
            _ => Step::Stop("Can't leave \"Chat about this\" safely.".into()),
        };
    }
    let other_row = p.rows.iter().position(|r| r.kind == RowKind::Other);
    if !p.multi_select {
        let target = match &a.other {
            Some(_) => other_row,
            None => p
                .rows
                .iter()
                .position(|r| r.kind == RowKind::Choice && a.picks.first() == Some(&r.label)),
        };
        let Some(to) = target else {
            return Step::Stop("The chosen answer isn't on the agent's screen.".into());
        };
        if let Some(step) = toward(p, at, to) {
            return step;
        }
        if a.other.is_some() {
            return other_then_enter(p, to, a, pasted, done());
        }
        return Step::Key(Key::Enter, done());
    }
    // Multi-select: fix every mark top-down, then the typed text, then Submit.
    for (i, r) in p.rows.iter().enumerate() {
        let want = match r.kind {
            RowKind::Choice => a.picks.contains(&r.label),
            RowKind::Other => {
                if a.other.is_none() {
                    if r.checked == Some(true) || !r.other_empty() {
                        return Step::Stop(
                            "The agent's own \"Type something\" box is in use; answer in the \
                             terminal."
                                .into(),
                        );
                    }
                    continue;
                }
                if pasted {
                    if !a
                        .other
                        .as_deref()
                        .is_some_and(|t| same_words(&r.typed(), t))
                    {
                        return Step::Stop(
                            "The typed answer doesn't show on the agent's screen as sent.".into(),
                        );
                    }
                    continue;
                }
                if let Some(step) = toward(p, at, i) {
                    return step;
                }
                return other_then_enter(p, i, a, false, Expect::Typed(i));
            }
            _ => continue,
        };
        if r.checked != Some(want) {
            if let Some(step) = toward(p, at, i) {
                return step;
            }
            return Step::Key(Key::Enter, Expect::Checked(i, want));
        }
    }
    let Some(adv) = p.rows.iter().position(|r| r.kind == RowKind::Advance) else {
        return Step::Stop("No Submit row on the agent's screen.".into());
    };
    // "Next" leads to another tab: only in a set. The last tab's "Submit" leads to the review.
    let label = p.rows[adv].label.as_str();
    if !(label == "Submit" || set && label == "Next") {
        return Step::Stop(format!("Unexpected \"{label}\" row on the agent's screen."));
    }
    if let Some(step) = toward(p, at, adv) {
        return step;
    }
    // Every mark and the typed text were just read as wanted from this same screen.
    let next = if set || p.submits_directly {
        done()
    } else {
        Expect::Review
    };
    Step::Key(Key::Enter, next)
}

/// On the "Type something" row `i`: paste once (it must be empty first), then (single-select)
/// Enter once the screen shows the text.
fn other_then_enter(p: &Picker, i: usize, a: &Answer, pasted: bool, after: Expect) -> Step {
    let r = &p.rows[i];
    if !pasted {
        if !r.other_empty() {
            return Step::Stop(
                "The agent's own \"Type something\" box already holds text; answer in the \
                 terminal."
                    .into(),
            );
        }
        return Step::Paste(Expect::Typed(i));
    }
    if !a
        .other
        .as_deref()
        .is_some_and(|t| same_words(&r.typed(), t))
    {
        return Step::Stop("The typed answer doesn't show on the agent's screen as sent.".into());
    }
    Step::Key(Key::Enter, after)
}

fn plan_review(r: &Review, a: &Answer) -> Step {
    if r.unanswered {
        return Step::Stop(UNANSWERED_REASON.into());
    }
    if r.tabs.len() > 1 {
        // A set: the reviewed answers were checked by the fingerprint (and an answer with
        // choices was refused at Submit); only the final click is left. Enter ONLY on "Submit
        // answers" (row 0): "Cancel" declines every question.
        return match r.cursor {
            Some(0) => Step::Key(Key::Enter, Expect::Gone),
            Some(1) => Step::Key(Key::Up, Expect::ReviewCursor(0)),
            _ => Step::Stop("Can't tell which row is selected on the agent's screen.".into()),
        };
    }
    let [(_, shown)] = r.entries.as_slice() else {
        return Step::Stop("The review screen lists more than one question.".into());
    };
    if !review_matches(shown, a) {
        return Step::Stop(format!(
            "The agent's review screen shows \"{shown}\", not the chosen answer."
        ));
    }
    match r.cursor {
        Some(0) => Step::Key(Key::Enter, Expect::Gone),
        Some(1) => Step::Key(Key::Up, Expect::ReviewCursor(0)),
        _ => Step::Stop("Can't tell which row is selected on the agent's screen.".into()),
    }
}

/// Does the review screen's answer line show `a`? The picks in screen order (the bridge sorts
/// them so), then the typed text: plain (`teal`) or quoted with `"` escaped (seen for text with
/// spaces and quotes), so both forms are accepted.
pub fn review_matches(shown: &str, a: &Answer) -> bool {
    let with = |other: Option<String>| {
        let mut parts = a.picks.clone();
        parts.extend(other);
        parts.join(", ")
    };
    let plain = with(a.other.clone());
    let quoted = with(
        a.other
            .as_ref()
            .map(|t| format!("\"{}\"", t.replace('"', "\\\""))),
    );
    same_words(shown, &plain) || same_words(shown, &quoted)
}

/// The picker part of a screen (from the separator above its tab row), for an uncertain
/// result; the whole tail when there is no picker.
pub fn picker_part(screen: &str) -> String {
    let styled = unstyle_all(screen);
    let lines: Vec<&str> = styled.iter().map(|l| l.text.trim_end()).collect();
    let start = header_line(&styled, &lines).unwrap_or(lines.len().saturating_sub(12));
    lines[start..]
        .iter()
        .filter(|l| !l.is_empty() && !is_separator(l))
        .copied()
        .collect::<Vec<_>>()
        .join("\n")
}
