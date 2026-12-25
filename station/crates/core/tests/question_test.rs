//! The question picker read from real screens (fixtures/question, captured from a
//! throwaway Claude Code 2.1.334 session) and the key plan that answers it.

use observatory_core::question::*;

fn fx(name: &str) -> String {
    let p = format!(
        "{}/tests/fixtures/question/{name}.txt",
        env!("CARGO_MANIFEST_DIR")
    );
    std::fs::read_to_string(&p).unwrap_or_else(|e| panic!("{p}: {e}"))
}

fn picker(name: &str) -> Picker {
    match parse_screen(&fx(name)) {
        Some(Screen::Picker(p)) => p,
        other => panic!("{name}: not a picker: {other:?}"),
    }
}

fn review(name: &str) -> Review {
    match parse_screen(&fx(name)) {
        Some(Screen::Review(r)) => r,
        other => panic!("{name}: not a review: {other:?}"),
    }
}

fn kinds(p: &Picker) -> Vec<RowKind> {
    p.rows.iter().map(|r| r.kind).collect()
}

fn ans(q: &Question, picks: &[&str], other: Option<&str>) -> Answer {
    Answer {
        fingerprint: q.fingerprint.clone(),
        picks: picks.iter().map(|s| s.to_string()).collect(),
        other: other.map(str::to_owned),
    }
}

fn step(name: &str, picks: &[&str], other: Option<&str>, pasted: bool) -> Step {
    let s = parse_screen(&fx(name)).unwrap();
    let a = Answer {
        fingerprint: String::new(),
        picks: picks.iter().map(|s| s.to_string()).collect(),
        other: other.map(str::to_owned),
    };
    plan(&s, &a, pasted)
}

use RowKind::{Advance, Chat, Choice, Other};

#[test]
fn list_layout_single_select_reads_whole() {
    let p = picker("list-open");
    assert_eq!(p.tabs, ["One"]);
    assert_eq!(p.text, "Pick one");
    assert_eq!(kinds(&p), [Choice, Choice, Other, Chat]);
    assert_eq!(p.cursor, Some(0));
    assert!(!p.multi_select && !p.preview_layout);
    assert!(p.rows[2].other_empty());
    let q = question_of(&p, Some(7));
    assert_eq!(q.options.len(), 2);
    assert_eq!(q.options[0].label, "Alpha");
    assert!(
        q.options[0]
            .description
            .as_deref()
            .unwrap()
            .starts_with("first option, with a description long enough")
    );
    assert_eq!(q.options[1].description.as_deref(), Some("second"));
    assert!(q.other && !q.is_set() && q.preview.is_none());
    // The synthetic row-like line above the picker is not read as a row.
    assert!(!p.rows.iter().any(|r| r.label.contains("prompt echo")));
}

#[test]
fn preview_layout_shows_only_the_focused_preview() {
    let p = picker("preview-open");
    assert!(p.preview_layout && !p.multi_select);
    assert_eq!(kinds(&p), [Choice, Choice, Choice, Chat]);
    assert_eq!(
        p.text,
        "Which fruit do you want for the long afternoon break today?"
    );
    assert_eq!(p.preview, None, "\"No preview available\" is no preview");
    let q = question_of(&p, None);
    assert!(!q.other, "no Type-something row in this layout");
    assert!(q.options.iter().all(|o| o.description.is_none()));
    let p = picker("preview-down2");
    assert_eq!(p.cursor, Some(2));
    let q = question_of(&p, None);
    assert_eq!(
        q.preview,
        Some(("Cherry".into(), "CHERRY PREVIEW\nline two".into()))
    );
    // On "Chat about this" a dim ❯ stays on Cherry: the chat row wins.
    let p = picker("preview-down3");
    assert_eq!(p.cursor, Some(3));
    assert_eq!(p.rows[3].kind, Chat);
}

