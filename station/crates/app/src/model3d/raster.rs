//! Drawing a [`Model`] on the CPU into an image: the same pixels under the
//! app's glow window and the tests' wgpu renderer, so kittest can check them.
//!
//! - Camera: [`Camera`] orbits the bounding-box center, Y-up, framed from the box size (the
//!   reference viewer's rule: distance = 1.4 · size / (2 · tan(fov / 2))), so game-unit models fit too.
//! - Depth: a 1/w buffer (closer = larger), near-plane clipping, perspective-correct attributes.
//! - Alpha: OPAQUE and MASK (cutoff) write depth; BLEND triangles are drawn after, back to front,
//!   depth-tested but not written. Every face is drawn from both sides.
//! - Light: one fixed directional light, diffuse + specular + ambient (not PBR). Unlit materials
//!   (`KHR_materials_unlit`) are texture × color × vertex color exactly.

use egui::{Color32, ColorImage};

use super::load::{Alpha, Model, Texture, Wrap, normalize};

/// Vertical field of view (as the reference viewer: 30°).
pub const FOV_Y_DEG: f32 = 30.0;
/// The background (the reference viewer's sky).
pub const BACKGROUND: Color32 = Color32::from_rgb(0x8f, 0xb8, 0xe0);
const AMBIENT: f32 = 0.45;
const DIFFUSE: f32 = 0.6;
const SPECULAR: f32 = 0.25;
const SHININESS: i32 = 32;
/// Toward the light, in scene space (above, in front, to the left).
const LIGHT: [f32; 3] = [-0.4, 0.8, 0.6];

/// Where the viewer looks from. The default is the front view (looking down −Z).
#[derive(Clone, Copy, Debug, PartialEq)]
pub struct Camera {
    pub yaw: f32,
    pub pitch: f32,
    /// Distance multiplier (1 = framed; smaller = closer).
    pub zoom: f32,
}

impl Default for Camera {
    fn default() -> Self {
        Camera {
            yaw: 0.0,
            pitch: 0.0,
            zoom: 1.0,
        }
    }
}

impl Camera {
    /// Drag by `dx`, `dy` points: right turns the model right, down tilts it toward you.
    pub fn orbit(&mut self, dx: f32, dy: f32) {
        self.yaw -= dx * 0.01;
        self.pitch = (self.pitch + dy * 0.01).clamp(-1.55, 1.55);
    }

    /// Wheel by `scroll` points: up (positive) zooms in.
    pub fn zoom_by(&mut self, scroll: f32) {
        self.zoom = (self.zoom * (-scroll * 0.002).exp()).clamp(0.05, 20.0);
    }
}

/// Draw `model` from `cam` into a `width` × `height` image.
pub fn render(model: &Model, cam: &Camera, width: usize, height: usize) -> ColorImage {
    let mut target = Target::new(width.max(1), height.max(1));
    let center = [
        (model.min[0] + model.max[0]) / 2.0,
        (model.min[1] + model.max[1]) / 2.0,
        (model.min[2] + model.max[2]) / 2.0,
    ];
    let ext = [
        model.max[0] - model.min[0],
        model.max[1] - model.min[1],
        model.max[2] - model.min[2],
    ];
    let size = ext[0].max(ext[1]).max(ext[2]).max(1e-6);
    let half_fov = (FOV_Y_DEG.to_radians()) / 2.0;
    let dist = 1.4 * size / (2.0 * half_fov.tan()) * cam.zoom;
    let back = [
        cam.yaw.sin() * cam.pitch.cos(),
        cam.pitch.sin(),
        cam.yaw.cos() * cam.pitch.cos(),
    ];
    let eye = [
        center[0] + back[0] * dist,
        center[1] + back[1] * dist,
        center[2] + back[2] * dist,
    ];
    // Camera basis: forward = −back; right = forward × up; up' = right × forward.
    let fwd = [-back[0], -back[1], -back[2]];
    let right = normalize(cross(fwd, [0.0, 1.0, 0.0]));
    let up = cross(right, fwd);
    let f = 1.0 / half_fov.tan();
    let aspect = target.w as f32 / target.h as f32;
    let near = dist * 1e-3;
    let light = normalize(LIGHT);
    let half = normalize(add(light, back));
    let ctx = Ctx {
        eye,
        right,
        up,
        fwd,
        fx: f / aspect,
        fy: f,
        near,
        light,
        half,
    };

    // Scene → view space once per vertex; then the draw order: opaque and mask triangles in file
    // order, then blended ones back to front (the largest view depth first).
    let views: Vec<Vec<[f32; 3]>> = model
        .prims
        .iter()
        .map(|p| p.positions.iter().map(|v| ctx.to_view(*v)).collect())
        .collect();
    let mut order: Vec<(usize, usize)> = Vec::new();
    let mut blended: Vec<(f32, usize, usize)> = Vec::new();
    for (pi, p) in model.prims.iter().enumerate() {
        let blend = model.materials[p.material].alpha == Alpha::Blend;
        for t in 0..p.indices.len() / 3 {
            if blend {
                let d: f32 = (0..3)
                    .map(|k| views[pi][p.indices[t * 3 + k] as usize][2])
                    .sum();
                blended.push((d, pi, t));
            } else {
                order.push((pi, t));
            }
        }
    }
    blended.sort_by(|a, b| b.0.total_cmp(&a.0));
    order.extend(blended.into_iter().map(|(_, pi, t)| (pi, t)));
    // Horizontal bands drawn in parallel: each owns its rows, so the result is the same as one
    // band (every pixel sees the triangles in the same order).
    let bands = std::thread::available_parallelism()
        .map_or(1, |n| n.get())
        .clamp(1, MAX_BANDS);
    let rows = target.h.div_ceil(bands);
    let (w, h) = (target.w, target.h);
    std::thread::scope(|scope| {
        for (bi, (color, depth)) in target
            .color
            .chunks_mut(rows * w)
            .zip(target.depth.chunks_mut(rows * w))
            .enumerate()
        {
            let (order, views, ctx) = (&order, &views, &ctx);
            scope.spawn(move || {
                let mut band = Band {
                    w,
                    h,
                    y0: bi * rows,
                    y1: (bi * rows + rows).min(h),
                    color,
                    depth,
                };
                for &(pi, t) in order {
                    draw_triangle(model, pi, t, &views[pi], ctx, &mut band);
                }
            });
        }
    });
    target.into_image()
}

