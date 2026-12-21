//! What each agent costs: `/proc/<pid>/stat` parsing, grouping an agent's process
//! tree, and CPU % from two samples. Every stat line here is synthetic, written in the kernel's
//! layout (52 fields; the command name in parentheses may hold spaces and parentheses).

use observatory_core::perf::{
    PAGE_BYTES, ProcStat, Root, Sampler, USER_HZ, cpu_pct, parse_stat, tree_totals,
};

/// A stat line for `pid` (parent `ppid`) with these CPU ticks and resident pages.
fn stat_line(pid: u32, comm: &str, ppid: u32, ticks: [i64; 4], rss: i64) -> String {
    let [ut, st, cut, cst] = ticks;
    // Fields 3.. : state ppid pgrp session tty tpgid flags minflt cminflt majflt cmajflt
    // utime stime cutime cstime priority nice threads itrealvalue starttime vsize rss …
    format!(
        "{pid} ({comm}) S {ppid} {pid} {pid} 0 -1 4194560 100 0 0 0 {ut} {st} {cut} {cst} 20 0 1 0 12345 104857600 {rss} 18446744073709551615 1 1 0 0 0 0 0 0 0 0 0 0 0 17 3 0 0 0 0 0 0 0 0 0 0 0 0 0"
    )
}

/// A process with this much CPU time of its own (no finished children yet).
fn p(pid: u32, ppid: u32, ticks: u64, rss: u64) -> ProcStat {
    ProcStat {
        pid,
        ppid,
        start: 1_000 + u64::from(pid),
        own_ticks: ticks,
        child_ticks: 0,
        rss_pages: rss,
    }
}

fn find(v: &mut [ProcStat], pid: u32) -> &mut ProcStat {
    v.iter_mut().find(|x| x.pid == pid).unwrap()
}

/// (name, CPU %) in the sampler's order.
fn cpu_of(v: &[observatory_core::wire::AgentUsage]) -> Vec<(&str, Option<f32>)> {
    v.iter()
        .map(|a| (a.name.as_deref().unwrap(), a.cpu_pct))
        .collect()
}

fn root(pid: u32, name: &str) -> Root {
    Root {
        pid,
        session_id: Some(format!("sid-{name}")),
        name: Some(name.into()),
    }
}

#[test]
fn a_stat_line_parses_and_counts_finished_children() {
    let s = parse_stat(&stat_line(4242, "claude", 1, [300, 50, 1000, 200], 2560)).unwrap();
    assert_eq!(
        s,
        ProcStat {
            pid: 4242,
            ppid: 1,
            start: 12345,
            own_ticks: 300 + 50,
            child_ticks: 1000 + 200,
            rss_pages: 2560
        },
        "own time, finished children's time, start time"
    );
    assert_eq!(s.ticks(), 300 + 50 + 1000 + 200);
    // A command name with spaces and a ')' is read from the LAST ')'.
    let odd = parse_stat(&stat_line(7, "a) (b c", 4242, [1, 2, 3, 4], 9)).unwrap();
    assert_eq!(
        (odd.pid, odd.ppid, odd.ticks(), odd.rss_pages),
        (7, 4242, 10, 9)
    );
    // Negative child times (the kernel's type is signed) never subtract.
    let neg = parse_stat(&stat_line(8, "x", 1, [5, 5, -3, 0], 1)).unwrap();
    assert_eq!(neg.ticks(), 10);
    assert_eq!(parse_stat("not a stat line"), None);
    assert_eq!(parse_stat("12 (cut short) S 1 2"), None);
}

/// Two agents: Ada (100) with a shell, a build and the build's compiler; Bo (200) idle. Ada's
/// tree also holds Cy (150), an agent Ada started: Cy and its child count for Cy only. A stray
/// process (900) belongs to nobody.
fn machine() -> Vec<ProcStat> {
    vec![
        p(1, 0, 0, 10),
        p(100, 1, 1_000, 1_000),
        p(101, 100, 200, 100),
        p(102, 101, 3_000, 5_000),
        p(103, 102, 9_000, 20_000),
        p(150, 100, 400, 800),
        p(151, 150, 600, 300),
        p(200, 1, 50, 900),
        p(900, 1, 77_777, 77_777),
    ]
}