#[test]
fn multi_select_rows_marks_and_submit_row() {
    let p = picker("multi-open");
    assert!(p.multi_select);
    assert_eq!(p.tabs, ["Colors"]);
    assert_eq!(kinds(&p), [Choice, Choice, Choice, Other, Advance, Chat]);
    assert!(p.rows[..4].iter().all(|r| r.checked == Some(false)));
    assert_eq!(p.rows[4].label, "Submit");
    let p = picker("multi-other-typed");
    assert_eq!(p.rows[0].checked, Some(true));
    assert_eq!(p.rows[3].label, "teal");
    assert_eq!(p.rows[3].checked, Some(true));
    assert_eq!(p.cursor, Some(3));
}

#[test]
fn review_and_unanswered_and_gone() {
    let r = review("multi-review");
    assert_eq!(
        r.entries,
        [(
            "Which colors should the new dashboard theme use for its charts?".into(),
            "Red, teal".into()
        )]
    );
    assert_eq!(r.cursor, Some(0));
    assert!(!r.unanswered);
    assert_eq!(review("review-cancel").cursor, Some(1));
    assert!(review("tabs-right2").unanswered);
    assert_eq!(parse_screen(&fx("after-answer")), None);
}

/// Claude Code's highlight of the open tab, as `capture-pane -e` shows it (same-*.txt).
const HL: &str = "\u{1b}[38;5;16m\u{1b}[48;5;153m";
const OFF: &str = "\u{1b}[39m\u{1b}[49m";

/// A plain capture with tab `seg` (e.g. "☒ Snacks") highlighted the way the real screen does,
/// for the plain set3-* captures (edited in the test; the same-* fixtures are real -e captures).
fn lit(name: &str, seg: &str) -> String {
    let text = fx(name);
    let row = text
        .lines()
        .find(|l| l.ends_with("✔ Submit  →"))
        .unwrap()
        .to_owned();
    let from = format!(" {seg} ");
    assert_eq!(row.matches(&from).count(), 1, "{name}: {seg}");
    let new = row.replacen(&from, &format!("{HL} {seg} {OFF}"), 1);
    text.replacen(&row, &new, 1)
}

fn step_on(screen: &str, picks: &[&str], other: Option<&str>, pasted: bool) -> Step {
    let a = Answer {
        fingerprint: String::new(),
        picks: picks.iter().map(|s| s.to_string()).collect(),
        other: other.map(str::to_owned),
    };
    plan(&parse_screen(screen).unwrap(), &a, pasted)
}

fn picker_of(screen: &str) -> Picker {
    match parse_screen(screen) {
        Some(Screen::Picker(p)) => p,
        other => panic!("not a picker: {other:?}"),
    }
}

fn tabs3() -> Vec<String> {
    vec!["Pet".into(), "Snacks".into(), "Time".into()]
}

/// A review screen with the focus moved to "Cancel" (from a real capture, edited in the test).
fn on_cancel(name: &str) -> Screen {
    let t = fx(name)
        .replace("❯ 1. Submit answers", "  1. Submit answers")
        .replace("  2. Cancel", "❯ 2. Cancel");
    parse_screen(&t).unwrap()
}

