//! Performance view: the sidebar entry, the machine graphs, the agents list, and the
//! wire rules around the bridge's `perf` frame. Every number here is synthetic.

use std::io::{Cursor, Write};
use std::sync::atomic::{AtomicUsize, Ordering};
use std::sync::{Arc, Mutex};
use std::time::{Duration, Instant};

use egui::{Theme, vec2};
use egui_kittest::Harness;
use egui_kittest::kittest::{NodeT, Queryable};
use observatory_app::bridge::{Launch, LiveSource, Repaint, pump};
use observatory_app::live::{LiveState, Seats, utc_offset};
use observatory_app::perf::{
    self, CPU_NOTE, DiskSample, MEMORY_NOTE, MachineSample, MachineSource, OTHER_PROJECT,
    ROW_LABEL, WINDOWS_PROGRAMS_NOTE,
};
use observatory_app::{Clock, ObservatoryApp};
use observatory_core::session::SessionMeta;
use observatory_core::wire::{AgentUsage, PROTOCOL, Request};
use observatory_core::{Frame, Liveness, Session};

/// 2026-11-23 18:00:00 UTC.
const NOW: i64 = 1_795_456_800;

fn session(id: &str, agent: &str) -> Session {
    let mut s = Session::new("-home-u-proj", id);
    s.meta = SessionMeta {
        session_id: id.into(),
        slug: "-home-u-proj".into(),
        agent_name: Some(agent.into()),
        last_activity_ms: Some(NOW * 1000),
        ..Default::default()
    };
    s.status.liveness = Liveness::Running;
    s
}

/// A node's text: egui puts a label's words in `value`, a widget's in `label`.
fn text_of(n: &egui_kittest::Node<'_>) -> String {
    let a = n.accesskit_node();
    a.label().or_else(|| a.value()).unwrap_or_default()
}

fn hello(protocol: u32) -> String {
    Frame::Hello {
        protocol,
        distro: None,
        seats: vec![],
        note: None,
    }
    .to_line()
}

/// A `perf` frame as the protocol-17 bridge writes it, spelled out by hand so this test does
/// not depend on the app's own types (an older app has none of them).
const PERF_LINE: &str = r#"{"frame":"perf","agents":[{"pid":4242,"session_id":"s-ada","name":"Ada","cpu_pct":12.5,"memory_bytes":104857600,"processes":3}]}"#;

fn agents_named(st: &LiveState) -> Vec<String> {
    st.view_model(&Seats::default(), NOW, utc_offset)
        .projects
        .iter()
        .flat_map(|p| p.agents.iter().map(|a| a.name.clone()))
        .collect()
}

/// Whatever this app knows of the `perf` frame, a perf line never crashes it and
/// never costs it the view it holds; and a newer bridge's hello is refused with the view kept.
#[test]
fn a_perf_frame_never_costs_the_view() {
    let mut st = LiveState::default();
    st.apply_line(&hello(PROTOCOL));
    st.apply_line(
        &Frame::Session {
            project: "proj".into(),
            session: Box::new(session("s-ada", "Ada")),
        }
        .to_line(),
    );
    assert_eq!(agents_named(&st), ["Ada"]);
    st.apply_line(PERF_LINE);
    assert_eq!(st.session_count(), 1);
    assert_eq!(agents_named(&st), ["Ada"], "the perf line kept the view");

    // A bridge one protocol ahead: refused, and the last view stays on screen.
    st.apply_line(&hello(PROTOCOL + 1));
    assert_eq!(st.refused, Some(PROTOCOL + 1));
    st.apply_line(PERF_LINE);
    assert_eq!(agents_named(&st), ["Ada"], "refused, the view is kept");
}

// ---- the view --------------------------------------------------------------------------------

#[derive(Clone, Default)]
struct Sink(Arc<Mutex<Vec<u8>>>);

impl Write for Sink {
    fn write(&mut self, b: &[u8]) -> std::io::Result<usize> {
        self.0.lock().unwrap().extend_from_slice(b);
        Ok(b.len())
    }
    fn flush(&mut self) -> std::io::Result<()> {
        Ok(())
    }
}

impl Sink {
    fn requests(&self) -> Vec<Request> {
        String::from_utf8(self.0.lock().unwrap().clone())
            .unwrap()
            .lines()
            .map(|l| Request::from_line(l).unwrap())
            .collect()
    }
}

/// A machine that reads the same numbers every time, counting its reads; the first read may
/// take `first_delay` (Windows' counters take ~0.8 s to open).
#[derive(Clone)]
struct FakeMachine {
    reads: Arc<AtomicUsize>,
    first_delay: Duration,
}

