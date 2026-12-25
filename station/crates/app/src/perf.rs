//! The Performance view: the whole machine like Task Manager's Performance tab, and
//! which agents use the most right now. Read-only: numbers, never an action on a process.
//!
//! - **Machine** numbers are read on the Windows side, on this module's own thread
//!   ([`MachineSampler`]), once a second, and only while the view is open. The window only reads
//!   the last [`HISTORY`] samples under a lock held for a copy, so it never waits for a reading
//!   (the first one loads Windows' performance counters and takes ~0.8 s).
//! - **Agents** come from the bridge's `perf` frames ([`observatory_core::perf`]), which it sends
//!   only after this view asks (`perf on`) and stops on `perf off` or when the app goes away.

use std::collections::{BTreeMap, VecDeque};
use std::sync::atomic::{AtomicBool, Ordering};
use std::sync::{Arc, Mutex};
use std::time::Duration;

use egui::{Align2, FontId, RichText, Sense, Stroke, Ui, pos2, vec2};
use observatory_core::wire::AgentUsage;

use crate::style::Palette;

/// Seconds of history each graph shows (one sample a second).
pub const HISTORY: usize = 60;

/// How often the machine is sampled while the view is open.
pub const SAMPLE_EVERY: Duration = Duration::from_secs(1);

/// One disk at one sample.
#[derive(Debug, Clone, PartialEq, Default)]
pub struct DiskSample {
    /// As Windows names it: "0 C:".
    pub name: String,
    /// Share of the time the disk was busy, 0–100 (Task Manager's "Active time").
    pub active_pct: f32,
    pub read_bps: f64,
    pub write_bps: f64,
}

/// The whole machine at one sample. A number Windows did not give is `None` / empty.
#[derive(Debug, Clone, PartialEq, Default)]
pub struct MachineSample {
    pub cpu_pct: Option<f32>,
    /// (in use, total) bytes of physical memory.
    pub memory: Option<(u64, u64)>,
    pub disks: Vec<DiskSample>,
    /// (send, receive) bytes per second over the machine's network adapters.
    pub net: Option<(f64, f64)>,
    /// The busiest kind of GPU work (3D, video, copy…), 0–100, as Task Manager shows it.
    pub gpu_pct: Option<f32>,
}

/// Where machine samples come from: Windows itself, or a test's fake.
pub trait MachineSource: Send {
    /// One sample. May be slow (the first Windows read loads the counters); it runs on the
    /// sampler's thread, never the window's.
    fn read(&mut self) -> MachineSample;
}

/// Makes the source when the view opens (`None`: this build cannot read the machine).
pub type SourceFactory = Box<dyn Fn() -> Option<Box<dyn MachineSource>> + Send>;

/// The platform's source: Windows' own counters, or none.
pub fn platform_source() -> Option<Box<dyn MachineSource>> {
    #[cfg(windows)]
    {
        Some(Box::new(win::WinSource::default()))
    }
    #[cfg(not(windows))]
    {
        None
    }
}

/// The machine sampler's thread and the history it fills. Dropping it (or [`Self::stop`]) ends
/// the thread after the reading in progress; nothing waits for that.
pub struct MachineSampler {
    stop: Arc<AtomicBool>,
    history: Arc<Mutex<VecDeque<MachineSample>>>,
    thread: Option<std::thread::Thread>,
}

impl MachineSampler {
    /// Start sampling `source` every `every`; `repaint` runs after each new sample.
    pub fn start(
        mut source: Box<dyn MachineSource>,
        every: Duration,
        repaint: impl Fn() + Send + 'static,
    ) -> Self {
        let stop = Arc::new(AtomicBool::new(false));
        let history = Arc::new(Mutex::new(VecDeque::with_capacity(HISTORY)));
        let (st, hist) = (stop.clone(), history.clone());
        let handle = std::thread::Builder::new()
            .name("machine-sampler".into())
            .spawn(move || {
                while !st.load(Ordering::Acquire) {
                    let s = source.read();
                    if st.load(Ordering::Acquire) {
                        break;
                    }
                    {
                        let mut h = hist.lock().unwrap_or_else(|e| e.into_inner());
                        if h.len() == HISTORY {
                            h.pop_front();
                        }
                        h.push_back(s);
                    }
                    repaint();
                    std::thread::park_timeout(every);
                }
            })
            .ok();
        MachineSampler {
            stop,
            history,
            thread: handle.map(|h| h.thread().clone()),
        }
    }