#[test]
fn a_set_reads_tab_by_tab_with_its_answered_marks() {
    let p = picker("set3-tab1");
    assert_eq!(p.tabs, tabs3());
    assert_eq!(p.tabs_answered, [false, false, false]);
    assert_eq!(p.text, "Which pet?");
    assert_eq!(kinds(&p), [Choice, Choice, Other, Chat]);
    // A plain capture can't show which tab is open: a set isn't answered from it.
    assert_eq!(p.open_tab, None);
    let q = question_of(&p, Some(1));
    assert!(q.is_set() && !q.is_review());
    assert_eq!(
        answer_problem(&q, &ans(&q, &["Dog"], None)),
        Some(OPEN_TAB_UNKNOWN.into())
    );
    assert_eq!(
        step("set3-tab1", &["Dog"], None, false),
        Step::Stop(OPEN_TAB_UNKNOWN.into())
    );
    let q = question_of(&picker_of(&lit("set3-tab1", "☐ Pet")), Some(1));
    assert_eq!(q.open_tab, Some(0));
    assert_eq!(answer_problem(&q, &ans(&q, &["Dog"], None)), None);
    let p = picker("set3-tab2");
    assert_eq!(p.tabs_answered, [true, false, false]);
    assert!(p.multi_select);
    assert_eq!(kinds(&p), [Choice, Choice, Choice, Other, Advance, Chat]);
    let p = picker("set3-tab2-next");
    assert_eq!(p.rows[4].label, "Next");
    assert_eq!(p.cursor, Some(4));
    assert_eq!(p.rows[3].label, "crackers, \"salted\"");
    // A revisited tab: its choice carries a ✔ that is not part of the label.
    let p = picker("set3-back-tab1");
    assert_eq!(p.rows[1].label, "Dog");
    assert!(p.rows[1].chosen && !p.rows[0].chosen);
    assert_eq!(p.cursor, Some(1));
    assert_eq!(picker("set3-review-left").rows[0].label, "Morning");
    // Its fingerprint ignores the ☒ marks, the ✔, the checks and the typed text.
    assert_eq!(
        fingerprint(&picker("set3-tab1"), Some(4)),
        fingerprint(&picker("set3-back-tab1"), Some(4))
    );
    assert_eq!(
        fingerprint(&picker("set3-tab2"), Some(4)),
        fingerprint(&picker("set3-tab2-next"), Some(4))
    );
    assert_ne!(
        fingerprint(&picker("set3-tab1"), Some(4)),
        fingerprint(&picker("set3-tab2"), Some(4))
    );
}

#[test]
fn a_sets_review_is_its_own_question_answered_by_the_bare_click() {
    let r = review("set3-review");
    assert_eq!(r.tabs_answered, [true, true, true]);
    assert_eq!(
        r.entries,
        [
            ("Which pet?".to_owned(), "Dog".to_owned()),
            (
                "Which snacks?".into(),
                "Apple, \"crackers, \\\"salted\\\"\"".into()
            ),
            ("What time?".into(), "Morning".into()),
        ]
    );
    let q = question_of_review(&r, Some(9));
    assert!(q.is_review() && q.is_set() && !q.unanswered);
    assert_eq!(q.review.as_ref().unwrap().len(), 3);
    assert_eq!(answer_problem(&q, &ans(&q, &[], None)), None);
    assert!(answer_problem(&q, &ans(&q, &["Dog"], None)).is_some());
    assert!(answer_problem(&q, &ans(&q, &[], Some("x"))).is_some());
    // Same review = same answers listed, same stamp.
    let s = Screen::Review(r.clone());
    assert!(same_question(&s, &q.fingerprint, Some(9)));
    assert!(!same_question(&s, &q.fingerprint, Some(10)));
    let other = parse_screen(&fx("set3-review").replace("→ Dog", "→ Cat")).unwrap();
    assert!(!same_question(&other, &q.fingerprint, Some(9)));
    assert!(
        same_question(&on_cancel("set3-review"), &q.fingerprint, Some(9)),
        "the focus is not part of it"
    );
    // A tab's fingerprint never passes for the review, nor the other way round.
    let t1 = fingerprint(&picker("set3-tab1"), Some(9));
    assert!(!same_question(&s, &t1, Some(9)));
    assert!(!same_question(
        &Screen::Picker(picker("set3-tab1")),
        &q.fingerprint,
        Some(9)
    ));
    // With the warning: shown, never submitted.
    let w = review("set2-review-partial");
    assert!(w.unanswered);
    assert_eq!(w.entries, [("Which color?".to_owned(), "Red".to_owned())]);
    let wq = question_of_review(&w, Some(9));
    assert_eq!(
        answer_problem(&wq, &ans(&wq, &[], None)),
        Some(UNANSWERED_REASON.into())
    );
}

