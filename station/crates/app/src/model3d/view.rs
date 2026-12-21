//! The model viewer widget: one `.glb`, loaded on a background thread, then drawn by
//! [`super::raster`] on its own render worker ([`super::worker`]) into a texture: the UI thread
//! never draws, so a slow model cannot freeze the window. It shows the last finished picture
//! ("Drawing…" before the first). Drag orbits, the wheel zooms, "Reset view" returns to the first
//! view. It asks for a frame only when the camera or the size changed ([`ModelView::renders`]
//! counts the frames drawn). A file it cannot draw shows a card: the name, the size and the reason.

use std::path::Path;
use std::sync::Arc;
use std::sync::atomic::AtomicBool;
use std::sync::mpsc::{Receiver, TryRecvError, channel};
use std::time::Duration;

use egui::{
    Color32, ColorImage, Frame, Margin, Rect, RichText, Sense, TextureHandle, TextureOptions, Ui,
    WidgetInfo, pos2, vec2,
};

use super::load::{Model, Problem, human_size, load_as};
use super::raster::Camera;
use super::worker::Worker;

/// The largest image one redraw makes, in physical pixels.
const MAX_PX: [usize; 2] = [1600, 1200];
/// The tallest the view gets, in points (it is 4:3 below that).
const MAX_H: f32 = 600.0;

/// The button that restores the first view.
pub const RESET_LABEL: &str = "Reset view";
/// The hint under the view.
pub const HINT: &str = "Drag to turn · wheel to zoom";
/// Shown in the view until the first picture is drawn.
pub const DRAWING: &str = "Drawing…";

enum State {
    Loading(Receiver<Result<Model, Problem>>),
    Ready(Arc<Model>),
    Failed(Problem),
}

/// The viewer held in `slot` for `path`: the one there, or a new one (loading `path`, shown and
/// typed as `name`, the written file name) in its place.
pub fn spot<'a>(
    slot: &'a mut Option<(String, ModelView)>,
    path: &str,
    name: &str,
) -> &'a mut ModelView {
    if slot.as_ref().is_none_or(|(p, _)| p != path) {
        *slot = Some((path.to_owned(), ModelView::open_as(Path::new(path), name)));
    }
    &mut slot.as_mut().expect("just set").1
}

pub struct ModelView {
    name: String,
    size: Option<u64>,
    state: State,
    camera: Camera,
    texture: Option<TextureHandle>,
    /// The camera and pixel size last asked of the worker.
    requested: Option<(Camera, [usize; 2])>,
    last: Option<ColorImage>,
    worker: Worker,
}

impl ModelView {
    /// Start loading the file at `path` on a background thread.
    pub fn open(path: &Path) -> Self {
        let name = path.file_name().map_or_else(
            || path.display().to_string(),
            |n| n.to_string_lossy().into_owned(),
        );
        ModelView::open_as(path, &name)
    }

    /// [`ModelView::open`], shown as and typed by `name` (the written file name; `path` may be a
    /// symlink's target named otherwise).
    pub fn open_as(path: &Path, name: &str) -> Self {
        let (tx, rx) = channel();
        let (p, n) = (path.to_owned(), name.to_owned());
        std::thread::spawn(move || {
            let _ = tx.send(load_as(&p, &n));
        });
        ModelView::new(
            name.to_owned(),
            std::fs::metadata(path).ok().map(|m| m.len()),
            State::Loading(rx),
        )
    }

    /// A viewer for an already loaded (or failed) model.
    pub fn with(name: &str, size: Option<u64>, model: Result<Model, Problem>) -> Self {
        let state = match model {
            Ok(m) => State::Ready(Arc::new(m)),
            Err(p) => State::Failed(p),
        };
        ModelView::new(name.to_owned(), size, state)
    }

    fn new(name: String, size: Option<u64>, state: State) -> Self {
        ModelView {
            name,
            size,
            state,
            camera: Camera::default(),
            texture: None,
            requested: None,
            last: None,
            worker: Worker::default(),
        }
    }

    pub fn name(&self) -> &str {
        &self.name
    }

    pub fn camera(&self) -> Camera {
        self.camera
    }

    /// How many frames the worker drew and the view received.
    pub fn renders(&self) -> u64 {
        self.worker.received()
    }

    /// A frame was asked for and has not arrived yet.
    pub fn is_drawing(&self) -> bool {
        self.worker.busy()
    }