struct Ctx {
    eye: [f32; 3],
    right: [f32; 3],
    up: [f32; 3],
    fwd: [f32; 3],
    fx: f32,
    fy: f32,
    near: f32,
    light: [f32; 3],
    half: [f32; 3],
}

impl Ctx {
    /// Scene point → (x right, y up, depth along the view direction).
    fn to_view(&self, p: [f32; 3]) -> [f32; 3] {
        let d = sub(p, self.eye);
        [dot(d, self.right), dot(d, self.up), dot(d, self.fwd)]
    }
}

/// The most threads one redraw uses.
const MAX_BANDS: usize = 8;

struct Target {
    w: usize,
    h: usize,
    color: Vec<[f32; 3]>,
    /// 1/depth of the nearest opaque surface (0 = nothing).
    depth: Vec<f32>,
}

/// Rows `y0..y1` of the image (`w` × `h`), owned by one drawing thread.
struct Band<'a> {
    w: usize,
    h: usize,
    y0: usize,
    y1: usize,
    color: &'a mut [[f32; 3]],
    depth: &'a mut [f32],
}

impl Target {
    fn new(w: usize, h: usize) -> Self {
        let bg = [
            BACKGROUND.r() as f32 / 255.0,
            BACKGROUND.g() as f32 / 255.0,
            BACKGROUND.b() as f32 / 255.0,
        ];
        Target {
            w,
            h,
            color: vec![bg; w * h],
            depth: vec![0.0; w * h],
        }
    }

    fn into_image(self) -> ColorImage {
        let pixels = self
            .color
            .iter()
            .map(|c| {
                let q = |x: f32| (x.clamp(0.0, 1.0) * 255.0).round() as u8;
                Color32::from_rgb(q(c[0]), q(c[1]), q(c[2]))
            })
            .collect();
        ColorImage::new([self.w, self.h], pixels)
    }
}

/// Per-vertex attributes: uv (2), color (4), normal (3).
type Attr = [f32; 9];

#[derive(Clone, Copy)]
struct ClipVert {
    view: [f32; 3],
    attr: Attr,
}