    /// Stop sampling (the thread ends after its current reading).
    pub fn stop(&mut self) {
        self.stop.store(true, Ordering::Release);
        if let Some(t) = &self.thread {
            t.unpark();
        }
    }

    /// The samples so far, oldest first (at most [`HISTORY`]).
    pub fn history(&self) -> Vec<MachineSample> {
        let h = self.history.lock().unwrap_or_else(|e| e.into_inner());
        h.iter().cloned().collect()
    }
}

impl Drop for MachineSampler {
    fn drop(&mut self) {
        self.stop();
    }
}

/// The view's state: open or closed, the machine sampler, and the bridge watch.
pub struct PerfState {
    /// The view fills the main pane.
    pub open: bool,
    /// Where machine samples come from (tests swap in a fake).
    pub source: SourceFactory,
    /// Machine sample interval (tests shorten it).
    pub every: Duration,
    machine: Option<MachineSampler>,
    /// This build has no machine source (shown as one line instead of the graphs).
    no_source: bool,
    /// The bridge connection (epoch) that was last asked for `perf on`.
    watching: Option<u64>,
}

impl Default for PerfState {
    fn default() -> Self {
        PerfState {
            open: false,
            source: Box::new(platform_source),
            every: SAMPLE_EVERY,
            machine: None,
            no_source: false,
            watching: None,
        }
    }
}

impl PerfState {
    /// Bring the samplers in line with `open`: start the machine sampler and ask the bridge for
    /// agent numbers while open (again after a reconnect), stop both once closed.
    pub fn sync(&mut self, ctx: &egui::Context, live: Option<&crate::bridge::LiveSource>) {
        if self.open {
            if self.machine.is_none() && !self.no_source {
                match (self.source)() {
                    Some(src) => {
                        let ctx = ctx.clone();
                        self.machine = Some(MachineSampler::start(src, self.every, move || {
                            ctx.request_repaint()
                        }));
                    }
                    None => self.no_source = true,
                }
            }
            if let Some(live) = live
                && live.is_live()
                && self.watching != Some(live.epoch())
                && let Ok(sent) = live.perf_watch(true)
            {
                self.watching = Some(sent.epoch);
            }
        } else {
            if let Some(mut m) = self.machine.take() {
                m.stop();
            }
            self.no_source = false;
            if self.watching.take().is_some()
                && let Some(live) = live
            {
                let _ = live.perf_watch(false);
            }
        }
    }

    /// The machine samples so far (empty while closed).
    pub fn history(&self) -> Vec<MachineSample> {
        self.machine
            .as_ref()
            .map(MachineSampler::history)
            .unwrap_or_default()
    }

    /// The machine sampler is running.
    pub fn sampling(&self) -> bool {
        self.machine.is_some()
    }
}

/// One agent's line in the view.
#[derive(Debug, Clone, PartialEq)]
pub struct AgentRow {
    pub name: String,
    pub cpu_pct: Option<f32>,
    pub memory_bytes: u64,
    pub processes: u32,
}

/// One project's agents, heaviest first, with its totals.
#[derive(Debug, Clone, PartialEq)]
pub struct ProjectRows {
    pub project: String,
    pub cpu_pct: f32,
    pub memory_bytes: u64,
    pub agents: Vec<AgentRow>,
}

/// The group of agents the bridge could not tie to a project the app shows.
pub const OTHER_PROJECT: &str = "Other agents";

