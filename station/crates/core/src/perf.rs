//! What each running agent costs the machine: one `/proc/<pid>/stat` line per
//! process, grouped under each agent's own process (its session-registry pid) with everything it
//! started, and CPU % from two samples of those groups.
//!
//! - **CPU time** is counted per PROCESS between two samples, then summed over the group's
//!   members: what each member gained in `utime + stime` (its own time) and in `cutime + cstime`
//!   (its finished, reaped children), so a test run that started and ended between two samples
//!   still counts. A process is the same process only if its pid AND start time (field 22) match.
//! - A process that ended since the last sample was already counted up to then; its reaper's
//!   `cutime` gains its WHOLE lifetime, so its last-seen total is taken off the gain of its nearest
//!   living ancestor. A nested agent that ends is never charged again to the agent that started
//!   it, and a process that left the group (a `server &` moved under init) never makes the
//!   group's time go down.
//! - **CPU %** = the group's CPU time gained ÷ the wall time between the samples ÷ the logical
//!   CPUs Linux can use × 100 (WSL gives Linux every logical processor of the machine unless
//!   `.wslconfig` sets `processors=`).
//! - **Memory** = the members' resident memory (RSS, field 24). Pages two processes share are
//!   counted in both (the exact fair share, PSS, costs ~50× more to read).
//! - An agent's process that is itself another agent's root (an agent started by an agent) is
//!   that agent's, never also its parent's: every process counts once.

use std::collections::{HashMap, HashSet};

use crate::wire::AgentUsage;

/// Clock ticks per second in `/proc/<pid>/stat` (Linux's USER_HZ: 100 on every architecture
/// WSL runs on; it is part of the kernel's user ABI).
pub const USER_HZ: u64 = 100;

/// Bytes per page for the RSS field (4 KiB on x86_64 and on WSL's arm64 kernels).
pub const PAGE_BYTES: u64 = 4096;

/// One process, from its `/proc/<pid>/stat` line.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct ProcStat {
    pub pid: u32,
    pub ppid: u32,
    /// Start time after boot (field 22, ticks): with the pid, which process this is.
    pub start: u64,
    /// Its own CPU time, utime + stime, in [`USER_HZ`] ticks.
    pub own_ticks: u64,
    /// Its finished (reaped) children's CPU time, cutime + cstime (never negative).
    pub child_ticks: u64,
    /// Resident pages (field 24).
    pub rss_pages: u64,
}

impl ProcStat {
    /// Its whole CPU time so far: its own plus its finished children's.
    pub fn ticks(&self) -> u64 {
        self.own_ticks + self.child_ticks
    }
}

/// Parse one `/proc/<pid>/stat` line. The command name (field 2) may hold spaces and `)`, so the
/// fields are counted from the LAST `)`. `None` for a line that is not a stat line.
pub fn parse_stat(text: &str) -> Option<ProcStat> {
    let open = text.find(" (")?;
    let pid = text[..open].trim().parse().ok()?;
    let close = text.rfind(')')?;
    let f: Vec<&str> = text.get(close + 1..)?.split_whitespace().collect();
    // f[0] is field 3 (state), so field N is f[N - 3].
    let num = |n: usize| f.get(n - 3).and_then(|s| s.parse::<i64>().ok());
    let sum = |fields: [usize; 2]| {
        fields
            .iter()
            .map(|&n| num(n).map(|v| v.max(0) as u64))
            .sum::<Option<u64>>()
    };
    Some(ProcStat {
        pid,
        ppid: u32::try_from(num(4)?).ok()?,
        start: num(22)?.max(0) as u64,
        own_ticks: sum([14, 15])?,
        child_ticks: sum([16, 17])?,
        rss_pages: num(24)?.max(0) as u64,
    })
}

/// One group's totals at one sample.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Default)]
pub struct TreeTotal {
    /// The members' whole CPU time so far ([`ProcStat::ticks`]).
    pub ticks: u64,
    pub rss_pages: u64,
    /// Processes in the group, the root included.
    pub processes: u32,
}

/// Each root's totals over itself and every descendant, by ppid. A descendant that is itself a
/// root is left to its own group (with its whole subtree). A root missing from `procs` (its
/// process ended) has no entry.
pub fn tree_totals(procs: &[ProcStat], roots: &[u32]) -> HashMap<u32, TreeTotal> {
    let by_pid: HashMap<u32, &ProcStat> = procs.iter().map(|p| (p.pid, p)).collect();
    tree_members(procs, roots)
        .into_iter()
        .map(|(root, pids)| {
            let mut t = TreeTotal::default();
            for p in pids.iter().filter_map(|pid| by_pid.get(pid)) {
                t.ticks += p.ticks();
                t.rss_pages += p.rss_pages;
                t.processes += 1;
            }
            (root, t)
        })
        .collect()
}

/// Each root's members: itself and every descendant, by ppid, except a descendant that is itself
/// a root (with its whole subtree). A root missing from `procs` has no entry.
pub fn tree_members(procs: &[ProcStat], roots: &[u32]) -> HashMap<u32, Vec<u32>> {
    let by_pid: HashMap<u32, &ProcStat> = procs.iter().map(|p| (p.pid, p)).collect();
    let mut children: HashMap<u32, Vec<u32>> = HashMap::new();
    for p in procs {
        if p.ppid != p.pid {
            children.entry(p.ppid).or_default().push(p.pid);
        }
    }
    let root_set: HashSet<u32> = roots.iter().copied().collect();
    let mut out = HashMap::new();
    for &root in roots {
        let Some(r) = by_pid.get(&root) else { continue };
        let mut members = Vec::new();
        let mut seen = HashSet::new();
        let mut stack = vec![r.pid];
        while let Some(pid) = stack.pop() {
            if !seen.insert(pid) {
                continue; // a ppid loop never hangs the walk
            }
            if !by_pid.contains_key(&pid) {
                continue;
            }
            members.push(pid);
            for &c in children.get(&pid).map(Vec::as_slice).unwrap_or_default() {
                if !root_set.contains(&c) {
                    stack.push(c);
                }
            }
        }
        out.insert(root, members);
    }
    out
}

