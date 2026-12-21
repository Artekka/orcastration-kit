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

#[test]
fn a_two_question_set_is_shown_but_not_answered_here() {
    let p = picker("tabs-open");
    assert_eq!(p.tabs, ["Q1", "Q2"]);
    let q = question_of(&p, Some(1));
    assert!(q.is_set());
    assert!(answer_problem(&q, &ans(&q, &["One"], None)).is_some());
    assert!(matches!(
        plan(&Screen::Picker(p), &ans(&q, &["One"], None), false),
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