#[test]
fn each_agent_counts_its_whole_tree_once() {
    let t = tree_totals(&machine(), &[100, 150, 200, 4040]);
    let ada = t[&100];
    assert_eq!(
        ada.processes, 4,
        "Ada + shell + build + compiler, not Cy's two"
    );
    assert_eq!(ada.ticks, 1_000 + 200 + 3_000 + 9_000);
    assert_eq!(ada.rss_pages, 1_000 + 100 + 5_000 + 20_000);
    let cy = t[&150];
    assert_eq!((cy.processes, cy.ticks, cy.rss_pages), (2, 1_000, 1_100));
    assert_eq!(t[&200].processes, 1);
    assert!(
        !t.contains_key(&4040),
        "a root whose process is gone has no entry"
    );
    // Non-vacuity: the stray process exists and nobody counted it.
    let total: u64 = t.values().map(|x| x.ticks).sum();
    assert_eq!(total, 1_000 + 200 + 3_000 + 9_000 + 1_000 + 50);
}

#[test]
fn a_ppid_loop_never_hangs_the_walk() {
    let procs = vec![p(10, 11, 1, 1), p(11, 10, 1, 1)];
    assert_eq!(tree_totals(&procs, &[10])[&10].processes, 2);
}

#[test]
fn cpu_pct_is_a_share_of_the_cpus_linux_can_use() {
    // 4 CPU-seconds in 2 s on 16 CPUs = 2 of 16 CPUs busy = 12.5 %.
    assert_eq!(cpu_pct(1_000, 1_000 + 4 * USER_HZ, 2.0, 16), 12.5);
    assert_eq!(cpu_pct(500, 400, 1.0, 16), 0.0, "time going down reads 0");
    assert_eq!(cpu_pct(0, 100 * USER_HZ, 1.0, 16), 100.0, "capped at 100");
    assert_eq!(cpu_pct(0, 100, 0.0, 16), 0.0, "no time passed");
}

#[test]
fn two_samples_give_cpu_pct_heaviest_first_and_gone_agents_drop() {
    let roots = [root(100, "Ada"), root(150, "Cy"), root(200, "Bo")];
    let mut s = Sampler::default();
    let first = s.sample(&machine(), &roots, 10.0, 16);
    assert_eq!(first.len(), 3);
    assert!(
        first.iter().all(|a| a.cpu_pct.is_none()),
        "one sample: no CPU % yet"
    );
    let ada = first.iter().find(|a| a.pid == 100).unwrap();
    assert_eq!(
        ada.memory_bytes,
        (1_000 + 100 + 5_000 + 20_000) * PAGE_BYTES
    );
    assert_eq!(ada.processes, 4);

    // One second later: Bo used 8 CPU-seconds (a test run that started and finished in between
    // shows only as Bo's cutime), Cy 1.6 of its own, Ada 0. Cy's child (151, idle) ended and Cy
    // reaped it: Cy's cutime gained 151's whole 600 ticks, already counted before.
    let mut later = machine();
    find(&mut later, 200).child_ticks += 8 * USER_HZ;
    find(&mut later, 150).own_ticks += 160;
    find(&mut later, 150).child_ticks += 600;
    later.retain(|x| x.pid != 151);
    let second = s.sample(&later, &roots, 11.0, 16);
    assert_eq!(
        cpu_of(&second),
        [("Bo", Some(50.0)), ("Cy", Some(10.0)), ("Ada", Some(0.0))],
        "heaviest first; a reaped child's old time is not counted again"
    );

    // Bo's process is gone: Bo drops off.
    later.retain(|x| x.pid != 200);
    let third = s.sample(&later, &roots, 12.0, 16);
    assert_eq!(
        third.iter().map(|a| a.pid).collect::<Vec<_>>(),
        [100, 150],
        "a gone agent drops off"
    );
}

