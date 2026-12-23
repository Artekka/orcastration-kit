//! The "Ask" shape of the question picker (seen on Claude Code 2.1.354): `Ask · Header` or
//! a tab bar `Ask  A ✔   B   Submit` with the open tab in reverse video, everything two columns
//! further right, no chat row. Fixtures `ask-*` are styled captures of throwaway sessions
//! (fixtures/question/README.md).

use observatory_core::question::*;

fn fx(name: &str) -> String {
    let p = format!(
        "{}/tests/fixtures/question/ask-{name}.txt",
        env!("CARGO_MANIFEST_DIR")
    );
    std::fs::read_to_string(&p).unwrap_or_else(|e| panic!("{p}: {e}"))
}

fn picker_of(screen: &str) -> Picker {
    match parse_screen(screen) {
        Some(Screen::Picker(p)) => p,
        other => panic!("not a picker: {other:?}"),
    }
}

fn picker(name: &str) -> Picker {
    picker_of(&fx(name))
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

fn labels(p: &Picker) -> Vec<&str> {
    p.rows.iter().map(|r| r.label.as_str()).collect()
}

fn answer(picks: &[&str], other: Option<&str>) -> Answer {
    Answer {
        fingerprint: String::new(),
        picks: picks.iter().map(|s| s.to_string()).collect(),
        other: other.map(str::to_owned),
    }
}

fn step(name: &str, picks: &[&str], other: Option<&str>, pasted: bool) -> Step {
    plan(
        &parse_screen(&fx(name)).unwrap(),
        &answer(picks, other),
        pasted,
    )
}

fn pairs(v: &[(&str, &str)]) -> Vec<(String, String)> {
    v.iter()
        .map(|(a, b)| (a.to_string(), b.to_string()))
        .collect()
}

/// `from` → `to`, exactly once.
fn edit(text: &str, from: &str, to: &str) -> String {
    assert_eq!(text.matches(from).count(), 1, "{from:?}");
    text.replacen(from, to, 1)
}

use RowKind::{Advance, Choice, Other};

#[test]
fn a_lone_question_reads_whole() {
    let p = picker("single-open");
    assert_eq!(p.tabs, ["Fruit"]);
    assert_eq!(p.text, "Which fruit goes in the picnic basket?");
    assert_eq!(kinds(&p), [Choice, Choice, Other]);
    assert_eq!(p.cursor, Some(0));
    assert!(!p.multi_select && !p.preview_layout);
    assert!(p.rows[2].other_empty());
    let q = question_of(&p, Some(7));
    assert!(q.other && !q.is_set());
    assert_eq!(q.options.len(), 2);
    let d = q.options[0].description.as_deref().unwrap();
    assert!(
        d.starts_with("Crisp and easy") && d.ends_with("when it is shown."),
        "{d}"
    );
    assert_eq!(q.options[1].description.as_deref(), Some("Soft."));
    // On the own-text row (another footer) and with text in it.
    assert_eq!(picker("single-on-other").cursor, Some(2));
    let typed = picker("single-typed");
    assert_eq!(typed.rows[2].label, "mango, \"ripe\"");
    assert_eq!(typed.rows[2].detail, ["second line"]);
    assert!(!typed.rows[2].other_empty());
    assert_eq!(picker("single-typed-up").cursor, Some(1));
    // Nothing on the way changed which question it is.
    assert_eq!(fingerprint(&typed, Some(7)), q.fingerprint);
    assert_eq!(parse_screen(&fx("after-answer")), None);
}

#[test]
fn a_lone_question_is_answered_by_arrows_and_enter() {
    use Expect::{Cursor, Gone, Typed};
    use Key::{Down, Enter, Up};
    assert_eq!(
        step("single-open", &["Apple"], None, false),
        Step::Key(Enter, Gone)
    );
    assert_eq!(
        step("single-open", &["Banana"], None, false),
        Step::Key(Down, Cursor(1))
    );
    assert_eq!(
        step("single-on-other", &["Banana"], None, false),
        Step::Key(Up, Cursor(1))
    );
    let text = Some("mango, \"ripe\" second line");
    assert_eq!(
        step("single-on-other", &[], text, false),
        Step::Paste(Typed(2))
    );
    assert_eq!(
        step("single-typed", &[], text, true),
        Step::Key(Enter, Gone)
    );
    // Someone else's text in the box is never added to.
    assert!(matches!(
        step("single-typed", &[], text, false),
        Step::Stop(_)
    ));
}

#[test]
fn a_lone_multi_select_submits_with_no_review_step() {
    use Expect::{Checked, Gone};
    let p = picker("multi-open");
    assert!(p.multi_select && p.submits_directly);
    assert_eq!(kinds(&p), [Choice, Choice, Choice, Other, Advance]);
    assert!(p.rows[..4].iter().all(|r| r.checked == Some(false)));
    assert_eq!(p.rows[4].label, "Submit");
    assert_eq!(
        step("multi-open", &["Red"], Some("teal"), false),
        Step::Key(Key::Enter, Checked(0, true))
    );
    let p = picker("multi-typed");
    assert_eq!(
        (p.rows[3].label.as_str(), p.rows[3].checked),
        ("teal", Some(true))
    );
    assert_eq!(
        step("multi-submitrow", &["Red"], Some("teal"), true),
        Step::Key(Key::Enter, Gone)
    );
    // Not what is marked on the screen: never submitted.
    assert_ne!(
        step("multi-submitrow", &["Red", "Blue"], Some("teal"), true),
        Step::Key(Key::Enter, Gone)
    );
    // The older shape keeps its review step.
    let old = std::fs::read_to_string(format!(
        "{}/tests/fixtures/question/multi-submitrow.txt",
        env!("CARGO_MANIFEST_DIR")
    ))
    .unwrap();
    assert!(!picker_of(&old).submits_directly);
    assert_eq!(
        plan(
            &parse_screen(&old).unwrap(),
            &answer(&["Red"], Some("teal")),
            true
        ),
        Step::Key(Key::Enter, Expect::Review)
    );
}

#[test]
fn a_lone_questions_empty_review_is_a_review_that_is_never_submitted() {
    // Submit with nothing chosen (at the terminal): `Colors:  Not answered` and the two rows.
    let r = review("multi-review-empty");
    assert_eq!(r.entries, pairs(&[("Colors", "Not answered")]));
    assert!(r.unanswered);
    assert!(matches!(
        plan(&Screen::Review(r), &answer(&[], None), false),
        Step::Stop(_)
    ));
}

#[test]
fn a_tab_bar_with_one_question_is_not_read() {
    // Never seen: whether its Submit sends at once or opens a review would be a guess.
    let s = edit(
        &fx("multi-open"),
        "\u{1b}[1mAsk \u{1b}[0m\u{1b}[38;5;248m· \u{1b}[39mColors",
        "\u{1b}[1mAsk \u{1b}[7m Colors \u{1b}[0m  Submit",
    );
    assert_eq!(parse_screen(&s), None);
}

#[test]
fn a_set_reads_tab_by_tab() {
    let tabs = ["Pet", "Snacks", "Time slot"];
    for (name, text, answered, open, cursor) in [
        ("set-tab1", "Which pet?", [false, false, false], 0, 0),
        ("set-tab2", "Which snacks?", [true, false, false], 1, 0),
        ("set-tab2-next", "Which snacks?", [true, true, false], 1, 3),
        ("set-tab3", "What time?", [true, true, false], 2, 0),
        ("set-back-tab1", "Which pet?", [true, true, false], 0, 1),
    ] {
        let p = picker(name);
        assert_eq!(p.tabs, tabs, "{name}");
        assert_eq!(p.text, text, "{name}");
        assert_eq!(p.tabs_answered, answered, "{name}");
        assert_eq!(p.open_tab, Some(open), "{name}");
        assert_eq!(p.cursor, Some(cursor), "{name}");
        assert!(!p.submits_directly, "{name}");
    }
    let p = picker("set-tab2-next");
    assert_eq!(
        labels(&p),
        ["Apple", "Nuts", "crackers, \"salted\"", "Next"]
    );
    let p = picker("set-back-tab1");
    assert_eq!((p.rows[1].label.as_str(), p.rows[1].chosen), ("Dog", true));
    // The same tab is the same question before and after it was answered.
    assert_eq!(
        fingerprint(&p, Some(1)),
        fingerprint(&picker("set-tab1"), Some(1))
    );
    let r = review("set-review");
    assert_eq!(
        r.entries,
        pairs(&[
            ("Pet", "Dog"),
            ("Snacks", "Apple, \"crackers, \\\"salted\\\"\""),
            ("Time slot", "Morning"),
        ])
    );
    assert_eq!((r.cursor, r.unanswered), (Some(0), false));
}

#[test]
fn a_sets_plan_moves_on_tab_by_tab_and_submits_only_from_the_review() {
    let on = |from| Expect::Advanced {
        tabs: vec!["Pet".into(), "Snacks".into(), "Time slot".into()],
        from,
    };
    assert_eq!(
        step("set-tab1", &["Cat"], None, false),
        Step::Key(Key::Enter, on(0))
    );
    let typed = Some("crackers, \"salted\"");
    assert_eq!(
        step("set-tab2-next", &["Apple"], typed, true),
        Step::Key(Key::Enter, on(1))
    );
    let reached_from = |name: &str, from| {
        reached(
            parse_screen(&fx(name)).as_ref(),
            &on(from),
            &answer(&[], None),
        )
    };
    assert!(reached_from("set-tab2", 0) && reached_from("set-tab3", 1));
    assert!(reached_from("set-review", 2));
    assert!(!reached_from("set-tab1", 0), "still the same tab");
    // The review: Enter only on "Submit answers", never on "Cancel".
    assert_eq!(
        step("set-review", &[], None, false),
        Step::Key(Key::Enter, Expect::Gone)
    );
    assert_eq!(
        step("set-review-cancel", &[], None, false),
        Step::Key(Key::Up, Expect::ReviewCursor(0))
    );
}

#[test]
fn equal_headers_stay_two_questions() {
    // Tabs 1 and 2 share the header and the options.
    let (one, two) = (picker("same-tab1"), picker("same-tab2"));
    assert_eq!(one.tabs, ["Same", "Same", "Strings"]);
    assert_eq!((one.open_tab, two.open_tab), (Some(0), Some(1)));
    assert_ne!(fingerprint(&one, Some(1)), fingerprint(&two, Some(1)));
    // Even when the question text is the same too.
    let twin = edit(&fx("same-tab2"), "Pick one again?", "Which kite?");
    assert_ne!(
        fingerprint(&one, Some(1)),
        fingerprint(&picker_of(&twin), Some(1))
    );
    let r = review("same-review");
    assert_eq!(
        r.entries,
        pairs(&[("Same", "Red"), ("Same", "Blue"), ("Strings", "Cotton")])
    );
    // The two answers swapped: another review, so an old click doesn't submit it.
    let mut swapped = r.clone();
    swapped.entries.swap(0, 1);
    assert_ne!(
        review_fingerprint(&r, Some(1)),
        review_fingerprint(&swapped, Some(1))
    );
}

#[test]
fn an_unanswered_tab_blocks_the_review_by_its_mark_not_by_words() {
    let r = review("same-review-partial");
    assert_eq!(r.entries[1], ("Same".into(), "Not answered".into()));
    assert_eq!(r.tabs_answered, [true, false, false]);
    assert!(r.unanswered);
    assert_eq!(
        step("same-review-partial", &[], None, false),
        Step::Stop(UNANSWERED_REASON.into())
    );
    // Typed by the human as an answer: the tab has its ✔, so nothing is missing.
    let typed = edit(&fx("set-review"), "Morning", "Not answered");
    let Some(Screen::Review(r)) = parse_screen(&typed) else {
        panic!("not a review")
    };
    assert!(!r.unanswered);
}

#[test]
fn a_set_needs_exactly_one_lit_tab() {
    const REV: &str = "\u{1b}[7m";
    // No highlight: shown, but refused.
    let none = fx("set-tab1").replace(REV, "");
    let p = picker_of(&none);
    assert_eq!(p.open_tab, None);
    let a = answer(&["Cat"], None);
    assert_eq!(
        plan(&Screen::Picker(p.clone()), &a, false),
        Step::Stop(OPEN_TAB_UNKNOWN.into())
    );
    assert_eq!(
        answer_problem(&question_of(&p, Some(1)), &a).as_deref(),
        Some(OPEN_TAB_UNKNOWN)
    );
    // Two lit tabs: unclear too.
    let two = edit(
        &fx("set-tab1"),
        " Snacks ",
        &format!("{REV} Snacks \u{1b}[27m"),
    );
    assert_eq!(picker_of(&two).open_tab, None);
    // A question under a lit Submit, and a review without one, are nothing known.
    let odd = edit(
        &edit(&fx("set-tab1"), REV, ""),
        "Submit",
        &format!("{REV}Submit\u{1b}[27m"),
    );
    assert_eq!(parse_screen(&odd), None);
    let unlit = fx("set-review");
    let unlit = edit(&unlit, "\u{1b}[1;7m Submit", "\u{1b}[1m Submit");
    assert_eq!(parse_screen(&unlit), None);
}

#[test]
fn reverse_video_carries_over_a_line_break() {
    // tmux leaves a style on over a line break: this wrapped bar's second line starts lit.
    let s = "x\n────\n  Ask  One ✔   Two ✔ \u{1b}[7m\n   Submit \u{1b}[0m\n\n  One:  A\n  Two:  B\n\n  \
             ❯ 1. Submit answers\n    2. Cancel\n\n  enter to select · esc to cancel";
    let Some(Screen::Review(r)) = parse_screen(s) else {
        panic!("not a review: {:?}", parse_screen(s))
    };
    assert_eq!(r.entries, pairs(&[("One", "A"), ("Two", "B")]));
}

#[test]
fn long_and_multi_line_questions_read_without_the_gutter() {
    let p = picker("bar-tab1");
    assert!(p.text.starts_with("Should the garden list") && p.text.ends_with("each time?"));
    assert!(!p.text.contains('│'));
    assert_eq!(
        picker("bar-blank-line").text,
        "One paragraph.\n\nAnother one?"
    );
    // A header with a colon, and an answer of two lines.
    assert_eq!(
        review("bar-review-lines").entries,
        pairs(&[
            ("Garden", "Keep"),
            ("Lines", "one, two\nthree"),
            ("Blank: line", "Up")
        ])
    );
    // Back on a tab answered by typed text: the ✔ is after its first line.
    let p = picker("bar-back-typed");
    assert_eq!(p.rows[2].label, "one, two");
    assert!(p.rows[2].chosen);
    assert_eq!(p.rows[2].detail, ["three"]);
}

#[test]
fn narrow_terminals_wrap_the_tab_bar_and_the_footer() {
    let tabs = [
        "Long header1",
        "Long header2",
        "Long header3",
        "Long header4",
    ];
    let p = picker("narrow-tab4");
    assert_eq!(p.tabs, tabs);
    assert_eq!(p.tabs_answered, [true, true, true, false]);
    assert_eq!(p.open_tab, Some(3));
    let p = picker("tiny-on-other"); // the footer takes two lines
    assert_eq!(p.tabs, tabs);
    assert_eq!((p.open_tab, p.cursor), (Some(3), Some(2)));
    let typed =
        Some("a rather long typed answer that surely wraps in a narrow window, with a comma");
    assert!(matches!(
        step("narrow-typed", &[], typed, true),
        Step::Key(Key::Enter, Expect::Advanced { from: 1, .. })
    ));
    let r = review("narrow-review");
    assert_eq!(r.tabs, tabs);
    assert_eq!(
        r.entries[1].1,
        "a rather long typed answer that surely wraps in a\nnarrow window, with a comma"
    );
    // The bar cuts a long header; the review has it whole.
    let p = picker("long-header");
    assert_eq!(p.tabs, ["A rather long header te…", "Two"]);
    assert_eq!(
        review("long-header-review").entries,
        pairs(&[("A rather long header text", "Use `cargo`"), ("Two", "A")])
    );
}

#[test]
fn cut_off_or_changed_screens_are_not_read() {
    let open = fx("single-open");
    // No footer yet (still drawing), another header, or a line outside the picker's indent.
    assert_eq!(parse_screen(&edit(&open, "esc to cancel", "")), None);
    assert_eq!(
        parse_screen(&edit(&open, "· \u{1b}[39mFruit", "\u{1b}[39mFruit")),
        None
    );
    assert_eq!(
        parse_screen(&open.replace("  Which fruit", "Which fruit")),
        None
    );
    // A review line that isn't its tab's, or one missing.
    let r = fx("set-review");
    assert_eq!(parse_screen(&edit(&r, "Snacks:  ", "Snags:   ")), None);
    let cut: Vec<&str> = r.lines().filter(|l| !l.contains("Snacks:")).collect();
    assert_eq!(parse_screen(&cut.join("\n")), None);
    // The uncertain note shows the picker part, from its header on.
    let part = picker_part(&open);
    assert!(part.starts_with("  Ask · Fruit\n"), "{part}");
    assert!(!part.contains("prompt echo"));
}

#[test]
fn two_options_that_read_the_same_are_not_picked() {
    let mut q = question_of(&picker("multi-open"), Some(1));
    assert_eq!(answer_problem(&q, &answer(&["Red"], None)), None);
    q.options[2].label = "Red".into();
    assert_eq!(
        answer_problem(&q, &answer(&["Red"], None)).as_deref(),
        Some(SAME_LABEL)
    );
    assert_eq!(answer_problem(&q, &answer(&["Green"], None)), None);
}

#[test]
fn a_call_is_this_question_by_headers_and_text() {
    let call = |qs: &[(&str, &str)]| {
        let qs: Vec<_> = qs
            .iter()
            .map(|(h, q)| serde_json::json!({"header": h, "question": q, "options": []}))
            .collect();
        serde_json::to_string_pretty(&serde_json::json!({ "questions": qs })).unwrap()
    };
    let lone = Screen::Picker(picker("single-open"));
    let text = "Which fruit goes in the picnic basket?";
    let own = call(&[("Fruit", text)]);
    assert!(call_asks(&lone, &own, false));
    assert!(!call_asks(
        &lone,
        &call(&[("Fruit", "Which fruit?")]),
        false
    ));
    assert!(!call_asks(&lone, &call(&[("Food", text)]), false));
    assert!(!call_asks(
        &lone,
        &call(&[("Fruit", text), ("Two", "Second?")]),
        false
    ));
    assert!(!call_asks(&lone, "not json", false));
    // Cut by the log reader: no JSON any more.
    assert!(call_asks(&lone, &own[..own.len() - 4], true));
    assert!(!call_asks(&lone, &call(&[("Fruit", "Which fruit?")]), true));
    // A wrapped, barred question and a header the bar cut.
    let long = Screen::Picker(picker("long-header"));
    let q1 = "Use `cargo` or **make** for _this_ one, in /home/user/some/very/long/path/that/has/no/spaces/at/all/and/never/ends/anywhere/near/here/ok?";
    let set = call(&[("A rather long header text", q1), ("Two", "Second?")]);
    assert!(call_asks(&long, &set, false) && call_asks(&long, &set, true));
    let blank = Screen::Picker(picker("bar-blank-line"));
    let set = call(&[
        ("Lines", "First line of it.\nSecond line of it?"),
        ("Blank", "One paragraph.\n\nAnother one?"),
    ]);
    assert!(call_asks(&blank, &set, false));
    // The review lists headers only.
    let r = parse_screen(&fx("same-review")).unwrap();
    assert!(call_asks(
        &r,
        &call(&[("Same", "a"), ("Same", "b"), ("Strings", "c")]),
        false
    ));
    assert!(!call_asks(
        &r,
        &call(&[("Strings", "c"), ("Same", "a"), ("Same", "b")]),
        false
    ));
}

#[test]
fn the_footer_may_start_with_any_of_its_hints() {
    // At 51 to 68 columns the first hint is dropped: `←/→ to switch · …`.
    for (name, text, multi) in [
        ("mid-tab", "Which pet?", false),
        ("mid-multi-tab", "Which snacks?", true),
    ] {
        let p = picker(name);
        assert_eq!(p.tabs, ["Pet", "Snacks", "Time slot"], "{name}");
        assert_eq!((p.text.as_str(), p.multi_select), (text, multi), "{name}");
        assert_eq!(p.cursor, Some(0), "{name}");
    }
    let r = review("mid-review");
    assert_eq!(r.entries.len(), 3);
    assert!(!r.unanswered);
    // `← to go back · …`: a lone question submitted with nothing chosen.
    assert!(review("mid-review-empty").unanswered);
}

/// The `+N more option(s)` line of a screen with hidden rows.
fn more_line(screen: &str) -> &str {
    let mut l = screen
        .lines()
        .filter(|l| l.contains(" more option") && !l.contains('.'));
    let found = l.next().expect("a hidden-rows line");
    assert_eq!(l.next(), None);
    found
}

#[test]
fn a_picker_with_hidden_rows_is_not_read() {
    for name in ["short-single", "short-multi-submit", "short-set"] {
        let s = fx(name);
        assert_eq!(parse_screen(&s), None, "{name}");
        // Two checks refuse it; each does so without the other. The line itself, with a blank
        // line before the footer as on a whole picker ...
        let line = more_line(&s);
        let spaced = edit(&s, &format!("{line}\n"), &format!("{line}\n\n"));
        assert_eq!(parse_screen(&spaced), None, "{name}: spaced");
        // ... and the missing blank line, whatever the line above the footer says.
        let reworded = edit(&s, line, "  3 rows hidden");
        assert_eq!(parse_screen(&reworded), None, "{name}: reworded");
        // Non-vacuity: with neither, this same screen reads.
        let neither = edit(&s, &format!("{line}\n"), "\n");
        assert!(parse_screen(&neither).is_some(), "{name}: neither");
    }
}

#[test]
fn an_option_that_reads_like_the_hidden_rows_line_is_an_option() {
    let p = picker("more-label");
    assert_eq!(
        labels(&p),
        [
            "Red",
            "Green",
            "Blue",
            "+2 more options",
            "Type something else",
            "Submit"
        ]
    );
    let q = question_of(&p, Some(1));
    assert_eq!(
        answer_problem(&q, &answer(&["+2 more options"], None)),
        None
    );
}
