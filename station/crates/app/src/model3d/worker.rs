//! The render worker of one model viewer: [`super::raster::render`] runs
//! here, never on the UI thread, so a slow model cannot freeze the window.
//!
//! - The viewer asks for a frame (camera + pixel size); the worker draws it and wakes the UI.
//! - One request waits at a time: a newer request REPLACES the one still waiting, so a superseded
//!   view is never drawn. The frame being drawn when a newer request comes is finished and shown
//!   (it is the newest picture there is) and the newer one follows it.
//! - One worker thread per viewer, started at its first request; dropping the viewer stops it
//!   (the thread ends after the frame it is drawing, if any).

use std::sync::atomic::{AtomicBool, AtomicU64, Ordering};
use std::sync::mpsc::{Receiver, Sender, channel};
use std::sync::{Arc, Condvar, Mutex, MutexGuard};

use egui::{ColorImage, Context};

use super::load::Model;
use super::raster::{Camera, render};

struct Job {
    camera: Camera,
    px: [usize; 2],
}

#[derive(Default)]
struct Slot {
    /// The one request waiting to be drawn.
    pending: Option<Job>,
    stop: bool,
    /// Test hook: while set, the worker starts no new frame.
    hold: bool,
}

#[derive(Default)]
struct Shared {
    slot: Mutex<Slot>,
    wake: Condvar,
}

impl Shared {
    fn lock(&self) -> MutexGuard<'_, Slot> {
        self.slot.lock().unwrap_or_else(|e| e.into_inner())
    }
}

/// A viewer's handle on its render worker.
#[derive(Default)]
pub(super) struct Worker {
    shared: Arc<Shared>,
    /// Finished frames; `None` until the thread is started.
    done: Option<Receiver<ColorImage>>,
    /// Frames the worker started (a superseded request is never counted: it never starts).
    started: Arc<AtomicU64>,
    /// Frames received from the worker.
    received: u64,
    /// Set when the worker thread has ended.
    ended: Arc<AtomicBool>,
}

impl Worker {
    /// Ask for the view `camera` at `px` pixels; replaces any request still waiting.
    pub(super) fn request(
        &mut self,
        model: &Arc<Model>,
        ctx: &Context,
        camera: Camera,
        px: [usize; 2],
    ) {
        if self.done.is_none() {
            let (tx, rx) = channel();
            self.done = Some(rx);
            let (shared, model, ctx, started, ended) = (
                self.shared.clone(),
                model.clone(),
                ctx.clone(),
                self.started.clone(),
                self.ended.clone(),
            );
            std::thread::Builder::new()
                .name("model3d-render".into())
                .spawn(move || {
                    run(&shared, &model, &tx, &ctx, &started);
                    ended.store(true, Ordering::SeqCst);
                })
                .expect("spawn the render thread");
        }
        self.shared.lock().pending = Some(Job { camera, px });
        self.shared.wake.notify_all();
    }

    /// The newest finished frame, if one came since the last call (older ones are skipped).
    pub(super) fn poll(&mut self) -> Option<ColorImage> {
        let mut last = None;
        for img in self.done.as_ref()?.try_iter() {
            self.received += 1;
            last = Some(img);
        }
        last
    }

    /// A requested frame has not arrived yet: one is waiting to start, or started and not received.
    pub(super) fn busy(&self) -> bool {
        self.shared.lock().pending.is_some() || self.started.load(Ordering::SeqCst) > self.received
    }

    /// Frames the worker drew and the viewer received.
    pub(super) fn received(&self) -> u64 {
        self.received
    }

    pub(super) fn hold(&self, on: bool) {
        self.shared.lock().hold = on;
        self.shared.wake.notify_all();
    }

    /// Set (true) once the worker thread has ended.
    pub(super) fn ended(&self) -> Arc<AtomicBool> {
        self.ended.clone()
    }
}

impl Drop for Worker {
    fn drop(&mut self) {
        self.shared.lock().stop = true;
        self.shared.wake.notify_all();
    }
}

fn run(
    shared: &Shared,
    model: &Model,
    tx: &Sender<ColorImage>,
    ctx: &Context,
    started: &AtomicU64,
) {
    loop {
        let job = {
            let mut s = shared.lock();
            loop {
                if s.stop {
                    break None;
                }
                if !s.hold
                    && let Some(j) = s.pending.take()
                {
                    started.fetch_add(1, Ordering::SeqCst);
                    break Some(j);
                }
                s = shared.wake.wait(s).unwrap_or_else(|e| e.into_inner());
            }
        };
        let Some(job) = job else { break };
        let img = render(model, &job.camera, job.px[0], job.px[1]);
        if tx.send(img).is_err() {
            break;
        }
        ctx.request_repaint();
    }
}
