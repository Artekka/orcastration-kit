//! The 3D model viewer: loading, drawing, the widget and its cards. Every model is a
//! synthetic `.glb` built here (no fixture files, no real values).

use std::io::Cursor;

use egui::{Color32, ColorImage};
use egui_kittest::Harness;
use egui_kittest::kittest::Queryable;
use observatory_app::model3d::load::{self, Problem};
use observatory_app::model3d::raster::{self, BACKGROUND, Camera};
use observatory_app::model3d::view::{DRAWING, HINT, ModelView, RESET_LABEL};
use serde_json::{Value, json};

// ------------------------------------------------------------------ synthetic .glb builder

#[derive(Clone, Default)]
struct Mesh {
    pos: Vec<[f32; 3]>,
    uv: Vec<[f32; 2]>,
    nrm: Vec<[f32; 3]>,
    col: Vec<[f32; 4]>,
    idx: Vec<u32>,
    material: Option<usize>,
}

#[derive(Clone)]
struct Mat {
    color: [f32; 4],
    texture: Option<usize>,
    alpha: &'static str,
    cutoff: Option<f32>,
    unlit: bool,
}

impl Default for Mat {
    fn default() -> Self {
        Mat {
            color: [1.0; 4],
            texture: None,
            alpha: "OPAQUE",
            cutoff: None,
            unlit: false,
        }
    }
}

/// glTF sampler wrap codes.
const REPEAT: u32 = 10497;
const MIRROR: u32 = 33648;
const NEAREST: u32 = 9728;

#[derive(Clone)]
struct Tex {
    png: Vec<u8>,
    wrap_s: u32,
    wrap_t: u32,
    nearest: bool,
}

fn png(w: u32, h: u32, f: impl Fn(u32, u32) -> [u8; 4]) -> Vec<u8> {
    let img = image::RgbaImage::from_fn(w, h, |x, y| image::Rgba(f(x, y)));
    let mut out = Cursor::new(Vec::new());
    img.write_to(&mut out, image::ImageFormat::Png).unwrap();
    out.into_inner()
}

struct Bin {
    data: Vec<u8>,
    views: Vec<Value>,
    accessors: Vec<Value>,
}

impl Bin {
    fn view(&mut self, bytes: &[u8]) -> usize {
        while !self.data.len().is_multiple_of(4) {
            self.data.push(0);
        }
        self.views
            .push(json!({"buffer": 0, "byteOffset": self.data.len(), "byteLength": bytes.len()}));
        self.data.extend_from_slice(bytes);
        self.views.len() - 1
    }
    fn floats<const N: usize>(&mut self, v: &[[f32; N]], ty: &str, minmax: bool) -> usize {
        let bytes: Vec<u8> = v.iter().flatten().flat_map(|x| x.to_le_bytes()).collect();
        let view = self.view(&bytes);
        let mut a =
            json!({"bufferView": view, "componentType": 5126, "count": v.len(), "type": ty});
        if minmax {
            let mn: Vec<f32> = (0..N)
                .map(|k| v.iter().map(|p| p[k]).fold(f32::INFINITY, f32::min))
                .collect();
            let mx: Vec<f32> = (0..N)
                .map(|k| v.iter().map(|p| p[k]).fold(f32::NEG_INFINITY, f32::max))
                .collect();
            a["min"] = json!(mn);
            a["max"] = json!(mx);
        }
        self.accessors.push(a);
        self.accessors.len() - 1
    }
    fn indices(&mut self, v: &[u32]) -> usize {
        let bytes: Vec<u8> = v.iter().flat_map(|x| x.to_le_bytes()).collect();
        let view = self.view(&bytes);
        self.accessors.push(
            json!({"bufferView": view, "componentType": 5125, "count": v.len(), "type": "SCALAR"}),
        );
        self.accessors.len() - 1
    }
}