#[test]
fn a_sets_tab_plan_ends_when_the_screen_moves_on() {
    let next = |screen: &str| {
        let p = picker_of(screen);
        Expect::Advanced {
            tabs: p.tabs,
            from: p.open_tab.unwrap(),
        }
    };
    let tab1 = lit("set3-tab1", "☐ Pet");
    assert_eq!(
        step_on(&tab1, &["Dog"], None, false),
        Step::Key(Key::Down, Expect::Cursor(1))
    );
    // Enter on the chosen row moves to the next tab: never Expect::Gone in a set.
    let back = lit("set3-back-tab1", "☒ Pet");
    assert_eq!(
        step_on(&back, &["Dog"], None, false),
        Step::Key(Key::Enter, next(&back))
    );
    // Multi-select: marks, typed text, then "Next".
    let a = (&["Apple"][..], Some("crackers, \"salted\""));
    assert_eq!(
        step_on(&lit("set3-tab2", "☐ Snacks"), a.0, a.1, false),
        Step::Key(Key::Enter, Expect::Checked(0, true))
    );
    let tab2_next = lit("set3-tab2-next", "☒ Snacks");
    assert_eq!(
        step_on(&tab2_next, a.0, a.1, true),
        Step::Key(Key::Enter, next(&tab2_next))
    );
    // Typed text on a single-select tab: arrows first.
    assert_eq!(
        step_on(&lit("set3-tab3", "☐ Time"), &[], Some("noon"), false),
        Step::Key(Key::Down, Expect::Cursor(1))
    );
    // Real -e captures: the multi-select last tab, checked, cursor on its first row.
    let up = fx("same-tab3-up");
    assert_eq!(
        step_on(&up, &["Up"], None, false),
        Step::Key(Key::Down, Expect::Cursor(1))
    );
    let a = Answer {
        fingerprint: String::new(),
        picks: vec!["Dog".into()],
        other: None,
    };
    let e = next(&tab1);
    let s = |t: &str| parse_screen(t);
    assert!(reached(s(&lit("set3-tab2", "☐ Snacks")).as_ref(), &e, &a));
    assert!(reached(s(&fx("set3-review")).as_ref(), &e, &a));
    assert!(
        !reached(s(&back).as_ref(), &e, &a),
        "the same tab still open"
    );
    assert!(
        !reached(s(&fx("set3-tab2")).as_ref(), &e, &a),
        "can't tell which tab is open"
    );
    assert!(
        !reached(s(&fx("tabs-open")).as_ref(), &e, &a),
        "another set"
    );
    assert!(
        !reached(s(&fx("multi-review")).as_ref(), &e, &a),
        "another set's review"
    );
    assert!(!reached(None, &e, &a), "submitted is not moved on");
}

#[test]
fn two_identical_tabs_differ_by_which_one_is_open() {
    // Real -e captures of a set whose tabs 1 and 2 have the same header and options; the agent
    // worded tab 2's question "Pick one again?", so the test makes it read the same as tab 1's.
    let t1 = picker("same-tab1");
    let t2 = picker_of(&fx("same-tab2").replacen("Pick one again?", "Pick one?", 1));
    assert_eq!((t1.open_tab, t2.open_tab), (Some(0), Some(1)));
    assert_eq!((&t1.tabs, &t1.text), (&t2.tabs, &t2.text));
    assert_eq!(option_labels(&t1), option_labels(&t2));
    assert_eq!(picker("same-tab3-up").open_tab, Some(2));
    let back = picker("same-back-tab1");
    assert_eq!(back.open_tab, Some(0));
    assert_eq!(back.tabs_answered, [true, true, true]);
    let fp1 = fingerprint(&t1, Some(3));
    assert_ne!(fp1, fingerprint(&t2, Some(3)));
    assert_eq!(
        fp1,
        fingerprint(&back, Some(3)),
        "revisiting tab 1 is tab 1"
    );
    // A tab-1 click is refused on tab 2, and tab 1's step ends on tab 2.
    assert!(!same_question(&Screen::Picker(t2.clone()), &fp1, Some(3)));
    let a = Answer {
        fingerprint: fp1,
        picks: vec!["Yes".into()],
        other: None,
    };
    let Step::Key(Key::Enter, e) = plan(&Screen::Picker(t1.clone()), &a, false) else {
        panic!("Enter on Yes")
    };
    assert!(reached(Some(&Screen::Picker(t2)), &e, &a));
    assert!(!reached(Some(&Screen::Picker(t1)), &e, &a));
    // The review: "✔ Submit" is the highlighted one; no tab is open.
    let r = parse_screen(&fx("same-review")).unwrap();
    assert!(
        matches!(&r, Screen::Review(r) if r.entries.len() == 3),
        "{r:?}"
    );
}