/// Group `agents` by project with `name_of` (session id → (project, sidebar name)); heaviest
/// first inside a project, and projects by their total CPU % then memory.
pub fn group(
    agents: &[AgentUsage],
    name_of: impl Fn(&str) -> Option<(String, String)>,
) -> Vec<ProjectRows> {
    let mut by: BTreeMap<String, Vec<AgentRow>> = BTreeMap::new();
    for a in agents {
        let (project, name) = a
            .session_id
            .as_deref()
            .and_then(&name_of)
            .unwrap_or_else(|| {
                let name = a
                    .name
                    .clone()
                    .unwrap_or_else(|| format!("process {}", a.pid));
                (OTHER_PROJECT.to_owned(), name)
            });
        by.entry(project).or_default().push(AgentRow {
            name,
            cpu_pct: a.cpu_pct,
            memory_bytes: a.memory_bytes,
            processes: a.processes,
        });
    }
    let key = |c: Option<f32>| c.unwrap_or(0.0);
    let mut out: Vec<ProjectRows> = by
        .into_iter()
        .map(|(project, mut agents)| {
            agents.sort_by(|a, b| {
                key(b.cpu_pct)
                    .total_cmp(&key(a.cpu_pct))
                    .then(b.memory_bytes.cmp(&a.memory_bytes))
                    .then(a.name.cmp(&b.name))
            });
            ProjectRows {
                cpu_pct: agents.iter().map(|a| key(a.cpu_pct)).sum(),
                memory_bytes: agents.iter().map(|a| a.memory_bytes).sum(),
                project,
                agents,
            }
        })
        .collect();
    out.sort_by(|a, b| {
        b.cpu_pct
            .total_cmp(&a.cpu_pct)
            .then(b.memory_bytes.cmp(&a.memory_bytes))
            .then(a.project.cmp(&b.project))
    });
    out
}

/// "1.2 GB", "32 GB", "350 MB": decimal units, as Task Manager shows memory and disk; one decimal
/// below 10.
pub fn bytes_label(b: f64) -> String {
    const UNITS: [&str; 5] = ["B", "KB", "MB", "GB", "TB"];
    let mut v = b.max(0.0);
    let mut u = 0;
    while v >= 1000.0 && u < UNITS.len() - 1 {
        v /= 1000.0;
        u += 1;
    }
    if u == 0 || v >= 10.0 {
        format!("{v:.0} {}", UNITS[u])
    } else {
        format!("{v:.1} {}", UNITS[u])
    }
}

/// "12%", "0.4%": one decimal below 10.
pub fn pct_label(p: f32) -> String {
    if p < 10.0 {
        format!("{p:.1}%")
    } else {
        format!("{p:.0}%")
    }
}

/// Windows' disk name "0 C:" → "Disk 0 (C:)"; a name without drive letters → "Disk 0".
pub fn disk_label(name: &str) -> String {
    match name.split_once(' ') {
        Some((n, drives)) if !drives.trim().is_empty() => format!("Disk {n} ({})", drives.trim()),
        _ => format!("Disk {}", name.trim()),
    }
}

/// CPU % of the whole machine from two `GetSystemTimes` readings, each (idle, kernel + user);
/// Windows counts idle time inside kernel time.
pub fn cpu_from_times(prev: (u64, u64), now: (u64, u64)) -> Option<f32> {
    let idle = now.0.checked_sub(prev.0)?;
    let total = now.1.checked_sub(prev.1)?;
    (total > 0).then(|| ((1.0 - idle as f64 / total as f64) * 100.0).clamp(0.0, 100.0) as f32)
}

/// The GPU number Task Manager shows: the busiest single engine of any GPU. Each counter
/// instance is one process on one engine (`pid_12_luid_0x0_0x1_phys_0_eng_3_engtype_3D` → 4.5):
/// the processes are summed per engine (the name without its `pid_12_`, so GPU (luid + phys) and
/// engine stay apart), then the busiest engine, capped at 100.
pub fn gpu_from_engines<'a>(engines: impl IntoIterator<Item = (&'a str, f64)>) -> Option<f32> {
    let mut by_engine: BTreeMap<&str, f64> = BTreeMap::new();
    for (name, v) in engines {
        let engine = name.find("luid_").map_or(name, |i| &name[i..]);
        *by_engine.entry(engine).or_default() += v.max(0.0);
    }
    by_engine
        .values()
        .copied()
        .reduce(f64::max)
        .map(|v| v.min(100.0) as f32)
}

/// One network adapter's byte counters at one reading (Windows' `InterfaceLuid` names it).
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct IfBytes {
    pub luid: u64,
    pub sent: u64,
    pub received: u64,
}

/// Bytes (sent, received) between two readings, adapter by adapter. An adapter missing from the
/// previous reading (new, or just back up) adds nothing this time: its counters hold everything
/// since it started, not since the last reading. A counter that went back adds nothing.
pub fn net_change(prev: &[IfBytes], now: &[IfBytes]) -> (u64, u64) {
    now.iter()
        .filter_map(|n| {
            let p = prev.iter().find(|p| p.luid == n.luid)?;
            Some((
                n.sent.saturating_sub(p.sent),
                n.received.saturating_sub(p.received),
            ))
        })
        .fold((0, 0), |(s, r), (ds, dr)| (s + ds, r + dr))
}