/// A `.glb` with one node per mesh; `edit` may change the JSON before it is written.
fn glb(meshes: &[Mesh], mats: &[Mat], texs: &[Tex], edit: impl FnOnce(&mut Value)) -> Vec<u8> {
    let mut bin = Bin {
        data: Vec::new(),
        views: Vec::new(),
        accessors: Vec::new(),
    };
    let mut gl_meshes = Vec::new();
    for m in meshes {
        let mut attrs = json!({"POSITION": bin.floats(&m.pos, "VEC3", true)});
        if !m.uv.is_empty() {
            attrs["TEXCOORD_0"] = json!(bin.floats(&m.uv, "VEC2", false));
        }
        if !m.nrm.is_empty() {
            attrs["NORMAL"] = json!(bin.floats(&m.nrm, "VEC3", false));
        }
        if !m.col.is_empty() {
            attrs["COLOR_0"] = json!(bin.floats(&m.col, "VEC4", false));
        }
        let mut prim = json!({"attributes": attrs, "indices": bin.indices(&m.idx)});
        if let Some(mi) = m.material {
            prim["material"] = json!(mi);
        }
        gl_meshes.push(json!({"primitives": [prim]}));
    }
    let images: Vec<Value> = texs
        .iter()
        .map(|t| json!({"bufferView": bin.view(&t.png), "mimeType": "image/png"}))
        .collect();
    let samplers: Vec<Value> = texs
        .iter()
        .map(|t| {
            let mut s = json!({"wrapS": t.wrap_s, "wrapT": t.wrap_t});
            if t.nearest {
                s["magFilter"] = json!(NEAREST);
            }
            s
        })
        .collect();
    let textures: Vec<Value> = (0..texs.len())
        .map(|i| json!({"source": i, "sampler": i}))
        .collect();
    let materials: Vec<Value> = mats
        .iter()
        .map(|m| {
            let mut pbr = json!({"baseColorFactor": m.color});
            if let Some(t) = m.texture {
                pbr["baseColorTexture"] = json!({"index": t});
            }
            let mut v =
                json!({"pbrMetallicRoughness": pbr, "alphaMode": m.alpha, "doubleSided": true});
            if let Some(c) = m.cutoff {
                v["alphaCutoff"] = json!(c);
            }
            if m.unlit {
                v["extensions"] = json!({"KHR_materials_unlit": {}});
            }
            v
        })
        .collect();
    while !bin.data.len().is_multiple_of(4) {
        bin.data.push(0);
    }
    let mut doc = json!({
        "asset": {"version": "2.0", "generator": "observatory tests"},
        "scene": 0,
        "scenes": [{"nodes": (0..meshes.len()).collect::<Vec<_>>()}],
        "nodes": (0..meshes.len()).map(|i| json!({"mesh": i})).collect::<Vec<_>>(),
        "meshes": gl_meshes,
        "accessors": bin.accessors,
        "bufferViews": bin.views,
        "buffers": [{"byteLength": bin.data.len()}],
    });
    if !materials.is_empty() {
        doc["materials"] = json!(materials);
    }
    if !texs.is_empty() {
        doc["textures"] = json!(textures);
        doc["images"] = json!(images);
        doc["samplers"] = json!(samplers);
    }
    if mats.iter().any(|m| m.unlit) {
        doc["extensionsUsed"] = json!(["KHR_materials_unlit"]);
    }
    edit(&mut doc);
    let mut js = serde_json::to_vec(&doc).unwrap();
    while !js.len().is_multiple_of(4) {
        js.push(b' ');
    }
    let total = 12 + 8 + js.len() + 8 + bin.data.len();
    let mut out = Vec::with_capacity(total);
    out.extend_from_slice(b"glTF");
    out.extend_from_slice(&2u32.to_le_bytes());
    out.extend_from_slice(&(total as u32).to_le_bytes());
    out.extend_from_slice(&(js.len() as u32).to_le_bytes());
    out.extend_from_slice(&0x4E4F_534Au32.to_le_bytes());
    out.extend_from_slice(&js);
    out.extend_from_slice(&(bin.data.len() as u32).to_le_bytes());
    out.extend_from_slice(&0x004E_4942u32.to_le_bytes());
    out.extend_from_slice(&bin.data);
    out
}

/// A UV sphere of radius `r`: (lat + 1) × (lon + 1) vertices.
fn sphere(r: f32, lat: u32, lon: u32, material: usize) -> Mesh {
    let mut m = Mesh {
        material: Some(material),
        ..Default::default()
    };
    for i in 0..=lat {
        let th = std::f32::consts::PI * i as f32 / lat as f32;
        for j in 0..=lon {
            let ph = 2.0 * std::f32::consts::PI * j as f32 / lon as f32;
            let n = [th.sin() * ph.cos(), th.cos(), th.sin() * ph.sin()];
            m.pos.push([n[0] * r, n[1] * r, n[2] * r]);
            m.nrm.push(n);
            m.uv.push([j as f32 / lon as f32 * 4.0, i as f32 / lat as f32 * 2.0]);
        }
    }
    for i in 0..lat {
        for j in 0..lon {
            let a = i * (lon + 1) + j;
            let b = a + lon + 1;
            m.idx.extend_from_slice(&[a, b, a + 1, a + 1, b, b + 1]);
        }
    }
    m
}

// ------------------------------------------------------------------ timing

/// One redraw at 800×600 of a textured + blended model of ≥ 40,791 vertices, in a
/// RELEASE build: `cargo test --release -p observatory-app --test model3d -- --ignored --nocapture`.
/// Reports the median of 21 redraws over 7 camera angles and the 1-minute load.
#[test]
#[ignore = "timing: run in release by hand"]
fn timing_redraw_of_the_largest_seen_model() {
    let tex = Tex {
        png: png(256, 256, |x, y| {
            if (x / 32 + y / 32) % 2 == 0 {
                [220, 180, 60, 255]
            } else {
                [40, 90, 160, 255]
            }
        }),
        wrap_s: REPEAT,
        wrap_t: MIRROR,
        nearest: false,
    };
    let mats = [
        Mat {
            texture: Some(0),
            ..Default::default()
        },
        Mat {
            color: [1.0, 1.0, 1.0, 0.5],
            texture: Some(0),
            alpha: "BLEND",
            ..Default::default()
        },
    ];
    let bytes = glb(
        &[sphere(1.0, 143, 143, 0), sphere(1.08, 143, 143, 1)],
        &mats,
        &[tex],
        |_| {},
    );
    let model = load::load_glb(&bytes).unwrap();
    assert!(model.vertices >= 40_791, "{}", model.vertices);
    let mut times = Vec::new();
    for k in 0..21 {
        let cam = Camera {
            yaw: k as f32 * 0.9,
            pitch: (k % 7) as f32 * 0.2 - 0.6,
            zoom: 1.0,
        };
        let t = std::time::Instant::now();
        let img = raster::render(&model, &cam, 800, 600);
        times.push(t.elapsed().as_secs_f64() * 1000.0);
        assert_eq!(img.size, [800, 600]);
    }
    times.sort_by(f64::total_cmp);
    let load = std::fs::read_to_string("/proc/loadavg").unwrap_or_default();
    println!(
        "TIMING vertices {} triangles {} · 800x600 · median {:.2} ms · min {:.2} · max {:.2} · loadavg {}",
        model.vertices,
        model
            .prims
            .iter()
            .map(|p| p.indices.len() / 3)
            .sum::<usize>(),
        times[times.len() / 2],
        times[0],
        times[times.len() - 1],
        load.trim()
    );
}