impl MachineSource for FakeMachine {
    fn read(&mut self) -> MachineSample {
        if self.reads.fetch_add(1, Ordering::SeqCst) == 0 {
            std::thread::sleep(self.first_delay);
        }
        MachineSample {
            cpu_pct: Some(25.0),
            memory: Some((8_000_000_000, 32_000_000_000)),
            disks: vec![DiskSample {
                name: "0 C:".into(),
                active_pct: 3.0,
                read_bps: 1_200_000.0,
                write_bps: 300_000.0,
            }],
            net: Some((120_000.0, 2_100_000.0)),
            gpu_pct: Some(7.0),
        }
    }
}

fn usage(pid: u32, sid: Option<&str>, name: &str, cpu: f32, mb: u64, procs: u32) -> AgentUsage {
    AgentUsage {
        pid,
        session_id: sid.map(str::to_owned),
        name: Some(name.into()),
        cpu_pct: Some(cpu),
        memory_bytes: mb * 1_000_000,
        processes: procs,
    }
}

/// alpha: Ada (5 %) and Bo (40 %); beta: Cy (10 %); Zed runs but the app holds no session of it.
fn perf_frame() -> String {
    Frame::Perf {
        agents: vec![
            // CPU order and memory order disagree, for agents and for projects: Bo uses
            // more CPU than Ada but less memory; "Other agents" has the most memory and the
            // least CPU. Only a CPU-first sort gives the expected order.
            usage(1, Some("s-ada"), "Ada", 5.0, 300, 2),
            usage(2, Some("s-bo"), "Bo", 40.0, 200, 7),
            usage(3, Some("s-cy"), "Cy", 10.0, 200, 1),
            usage(4, None, "Zed", 1.0, 900, 1),
        ],
    }
    .to_line()
}

fn noop() -> Repaint {
    Arc::new(|| {})
}

fn feed(src: &LiveSource, lines: &[String]) {
    let epoch = src.shared.lock().unwrap().epoch;
    pump(
        Cursor::new(lines.join("\n") + "\n"),
        &src.shared,
        &noop(),
        epoch,
    );
}

fn full(project: &str, s: Session) -> String {
    Frame::Session {
        project: project.into(),
        session: Box::new(s),
    }
    .to_line()
}

type H = Harness<'static, ObservatoryApp>;

/// A live window over three agents, its machine read from `machine`, requests caught in a sink.
fn harness(machine: FakeMachine) -> (H, Sink) {
    let src = LiveSource::idle(Launch::for_platform(None), noop());
    feed(
        &src,
        &[
            hello(PROTOCOL),
            full("alpha", session("s-ada", "Ada")),
            full("alpha", session("s-bo", "Bo")),
            full("beta", session("s-cy", "Cy")),
        ],
    );
    let sink = Sink::default();
    src.attach_input(sink.clone());
    let mut app = ObservatoryApp::live(src, Seats::parse(""), utc_offset, Clock::Fixed(NOW));
    app.perf.every = Duration::from_millis(20);
    app.perf.source = Box::new(move || Some(Box::new(machine.clone())));
    let mut h = Harness::builder()
        .with_size(vec2(1100.0, 800.0))
        .with_theme(Theme::Dark)
        .with_context_setup(ObservatoryApp::install)
        .build_ui_state(|ui, app: &mut ObservatoryApp| app.ui(ui), app);
    h.run();
    (h, sink)
}

fn machine(first_delay: Duration) -> (FakeMachine, Arc<AtomicUsize>) {
    let reads = Arc::new(AtomicUsize::new(0));
    (
        FakeMachine {
            reads: reads.clone(),
            first_delay,
        },
        reads,
    )
}

/// Step frames until `cond` or `within` passes (the sampler thread fills in between).
fn step_until(h: &mut H, within: Duration, mut cond: impl FnMut(&H) -> bool) -> bool {
    let end = Instant::now() + within;
    while Instant::now() < end {
        h.step();
        if cond(h) {
            return true;
        }
        std::thread::sleep(Duration::from_millis(10));
    }
    false
}

fn has(h: &H, label: &str) -> bool {
    h.query_by_label(label).is_some()
}

fn src(h: &H) -> &LiveSource {
    &h.state().live.as_ref().unwrap().source
}

