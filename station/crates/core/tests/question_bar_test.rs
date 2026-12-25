//! Claude Code 2.1.337 draws a dim `│` gutter beside a LONG or MULTI-LINE question, in the
//! picker (`│ <question>`) and in a set's review (` │ ● <question>`, continuation ` │   …`).
//! The review with such an entry used to parse as nothing: the last tab's Enter ended
//! "uncertain" and no "Submit answers" card showed. Fixtures `bar-*` and
//! `notes-review` are synthetic captures of a throwaway session (fixtures/question/README.md).

use observatory_core::question::*;

fn fx(name: &str) -> String {
    let p = format!(
        "{}/tests/fixtures/question/{name}.txt",
        env!("CARGO_MANIFEST_DIR")
    );
    std::fs::read_to_string(&p).unwrap_or_else(|e| panic!("{p}: {e}"))
}

fn review_of(screen: &str) -> Review {
    match parse_screen(screen) {
        Some(Screen::Review(r)) => r,
        other => panic!("not a review: {other:?}"),
    }
}

fn review(name: &str) -> Review {
    review_of(&fx(name))
}

fn picker(name: &str) -> Picker {
    match parse_screen(&fx(name)) {
        Some(Screen::Picker(p)) => p,
        other => panic!("{name}: not a picker: {other:?}"),
    }
}

/// `text` without its CSI color sequences (`ESC [ … m`).
fn plain(text: &str) -> String {
    let mut out = String::new();
    let mut it = text.chars();
    while let Some(c) = it.next() {
        if c == '\u{1b}' {
            for c in it.by_ref() {
                if c.is_ascii_alphabetic() {
                    break;
                }
            }
        } else {
            out.push(c);
        }
    }
    out
}

fn e(q: &str, a: &str) -> (String, String) {
    (q.into(), a.into())
}

fn s(v: &[&str]) -> Vec<String> {
    v.iter().map(|x| x.to_string()).collect()
}

fn words(t: &str) -> Vec<&str> {
    t.split_whitespace().collect()
}

const LONG: &str = "Tile badge on each list row: should it show just a dot, or a dot with the number of \
                    items? (The old version had no badge here, so this is new.)";
const SORT: &str = "Should the list keep its current sort order when the window is resized very narrow \
                    and the side panel folds away under the main view area";