// ------------------------------------------------------------------ shapes and helpers

/// One face of an axis box: corners n·h ± u·h ± v·h, counter-clockwise seen from outside
/// (u × v = n), uv (0,1) (1,1) (1,0) (0,0) scaled by `uv_scale` across u.
fn face(n: [f32; 3], u: [f32; 3], v: [f32; 3], h: f32, uv_scale: f32, material: usize) -> Mesh {
    let at = |su: f32, sv: f32| [0, 1, 2].map(|k| (n[k] + u[k] * su + v[k] * sv) * h);
    Mesh {
        pos: vec![at(-1.0, -1.0), at(1.0, -1.0), at(1.0, 1.0), at(-1.0, 1.0)],
        nrm: vec![n; 4],
        uv: vec![[0.0, 1.0], [uv_scale, 1.0], [uv_scale, 0.0], [0.0, 0.0]],
        idx: vec![0, 1, 2, 0, 2, 3],
        material: Some(material),
        ..Default::default()
    }
}

const PX: [f32; 3] = [1.0, 0.0, 0.0];
const NX: [f32; 3] = [-1.0, 0.0, 0.0];
const PY: [f32; 3] = [0.0, 1.0, 0.0];
const NY: [f32; 3] = [0.0, -1.0, 0.0];
const PZ: [f32; 3] = [0.0, 0.0, 1.0];
const NZ: [f32; 3] = [0.0, 0.0, -1.0];

/// A cube of half-size `h`; face materials in the order +Z, −Z, +X, −X, +Y, −Y.
fn cube(h: f32) -> Vec<Mesh> {
    vec![
        face(PZ, PX, PY, h, 1.0, 0),
        face(NZ, NX, PY, h, 1.0, 1),
        face(PX, NZ, PY, h, 1.0, 2),
        face(NX, PZ, PY, h, 1.0, 3),
        face(PY, PX, NZ, h, 1.0, 4),
        face(NY, PX, PZ, h, 1.0, 5),
    ]
}

fn unlit(color: [f32; 4]) -> Mat {
    Mat {
        color,
        unlit: true,
        ..Default::default()
    }
}

/// Six unlit faces: +Z red, −Z cyan, +X green, −X magenta, +Y blue, −Y yellow.
fn cube_mats() -> Vec<Mat> {
    [
        [1.0, 0.0, 0.0, 1.0],
        [0.0, 1.0, 1.0, 1.0],
        [0.0, 1.0, 0.0, 1.0],
        [1.0, 0.0, 1.0, 1.0],
        [0.0, 0.0, 1.0, 1.0],
        [1.0, 1.0, 0.0, 1.0],
    ]
    .map(unlit)
    .to_vec()
}

fn cube_glb(h: f32) -> Vec<u8> {
    glb(&cube(h), &cube_mats(), &[], |_| {})
}

fn draw(bytes: &[u8], cam: &Camera) -> ColorImage {
    raster::render(&load::load_glb(bytes).unwrap(), cam, 320, 240)
}

fn px(img: &ColorImage, x: usize, y: usize) -> Color32 {
    img.pixels[y * img.size[0] + x]
}

fn center(img: &ColorImage) -> Color32 {
    px(img, img.size[0] / 2, img.size[1] / 2)
}

fn rgb(r: u8, g: u8, b: u8) -> Color32 {
    Color32::from_rgb(r, g, b)
}

/// x range of the non-background pixels on the middle row.
fn row_extent(img: &ColorImage) -> (usize, usize) {
    let y = img.size[1] / 2;
    let xs: Vec<usize> = (0..img.size[0])
        .filter(|&x| px(img, x, y) != BACKGROUND)
        .collect();
    (*xs.first().expect("something drawn"), *xs.last().unwrap())
}

// ------------------------------------------------------------------ camera

#[test]
fn the_first_view_faces_the_front_and_orbit_turns_to_another_face() {
    let bytes = cube_glb(0.5);
    let front = draw(&bytes, &Camera::default());
    assert_eq!(center(&front), rgb(255, 0, 0), "+Z face, red");
    assert_eq!(px(&front, 0, 0), BACKGROUND, "framed: the corner is sky");
    let mut cam = Camera::default();
    cam.orbit(-std::f32::consts::FRAC_PI_2 / 0.01, 0.0);
    assert_eq!(
        center(&draw(&bytes, &cam)),
        rgb(0, 255, 0),
        "+X face, green"
    );
    let mut cam = Camera::default();
    cam.orbit(0.0, 1.5 / 0.01);
    assert_eq!(
        center(&draw(&bytes, &cam)),
        rgb(0, 0, 255),
        "from above: +Y face, blue"
    );
}

