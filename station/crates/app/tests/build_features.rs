//! Build features the app relies on, read from cargo's resolved graph (not from Cargo.toml text).

use std::process::Command;

/// The features cargo resolved for package `name` (any version) in this workspace.
fn resolved_features(name: &str) -> Vec<String> {
    let manifest = concat!(env!("CARGO_MANIFEST_DIR"), "/../../Cargo.toml");
    let out = Command::new(env!("CARGO"))
        .args([
            "metadata",
            "--format-version",
            "1",
            "--offline",
            "--manifest-path",
        ])
        .arg(manifest)
        .output()
        .expect("cargo metadata runs");
    assert!(
        out.status.success(),
        "cargo metadata failed: {}",
        String::from_utf8_lossy(&out.stderr)
    );
    let v: serde_json::Value = serde_json::from_slice(&out.stdout).unwrap();
    let pkg_ids: Vec<&str> = v["packages"]
        .as_array()
        .unwrap()
        .iter()
        .filter(|p| p["name"] == name)
        .map(|p| p["id"].as_str().unwrap())
        .collect();
    assert!(!pkg_ids.is_empty(), "non-vacuity: {name} is in the graph");
    v["resolve"]["nodes"]
        .as_array()
        .unwrap()
        .iter()
        .filter(|n| pkg_ids.contains(&n["id"].as_str().unwrap()))
        .flat_map(|n| n["features"].as_array().unwrap().iter())
        .map(|f| f.as_str().unwrap().to_owned())
        .collect()
}

/// Without eframe's `clipboard`, egui falls back to an in-app clipboard: Ctrl+V of Windows text
/// or of a screenshot never reaches the message box.
#[test]
fn eframe_is_built_with_the_system_clipboard() {
    let f = resolved_features("eframe");
    assert!(f.iter().any(|x| x == "clipboard"), "eframe features: {f:?}");
    let w = resolved_features("egui-winit");
    assert!(
        w.iter().any(|x| x == "arboard"),
        "egui-winit features: {w:?}"
    );
}