/// The entry opens the view; the machine tiles and the agent lines show, agents
/// heaviest first within a project, projects by total; a project row returns to the chat.
#[test]
fn the_entry_opens_the_view_with_machine_graphs_and_agents_heaviest_first() {
    let (m, _) = machine(Duration::ZERO);
    let (mut h, sink) = harness(m);
    assert!(!h.state().perf.open);
    assert!(!h.state().perf.sampling(), "nothing samples while closed");
    assert!(sink.requests().is_empty());

    h.get_by_label(ROW_LABEL).click();
    h.step();
    assert!(h.state().perf.open);
    assert_eq!(sink.requests(), [Request::Perf { on: true }]);
    assert!(has(&h, "Waiting for the bridge's numbers…"));
    feed(src(&h), &[perf_frame()]);
    assert!(
        step_until(&mut h, Duration::from_secs(5), |h| has(h, "Network")),
        "the machine tiles appear"
    );
    for label in ["CPU", "Memory", "Disk 0 (C:)", "Network", "GPU", "25%"] {
        assert!(has(&h, label), "{label}");
    }
    assert!(has(&h, "8.0 GB of 32 GB"));
    assert!(has(&h, "send 120 KB/s · receive 2.1 MB/s"));
    assert!(has(&h, "3.0% busy · read 1.2 MB/s · write 300 KB/s"));
    assert!(has(&h, CPU_NOTE) && has(&h, MEMORY_NOTE) && has(&h, WINDOWS_PROGRAMS_NOTE));

    // The agent and project-total lines, top to bottom on screen.
    let mut lines: Vec<(f32, String)> = h
        .query_all_by_label_contains(": CPU ")
        .map(|n| (n.rect().top(), text_of(&n)))
        .collect();
    lines.sort_by(|a, b| a.0.total_cmp(&b.0));
    let order: Vec<&str> = lines.iter().map(|(_, l)| l.as_str()).collect();
    assert_eq!(
        order,
        [
            "project alpha total: CPU 45%, memory 500 MB",
            "Bo in alpha: CPU 40%, memory 200 MB, 7 processes",
            "Ada in alpha: CPU 5.0%, memory 300 MB, 2 processes",
            "project beta total: CPU 10%, memory 200 MB",
            "Cy in beta: CPU 10%, memory 200 MB, 1 process",
            &format!("project {OTHER_PROJECT} total: CPU 1.0%, memory 900 MB"),
            &format!("Zed in {OTHER_PROJECT}: CPU 1.0%, memory 900 MB, 1 process"),
        ]
    );

    // An agent that is gone drops off with the next frame.
    feed(
        src(&h),
        &[Frame::Perf {
            agents: vec![usage(3, Some("s-cy"), "Cy", 10.0, 200, 1)],
        }
        .to_line()],
    );
    h.step();
    assert!(h.query_by_label_contains("Bo in alpha").is_none());
    assert!(has(&h, "Cy in beta: CPU 10%, memory 200 MB, 1 process"));

    // A project's agent row returns to its chat.
    h.get_by_label_contains("Ada, ").click();
    h.step();
    assert!(!h.state().perf.open);
    assert!(h.query_by_label("Network").is_none(), "the view closed");
}

/// View side: closing the view stops the machine sampler and tells the bridge
/// `perf off`; the last agent numbers are forgotten.
#[test]
fn closing_the_view_stops_both_samplers() {
    let (m, reads) = machine(Duration::ZERO);
    let (mut h, sink) = harness(m);
    h.get_by_label(ROW_LABEL).click();
    assert!(step_until(&mut h, Duration::from_secs(5), |_| reads
        .load(Ordering::SeqCst)
        >= 3));
    feed(src(&h), &[perf_frame()]);
    h.get_by_label_contains("Ada, ").click();
    h.step();
    assert!(!h.state().perf.sampling());
    assert_eq!(
        sink.requests(),
        [Request::Perf { on: true }, Request::Perf { on: false }]
    );
    assert!(src(&h).perf_rows().is_none(), "old numbers forgotten");
    // A frame the bridge sent before it read `perf off` arrives late: dropped.
    feed(src(&h), &[perf_frame()]);
    h.step();
    assert!(
        src(&h).perf_rows().is_none(),
        "a late frame after off is dropped"
    );
    std::thread::sleep(Duration::from_millis(60)); // a read in flight finishes
    let after = reads.load(Ordering::SeqCst);
    std::thread::sleep(Duration::from_millis(300)); // 15 intervals
    h.step();
    assert_eq!(reads.load(Ordering::SeqCst), after, "no reads once closed");
}

/// The window never waits for a machine reading: with a first read that takes 1.5 s, frames
/// keep coming fast and say they are reading.
#[test]
fn a_slow_first_reading_never_holds_up_the_window() {
    let (m, reads) = machine(Duration::from_millis(1_500));
    let (mut h, _) = harness(m);
    h.get_by_label(ROW_LABEL).click();
    let mut slowest = Duration::ZERO;
    for _ in 0..10 {
        let t = Instant::now();
        h.step();
        slowest = slowest.max(t.elapsed());
    }
    assert!(reads.load(Ordering::SeqCst) >= 1, "the slow read started");
    assert!(has(&h, "Reading the machine…"));
    assert!(
        slowest < Duration::from_millis(500),
        "a frame took {slowest:?} while the reading was in progress"
    );
    assert!(step_until(&mut h, Duration::from_secs(5), |h| has(
        h, "CPU"
    )));
}