#[test]
fn a_model_in_game_units_is_framed_like_a_small_one() {
    let small = draw(&cube_glb(0.5), &Camera::default());
    let big = draw(&cube_glb(50.0), &Camera::default());
    assert_eq!(row_extent(&small), row_extent(&big));
    let (a, b) = row_extent(&small);
    let w = small.size[0];
    assert!(
        b - a > w / 4 && b - a < w * 3 / 4,
        "fills a good part of the view: {a}..{b} of {w}"
    );
}

#[test]
fn zoom_in_makes_the_model_bigger() {
    let bytes = cube_glb(0.5);
    let mut cam = Camera::default();
    let (a0, b0) = row_extent(&draw(&bytes, &cam));
    cam.zoom_by(200.0);
    assert!(cam.zoom < 1.0);
    let (a1, b1) = row_extent(&draw(&bytes, &cam));
    assert!(b1 - a1 > b0 - a0, "{a1}..{b1} vs {a0}..{b0}");
}

// ------------------------------------------------------------------ look

/// A quad facing the camera with u running 0..2 over a 2×1 nearest texture (left red, right
/// blue): REPEAT reads R B R B, MIRRORED_REPEAT R B B R, CLAMP R B B B.
fn wrap_strip(wrap_s: u32) -> Vec<Color32> {
    let tex = Tex {
        png: png(2, 1, |x, _| {
            if x == 0 {
                [255, 0, 0, 255]
            } else {
                [0, 0, 255, 255]
            }
        }),
        wrap_s,
        wrap_t: REPEAT,
        nearest: true,
    };
    let mats = [Mat {
        texture: Some(0),
        unlit: true,
        ..Default::default()
    }];
    let bytes = glb(&[face(PZ, PX, PY, 0.5, 2.0, 0)], &mats, &[tex], |_| {});
    let img = draw(&bytes, &Camera::default());
    let (a, b) = row_extent(&img);
    let y = img.size[1] / 2;
    [1.0, 3.0, 5.0, 7.0]
        .map(|q| px(&img, a + ((b - a) as f32 * q / 8.0) as usize, y))
        .to_vec()
}

#[test]
fn sampler_wrap_modes_repeat_mirror_and_clamp() {
    const CLAMP: u32 = 33071;
    let (r, b) = (rgb(255, 0, 0), rgb(0, 0, 255));
    assert_eq!(wrap_strip(REPEAT), [r, b, r, b]);
    assert_eq!(wrap_strip(MIRROR), [r, b, b, r]);
    assert_eq!(wrap_strip(CLAMP), [r, b, b, b]);
}

#[test]
fn blend_mixes_over_what_is_behind_whatever_the_file_order() {
    // A half-transparent red quad in front of an opaque green one; the blended one comes FIRST
    // in the file, and is still drawn over the green.
    let mut front = face(PZ, PX, PY, 0.5, 1.0, 0);
    for p in &mut front.pos {
        p[2] = 0.75;
    }
    let mats = [
        Mat {
            alpha: "BLEND",
            ..unlit([1.0, 0.0, 0.0, 0.5])
        },
        unlit([0.0, 1.0, 0.0, 1.0]),
    ];
    let bytes = glb(&[front, face(PZ, PX, PY, 0.5, 1.0, 1)], &mats, &[], |_| {});
    let c = center(&draw(&bytes, &Camera::default()));
    assert_eq!(c, rgb(128, 128, 0), "{c:?}");
}

#[test]
fn mask_drops_pixels_below_the_cutoff() {
    // Left texel opaque, right texel alpha 50/255 (below the 0.5 cutoff).
    let tex = Tex {
        png: png(2, 1, |x, _| {
            if x == 0 {
                [255, 0, 0, 255]
            } else {
                [255, 0, 0, 50]
            }
        }),
        wrap_s: REPEAT,
        wrap_t: REPEAT,
        nearest: true,
    };
    let mats = [Mat {
        texture: Some(0),
        alpha: "MASK",
        cutoff: Some(0.5),
        unlit: true,
        ..Default::default()
    }];
    let img = draw(
        &glb(&[face(PZ, PX, PY, 0.5, 1.0, 0)], &mats, &[tex], |_| {}),
        &Camera::default(),
    );
    let (w, y) = (img.size[0], img.size[1] / 2);
    let drawn: Vec<usize> = (0..w).filter(|&x| px(&img, x, y) != BACKGROUND).collect();
    assert!(!drawn.is_empty());
    assert!(
        drawn.iter().all(|&x| x < w / 2),
        "only the left half is drawn"
    );
    assert_eq!(px(&img, drawn[0] + 2, y), rgb(255, 0, 0));
}

#[test]
fn a_face_seen_from_behind_is_drawn() {
    let bytes = glb(
        &[face(PZ, PX, PY, 0.5, 1.0, 0)],
        &[unlit([1.0, 0.0, 0.0, 1.0])],
        &[],
        |_| {},
    );
    let mut cam = Camera::default();
    cam.orbit(-std::f32::consts::PI / 0.01, 0.0);
    assert_eq!(center(&draw(&bytes, &cam)), rgb(255, 0, 0));
}