fn draw_triangle(
    model: &Model,
    pi: usize,
    t: usize,
    view: &[[f32; 3]],
    ctx: &Ctx,
    target: &mut Band,
) {
    let p = &model.prims[pi];
    let ids = [
        p.indices[t * 3] as usize,
        p.indices[t * 3 + 1] as usize,
        p.indices[t * 3 + 2] as usize,
    ];
    let face = normalize(cross(
        sub(p.positions[ids[1]], p.positions[ids[0]]),
        sub(p.positions[ids[2]], p.positions[ids[0]]),
    ));
    let verts = ids.map(|i| {
        let uv = p.uvs.get(i).copied().unwrap_or([0.0, 0.0]);
        let c = p.colors.get(i).copied().unwrap_or([1.0; 4]);
        let n = p.normals.get(i).copied().unwrap_or(face);
        ClipVert {
            view: view[i],
            attr: [uv[0], uv[1], c[0], c[1], c[2], c[3], n[0], n[1], n[2]],
        }
    });
    // Clip against the near plane (depth ≥ near): a triangle becomes a polygon of up to 4.
    let mut poly: Vec<ClipVert> = Vec::with_capacity(4);
    for k in 0..3 {
        let a = verts[k];
        let b = verts[(k + 1) % 3];
        let (ia, ib) = (a.view[2] >= ctx.near, b.view[2] >= ctx.near);
        if ia {
            poly.push(a);
        }
        if ia != ib {
            let s = (ctx.near - a.view[2]) / (b.view[2] - a.view[2]);
            let mut v = a;
            for j in 0..3 {
                v.view[j] = a.view[j] + (b.view[j] - a.view[j]) * s;
            }
            for j in 0..9 {
                v.attr[j] = a.attr[j] + (b.attr[j] - a.attr[j]) * s;
            }
            poly.push(v);
        }
    }
    if poly.len() < 3 {
        return;
    }
    // Front faces are counter-clockwise on screen (glTF); a back face flips its normal.
    let screen: Vec<[f32; 3]> = poly
        .iter()
        .map(|v| {
            let inv = 1.0 / v.view[2];
            [
                (v.view[0] * ctx.fx * inv * 0.5 + 0.5) * target.w as f32,
                (0.5 - v.view[1] * ctx.fy * inv * 0.5) * target.h as f32,
                inv,
            ]
        })
        .collect();
    for k in 1..poly.len() - 1 {
        let tri = [0, k, k + 1];
        fill(
            [screen[tri[0]], screen[tri[1]], screen[tri[2]]],
            [poly[tri[0]].attr, poly[tri[1]].attr, poly[tri[2]].attr],
            model,
            p.material,
            ctx,
            target,
        );
    }
}

fn fill(
    s: [[f32; 3]; 3],
    a: [Attr; 3],
    model: &Model,
    material: usize,
    ctx: &Ctx,
    target: &mut Band,
) {
    let edge = |p: [f32; 3], q: [f32; 3], x: f32, y: f32| {
        (q[0] - p[0]) * (y - p[1]) - (q[1] - p[1]) * (x - p[0])
    };
    let area = edge(s[0], s[1], s[2][0], s[2][1]);
    if area.abs() < 1e-12 || !area.is_finite() {
        return;
    }
    // Screen y points down, so a counter-clockwise (front) face has a negative area here.
    let back_face = area > 0.0;
    let mat = &model.materials[material];
    let tex = mat
        .texture
        .and_then(|i| model.textures.get(i))
        .and_then(Option::as_ref);
    let x0 = s
        .iter()
        .map(|p| p[0])
        .fold(f32::INFINITY, f32::min)
        .floor()
        .max(0.0) as usize;
    let x1 = s
        .iter()
        .map(|p| p[0])
        .fold(f32::NEG_INFINITY, f32::max)
        .ceil()
        .min(target.w as f32) as usize;
    let y0 = (s
        .iter()
        .map(|p| p[1])
        .fold(f32::INFINITY, f32::min)
        .floor()
        .max(0.0) as usize)
        .max(target.y0);
    let y1 = (s
        .iter()
        .map(|p| p[1])
        .fold(f32::NEG_INFINITY, f32::max)
        .ceil()
        .min(target.h as f32) as usize)
        .min(target.y1);
    // Attributes pre-divided by depth, for perspective-correct interpolation.
    let pa: [Attr; 3] = [0, 1, 2].map(|k| a[k].map(|x| x * s[k][2]));
    for y in y0..y1 {
        let py = y as f32 + 0.5;
        for x in x0..x1 {
            let px = x as f32 + 0.5;
            let w0 = edge(s[1], s[2], px, py) / area;
            let w1 = edge(s[2], s[0], px, py) / area;
            let w2 = 1.0 - w0 - w1;
            if w0 < 0.0 || w1 < 0.0 || w2 < 0.0 {
                continue;
            }
            let inv = w0 * s[0][2] + w1 * s[1][2] + w2 * s[2][2];
            let i = (y - target.y0) * target.w + x;
            if inv <= target.depth[i] {
                continue;
            }
            let mut v = [0.0f32; 9];
            for (j, o) in v.iter_mut().enumerate() {
                *o = (w0 * pa[0][j] + w1 * pa[1][j] + w2 * pa[2][j]) / inv;
            }
            let texel = tex.map_or([1.0; 4], |t| sample(t, v[0], v[1]));
            let mut c = [
                mat.color[0] * texel[0] * v[2],
                mat.color[1] * texel[1] * v[3],
                mat.color[2] * texel[2] * v[4],
                mat.color[3] * texel[3] * v[5],
            ];
            match mat.alpha {
                Alpha::Opaque => c[3] = 1.0,
                Alpha::Mask(cut) => {
                    if c[3] < cut {
                        continue;
                    }
                    c[3] = 1.0;
                }
                Alpha::Blend => {}
            }
            if !mat.unlit {
                let mut n = normalize([v[6], v[7], v[8]]);
                if back_face {
                    n = [-n[0], -n[1], -n[2]];
                }
                let diffuse = dot(n, ctx.light).max(0.0);
                let spec = if diffuse > 0.0 {
                    dot(n, ctx.half).max(0.0).powi(SHININESS) * SPECULAR
                } else {
                    0.0
                };
                let k = AMBIENT + DIFFUSE * diffuse;
                for ch in c.iter_mut().take(3) {
                    *ch = *ch * k + spec;
                }
            }
            let dst = &mut target.color[i];
            if mat.alpha == Alpha::Blend {
                for k in 0..3 {
                    dst[k] = c[k] * c[3] + dst[k] * (1.0 - c[3]);
                }
            } else {
                *dst = [c[0], c[1], c[2]];
                target.depth[i] = inv;
            }
        }
    }
}