#[test]
fn only_exactly_one_highlighted_tab_counts() {
    let t1 = fx("same-tab1");
    // Plain text: unknown.
    let plain = t1.replace(HL, "").replace(OFF, "");
    assert_eq!(picker_of(&plain).open_tab, None);
    // 24-bit background color: still read.
    let rgb = t1.replace("48;5;153", "48;2;10;20;30");
    assert_eq!(picker_of(&rgb).open_tab, Some(0));
    // Two highlighted: unclear.
    let row = t1.lines().find(|l| l.contains("Last")).unwrap();
    let two = t1.replace(
        row,
        &row.replacen(" ☐ Last ", &format!("{HL} ☐ Last {OFF}"), 1),
    );
    assert_eq!(picker_of(&two).open_tab, None);
    // Color on the text only (no background): not a highlight.
    let fg = t1.replace("48;5;153", "1");
    assert_eq!(picker_of(&fg).open_tab, None);
    // The text the planner reads is the same as the plain capture's.
    assert_eq!(picker_of(&t1).rows, picker_of(&plain).rows);
}

#[test]
fn a_sets_review_enters_only_on_submit_answers_never_cancel() {
    let none = |s: &Screen| {
        plan(
            s,
            &Answer {
                fingerprint: String::new(),
                picks: vec![],
                other: None,
            },
            false,
        )
    };
    let r = parse_screen(&fx("set3-review")).unwrap();
    assert_eq!(none(&r), Step::Key(Key::Enter, Expect::Gone));
    // Focus on "Cancel" (it declines every question): only Up, never Enter there.
    assert_eq!(
        none(&on_cancel("set3-review")),
        Step::Key(Key::Up, Expect::ReviewCursor(0))
    );
    assert!(matches!(
        none(&parse_screen(&fx("set2-review-partial")).unwrap()),
        Step::Stop(_)
    ));
    assert!(matches!(
        none(&on_cancel("set2-review-partial")),
        Step::Stop(_)
    ));
}

#[test]
fn fingerprint_ignores_cursor_marks_and_typed_text_but_not_the_registry() {
    let a = fingerprint(&picker("list-open"), Some(5));
    assert_eq!(a, fingerprint(&picker("list-up-at-top"), Some(5)));
    assert_eq!(a, fingerprint(&picker("list-other-typed"), Some(5)));
    assert_ne!(a, fingerprint(&picker("list-open"), Some(6)));
    assert_ne!(a, fingerprint(&picker("multi-open"), Some(5)));
    let m = fingerprint(&picker("multi-open"), Some(5));
    assert_eq!(m, fingerprint(&picker("multi-other-typed"), Some(5)));
    // The review screen of that question counts as the same question, same stamp only.
    let r = parse_screen(&fx("multi-review")).unwrap();
    assert!(same_question(&r, &m, Some(5)));
    assert!(!same_question(&r, &m, Some(6)));
    assert!(!same_question(&r, &a, Some(5)));
}

#[test]
fn single_select_plan_walks_by_arrows_then_enter() {
    assert_eq!(
        step("list-open", &["Beta"], None, false),
        Step::Key(Key::Down, Expect::Cursor(1))
    );
    assert_eq!(
        step("list-open", &["Alpha"], None, false),
        Step::Key(Key::Enter, Expect::Gone)
    );
    assert_eq!(
        step("list-up-at-top", &["Alpha"], None, false),
        Step::Key(Key::Up, Expect::Cursor(1))
    );
    assert_eq!(
        step("preview-down2", &["Banana"], None, false),
        Step::Key(Key::Up, Expect::Cursor(1))
    );
}