/// Ruling (d): the reviews that parse today parse exactly the same (values pinned from main).
#[test]
fn plain_reviews_parse_exactly_as_before() {
    let r = |tabs: &[&str], answered: &[bool], entries: Vec<(String, String)>, unanswered| Review {
        tabs: s(tabs),
        tabs_answered: answered.to_vec(),
        entries,
        unanswered,
        cursor: Some(0),
    };
    assert_eq!(
        review("set3-review"),
        r(
            &["Pet", "Snacks", "Time"],
            &[true, true, true],
            vec![
                e("Which pet?", "Dog"),
                e("Which snacks?", r#"Apple, "crackers, \"salted\"""#),
                e("What time?", "Morning"),
            ],
            false
        )
    );
    assert_eq!(
        review("same-review"),
        r(
            &["Same", "Same", "Last"],
            &[true, true, true],
            vec![
                e("Pick one?", "Yes"),
                e("Pick one again?", "No"),
                e("Last one?", "Up")
            ],
            false
        )
    );
    assert_eq!(
        review("notes-review"),
        r(
            &["Icon", "Count"],
            &[true, true],
            vec![
                e("Which icon should mark a row with items?", "(notes only)"),
                e("Where should the count go?", "Under the icon"),
            ],
            false
        )
    );
    assert_eq!(
        review("set2-review-partial"),
        r(
            &["Color", "Size"],
            &[true, false],
            vec![e("Which color?", "Red")],
            true
        )
    );
}

/// R2, the human's case: a long question's entry carries the bar; the review reads, and it is
/// the change the last tab's Enter predicts.
#[test]
fn a_long_question_entry_with_the_bar_reads_and_counts_as_the_review() {
    let r = review("bar-review");
    assert_eq!(
        r.entries,
        [
            e(LONG, "Dot only"),
            e(
                "Should the same badge also appear on the Part 1...5 tabs on the Detail page?",
                "Yes, both places (Recommended)"
            )
        ]
    );
    assert_eq!((r.cursor, r.unanswered), (Some(0), false));
    let tabs = r.tabs.clone();
    let any = Answer {
        fingerprint: String::new(),
        picks: vec![],
        other: None,
    };
    assert!(reached(
        Some(&Screen::Review(r.clone())),
        &Expect::Advanced { tabs, from: 1 },
        &any
    ));
    let q = question_of_review(&r, Some(5));
    assert!(q.is_review() && !q.unanswered);
    assert_eq!(q.review.as_deref(), Some(r.entries.as_slice()));
}

/// R3: a wrapped (narrow pane) or multi-line question: every question line carries the bar.
#[test]
fn wrapped_and_multi_line_question_entries_with_the_bar_read() {
    let narrow = review("bar-review-narrow");
    assert_eq!(narrow.entries.len(), 2);
    assert_eq!(words(&narrow.entries[0].0), words(LONG));
    assert_eq!(narrow.entries[0].1, "Dot only");
    assert_eq!(
        words(&narrow.entries[1].0),
        words("Should the same badge also appear on the Part 1...5 tabs on the Detail page?")
    );
    let nl = review("bar-review-newline");
    assert_eq!(
        nl.entries,
        [
            e(SORT, "Keep it"),
            e("Pick a color? (Short.)", "Red"),
            e(
                "First line of the question.\nSecond line of the question?",
                "Yes"
            ),
        ]
    );
}

/// R4: the bar beside the "unanswered" warning.
#[test]
fn a_partial_review_with_the_bar_reads_with_its_warning() {
    let r = review("bar-review-partial");
    assert!(r.unanswered);
    assert_eq!(r.tabs_answered, [true, true, false]);
    assert_eq!(
        r.entries,
        [
            e(&format!("{SORT} (part one)?"), "Reset"),
            e("Short plain question?", "my own words here")
        ]
    );
}

/// R5: two bar entries around a plain one with typed text.
#[test]
fn two_bar_entries_and_typed_text_read() {
    let r = review("bar-review-typed");
    assert!(!r.unanswered);
    assert_eq!(
        r.entries,
        [
            e(&format!("{SORT} (part one)?"), "Reset"),
            e("Short plain question?", "my own words here"),
            e(&format!("{SORT} (part three)?"), "Gamma"),
        ]
    );
}

/// R6: a single multi-select question's own review.
#[test]
fn a_single_multi_select_review_with_the_bar_reads() {
    let r = review("bar-multi-review");
    assert_eq!(r.tabs, ["Panels"]);
    assert_eq!(
        r.entries,
        [e(
            "Which of these panels should stay open when the window is resized very narrow and \
             the side panel folds away under the main view area?",
            "Notes, Timeline"
        )]
    );
}

/// The picker shows the question with the same gutter: the card's text has no `│`.
#[test]
fn the_pickers_question_text_drops_the_bar() {
    let p = picker("bar-tab1");
    assert_eq!(p.text, LONG);
    assert!(p.preview_layout && p.cursor == Some(0));
    let p = picker("bar-tab3-newline");
    assert_eq!(
        p.text,
        "First line of the question.\nSecond line of the question?"
    );
}

/// Ruling (b): the bar is read ONLY beside a question. Anywhere else the screen is unexpected.
#[test]
fn a_bar_anywhere_else_is_still_not_a_review() {
    // The fixture's plain text (color codes dropped), so the edits below have plain anchors.
    let good = plain(&fx("bar-review"));
    assert!(
        parse_screen(&good).is_some(),
        "non-vacuity: the base parses"
    );
    let edit = |from: &str, to: &str| {
        assert_eq!(good.matches(from).count(), 1, "anchor {from:?}");
        good.replacen(from, to, 1)
    };
    // A bar line before any question.
    let before = edit("Review your answers", "Review your answers\n │ stray text");
    assert_eq!(parse_screen(&before), None);
    // A bar on an answer line.
    let on_answer = edit("   → Dot only", " │ → Dot only");
    assert_eq!(parse_screen(&on_answer), None);
    // A bar continuation after the entry's answer started.
    let after = edit("   → Dot only", "   → Dot only\n │   more question text");
    assert_eq!(parse_screen(&after), None);
    // An unknown row.
    let row = edit("  2. Cancel", "  2. Cancel\n  3. Maybe later");
    assert_eq!(parse_screen(&row), None);
}

/// A blank line inside a multi-line question is a bare bar (` │` in the review, `│` in the
/// picker): an empty line of the question, never a literal "│". A typed answer that itself holds
/// `│` stays the answer's text.
#[test]
fn a_blank_line_inside_a_barred_question_is_an_empty_line() {
    let r = review("bar-review-blank");
    assert_eq!(r.entries.len(), 3);
    assert_eq!(
        words(&r.entries[0].0),
        words(
            "Should the tile list keep its current sort order when the window is resized to a \
             very narrow width and the side panel folds away under the chat pane?"
        )
    );
    assert_eq!(r.entries[0].1, "Keep it");
    assert_eq!(
        r.entries[1],
        e(
            "First paragraph of the question.\n\nSecond paragraph, after one blank line?",
            "Yes"
        )
    );
    assert_eq!(
        r.entries[2],
        e("Pick a fruit?", "│ bar first\n│ second line")
    );
    let p = picker("bar-tab2-blank");
    assert_eq!(
        p.text,
        "First paragraph of the question.\n\nSecond paragraph, after one blank line?"
    );
}

/// A bare bar outside an entry's question is unexpected, like any other stray bar. And a bar
/// line after "Submit answers" is unexpected even when the last entry shows no answer.
#[test]
fn a_bare_bar_outside_a_question_is_not_a_review() {
    let good = plain(&fx("bar-review"));
    assert!(
        parse_screen(&good).is_some(),
        "non-vacuity: the base parses"
    );
    let edit = |from: &str, to: &str| {
        assert_eq!(good.matches(from).count(), 1, "anchor {from:?}");
        good.replacen(from, to, 1)
    };
    let before = edit("Review your answers", "Review your answers\n │");
    assert_eq!(parse_screen(&before), None, "before the first entry");
    let after_answer = edit("   → Dot only", "   → Dot only\n │");
    assert_eq!(parse_screen(&after_answer), None, "after an answer");
    let after_submit = edit("❯ 1. Submit answers", "❯ 1. Submit answers\n │");
    assert_eq!(parse_screen(&after_submit), None, "after Submit");
    // The LAST entry with no answer line, then Submit, then more barred text: not its question
    // (only "after Submit" decides here: the entry the bar would join has an empty answer).
    let unanswered_last = good
        .lines()
        .filter(|l| l.trim() != "→ Yes, both places (Recommended)")
        .collect::<Vec<_>>()
        .join("\n");
    let base = review_of(&unanswered_last);
    assert_eq!(
        base.entries[1].1, "",
        "non-vacuity: the last entry has no answer"
    );
    let no_answer = unanswered_last.replacen(
        "❯ 1. Submit answers",
        "❯ 1. Submit answers\n │   more text",
        1,
    );
    assert_ne!(no_answer, unanswered_last);
    assert_eq!(parse_screen(&no_answer), None, "a bar line after Submit");
}