/// The one-line limits the agents section states, in plain words.
pub const WINDOWS_PROGRAMS_NOTE: &str = "Windows programs an agent starts (such as uv.exe) are not counted here: they run outside Linux. They are in the machine graphs above.";
pub const CPU_NOTE: &str = "An agent's CPU is its share of the processors Linux can use: all of this machine's, unless WSL is set to fewer.";
pub const MEMORY_NOTE: &str = "Memory is what each agent's processes hold in RAM. Memory two processes share is counted in both.";

/// Accessible name of the sidebar's Performance row; tests click it by this.
pub const ROW_LABEL: &str = "Performance";

const GRAPH_H: f32 = 46.0;
const GRAPH_W: f32 = 220.0;

/// One graph tile: title, current value, and the last [`HISTORY`] points scaled to `max`.
fn tile(ui: &mut Ui, title: &str, value: &str, points: &[f32], max: f32, pal: Palette) {
    ui.vertical(|ui| {
        ui.set_width(GRAPH_W);
        ui.horizontal(|ui| {
            ui.label(RichText::new(title).size(13.0).color(pal.text));
            ui.with_layout(egui::Layout::right_to_left(egui::Align::Center), |ui| {
                ui.label(RichText::new(value).size(12.5).color(pal.weak));
            });
        });
        let (rect, _) = ui.allocate_exact_size(vec2(GRAPH_W, GRAPH_H), Sense::hover());
        let p = ui.painter();
        p.rect_stroke(
            rect,
            3.0,
            Stroke::new(1.0, pal.weak.gamma_multiply(0.5)),
            egui::StrokeKind::Inside,
        );
        if points.len() >= 2 && max > 0.0 {
            let step = rect.width() / (HISTORY - 1) as f32;
            let x0 = rect.right() - step * (points.len() - 1) as f32;
            let line: Vec<egui::Pos2> = points
                .iter()
                .enumerate()
                .map(|(i, v)| {
                    let y = rect.bottom() - (v / max).clamp(0.0, 1.0) * (rect.height() - 2.0) - 1.0;
                    pos2(x0 + step * i as f32, y)
                })
                .collect();
            p.add(egui::Shape::line(line, Stroke::new(1.5, pal.link)));
        }
    });
}

/// The Performance view in the main pane. `agents`: grouped rows, or `None` before the bridge's
/// first numbers.
pub fn view(ui: &mut Ui, st: &PerfState, agents: Option<&[ProjectRows]>, pal: Palette) {
    ui.add_space(12.0);
    ui.label(RichText::new("Performance").size(18.0).strong());
    ui.add_space(8.0);
    ui.label(RichText::new("This machine").size(14.0).color(pal.weak));
    ui.add_space(4.0);
    let hist = st.history();
    if st.no_source {
        ui.label(
            RichText::new("Machine numbers are read from Windows; this build cannot read them.")
                .color(pal.weak),
        );
    } else if hist.is_empty() {
        ui.label(RichText::new("Reading the machine…").color(pal.weak));
    } else {
        machine_tiles(ui, &hist, pal);
    }
    ui.add_space(16.0);
    ui.label(
        RichText::new("Agents, heaviest first")
            .size(14.0)
            .color(pal.weak),
    );
    ui.add_space(4.0);
    match agents {
        None => {
            ui.label(RichText::new("Waiting for the bridge's numbers…").color(pal.weak));
        }
        Some([]) => {
            ui.label(RichText::new("No agents running.").color(pal.weak));
        }
        Some(groups) => agent_table(ui, groups, pal),
    }
    ui.add_space(10.0);
    for note in [CPU_NOTE, MEMORY_NOTE, WINDOWS_PROGRAMS_NOTE] {
        ui.add(egui::Label::new(RichText::new(note).size(12.0).color(pal.weak)).wrap());
    }
}