// ------------------------------------------------------------------ light

#[test]
fn unlit_is_texture_times_color_exactly_and_lit_is_not() {
    let tex = || Tex {
        png: png(4, 4, |_, _| [200, 100, 50, 255]),
        wrap_s: REPEAT,
        wrap_t: REPEAT,
        nearest: false,
    };
    let quad = |colors: bool| {
        let mut q = face(PZ, PX, PY, 0.5, 1.0, 0);
        if colors {
            q.col = vec![[1.0, 0.5, 1.0, 1.0]; 4];
        }
        q
    };
    let with = |unlit: bool, colors: bool| {
        let mats = [Mat {
            color: [0.5, 1.0, 1.0, 1.0],
            texture: Some(0),
            unlit,
            ..Default::default()
        }];
        center(&draw(
            &glb(&[quad(colors)], &mats, &[tex()], |_| {}),
            &Camera::default(),
        ))
    };
    // 200·0.5 = 100, 100·1 = 100, 50·1 = 50.
    assert_eq!(with(true, false), rgb(100, 100, 50));
    // COLOR_0 multiplies in: green × 0.5.
    assert_eq!(with(true, true), rgb(100, 50, 50));
    let lit = with(false, false);
    assert_ne!(lit, rgb(100, 100, 50), "a lit face is shaded");
}

#[test]
fn lit_faces_facing_the_light_are_brighter() {
    // A white lit cube seen from above the front: the top (+Y, more toward the light) is brighter
    // than the front (+Z), and the ambient term keeps the front well above black.
    let mats = vec![Mat::default(); 6];
    let bytes = glb(&cube(0.5), &mats, &[], |_| {});
    let model = load::load_glb(&bytes).unwrap();
    let mut cam = Camera::default();
    cam.orbit(0.0, 0.9 / 0.01);
    let img = raster::render(&model, &cam, 320, 240);
    let (w, h) = (img.size[0], img.size[1]);
    let top = px(&img, w / 2, h / 2 - h / 8);
    let front = px(&img, w / 2, h / 2 + h / 6);
    assert!(top.r() > front.r(), "top {top:?} front {front:?}");
    assert!(front.r() > 60, "ambient keeps it visible: {front:?}");
}

// ------------------------------------------------------------------ rest pose

#[test]
fn a_skinned_mesh_is_drawn_in_its_rest_pose() {
    // The skinned node is moved 100 units; glTF ignores a skinned node's transform, and the viewer
    // draws the vertices where they are (rest pose).
    let bytes = glb(
        &[face(PZ, PX, PY, 0.5, 1.0, 0)],
        &[unlit([1.0, 0.0, 0.0, 1.0])],
        &[],
        |d| {
            d["nodes"] = json!([{"mesh": 0, "skin": 0, "translation": [100.0, 0.0, 0.0]}, {}]);
            d["scenes"] = json!([{"nodes": [0, 1]}]);
            d["skins"] = json!([{"joints": [1]}]);
        },
    );
    let m = load::load_glb(&bytes).unwrap();
    assert_eq!((m.min, m.max), ([-0.5, -0.5, 0.5], [0.5, 0.5, 0.5]));
    // A plain (unskinned) node's transform is applied.
    let moved = glb(
        &[face(PZ, PX, PY, 0.5, 1.0, 0)],
        &[unlit([1.0, 0.0, 0.0, 1.0])],
        &[],
        |d| {
            d["nodes"] = json!([{"mesh": 0, "translation": [100.0, 0.0, 0.0]}]);
        },
    );
    assert_eq!(load::load_glb(&moved).unwrap().min[0], 99.5);
}

// ------------------------------------------------------------------ cards

fn tmp(name: &str) -> std::path::PathBuf {
    let dir = std::path::Path::new(env!("CARGO_TARGET_TMPDIR")).join("model3d");
    std::fs::create_dir_all(&dir).unwrap();
    dir.join(name)
}

/// Open `path` in the widget, wait for the loader, and return the harness.
fn opened(path: &std::path::Path) -> Harness<'static, ModelView> {
    let mut h = Harness::builder()
        .with_size(egui::vec2(480.0, 480.0))
        .with_context_setup(observatory_app::ObservatoryApp::install)
        .build_ui_state(|ui, v: &mut ModelView| v.ui(ui), ModelView::open(path));
    for _ in 0..200 {
        h.run_steps(1);
        if !h.state().is_loading() {
            break;
        }
        std::thread::sleep(std::time::Duration::from_millis(10));
    }
    settle(&mut h);
    assert!(!h.state().is_loading());
    h
}

/// Run frames until the render worker has answered the last request (it draws off the UI thread).
fn settle(h: &mut Harness<'static, ModelView>) {
    for _ in 0..2000 {
        h.run();
        if !h.state().is_drawing() {
            return;
        }
        std::thread::sleep(std::time::Duration::from_millis(2));
    }
    panic!("the render worker did not answer");
}

#[test]
fn card_missing_file() {
    let p = tmp("gone.glb");
    let _ = std::fs::remove_file(&p);
    let h = opened(&p);
    assert_eq!(h.state().problem(), Some(&Problem::Missing));
    h.get_by_label("gone.glb");
    h.get_by_label("File not found.");
}

