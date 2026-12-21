//! Reading a `.glb` into a [`Model`]: triangles placed in the scene (node transforms applied),
//! materials, and decoded textures. Anything the viewer cannot draw becomes a [`Problem`], which the
//! widget shows as a card (name, size, reason): never a panic, never a blank.

use std::path::Path;
use std::sync::Arc;

use gltf::Gltf;
use gltf::texture::{MagFilter, WrappingMode};

/// The largest file the viewer reads (3.7× the largest model seen in the agents' folders).
pub const MAX_FILE_BYTES: u64 = 64 * 1024 * 1024;
/// The most vertices the viewer draws (24× the most seen).
pub const MAX_VERTICES: usize = 1_000_000;
/// The most triangles the viewer draws. A redraw runs on the viewer's render thread at up to
/// ~18 µs per screen-filling triangle, so this bounds how long one frame can take (≈5 s for a
/// crafted file). 3.6× the largest real model timed (81,796 triangles); no real file is near it.
pub const MAX_TRIANGLES: usize = 300_000;
/// The extensions a file may REQUIRE and still be drawn.
const SUPPORTED_REQUIRED: &[&str] = &["KHR_materials_unlit"];

/// Why a file is shown as a card instead of a model.
#[derive(Clone, Debug, PartialEq, Eq)]
pub enum Problem {
    Missing,
    Unreadable(String),
    TooBig {
        bytes: u64,
    },
    TooManyVertices(usize),
    TooManyTriangles(usize),
    /// Not a `.glb` (the extension, lowercase, or "" when there is none).
    NotGlb(String),
    /// A required glTF extension the viewer does not draw.
    Unsupported(String),
    /// A valid `.glb` with no triangles to draw (an animation-only file).
    NoMesh,
    Invalid(String),
}

impl Problem {
    /// The reason line on the card.
    pub fn reason(&self) -> String {
        match self {
            Problem::Missing => "File not found.".into(),
            Problem::Unreadable(e) => format!("Can't read the file: {e}."),
            Problem::TooBig { bytes } => format!(
                "Too big to preview: {} (the limit is {}).",
                human_size(*bytes),
                human_size(MAX_FILE_BYTES)
            ),
            Problem::TooManyVertices(n) => {
                format!("Too many vertices to preview: {n} (the limit is {MAX_VERTICES}).")
            }
            Problem::TooManyTriangles(n) => {
                format!("Too many triangles to preview: {n} (the limit is {MAX_TRIANGLES}).")
            }
            Problem::NotGlb(ext) if ext.is_empty() => "Only .glb models can be previewed.".into(),
            Problem::NotGlb(ext) => {
                format!("Only .glb models can be previewed, not .{ext}.")
            }
            Problem::Unsupported(e) => format!("Uses {e}, which the viewer can't draw."),
            Problem::NoMesh => "Animation only: nothing to draw.".into(),
            Problem::Invalid(e) => format!("Not a valid glTF model: {e}."),
        }
    }
}

/// "17.4 MB", "216 KB", "968 B" (decimal units).
pub fn human_size(bytes: u64) -> String {
    match bytes {
        b if b >= 1_000_000 => format!("{:.1} MB", b as f64 / 1e6),
        b if b >= 1_000 => format!("{} KB", b / 1_000),
        b => format!("{b} B"),
    }
}

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum Wrap {
    Repeat,
    Mirror,
    Clamp,
}

/// A decoded texture with its sampler (glTF: a texture = an image + a sampler).
#[derive(Clone, Debug)]
pub struct Texture {
    pub width: usize,
    pub height: usize,
    /// RGBA8, rows top to bottom (glTF UV (0,0) is the top-left texel).
    pub rgba: Arc<Vec<u8>>,
    pub wrap_s: Wrap,
    pub wrap_t: Wrap,
    pub nearest: bool,
}

#[derive(Clone, Copy, Debug, PartialEq)]
pub enum Alpha {
    Opaque,
    /// Drawn where alpha ≥ the cutoff.
    Mask(f32),
    Blend,
}

#[derive(Clone, Debug)]
pub struct Material {
    /// Base color factor, linear multiplier on the texture (as stored).
    pub color: [f32; 4],
    /// Index into [`Model::textures`] (None: no texture, or one that could not be decoded).
    pub texture: Option<usize>,
    /// Which UV set the base color texture reads (0 or 1).
    pub tex_coord: u32,
    pub alpha: Alpha,
    /// `KHR_materials_unlit`: drawn as texture × color, no light.
    pub unlit: bool,
}

impl Default for Material {
    fn default() -> Self {
        Material {
            color: [1.0; 4],
            texture: None,
            tex_coord: 0,
            alpha: Alpha::Opaque,
            unlit: false,
        }
    }
}

/// One triangle list, in scene (world) space.
#[derive(Clone, Debug, Default)]
pub struct Prim {
    pub positions: Vec<[f32; 3]>,
    /// Empty when the file has none (a face normal is used).
    pub normals: Vec<[f32; 3]>,
    /// Empty when the material's UV set is missing.
    pub uvs: Vec<[f32; 2]>,
    /// Empty when the file has no COLOR_0.
    pub colors: Vec<[f32; 4]>,
    pub indices: Vec<u32>,
    pub material: usize,
}

