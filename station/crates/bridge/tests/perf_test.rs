//! What each agent costs: `perf` frames go out only between the app's `perf on` and
//! `perf off`, and stop on their own when the app's requests end (stdin closed). The process data
//! is a test folder laid out like `/proc`, except in the real-binary test (which reads nothing
//! but counts frames).

mod common;

use std::io::{BufRead, BufReader, Write};
use std::path::Path;
use std::process::{Command, Stdio};
use std::sync::mpsc;
use std::time::{Duration, Instant};

use common::*;
use observatory_bridge::bridge::Bridge;
use observatory_bridge::liveness::LiveProc;
use observatory_core::perf::{PAGE_BYTES, USER_HZ};
use observatory_core::wire::{Frame, Request};

const BIN: &str = env!("CARGO_BIN_EXE_observatory-bridge");

/// `<dir>/<pid>/stat` with these ticks (all utime) and resident pages.
fn put(dir: &Path, pid: u32, ppid: u32, ticks: u64, rss: u64) {
    write(
        &dir.join(pid.to_string()).join("stat"),
        &format!(
            "{pid} (p{pid}) S {ppid} {pid} {pid} 0 -1 0 0 0 0 0 {ticks} 0 0 0 20 0 1 0 1 0 {rss} 0"
        ),
    );
}

fn perf_frames(out: &[u8]) -> Vec<Vec<observatory_core::wire::AgentUsage>> {
    lines(out)
        .iter()
        .filter_map(|l| match Frame::from_line(l).unwrap() {
            Frame::Perf { agents } => Some(agents),
            _ => None,
        })
        .collect()
}

fn on(on: bool) -> String {
    Request::Perf { on }.to_line()
}

#[test]
fn perf_frames_flow_only_between_on_and_off_and_stop_when_requests_end() {
    let c = claude_tree("perf");
    let proc_dir = c.parent().unwrap().join("proc");
    put(&proc_dir, 100, 1, 1_000, 2_000); // Ada
    put(&proc_dir, 101, 100, 500, 1_000); // Ada's build
    put(&proc_dir, 200, 1, 10, 300); // Bo
    put(&proc_dir, 900, 1, 9_999, 9_999); // nobody's
    let ada = LiveProc {
        pid: 100,
        session_id: Some("sid-ada".into()),
        name: Some("Ada".into()),
        ..Default::default()
    };
    let bo = LiveProc {
        pid: 200,
        session_id: Some("sid-bo".into()),
        name: Some("Bo".into()),
        ..Default::default()
    };
    let mut b = Bridge::new(cfg(50), c.clone(), Vec::new())
        .with_scan(move |_| Some(vec![ada.clone(), bo.clone()]));
    b.perf.proc_dir = proc_dir.clone();
    b.perf.cpus = 4;
    let t0 = Instant::now();

    // Off: nothing is due and a tick sends nothing.
    assert_eq!(b.perf_due(), None);
    b.perf_tick(t0).unwrap();

    b.on_request_line(&on(true)).unwrap();
    let due = b.perf_due().expect("on: a sample is due");
    b.perf_tick(due).unwrap();
    // One second later Bo's process used 2 CPU-seconds: 2 of 4 CPUs = 50 %.
    put(&proc_dir, 200, 1, 10 + 2 * USER_HZ, 300);
    let due2 = b.perf_due().unwrap();
    assert!(due2 > due, "the next sample is a period later");
    b.perf_tick(due2).unwrap();
    // Not due again yet: nothing more.
    b.perf_tick(due2).unwrap();

    b.on_request_line(&on(false)).unwrap();
    assert_eq!(b.perf_due(), None, "off: nothing due");
    b.perf_tick(due2 + Duration::from_secs(5)).unwrap();

    // On again, then the app's requests end: stopped.
    b.on_request_line(&on(true)).unwrap();
    assert!(b.perf_due().is_some());
    b.on_requests_closed();
    assert_eq!(b.perf_due(), None, "requests ended: nothing due");
    b.perf_tick(due2 + Duration::from_secs(10)).unwrap();

    let frames = perf_frames(&b.into_output());
    assert_eq!(frames.len(), 2, "exactly the two samples while on");
    let first = &frames[0];
    assert_eq!(
        first
            .iter()
            .map(|a| (a.name.as_deref().unwrap(), a.processes, a.cpu_pct))
            .collect::<Vec<_>>(),
        [("Ada", 2, None), ("Bo", 1, None)],
        "first sample: no CPU % yet; more memory first"
    );
    assert_eq!(first[0].memory_bytes, 3_000 * PAGE_BYTES);
    let second: Vec<(&str, Option<f32>)> = frames[1]
        .iter()
        .map(|a| (a.name.as_deref().unwrap(), a.cpu_pct))
        .collect();
    let secs = due2.duration_since(due).as_secs_f64() as f32;
    let bo = 2.0 / secs / 4.0 * 100.0;
    assert_eq!(second[0].0, "Bo", "heaviest first: {second:?}");
    assert!(
        (second[0].1.unwrap() - bo).abs() < 0.01,
        "{second:?} vs {bo}"
    );
    assert_eq!(second[1], ("Ada", Some(0.0)));
}

/// The real binary: `perf on` starts frames about once a second; closing stdin (the app went
/// away) stops them while the bridge itself keeps running (its stdout still open).
#[test]
fn the_real_bridge_stops_perf_frames_when_the_app_goes_away() {
    let c = claude_tree("perf-bin");
    let cfg_path = c.parent().unwrap().join("bridge.json");
    write(
        &cfg_path,
        r#"{"projects":[{"name":"my-app","root":"/home/user/my-app"}],"liveness_secs":1}"#,
    );
    let mut child = Command::new(BIN)
        .arg("--claude-dir")
        .arg(&c)
        .arg("--config")
        .arg(&cfg_path)
        .stdin(Stdio::piped())
        .stdout(Stdio::piped())
        .stderr(Stdio::null())
        .spawn()
        .unwrap();
    let out = child.stdout.take().unwrap();
    let (tx, rx) = mpsc::channel();
    std::thread::spawn(move || {
        for l in BufReader::new(out).lines() {
            let Ok(l) = l else { break };
            if tx.send((Instant::now(), l)).is_err() {
                break;
            }
        }
    });
    let is_perf = |l: &str| matches!(Frame::from_line(l), Ok(Frame::Perf { .. }));
    let mut stdin = child.stdin.take().unwrap();
    writeln!(stdin, "{}", on(true)).unwrap();
    stdin.flush().unwrap();
    // Two perf frames arrive while on.
    let mut seen = 0;
    let deadline = Instant::now() + Duration::from_secs(10);
    while seen < 2 && Instant::now() < deadline {
        if let Ok((_, l)) = rx.recv_timeout(Duration::from_millis(200))
            && is_perf(&l)
        {
            seen += 1;
        }
    }
    assert_eq!(seen, 2, "perf frames flow while on");
    drop(stdin); // the app went away
    let closed = Instant::now();
    // Let a frame already on its way arrive, then none for 3 s.
    let mut late = Vec::new();
    while let Ok((at, l)) = rx.recv_timeout(Duration::from_millis(3_500)) {
        if is_perf(&l) {
            late.push(at.duration_since(closed));
        }
        if closed.elapsed() > Duration::from_secs(4) {
            break;
        }
    }
    let still_running = child.try_wait().unwrap().is_none();
    let _ = child.kill();
    let _ = child.wait();
    assert!(still_running, "the bridge itself kept running");
    assert!(
        late.iter().all(|d| *d < Duration::from_millis(500)),
        "perf frames after the app went away: {late:?}"
    );
}
