//! The 3D model viewer: a `.glb` an agent hands the human, drawn by Observatory itself.
//!
//! - [`load`]: the file → a [`load::Model`] (or a [`load::Problem`] shown as a card).
//! - [`raster`]: the model → an image, on the CPU (the same pixels in the app and in the tests).
//! - [`view`]: the widget: loads on a background thread, orbit / zoom / reset, asks for a frame
//!   only when the view changes.
//! - [`worker`]: each viewer's render thread (the UI thread never draws a model).
//!
//! Model bytes never travel in the wire or the view model: the app reads the path itself.

pub mod load;
pub mod raster;
pub mod view;
mod worker;