#[derive(Clone, Debug, Default)]
pub struct Model {
    pub prims: Vec<Prim>,
    /// The file's materials, then one default material (for primitives without one).
    pub materials: Vec<Material>,
    pub textures: Vec<Option<Texture>>,
    pub min: [f32; 3],
    pub max: [f32; 3],
    pub vertices: usize,
}

/// Read and parse the file at `path` (the format and size are checked before reading).
pub fn load_path(path: &Path) -> Result<Model, Problem> {
    let name = path
        .file_name()
        .map(|n| n.to_string_lossy().into_owned())
        .unwrap_or_default();
    load_as(path, &name)
}

/// [`load_path`], with the format taken from `name` (the file name the agent wrote) rather than
/// from `path` (what is read: a symlink's target may be named otherwise).
pub fn load_as(path: &Path, name: &str) -> Result<Model, Problem> {
    let ext = Path::new(name)
        .extension()
        .map(|e| e.to_string_lossy().to_ascii_lowercase())
        .unwrap_or_default();
    if ext != "glb" {
        return Err(Problem::NotGlb(ext));
    }
    let meta = std::fs::metadata(path).map_err(|e| match e.kind() {
        std::io::ErrorKind::NotFound => Problem::Missing,
        _ => Problem::Unreadable(e.to_string()),
    })?;
    if meta.len() > MAX_FILE_BYTES {
        return Err(Problem::TooBig { bytes: meta.len() });
    }
    let bytes = std::fs::read(path).map_err(|e| Problem::Unreadable(e.to_string()))?;
    load_glb(&bytes)
}

/// Parse `.glb` bytes.
pub fn load_glb(bytes: &[u8]) -> Result<Model, Problem> {
    let raw =
        Gltf::from_slice_without_validation(bytes).map_err(|e| Problem::Invalid(e.to_string()))?;
    if let Some(e) = raw
        .extensions_required()
        .find(|e| !SUPPORTED_REQUIRED.contains(e))
    {
        return Err(Problem::Unsupported(e.to_owned()));
    }
    let gltf = Gltf::from_slice(bytes).map_err(|e| Problem::Invalid(e.to_string()))?;
    let blob = gltf.blob.as_deref();
    let buffer = |b: gltf::Buffer| match b.source() {
        gltf::buffer::Source::Bin => blob,
        gltf::buffer::Source::Uri(_) => None,
    };

    let textures: Vec<Option<Texture>> =
        gltf.textures().map(|t| decode_texture(&t, blob)).collect();
    let mut materials: Vec<Material> = gltf
        .materials()
        .map(|m| {
            let pbr = m.pbr_metallic_roughness();
            let tex = pbr.base_color_texture();
            Material {
                color: pbr.base_color_factor(),
                texture: tex
                    .as_ref()
                    .map(|t| t.texture().index())
                    .filter(|i| textures.get(*i).is_some_and(Option::is_some)),
                tex_coord: tex.as_ref().map_or(0, |t| t.tex_coord()),
                alpha: match m.alpha_mode() {
                    gltf::material::AlphaMode::Opaque => Alpha::Opaque,
                    gltf::material::AlphaMode::Mask => Alpha::Mask(m.alpha_cutoff().unwrap_or(0.5)),
                    gltf::material::AlphaMode::Blend => Alpha::Blend,
                },
                unlit: m.unlit(),
            }
        })
        .collect();
    let default_material = materials.len();
    materials.push(Material::default());

    let mut model = Model {
        materials,
        textures,
        ..Default::default()
    };
    let roots: Vec<gltf::Node> = match gltf.default_scene().or_else(|| gltf.scenes().next()) {
        Some(scene) => scene.nodes().collect(),
        None => Vec::new(),
    };
    let mut stack: Vec<(gltf::Node, Mat4)> = roots.into_iter().map(|n| (n, IDENTITY)).collect();
    let mut visited = std::collections::HashSet::new();
    let mut triangles = 0usize;
    while let Some((node, parent)) = stack.pop() {
        // A node reached twice (a cycle, or a shared child) would loop forever or draw twice.
        if !visited.insert(node.index()) {
            return Err(Problem::Invalid("a node is reached twice (a cycle)".into()));
        }
        let world = mul(&parent, &node.transform().matrix());
        for child in node.children() {
            stack.push((child, world));
        }
        let Some(mesh) = node.mesh() else { continue };
        // A skinned mesh is drawn in its rest pose: its own vertex positions (glTF ignores the
        // node's transform for skinned meshes; joints are not applied).
        let m = if node.skin().is_some() {
            IDENTITY
        } else {
            world
        };
        for p in mesh.primitives() {
            if p.mode() != gltf::mesh::Mode::Triangles {
                continue;
            }
            triangles += p.indices().map_or(0, |a| a.count()) / 3;
            if triangles > MAX_TRIANGLES {
                return Err(Problem::TooManyTriangles(triangles));
            }
            let reader = p.reader(buffer);
            let Some(pos) = reader.read_positions() else {
                continue;
            };
            let positions: Vec<[f32; 3]> = pos.map(|v| point(&m, v)).collect();
            model.vertices += positions.len();
            if model.vertices > MAX_VERTICES {
                return Err(Problem::TooManyVertices(model.vertices));
            }
            let n = positions.len();
            let normals: Vec<[f32; 3]> = reader
                .read_normals()
                .map(|it| it.map(|v| normalize(dir(&m, v))).collect())
                .filter(|v: &Vec<_>| v.len() == n)
                .unwrap_or_default();
            let material = p.material().index().unwrap_or(default_material);
            let set = model.materials[material].tex_coord;
            let uvs: Vec<[f32; 2]> = reader
                .read_tex_coords(set)
                .map(|it| it.into_f32().collect())
                .filter(|v: &Vec<_>| v.len() == n)
                .unwrap_or_default();
            let colors: Vec<[f32; 4]> = reader
                .read_colors(0)
                .map(|it| it.into_rgba_f32().collect())
                .filter(|v: &Vec<_>| v.len() == n)
                .unwrap_or_default();
            let indices: Vec<u32> = match reader.read_indices() {
                Some(it) => it.into_u32().filter(|i| (*i as usize) < n).collect(),
                None => (0..n as u32).collect(),
            };
            let indices = indices[..indices.len() - indices.len() % 3].to_vec();
            if indices.is_empty() {
                continue;
            }
            model.prims.push(Prim {
                positions,
                normals,
                uvs,
                colors,
                indices,
                material,
            });
        }
    }
    if model.prims.is_empty() {
        return Err(Problem::NoMesh);
    }
    let mut min = [f32::INFINITY; 3];
    let mut max = [f32::NEG_INFINITY; 3];
    for p in &model.prims {
        for &i in &p.indices {
            let v = p.positions[i as usize];
            for k in 0..3 {
                min[k] = min[k].min(v[k]);
                max[k] = max[k].max(v[k]);
            }
        }
    }
    if !min.iter().chain(&max).all(|x| x.is_finite()) {
        return Err(Problem::Invalid("vertex positions are not finite".into()));
    }
    model.min = min;
    model.max = max;
    Ok(model)
}