#[test]
fn card_other_formats() {
    let p = tmp("scene.blend");
    std::fs::write(&p, b"BLENDER").unwrap();
    let h = opened(&p);
    h.get_by_label("Only .glb models can be previewed, not .blend.");
    h.get_by_label("7 B");
}

#[test]
fn card_too_big_file() {
    let p = tmp("huge.glb");
    let f = std::fs::File::create(&p).unwrap();
    f.set_len(load::MAX_FILE_BYTES + 10_000_000).unwrap();
    drop(f);
    let h = opened(&p);
    h.get_by_label("Too big to preview: 77.1 MB (the limit is 67.1 MB).");
    std::fs::remove_file(&p).unwrap();
}

#[test]
fn card_too_many_vertices() {
    let n = load::MAX_VERTICES + 1;
    let m = Mesh {
        pos: (0..n).map(|i| [i as f32, 0.0, 0.0]).collect(),
        idx: vec![0, 1, 2],
        ..Default::default()
    };
    let r = load::load_glb(&glb(&[m], &[], &[], |_| {}));
    assert_eq!(r.unwrap_err(), Problem::TooManyVertices(n));
}

#[test]
fn card_animation_only() {
    let p = tmp("walk.glb");
    std::fs::write(
        &p,
        glb(&[], &[], &[], |d| {
            d["nodes"] = json!([{"name": "joint"}]);
            d["scenes"] = json!([{"nodes": [0]}]);
            d.as_object_mut().unwrap().remove("meshes");
            d.as_object_mut().unwrap().remove("accessors");
            d.as_object_mut().unwrap().remove("bufferViews");
            d.as_object_mut().unwrap().remove("buffers");
        }),
    )
    .unwrap();
    let h = opened(&p);
    assert_eq!(h.state().problem(), Some(&Problem::NoMesh));
    h.get_by_label("Animation only: nothing to draw.");
}

#[test]
fn card_unsupported_required_extension() {
    let p = tmp("squashed.glb");
    std::fs::write(
        &p,
        glb(&cube(0.5), &cube_mats(), &[], |d| {
            d["extensionsUsed"] = json!(["KHR_draco_mesh_compression"]);
            d["extensionsRequired"] = json!(["KHR_draco_mesh_compression"]);
        }),
    )
    .unwrap();
    let h = opened(&p);
    h.get_by_label("Uses KHR_draco_mesh_compression, which the viewer can't draw.");
    // The unlit extension, required, is drawn.
    let ok = load::load_glb(&glb(&cube(0.5), &cube_mats(), &[], |d| {
        d["extensionsRequired"] = json!(["KHR_materials_unlit"]);
    }));
    assert!(ok.is_ok());
}

#[test]
fn card_not_a_gltf_file() {
    let p = tmp("junk.glb");
    std::fs::write(&p, b"this is not a model").unwrap();
    let h = opened(&p);
    assert!(matches!(h.state().problem(), Some(Problem::Invalid(_))));
    h.get_by_label_contains("Not a valid glTF model");
}

// ------------------------------------------------------------------ the widget (2, 6, 8)

fn viewer() -> Harness<'static, ModelView> {
    let bytes = cube_glb(0.5);
    let view = ModelView::with("cube.glb", Some(bytes.len() as u64), load::load_glb(&bytes));
    let mut h = Harness::builder()
        .with_size(egui::vec2(480.0, 480.0))
        .with_context_setup(observatory_app::ObservatoryApp::install)
        .build_ui_state(|ui, v: &mut ModelView| v.ui(ui), view);
    settle(&mut h);
    h
}

fn drag_view(h: &mut Harness<'static, ModelView>, dx: f32) {
    let r = h.get_by_label("3D view of cube.glb").rect();
    let from = r.center();
    h.hover_at(from);
    h.run();
    h.drag_at(from);
    h.run();
    for k in 1..=4 {
        h.hover_at(from + egui::vec2(dx * k as f32 / 4.0, 0.0));
        h.run();
    }
    h.drop_at(from + egui::vec2(dx, 0.0));
    settle(h);
}

#[test]
fn drag_turns_the_wheel_zooms_and_reset_restores_the_first_view() {
    let mut h = viewer();
    h.get_by_label(HINT);
    let first = h.state().image().cloned().expect("drawn");
    assert_eq!(center(&first), rgb(255, 0, 0));
    drag_view(&mut h, -160.0);
    assert!(h.state().camera().yaw > 1.0, "{:?}", h.state().camera());
    assert_ne!(h.state().image(), Some(&first));
    let r = h.get_by_label("3D view of cube.glb").rect();
    h.hover_at(r.center());
    h.event(egui::Event::MouseWheel {
        unit: egui::MouseWheelUnit::Point,
        delta: egui::vec2(0.0, 120.0),
        phase: egui::TouchPhase::Move,
        source: egui::MouseWheelSource::Unknown,
        modifiers: egui::Modifiers::NONE,
    });
    h.run();
    assert!(h.state().camera().zoom < 1.0, "{:?}", h.state().camera());
    h.get_by_label(RESET_LABEL).click();
    settle(&mut h);
    assert_eq!(h.state().camera(), Camera::default());
    assert_eq!(
        h.state().image(),
        Some(&first),
        "the same pixels as the first view"
    );
}