#[test]
fn never_onto_or_from_the_chat_row_except_upward() {
    // Focus on "Chat about this": the only move is Up, never Enter there.
    for name in ["list-chat", "preview-down3", "multi-chat"] {
        let s = step(name, &["Alpha"], None, false);
        let up = match parse_screen(&fx(name)).unwrap() {
            Screen::Picker(p) => p.cursor.unwrap() - 1,
            _ => unreachable!(),
        };
        assert_eq!(s, Step::Key(Key::Up, Expect::Cursor(up)), "{name}");
    }
    // Sweep: no planned step on any fixture lands on the chat row.
    for name in [
        "list-open",
        "list-up-at-top",
        "preview-open",
        "preview-down2",
        "multi-open",
    ] {
        let p = picker(name);
        for (picks, other) in [
            (vec!["Alpha"], None),
            (vec!["Cherry"], None),
            (vec!["Blue"], None),
            (vec![], Some("x")),
        ] {
            if let Step::Key(_, Expect::Cursor(i)) = step(name, &picks, other, false) {
                assert_ne!(p.rows[i].kind, Chat, "{name}");
            }
        }
    }
}

#[test]
fn other_text_is_pasted_once_on_an_empty_box_then_checked_before_enter() {
    assert_eq!(
        step("list-up-at-top", &[], Some("my own\nanswer"), false),
        Step::Paste(Expect::Typed(2))
    );
    // Pasted: the screen shows it (wrapped lines are fine) → Enter.
    assert_eq!(
        step("list-other-typed", &[], Some("my own\nanswer"), true),
        Step::Key(Key::Enter, Expect::Gone)
    );
    // Shows something else → stop, no Enter.
    assert!(matches!(
        step("list-other-typed", &[], Some("my own answer!"), true),
        Step::Stop(_)
    ));
    // Not pasted by us, but the box holds text → never paste on top of it.
    assert!(matches!(
        step("list-other-typed", &[], Some("mine"), false),
        Step::Stop(_)
    ));
}

#[test]
fn multi_select_plan_fixes_marks_types_then_submits_through_review() {
    let a = (&["Red"][..], Some("teal"));
    assert_eq!(
        step("multi-open", a.0, a.1, false),
        Step::Key(Key::Enter, Expect::Checked(0, true))
    );
    assert_eq!(
        step("multi-red", a.0, a.1, false),
        Step::Key(Key::Down, Expect::Cursor(1))
    );
    assert_eq!(
        step("multi-other", a.0, a.1, false),
        Step::Paste(Expect::Typed(3))
    );
    assert_eq!(
        step("multi-other-typed", a.0, a.1, true),
        Step::Key(Key::Down, Expect::Cursor(4))
    );
    assert_eq!(
        step("multi-submitrow", a.0, a.1, true),
        Step::Key(Key::Enter, Expect::Review)
    );
    assert_eq!(
        step("multi-review", a.0, a.1, true),
        Step::Key(Key::Enter, Expect::Gone)
    );
    assert_eq!(
        step("review-cancel", a.0, a.1, true),
        Step::Key(Key::Up, Expect::ReviewCursor(0))
    );
    // The review shows another answer → stop before submitting.
    assert!(matches!(
        step("multi-review", &["Green"], a.1, true),
        Step::Stop(_)
    ));
    // Unanswered warning → stop.
    assert!(matches!(
        step("tabs-right2", &["One"], None, true),
        Step::Stop(_)
    ));
    // A checked "Type something" the human typed, and we don't want → stop.
    assert!(matches!(
        step("multi-other-typed", &["Red"], None, false),
        Step::Stop(_)
    ));
}