    /// Test hook: while `on`, the render worker starts no new frame (requests still replace the
    /// one waiting), to hold a slow render in flight without timing.
    #[doc(hidden)]
    pub fn hold_renders(&self, on: bool) {
        self.worker.hold(on);
    }

    /// Test hook: true once this viewer's render worker has ended.
    #[doc(hidden)]
    pub fn worker_ended(&self) -> Arc<AtomicBool> {
        self.worker.ended()
    }

    /// The image shown now (None until the first frame arrives).
    pub fn image(&self) -> Option<&ColorImage> {
        self.last.as_ref()
    }

    pub fn is_loading(&self) -> bool {
        matches!(self.state, State::Loading(_))
    }

    /// Why the model is not shown, if it is not.
    pub fn problem(&self) -> Option<&Problem> {
        match &self.state {
            State::Failed(p) => Some(p),
            _ => None,
        }
    }

    pub fn reset(&mut self) {
        self.camera = Camera::default();
    }

    /// The accessible label of the drawing area.
    pub fn view_label(name: &str) -> String {
        format!("3D view of {name}")
    }

    pub fn ui(&mut self, ui: &mut Ui) {
        if let State::Loading(rx) = &self.state {
            match rx.try_recv() {
                Ok(Ok(m)) => self.state = State::Ready(Arc::new(m)),
                Ok(Err(p)) => self.state = State::Failed(p),
                Err(TryRecvError::Empty) => {
                    ui.label(format!("Loading {}…", self.name));
                    ui.ctx().request_repaint_after(Duration::from_millis(50));
                    return;
                }
                Err(TryRecvError::Disconnected) => {
                    self.state = State::Failed(Problem::Unreadable("the loader stopped".into()))
                }
            }
        }
        let model = match &self.state {
            State::Ready(m) => m.clone(),
            State::Failed(p) => {
                let reason = p.reason();
                Frame::group(ui.style())
                    .inner_margin(Margin::same(8))
                    .show(ui, |ui| {
                        ui.label(RichText::new(&self.name).strong());
                        if let Some(n) = self.size {
                            ui.label(human_size(n));
                        }
                        ui.label(reason);
                    });
                return;
            }
            State::Loading(_) => return,
        };
        ui.horizontal(|ui| {
            ui.label(RichText::new(&self.name).strong());
            if let Some(n) = self.size {
                ui.label(RichText::new(human_size(n)).weak());
            }
            if ui.button(RESET_LABEL).clicked() {
                self.reset();
            }
        });
        let w = ui.available_width().max(64.0);
        let h = (w * 0.75).min(MAX_H);
        let (rect, resp) = ui.allocate_exact_size(vec2(w, h), Sense::click_and_drag());
        let label = ModelView::view_label(&self.name);
        resp.widget_info(|| WidgetInfo::labeled(egui::Role::Image, true, label.clone()));
        if resp.dragged() {
            let d = resp.drag_delta();
            self.camera.orbit(d.x, d.y);
        }
        if resp.hovered() {
            let scroll = ui.input(|i| i.smooth_scroll_delta.y);
            if scroll != 0.0 {
                self.camera.zoom_by(scroll);
                ui.input_mut(|i| i.smooth_scroll_delta.y = 0.0);
            }
        }
        let ppp = ui.ctx().pixels_per_point();
        let px = [
            ((w * ppp).round() as usize).clamp(1, MAX_PX[0]),
            ((h * ppp).round() as usize).clamp(1, MAX_PX[1]),
        ];
        if self.requested != Some((self.camera, px)) {
            self.worker.request(&model, ui.ctx(), self.camera, px);
            self.requested = Some((self.camera, px));
        }
        if let Some(img) = self.worker.poll() {
            match &mut self.texture {
                Some(t) => t.set(img.clone(), TextureOptions::LINEAR),
                None => {
                    self.texture = Some(ui.ctx().load_texture(
                        format!("model3d:{}", self.name),
                        img.clone(),
                        TextureOptions::LINEAR,
                    ))
                }
            }
            self.last = Some(img);
        }
        match &self.texture {
            Some(t) => {
                ui.painter().image(
                    t.id(),
                    rect,
                    Rect::from_min_max(pos2(0.0, 0.0), pos2(1.0, 1.0)),
                    Color32::WHITE,
                );
            }
            None => {
                ui.put(rect, egui::Label::new(DRAWING).selectable(false));
            }
        }
        ui.label(RichText::new(HINT).weak().small());
    }
}