fn decode_texture(t: &gltf::Texture, blob: Option<&[u8]>) -> Option<Texture> {
    let bytes = match t.source().source() {
        gltf::image::Source::View { view, .. } => {
            let blob = blob?;
            blob.get(view.offset()..view.offset().checked_add(view.length())?)?
        }
        gltf::image::Source::Uri { .. } => return None,
    };
    let img = image::load_from_memory(bytes).ok()?.to_rgba8();
    let wrap = |w: WrappingMode| match w {
        WrappingMode::Repeat => Wrap::Repeat,
        WrappingMode::MirroredRepeat => Wrap::Mirror,
        WrappingMode::ClampToEdge => Wrap::Clamp,
    };
    let s = t.sampler();
    Some(Texture {
        width: img.width() as usize,
        height: img.height() as usize,
        rgba: Arc::new(img.into_raw()),
        wrap_s: wrap(s.wrap_s()),
        wrap_t: wrap(s.wrap_t()),
        nearest: s.mag_filter() == Some(MagFilter::Nearest),
    })
}

/// Column-major, as glTF stores it.
type Mat4 = [[f32; 4]; 4];
const IDENTITY: Mat4 = [
    [1.0, 0.0, 0.0, 0.0],
    [0.0, 1.0, 0.0, 0.0],
    [0.0, 0.0, 1.0, 0.0],
    [0.0, 0.0, 0.0, 1.0],
];

fn mul(a: &Mat4, b: &Mat4) -> Mat4 {
    let mut out = [[0.0; 4]; 4];
    for (c, col) in out.iter_mut().enumerate() {
        for (r, v) in col.iter_mut().enumerate() {
            *v = (0..4).map(|k| a[k][r] * b[c][k]).sum();
        }
    }
    out
}

fn point(m: &Mat4, v: [f32; 3]) -> [f32; 3] {
    let mut out = [0.0; 3];
    for (r, o) in out.iter_mut().enumerate() {
        *o = m[0][r] * v[0] + m[1][r] * v[1] + m[2][r] * v[2] + m[3][r];
    }
    out
}

fn dir(m: &Mat4, v: [f32; 3]) -> [f32; 3] {
    let mut out = [0.0; 3];
    for (r, o) in out.iter_mut().enumerate() {
        *o = m[0][r] * v[0] + m[1][r] * v[1] + m[2][r] * v[2];
    }
    out
}

pub(crate) fn normalize(v: [f32; 3]) -> [f32; 3] {
    let l = (v[0] * v[0] + v[1] * v[1] + v[2] * v[2]).sqrt();
    if l > 0.0 {
        [v[0] / l, v[1] / l, v[2] / l]
    } else {
        v
    }
}