#[test]
fn review_accepts_plain_or_quoted_typed_text() {
    let a = Answer {
        fingerprint: String::new(),
        picks: vec!["Red".into(), "Blue".into()],
        other: Some("purple $HOME; echo \"x\" `id`".into()),
    };
    assert!(review_matches(
        "Red, Blue, \"purple $HOME; echo \\\"x\\\" `id`\"",
        &a
    ));
    assert!(review_matches(
        "Red, Blue, purple $HOME; echo \"x\" `id`",
        &a
    ));
    assert!(!review_matches(
        "Red, \"purple $HOME; echo \\\"x\\\" `id`\"",
        &a
    ));
}

#[test]
fn answer_shape_rules() {
    let q = question_of(&picker("list-open"), Some(1));
    assert_eq!(answer_problem(&q, &ans(&q, &["Beta"], None)), None);
    assert_eq!(answer_problem(&q, &ans(&q, &[], Some("own"))), None);
    for bad in [
        ans(&q, &[], None),
        ans(&q, &["Beta", "Alpha"], None),
        ans(&q, &["Beta"], Some("x")),
        ans(&q, &["Gamma"], None),
        ans(&q, &[], Some("  ")),
        ans(&q, &[], Some("esc \u{1b}[201~ x")),
    ] {
        assert!(answer_problem(&q, &bad).is_some(), "{bad:?}");
    }
    let m = question_of(&picker("multi-open"), Some(1));
    assert_eq!(
        answer_problem(&m, &ans(&m, &["Red", "Blue"], Some("teal"))),
        None
    );
    assert!(answer_problem(&m, &ans(&m, &["Red", "Red"], None)).is_some());
    let pv = question_of(&picker("preview-open"), Some(1));
    assert!(answer_problem(&pv, &ans(&pv, &[], Some("x"))).is_some());
}

#[test]
fn reached_checks_exactly_the_predicted_change() {
    let a = Answer {
        fingerprint: String::new(),
        picks: vec!["Red".into()],
        other: Some("teal".into()),
    };
    let s = |n: &str| parse_screen(&fx(n));
    assert!(reached(
        s("multi-red").as_ref(),
        &Expect::Checked(0, true),
        &a
    ));
    assert!(!reached(
        s("multi-open").as_ref(),
        &Expect::Checked(0, true),
        &a
    ));
    assert!(reached(
        s("multi-other-typed").as_ref(),
        &Expect::Typed(3),
        &a
    ));
    assert!(!reached(s("multi-other").as_ref(), &Expect::Typed(3), &a));
    assert!(reached(s("multi-review").as_ref(), &Expect::Review, &a));
    assert!(reached(None, &Expect::Gone, &a));
    assert!(!reached(s("multi-review").as_ref(), &Expect::Gone, &a));
    assert!(reached(s("list-chat").as_ref(), &Expect::Cursor(3), &a));
}

#[test]
fn hyperlinks_in_options_and_descriptions_read_as_their_text() {
    // `capture-pane -e` keeps OSC 8 hyperlinks: ESC ] 8 ; ; URL ST TEXT ESC ] 8 ; ; ST, with ST
    // as ESC \ or BEL. Only the text is the option.
    let plain = fx("list-open");
    let link = |t: &str, st: &str| format!("\u{1b}]8;;file:///tmp/x{st}{t}\u{1b}]8;;{st}");
    let linked = plain
        .replacen("2. Beta", &format!("2. {}", link("Beta", "\u{1b}\\")), 1)
        .replacen(
            "     second",
            &format!("     {}", link("second", "\u{7}")),
            1,
        )
        .replacen(
            "Pick one",
            &format!("\u{1b}=\u{1b}(B{}", link("Pick one", "\u{7}")),
            1,
        );
    assert_ne!(linked, plain);
    let (p, l) = (picker("list-open"), picker_of(&linked));
    assert_eq!(l.rows, p.rows);
    assert_eq!(l.text, p.text);
    assert_eq!(question_of(&l, Some(5)), question_of(&p, Some(5)));
    assert_eq!(
        step_on(&linked, &["Beta"], None, false),
        step("list-open", &["Beta"], None, false)
    );
    assert_eq!(picker_part(&linked), picker_part(&plain));
}