#[test]
fn it_redraws_only_when_the_view_changes() {
    let mut h = viewer();
    let n = h.state().renders();
    assert_eq!(n, 1, "drawn once");
    for _ in 0..10 {
        h.step();
    }
    assert_eq!(h.state().renders(), n, "settled frames draw nothing");
    assert!(!h.state().is_drawing(), "and ask for nothing");
    drag_view(&mut h, 40.0);
    let after = h.state().renders();
    assert!(after > n, "a drag redraws");
    for _ in 0..10 {
        h.step();
    }
    assert_eq!(h.state().renders(), after);
}

#[test]
fn a_file_loads_on_a_background_thread_and_is_drawn() {
    let p = tmp("box.glb");
    std::fs::write(&p, cube_glb(0.5)).unwrap();
    let h = opened(&p);
    assert!(h.state().problem().is_none());
    assert_eq!(h.state().renders(), 1);
    assert_eq!(center(h.state().image().unwrap()), rgb(255, 0, 0));
    h.get_by_label("box.glb");
}

// ------------------------------------------------------------------ the render worker

/// A cube viewer whose render worker is held: it starts no frame until `hold_renders(false)`.
fn held_viewer() -> Harness<'static, ModelView> {
    let view = ModelView::with("cube.glb", None, load::load_glb(&cube_glb(0.5)));
    view.hold_renders(true);
    Harness::builder()
        .with_size(egui::vec2(480.0, 480.0))
        .with_context_setup(observatory_app::ObservatoryApp::install)
        .build_ui_state(|ui, v: &mut ModelView| v.ui(ui), view)
}

fn wheel(h: &mut Harness<'static, ModelView>) {
    let r = h.get_by_label("3D view of cube.glb").rect();
    h.hover_at(r.center());
    h.event(egui::Event::MouseWheel {
        unit: egui::MouseWheelUnit::Point,
        delta: egui::vec2(0.0, 120.0),
        phase: egui::TouchPhase::Move,
        source: egui::MouseWheelSource::Unknown,
        modifiers: egui::Modifiers::NONE,
    });
    h.run();
}

/// (a) The UI frame returns while a render is in flight: the view says "Drawing…" and nothing is
/// drawn on the UI thread; the picture comes once the worker draws it.
#[test]
fn the_ui_never_waits_for_a_render() {
    let mut h = held_viewer();
    h.run();
    assert!(h.state().is_drawing(), "a frame was asked for");
    assert_eq!(h.state().image(), None, "the UI thread drew nothing");
    assert_eq!(h.state().renders(), 0);
    h.get_by_label(DRAWING);
    h.state().hold_renders(false);
    settle(&mut h);
    assert_eq!(h.state().renders(), 1);
    assert!(
        h.query_by_label(DRAWING).is_none(),
        "the picture replaced it"
    );
    assert_eq!(center(h.state().image().unwrap()), rgb(255, 0, 0));
}

/// (b) Three requests made while the worker is busy: only the newest is drawn and shown.
#[test]
fn only_the_newest_request_is_drawn() {
    let mut h = held_viewer();
    h.run(); // request 1: the first view
    wheel(&mut h); // request 2
    wheel(&mut h); // request 3
    let cam = h.state().camera();
    assert!(cam.zoom < 1.0, "{cam:?}");
    assert_eq!(h.state().image(), None);
    h.state().hold_renders(false);
    settle(&mut h);
    assert_eq!(
        h.state().renders(),
        1,
        "the two older requests were never drawn"
    );
    let img = h.state().image().expect("drawn");
    let model = load::load_glb(&cube_glb(0.5)).unwrap();
    assert!(
        img == &raster::render(&model, &cam, img.size[0], img.size[1]),
        "the picture is the newest view"
    );
}

/// (c) Dropping the viewer ends its render worker.
#[test]
fn dropping_the_viewer_ends_its_render_worker() {
    let h = viewer();
    assert_eq!(h.state().renders(), 1, "the worker ran");
    let ended = h.state().worker_ended();
    assert!(
        !ended.load(std::sync::atomic::Ordering::SeqCst),
        "alive with its viewer"
    );
    drop(h);
    for _ in 0..2500 {
        if ended.load(std::sync::atomic::Ordering::SeqCst) {
            return;
        }
        std::thread::sleep(std::time::Duration::from_millis(2));
    }
    panic!("the render worker outlived its viewer");
}

/// The viewer reads the path; nothing in the view model carries model bytes.
#[test]
fn model_bytes_are_not_in_the_view_model() {
    let model_rs =
        std::fs::read_to_string(concat!(env!("CARGO_MANIFEST_DIR"), "/src/model.rs")).unwrap();
    assert!(
        !model_rs.contains("model3d"),
        "the view model does not hold models"
    );
    let wire = std::fs::read_to_string(concat!(env!("CARGO_MANIFEST_DIR"), "/../core/src/wire.rs"))
        .unwrap();
    // Code lines only: the protocol notes may name the format; no frame field may carry one.
    let code: String = wire
        .lines()
        .filter(|l| !l.trim_start().starts_with("//"))
        .collect::<Vec<_>>()
        .join("\n");
    assert!(
        code.contains("pub enum Frame"),
        "non-vacuity: the frames are read"
    );
    assert!(
        !code.to_lowercase().contains("glb"),
        "the wire carries no models"
    );
}

