//! What each running agent costs, sampled only while the app's Performance view is
//! open: the app sends `perf on` / `perf off` ([`observatory_core::wire::Request::Perf`]), and
//! the bridge stops on its own when the app's requests end (stdin closed). While on, one
//! [`observatory_core::wire::Frame::Perf`] goes out every [`PERF_EVERY`].
//!
//! One sample reads `/proc/<pid>/stat` of every process (measured 1.75 ms for ~140 processes);
//! the agents' own processes come from the last liveness scan, so nothing else is read. Grouping
//! and CPU %: [`observatory_core::perf`].

use std::path::{Path, PathBuf};
use std::time::{Duration, Instant};

use observatory_core::perf::{ProcStat, Root, Sampler, parse_stat};
use observatory_core::wire::AgentUsage;

use crate::fsro;
use crate::liveness::LiveProc;

/// How often a sample goes out while the view is open.
pub const PERF_EVERY: Duration = Duration::from_secs(1);

/// Every process's stat line under `proc_dir` (`/proc`, or a test folder laid out the same).
/// A process that ends mid-read is skipped.
pub fn read_stats(proc_dir: &Path) -> Vec<ProcStat> {
    fsro::list_dir(proc_dir)
        .into_iter()
        .filter(|p| {
            p.file_name()
                .and_then(|n| n.to_str())
                .is_some_and(|n| !n.is_empty() && n.bytes().all(|b| b.is_ascii_digit()))
        })
        .filter_map(|p| fsro::read_bytes(&p.join("stat")))
        .filter_map(|b| parse_stat(&String::from_utf8_lossy(&b)))
        .collect()
}

/// The agents to measure, from a liveness scan.
pub fn roots_of(procs: &[LiveProc]) -> Vec<Root> {
    procs
        .iter()
        .map(|p| Root {
            pid: p.pid,
            session_id: p.session_id.clone(),
            name: p.name.clone(),
        })
        .collect()
}

/// Logical CPUs Linux can use: every logical processor of the machine unless `.wslconfig` sets
/// `processors=` (then fewer, and an agent's CPU % is a share of those).
pub fn cpus() -> u32 {
    std::thread::available_parallelism().map_or(1, |n| n.get() as u32)
}

/// On or off, and what the next sample needs.
pub struct PerfWatch {
    /// When the next sample is due; `None` = off (nothing is read).
    next: Option<Instant>,
    sampler: Sampler,
    /// The agents' own processes, from the latest liveness scan.
    pub roots: Vec<Root>,
    /// `/proc`, or a test folder.
    pub proc_dir: PathBuf,
    /// Logical CPUs Linux can use (CPU % is a share of them).
    pub cpus: u32,
    every: Duration,
    t0: Instant,
}

impl Default for PerfWatch {
    fn default() -> Self {
        PerfWatch {
            next: None,
            sampler: Sampler::default(),
            roots: Vec::new(),
            proc_dir: PathBuf::from("/proc"),
            cpus: cpus(),
            every: PERF_EVERY,
            t0: Instant::now(),
        }
    }
}

impl PerfWatch {
    /// Start (first sample due now) or stop. Starting again while on changes nothing; stopping
    /// forgets the last sample, so the next start begins fresh.
    pub fn set(&mut self, on: bool, now: Instant) {
        match (on, self.next.is_some()) {
            (true, false) => {
                self.sampler = Sampler::default();
                self.next = Some(now);
            }
            (false, _) => {
                self.next = None;
                self.sampler = Sampler::default();
            }
            (true, true) => {}
        }
    }

    pub fn is_on(&self) -> bool {
        self.next.is_some()
    }

    /// When the next sample is due (`None` while off).
    pub fn due(&self) -> Option<Instant> {
        self.next
    }

    /// Sample interval (tests shorten it).
    pub fn set_every(&mut self, every: Duration) {
        self.every = every;
    }

    /// Take one sample now if one is due: the agents heaviest first.
    pub fn tick(&mut self, now: Instant) -> Option<Vec<AgentUsage>> {
        if self.next.is_none_or(|d| d > now) {
            return None;
        }
        self.next = Some(now + self.every);
        let stats = read_stats(&self.proc_dir);
        let at = now.duration_since(self.t0).as_secs_f64();
        Some(self.sampler.sample(&stats, &self.roots, at, self.cpus))
    }
}