fn machine_tiles(ui: &mut Ui, hist: &[MachineSample], pal: Palette) {
    let last = hist.last().expect("not empty");
    ui.horizontal_wrapped(|ui| {
        ui.spacing_mut().item_spacing = vec2(18.0, 12.0);
        let cpu: Vec<f32> = hist.iter().map(|s| s.cpu_pct.unwrap_or(0.0)).collect();
        let v = last.cpu_pct.map_or("…".to_owned(), pct_label);
        tile(ui, "CPU", &v, &cpu, 100.0, pal);
        if let Some((used, total)) = last.memory {
            let pts: Vec<f32> = hist
                .iter()
                .map(|s| {
                    s.memory
                        .map_or(0.0, |(u, t)| u as f32 / t.max(1) as f32 * 100.0)
                })
                .collect();
            let v = format!(
                "{} of {}",
                bytes_label(used as f64),
                bytes_label(total as f64)
            );
            tile(ui, "Memory", &v, &pts, 100.0, pal);
        }
        for d in &last.disks {
            let pts: Vec<f32> = hist
                .iter()
                .map(|s| {
                    s.disks
                        .iter()
                        .find(|x| x.name == d.name)
                        .map_or(0.0, |x| x.active_pct)
                })
                .collect();
            let v = format!(
                "{} busy · read {}/s · write {}/s",
                pct_label(d.active_pct),
                bytes_label(d.read_bps),
                bytes_label(d.write_bps)
            );
            tile(ui, &disk_label(&d.name), &v, &pts, 100.0, pal);
        }
        if let Some((send, recv)) = last.net {
            let pts: Vec<f32> = hist
                .iter()
                .map(|s| s.net.map_or(0.0, |(a, b)| (a + b) as f32))
                .collect();
            let max = pts.iter().copied().fold(1.0, f32::max);
            let v = format!(
                "send {}/s · receive {}/s",
                bytes_label(send),
                bytes_label(recv)
            );
            tile(ui, "Network", &v, &pts, max, pal);
        }
        if let Some(g) = last.gpu_pct {
            let pts: Vec<f32> = hist.iter().map(|s| s.gpu_pct.unwrap_or(0.0)).collect();
            tile(ui, "GPU", &pct_label(g), &pts, 100.0, pal);
        }
    });
}

/// "1 process", "7 processes".
pub fn processes_label(n: u32) -> String {
    if n == 1 {
        "1 process".to_owned()
    } else {
        format!("{n} processes")
    }
}

/// Accessible name of an agent's line; tests read the order by it.
pub fn agent_label(project: &str, a: &AgentRow) -> String {
    format!(
        "{} in {project}: CPU {}, memory {}, {}",
        a.name,
        a.cpu_pct.map_or("…".to_owned(), pct_label),
        bytes_label(a.memory_bytes as f64),
        processes_label(a.processes)
    )
}

fn agent_table(ui: &mut Ui, groups: &[ProjectRows], pal: Palette) {
    for g in groups {
        let (cpu, mem) = (pct_label(g.cpu_pct), bytes_label(g.memory_bytes as f64));
        line(
            ui,
            &format!("project {} total: CPU {cpu}, memory {mem}", g.project),
            &g.project,
            &cpu,
            &mem,
            "",
            true,
            pal,
        );
        for a in &g.agents {
            let procs = processes_label(a.processes);
            line(
                ui,
                &agent_label(&g.project, a),
                &a.name,
                &a.cpu_pct.map_or("…".to_owned(), pct_label),
                &bytes_label(a.memory_bytes as f64),
                &procs,
                false,
                pal,
            );
        }
        ui.add_space(6.0);
    }
}

#[allow(clippy::too_many_arguments)]
fn line(
    ui: &mut Ui,
    label: &str,
    name: &str,
    cpu: &str,
    mem: &str,
    extra: &str,
    total: bool,
    pal: Palette,
) {
    let h = 22.0;
    let (rect, resp) =
        ui.allocate_exact_size(vec2(ui.available_width().min(640.0), h), Sense::hover());
    resp.widget_info(|| egui::WidgetInfo::labeled(egui::Role::Label, true, label));
    let p = ui.painter();
    let cy = rect.center().y;
    let font = if total {
        FontId::new(13.5, crate::style::bold_family())
    } else {
        FontId::proportional(13.5)
    };
    let x = rect.left() + if total { 0.0 } else { 18.0 };
    p.text(
        pos2(x, cy),
        Align2::LEFT_CENTER,
        name,
        font.clone(),
        pal.text,
    );
    p.text(
        pos2(rect.left() + 300.0, cy),
        Align2::RIGHT_CENTER,
        cpu,
        font.clone(),
        pal.text,
    );
    p.text(
        pos2(rect.left() + 420.0, cy),
        Align2::RIGHT_CENTER,
        mem,
        font,
        pal.text,
    );
    p.text(
        pos2(rect.left() + 440.0, cy),
        Align2::LEFT_CENTER,
        extra,
        FontId::proportional(12.5),
        pal.weak,
    );
}