/// What one process looked like at the last sample.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
struct Seen {
    start: u64,
    ppid: u32,
    own: u64,
    child: u64,
}

/// CPU ticks each process in `now` gained since `prev` (by pid; the same process only if the
/// start time matches; a new process gained its whole time). Each process that ended since
/// `prev` has its last-seen total taken off the child-time gain of its nearest ancestor that is
/// still running (its reaper, which got its whole lifetime): it was counted up to then.
fn gained(prev: &HashMap<u32, Seen>, now: &[ProcStat]) -> HashMap<u32, u64> {
    let by_pid: HashMap<u32, &ProcStat> = now.iter().map(|p| (p.pid, p)).collect();
    let alive = |pid: u32, s: &Seen| by_pid.get(&pid).is_some_and(|p| p.start == s.start);
    let mut reaped: HashMap<u32, u64> = HashMap::new();
    for (&pid, s) in prev {
        if alive(pid, s) {
            continue;
        }
        let mut up = s.ppid;
        for _ in 0..prev.len() {
            let Some(a) = prev.get(&up) else { break };
            if alive(up, a) {
                *reaped.entry(up).or_default() += s.own + s.child;
                break;
            }
            if a.ppid == up {
                break;
            }
            up = a.ppid;
        }
    }
    now.iter()
        .map(|p| {
            let g = match prev.get(&p.pid).filter(|s| s.start == p.start) {
                Some(s) => {
                    let child = p.child_ticks.saturating_sub(s.child);
                    p.own_ticks.saturating_sub(s.own)
                        + child.saturating_sub(reaped.get(&p.pid).copied().unwrap_or(0))
                }
                None => p.ticks(),
            };
            (p.pid, g)
        })
        .collect()
}

/// CPU %: `ticks` gained over `secs` of wall time on `cpus` logical CPUs. Time that went DOWN
/// reads 0, never negative; never above 100.
pub fn cpu_pct(prev_ticks: u64, now_ticks: u64, secs: f64, cpus: u32) -> f32 {
    if secs <= 0.0 || cpus == 0 {
        return 0.0;
    }
    let used = now_ticks.saturating_sub(prev_ticks) as f64 / USER_HZ as f64;
    (used / secs / f64::from(cpus) * 100.0).clamp(0.0, 100.0) as f32
}

/// An agent to measure: its own process and how the app knows it.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Root {
    pub pid: u32,
    pub session_id: Option<String>,
    pub name: Option<String>,
}

/// CPU % needs two samples: this keeps the last one of every process.
#[derive(Debug, Default)]
pub struct Sampler {
    prev: HashMap<u32, Seen>,
    prev_at: Option<f64>,
}

impl Sampler {
    /// One sample at `at` seconds (any monotonic clock): every root still running, with its CPU %
    /// since the previous sample (`None` on the sampler's first), heaviest first. A root whose
    /// process is gone drops off.
    pub fn sample(
        &mut self,
        procs: &[ProcStat],
        roots: &[Root],
        at: f64,
        cpus: u32,
    ) -> Vec<AgentUsage> {
        let pids: Vec<u32> = roots.iter().map(|r| r.pid).collect();
        let totals = tree_totals(procs, &pids);
        let members = tree_members(procs, &pids);
        let gained = gained(&self.prev, procs);
        let secs = self.prev_at.map(|p| at - p);
        let mut out: Vec<AgentUsage> = roots
            .iter()
            .filter_map(|r| {
                let t = totals.get(&r.pid)?;
                let cpu_pct = secs.map(|secs| {
                    let ticks = members[&r.pid].iter().map(|pid| gained[pid]).sum();
                    cpu_pct(0, ticks, secs, cpus)
                });
                Some(AgentUsage {
                    pid: r.pid,
                    session_id: r.session_id.clone(),
                    name: r.name.clone(),
                    cpu_pct,
                    memory_bytes: t.rss_pages * PAGE_BYTES,
                    processes: t.processes,
                })
            })
            .collect();
        self.prev = procs
            .iter()
            .map(|p| {
                let seen = Seen {
                    start: p.start,
                    ppid: p.ppid,
                    own: p.own_ticks,
                    child: p.child_ticks,
                };
                (p.pid, seen)
            })
            .collect();
        self.prev_at = Some(at);
        sort_heaviest_first(&mut out);
        out
    }
}

/// CPU % first (an unknown one counts as 0), then memory, then pid: one fixed order.
pub fn sort_heaviest_first(v: &mut [AgentUsage]) {
    v.sort_by(|a, b| {
        let ca = a.cpu_pct.unwrap_or(0.0);
        let cb = b.cpu_pct.unwrap_or(0.0);
        cb.total_cmp(&ca)
            .then(b.memory_bytes.cmp(&a.memory_bytes))
            .then(a.pid.cmp(&b.pid))
    });
}