/// The texel color (0–1 RGBA) at `u`, `v`, with the texture's wrap modes and filter.
pub fn sample(t: &Texture, u: f32, v: f32) -> [f32; 4] {
    let (w, h) = (t.width as i64, t.height as i64);
    let texel = |x: i64, y: i64| {
        let (x, y) = (wrap_index(x, w, t.wrap_s), wrap_index(y, h, t.wrap_t));
        let o = (y * t.width + x) * 4;
        [
            t.rgba[o] as f32 / 255.0,
            t.rgba[o + 1] as f32 / 255.0,
            t.rgba[o + 2] as f32 / 255.0,
            t.rgba[o + 3] as f32 / 255.0,
        ]
    };
    let (fx, fy) = (u * w as f32, v * h as f32);
    if !fx.is_finite() || !fy.is_finite() {
        return texel(0, 0);
    }
    if t.nearest {
        return texel(fx.floor() as i64, fy.floor() as i64);
    }
    let (x, y) = (fx - 0.5, fy - 0.5);
    let (x0, y0) = (x.floor(), y.floor());
    let (tx, ty) = (x - x0, y - y0);
    let (x0, y0) = (x0 as i64, y0 as i64);
    let (a, b, c, d) = (
        texel(x0, y0),
        texel(x0 + 1, y0),
        texel(x0, y0 + 1),
        texel(x0 + 1, y0 + 1),
    );
    let mut out = [0.0; 4];
    for k in 0..4 {
        let top = a[k] + (b[k] - a[k]) * tx;
        let bottom = c[k] + (d[k] - c[k]) * tx;
        out[k] = top + (bottom - top) * ty;
    }
    out
}

/// A texel index wrapped into 0..n by the sampler's mode.
pub fn wrap_index(i: i64, n: i64, mode: Wrap) -> usize {
    let n = n.max(1);
    (match mode {
        Wrap::Repeat => i.rem_euclid(n),
        Wrap::Clamp => i.clamp(0, n - 1),
        Wrap::Mirror => {
            let p = i.rem_euclid(2 * n);
            if p >= n { 2 * n - 1 - p } else { p }
        }
    }) as usize
}

fn sub(a: [f32; 3], b: [f32; 3]) -> [f32; 3] {
    [a[0] - b[0], a[1] - b[1], a[2] - b[2]]
}
fn add(a: [f32; 3], b: [f32; 3]) -> [f32; 3] {
    [a[0] + b[0], a[1] + b[1], a[2] + b[2]]
}
fn dot(a: [f32; 3], b: [f32; 3]) -> f32 {
    a[0] * b[0] + a[1] * b[1] + a[2] * b[2]
}
fn cross(a: [f32; 3], b: [f32; 3]) -> [f32; 3] {
    [
        a[1] * b[2] - a[2] * b[1],
        a[2] * b[0] - a[0] * b[2],
        a[0] * b[1] - a[1] * b[0],
    ]
}