/// A reconnect while the view is open asks the new bridge again.
#[test]
fn a_new_bridge_connection_is_asked_again() {
    let (m, _) = machine(Duration::ZERO);
    let (mut h, sink) = harness(m);
    h.get_by_label(ROW_LABEL).click();
    h.step();
    h.step();
    assert_eq!(sink.requests().len(), 1, "asked once per connection");
    src(&h).shared.lock().unwrap().epoch += 1; // what a retry does
    h.step();
    assert_eq!(
        sink.requests(),
        [Request::Perf { on: true }, Request::Perf { on: true }]
    );
}

// ---- the pure parts --------------------------------------------------------------------------

#[test]
fn machine_math_and_labels() {
    // 10 s of all-CPU time, 7.5 s of it idle → 25 % busy.
    assert_eq!(perf::cpu_from_times((100, 1_000), (175, 1_100)), Some(25.0));
    assert_eq!(perf::cpu_from_times((100, 1_000), (100, 1_000)), None);
    assert_eq!(perf::cpu_from_times((200, 1_000), (100, 1_100)), None);
    let engines = [
        ("pid_1_luid_0x1_phys_0_eng_0_engtype_3D", 30.0),
        ("pid_2_luid_0x1_phys_0_eng_0_engtype_3D", 25.0),
        ("pid_1_luid_0x1_phys_0_eng_5_engtype_VideoDecode", 40.0),
    ];
    assert_eq!(
        perf::gpu_from_engines(engines),
        Some(55.0),
        "3D summed beats video"
    );
    assert_eq!(perf::gpu_from_engines([]), None);
    // Two GPUs: the built-in one's 3D at 50 % and the graphics card's at 60 % read 60 %, not 100.
    let two_gpus = [
        (
            "pid_7_luid_0x00000000_0x0000A1_phys_0_eng_0_engtype_3D",
            50.0,
        ),
        (
            "pid_8_luid_0x00000000_0x0000B2_phys_0_eng_0_engtype_3D",
            60.0,
        ),
    ];
    assert_eq!(perf::gpu_from_engines(two_gpus), Some(60.0), "per GPU");
    // Two engines of one type on one GPU (two copy engines, 30 % and 40 %): the busier one.
    let two_engines = [
        (
            "pid_7_luid_0x00000000_0x0000A1_phys_0_eng_1_engtype_Copy",
            30.0,
        ),
        (
            "pid_7_luid_0x00000000_0x0000A1_phys_0_eng_2_engtype_Copy",
            40.0,
        ),
        (
            "pid_9_luid_0x00000000_0x0000A1_phys_0_eng_2_engtype_Copy",
            5.0,
        ),
    ];
    assert_eq!(
        perf::gpu_from_engines(two_engines),
        Some(45.0),
        "per engine; two processes on engine 2 add up"
    );
    assert_eq!(perf::disk_label("0 C:"), "Disk 0 (C:)");
    assert_eq!(perf::disk_label("1 D: E:"), "Disk 1 (D: E:)");
    assert_eq!(perf::disk_label("2"), "Disk 2");
    assert_eq!(perf::bytes_label(999.0), "999 B");
    assert_eq!(perf::bytes_label(1_234_567.0), "1.2 MB");
    assert_eq!(perf::bytes_label(31_900_000_000.0), "32 GB");
    assert_eq!(perf::pct_label(4.25), "4.2%");
    assert_eq!(perf::pct_label(45.0), "45%");
}

/// Network bytes are counted adapter by adapter: Wi-Fi going down and coming back must not add
/// its whole lifetime (here 9 GB) in one reading.
#[test]
fn net_counts_each_adapter_and_skips_one_that_comes_back() {
    use perf::{IfBytes, net_change};
    let b = |luid, sent, received| IfBytes {
        luid,
        sent,
        received,
    };
    let (eth, wifi) = (1, 2);
    let r1 = [b(eth, 1_000, 5_000), b(wifi, 9_000_000_000, 9_000_000_000)];
    let r2 = [b(eth, 1_300, 5_800)]; // Wi-Fi went down
    let r3 = [b(eth, 1_400, 6_000), b(wifi, 9_100_000_000, 9_200_000_000)]; // … and is back
    let r4 = [b(eth, 1_400, 6_000), b(wifi, 9_100_000_500, 9_200_002_000)];
    assert_eq!(net_change(&r1, &r2), (300, 800));
    assert_eq!(
        net_change(&r2, &r3),
        (100, 200),
        "Wi-Fi's first reading back adds nothing"
    );
    assert_eq!(net_change(&r3, &r4), (500, 2_000), "then it counts");
    assert_eq!(
        net_change(&[], &r1),
        (0, 0),
        "every adapter new: nothing yet"
    );
    let reset = [b(eth, 10, 10)];
    assert_eq!(
        net_change(&r4, &reset),
        (0, 0),
        "a counter that went back adds nothing"
    );
}