/// Windows' own counters: CPU (GetSystemTimes), memory (GlobalMemoryStatusEx), network
/// (GetIfTable2, hardware adapters only), disks and GPU (PDH, opened on the first read).
#[cfg(windows)]
mod win {
    use super::*;
    use std::time::Instant;
    use windows_sys::Win32::Foundation::FILETIME;
    use windows_sys::Win32::NetworkManagement::IpHelper::{
        FreeMibTable, GetIfTable2, MIB_IF_TABLE2,
    };
    use windows_sys::Win32::NetworkManagement::Ndis::IfOperStatusUp;
    use windows_sys::Win32::System::Performance::*;
    use windows_sys::Win32::System::SystemInformation::{GlobalMemoryStatusEx, MEMORYSTATUSEX};
    use windows_sys::Win32::System::Threading::GetSystemTimes;

    type Handle = *mut core::ffi::c_void;

    fn ft(t: FILETIME) -> u64 {
        (u64::from(t.dwHighDateTime) << 32) | u64::from(t.dwLowDateTime)
    }

    fn wide(s: &str) -> Vec<u16> {
        s.encode_utf16().chain(Some(0)).collect()
    }

    struct Pdh {
        query: Handle,
        idle: Handle,
        read: Handle,
        write: Handle,
        gpu: Handle,
    }

    // The handles are only ever used from the sampler's one thread.
    unsafe impl Send for Pdh {}

    impl Drop for Pdh {
        fn drop(&mut self) {
            unsafe { PdhCloseQuery(self.query) };
        }
    }

    impl Pdh {
        fn open() -> Option<Pdh> {
            unsafe {
                let mut query: Handle = std::ptr::null_mut();
                if PdhOpenQueryW(std::ptr::null(), 0, &mut query) != 0 {
                    return None;
                }
                let add = |path: &str| {
                    let mut c: Handle = std::ptr::null_mut();
                    // A counter this machine lacks (no GPU counters) stays null: skipped.
                    PdhAddEnglishCounterW(query, wide(path).as_ptr(), 0, &mut c);
                    c
                };
                let p = Pdh {
                    query,
                    idle: add(r"\PhysicalDisk(*)\% Idle Time"),
                    read: add(r"\PhysicalDisk(*)\Disk Read Bytes/sec"),
                    write: add(r"\PhysicalDisk(*)\Disk Write Bytes/sec"),
                    gpu: add(r"\GPU Engine(*)\Utilization Percentage"),
                };
                PdhCollectQueryData(query); // rates need two collections
                Some(p)
            }
        }

        /// (instance name, value) for every instance of `counter`.
        fn values(counter: Handle) -> Vec<(String, f64)> {
            if counter.is_null() {
                return Vec::new();
            }
            unsafe {
                let (mut size, mut count) = (0u32, 0u32);
                PdhGetFormattedCounterArrayW(
                    counter,
                    PDH_FMT_DOUBLE,
                    &mut size,
                    &mut count,
                    std::ptr::null_mut(),
                );
                if size == 0 {
                    return Vec::new();
                }
                let mut buf = vec![0u64; (size as usize).div_ceil(8)];
                let items = buf.as_mut_ptr() as *mut PDH_FMT_COUNTERVALUE_ITEM_W;
                if PdhGetFormattedCounterArrayW(
                    counter,
                    PDH_FMT_DOUBLE,
                    &mut size,
                    &mut count,
                    items,
                ) != 0
                {
                    return Vec::new();
                }
                (0..count as usize)
                    .filter_map(|i| {
                        let it = &*items.add(i);
                        if it.FmtValue.CStatus != 0 {
                            return None;
                        }
                        let mut n = 0;
                        while *it.szName.add(n) != 0 {
                            n += 1;
                        }
                        let name =
                            String::from_utf16_lossy(std::slice::from_raw_parts(it.szName, n));
                        Some((name, it.FmtValue.Anonymous.doubleValue))
                    })
                    .collect()
            }
        }
    }