/// A nested agent (Cy, started by Ada) that ends is reaped by Ada: Ada's cutime gains Cy's
/// WHOLE lifetime, which was Cy's, not Ada's. Only what Cy used after the last sample is left.
#[test]
fn a_nested_agent_that_ends_is_not_charged_to_the_agent_that_started_it() {
    let roots = [root(100, "Ada"), root(150, "Cy")];
    let mut procs = vec![
        p(1, 0, 0, 1),
        p(100, 1, 1_000, 100),
        p(150, 100, 5_000, 100),
    ];
    let mut s = Sampler::default();
    s.sample(&procs, &roots, 10.0, 16);
    find(&mut procs, 150).own_ticks += 160; // Cy: 1.6 CPU-seconds of 16 CPUs = 10 %
    let second = s.sample(&procs, &roots, 11.0, 16);
    assert_eq!(cpu_of(&second), [("Cy", Some(10.0)), ("Ada", Some(0.0))]);
    // Cy used 32 more ticks, ended, and Ada (idle) reaped it.
    procs.retain(|x| x.pid != 150);
    find(&mut procs, 100).child_ticks += 5_000 + 160 + 32;
    let third = s.sample(&procs, &roots, 12.0, 16);
    assert_eq!(
        cpu_of(&third),
        [("Ada", Some(2.0))],
        "Cy's last 32 ticks (2 %) land on its reaper; its 5,160 earlier ones do not"
    );
}

/// `server &` then the shell exits: the server moves under init and leaves Ada's group. Ada's
/// other work (a build at 50 %) still reads 50 %, not 0.
#[test]
fn a_process_that_leaves_the_group_never_pulls_its_cpu_down() {
    let roots = [root(100, "Ada")];
    let mut procs = vec![
        p(1, 0, 0, 1),
        p(100, 1, 1_000, 100),
        p(101, 100, 2_000, 100), // the build
        p(102, 100, 50, 100),    // a shell …
        p(103, 102, 3_000, 100), // … that started a server
    ];
    let mut s = Sampler::default();
    s.sample(&procs, &roots, 10.0, 16);
    find(&mut procs, 101).own_ticks += 8 * USER_HZ; // 8 of 16 CPUs
    procs.retain(|x| x.pid != 102); // the shell exits; Ada reaps it
    find(&mut procs, 100).child_ticks += 50;
    let server = find(&mut procs, 103);
    server.ppid = 1;
    server.own_ticks += 8 * USER_HZ;
    let second = s.sample(&procs, &roots, 11.0, 16);
    assert_eq!(cpu_of(&second), [("Ada", Some(50.0))]);
    assert_eq!(second[0].processes, 2, "Ada and the build; the server left");
}

/// Ada started Cy; on the first sample Cy is not yet registered, so its processes are Ada's.
/// When Cy shows up as an agent, both read what they used since, from that very sample.
#[test]
fn an_agent_that_becomes_a_root_reads_right_on_its_first_sample() {
    let mut procs = vec![
        p(1, 0, 0, 1),
        p(100, 1, 1_000, 100),
        p(150, 100, 5_000, 100),
        p(151, 150, 600, 100),
    ];
    let mut s = Sampler::default();
    s.sample(&procs, &[root(100, "Ada")], 10.0, 16);
    find(&mut procs, 100).own_ticks += 160; // 10 %
    find(&mut procs, 151).own_ticks += 320; // 20 %, Cy's
    let second = s.sample(&procs, &[root(100, "Ada"), root(150, "Cy")], 11.0, 16);
    assert_eq!(cpu_of(&second), [("Cy", Some(20.0)), ("Ada", Some(10.0))]);
}

/// A pid reused by a new process (another start time) is a new process: its whole time is new,
/// and the old process's last total is taken off its reaper's gain.
#[test]
fn a_reused_pid_is_a_new_process() {
    let roots = [root(100, "Ada")];
    let mut procs = vec![
        p(1, 0, 0, 1),
        p(100, 1, 1_000, 100),
        p(101, 100, 9_000, 100),
    ];
    let mut s = Sampler::default();
    s.sample(&procs, &roots, 10.0, 16);
    // 101 ended (Ada reaped its 9,000) and a new 101 started and used 160.
    find(&mut procs, 100).child_ticks += 9_000;
    let new = find(&mut procs, 101);
    new.start += 50;
    new.own_ticks = 160;
    let second = s.sample(&procs, &roots, 11.0, 16);
    assert_eq!(cpu_of(&second), [("Ada", Some(10.0))]);
}