// ------------------------------------------------------------------ edge cases

/// Two half-transparent layers over the sky, blended back to front in either file order:
/// front blue over (back red over sky).
#[test]
fn two_blend_layers_mix_back_to_front_in_either_file_order() {
    let layer = |z: f32, m: usize| {
        let mut q = face(PZ, PX, PY, 0.5, 1.0, m);
        for p in &mut q.pos {
            p[2] = z;
        }
        q
    };
    let mats = [
        Mat {
            alpha: "BLEND",
            ..unlit([1.0, 0.0, 0.0, 0.5])
        },
        Mat {
            alpha: "BLEND",
            ..unlit([0.0, 0.0, 1.0, 0.5])
        },
    ];
    let bg = [BACKGROUND.r(), BACKGROUND.g(), BACKGROUND.b()].map(|c| c as f32);
    let want = [0.0f32, 0.0, 255.0]
        .iter()
        .zip([255.0f32, 0.0, 0.0])
        .zip(bg)
        .map(|((blue, red), sky)| blue * 0.5 + (red * 0.5 + sky * 0.5) * 0.5)
        .collect::<Vec<_>>();
    for order in [
        [layer(0.0, 0), layer(0.5, 1)],
        [layer(0.5, 1), layer(0.0, 0)],
    ] {
        let c = center(&draw(&glb(&order, &mats, &[], |_| {}), &Camera::default()));
        let got = [c.r(), c.g(), c.b()].map(|x| x as f32);
        for k in 0..3 {
            assert!((got[k] - want[k]).abs() <= 1.0, "{got:?} vs {want:?}");
        }
    }
}

/// The file's alphaCutoff is used, and a file without one uses 0.5.
#[test]
fn mask_uses_the_files_cutoff_and_defaults_to_one_half() {
    // Left texel alpha 0.6, right 0.3.
    let tex = || Tex {
        png: png(2, 1, |x, _| {
            if x == 0 {
                [255, 0, 0, 153]
            } else {
                [255, 0, 0, 77]
            }
        }),
        wrap_s: REPEAT,
        wrap_t: REPEAT,
        nearest: true,
    };
    let drawn = |cutoff: Option<f32>| {
        let mats = [Mat {
            texture: Some(0),
            alpha: "MASK",
            cutoff,
            unlit: true,
            ..Default::default()
        }];
        let img = draw(
            &glb(&[face(PZ, PX, PY, 0.5, 1.0, 0)], &mats, &[tex()], |_| {}),
            &Camera::default(),
        );
        let (w, y) = (img.size[0], img.size[1] / 2);
        let left = (0..w / 2).filter(|&x| px(&img, x, y) != BACKGROUND).count();
        let right = (w / 2..w).filter(|&x| px(&img, x, y) != BACKGROUND).count();
        (left > 0, right > 0)
    };
    assert_eq!(
        drawn(None),
        (true, false),
        "default 0.5: 0.6 drawn, 0.3 dropped"
    );
    assert_eq!(drawn(Some(0.7)), (false, false), "0.7: both dropped");
    assert_eq!(drawn(Some(0.2)), (true, true), "0.2: both drawn");
}

/// A file of `n` triangles (3 vertices, many indices).
fn triangles_glb(n: usize) -> Vec<u8> {
    let m = Mesh {
        pos: vec![[0.0, 0.0, 0.0], [1.0, 0.0, 0.0], [0.0, 1.0, 0.0]],
        idx: (0..n * 3).map(|i| (i % 3) as u32).collect(),
        ..Default::default()
    };
    glb(&[m], &[], &[], |_| {})
}

/// A file with more than MAX_TRIANGLES triangles is a card, never a redraw that freezes the
/// window.
#[test]
fn card_too_many_triangles() {
    let n = load::MAX_TRIANGLES + 1;
    let r = load::load_glb(&triangles_glb(n));
    assert_eq!(r.unwrap_err(), Problem::TooManyTriangles(n));
}

/// The cap is 300,000 triangles (a redraw costs up to ~18 µs per triangle). Literal counts, not
/// MAX_TRIANGLES: a cap moved either way turns this red.
#[test]
fn triangle_cap_is_300k() {
    assert!(
        load::load_glb(&triangles_glb(300_000)).is_ok(),
        "300,000 triangles load"
    );
    assert_eq!(
        load::load_glb(&triangles_glb(300_001)).unwrap_err(),
        Problem::TooManyTriangles(300_001),
        "300,001 is a card"
    );
}

/// Nodes that form a cycle are a card (the loader must not loop).
#[test]
fn card_node_cycle() {
    let bytes = glb(&cube(0.5), &cube_mats(), &[], |d| {
        d["nodes"] = json!([{"mesh": 0, "children": [1]}, {"children": [0]}]);
        d["scenes"] = json!([{"nodes": [0]}]);
    });
    let (tx, rx) = std::sync::mpsc::channel();
    std::thread::spawn(move || {
        let _ = tx.send(load::load_glb(&bytes).map(|_| ()));
    });
    let r = rx
        .recv_timeout(std::time::Duration::from_secs(10))
        .expect("the loader returns (no endless loop)");
    assert!(
        matches!(r, Err(Problem::Invalid(ref why)) if why.contains("cycle")),
        "{r:?}"
    );
}