    #[derive(Default)]
    pub struct WinSource {
        cpu: Option<(u64, u64)>,
        net: Option<(Vec<IfBytes>, Instant)>,
        pdh: Option<Pdh>,
        pdh_tried: bool,
    }

    impl WinSource {
        fn cpu(&mut self) -> Option<f32> {
            let (mut idle, mut kernel, mut user) =
                unsafe { std::mem::zeroed::<(FILETIME, FILETIME, FILETIME)>() };
            if unsafe { GetSystemTimes(&mut idle, &mut kernel, &mut user) } == 0 {
                return None;
            }
            let now = (ft(idle), ft(kernel) + ft(user));
            let pct = self.cpu.and_then(|prev| cpu_from_times(prev, now));
            self.cpu = Some(now);
            pct
        }

        fn memory() -> Option<(u64, u64)> {
            let mut m: MEMORYSTATUSEX = unsafe { std::mem::zeroed() };
            m.dwLength = std::mem::size_of::<MEMORYSTATUSEX>() as u32;
            if unsafe { GlobalMemoryStatusEx(&mut m) } == 0 {
                return None;
            }
            Some((
                m.ullTotalPhys.saturating_sub(m.ullAvailPhys),
                m.ullTotalPhys,
            ))
        }

        fn net(&mut self) -> Option<(f64, f64)> {
            let mut now_bytes = Vec::new();
            unsafe {
                let mut t: *mut MIB_IF_TABLE2 = std::ptr::null_mut();
                if GetIfTable2(&mut t) != 0 || t.is_null() {
                    return None;
                }
                let rows =
                    std::slice::from_raw_parts((*t).Table.as_ptr(), (*t).NumEntries as usize);
                for r in rows {
                    let f = r.InterfaceAndOperStatusFlags._bitfield;
                    // HardwareInterface (bit 0) and not FilterInterface (bit 1): each real
                    // adapter once; virtual ones (the WSL switch) are left out.
                    if f & 1 == 1 && f & 2 == 0 && r.OperStatus == IfOperStatusUp {
                        now_bytes.push(IfBytes {
                            luid: r.InterfaceLuid.Value,
                            sent: r.OutOctets,
                            received: r.InOctets,
                        });
                    }
                }
                FreeMibTable(t as _);
            }
            let now = Instant::now();
            let rate = self.net.as_ref().and_then(|(prev, at)| {
                let secs = now.duration_since(*at).as_secs_f64();
                let (sent, received) = net_change(prev, &now_bytes);
                (secs > 0.0).then(|| (sent as f64 / secs, received as f64 / secs))
            });
            self.net = Some((now_bytes, now));
            rate
        }
    }

    impl MachineSource for WinSource {
        fn read(&mut self) -> MachineSample {
            if !self.pdh_tried {
                self.pdh_tried = true;
                self.pdh = Pdh::open(); // ~0.8 s the first time: this thread, never the window's
            }
            let mut s = MachineSample {
                cpu_pct: self.cpu(),
                memory: Self::memory(),
                net: self.net(),
                ..Default::default()
            };
            if let Some(p) = &self.pdh {
                unsafe { PdhCollectQueryData(p.query) };
                let read = Pdh::values(p.read);
                let write = Pdh::values(p.write);
                s.disks = Pdh::values(p.idle)
                    .into_iter()
                    .filter(|(n, _)| n != "_Total")
                    .map(|(name, idle)| DiskSample {
                        active_pct: (100.0 - idle).clamp(0.0, 100.0) as f32,
                        read_bps: read.iter().find(|(n, _)| *n == name).map_or(0.0, |x| x.1),
                        write_bps: write.iter().find(|(n, _)| *n == name).map_or(0.0, |x| x.1),
                        name,
                    })
                    .collect();
                s.disks.sort_by(|a, b| a.name.cmp(&b.name));
                let gpu = Pdh::values(p.gpu);
                s.gpu_pct = gpu_from_engines(gpu.iter().map(|(n, v)| (n.as_str(), *v)));
            }
            s
        }
    }
}
