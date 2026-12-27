use std::path::Path;
use std::{env, fs, process};

#[path = "build/config.rs"]
mod config;

const CONFIG: &str = "config.yaml";

fn main() {
    println!("cargo::rerun-if-changed={CONFIG}");
    println!("cargo::rerun-if-changed=build");
    println!("cargo::rustc-link-arg-bins=-Wl,-fixup_chains");
    let source = fs::read_to_string(CONFIG)
        .map_err(|error| error.to_string())
        .and_then(|text| config::to_rust(&text))
        .unwrap_or_else(|error| {
            println!("cargo::error={CONFIG}: {error}");
            process::exit(1)
        });
    let out_dir = env::var_os("OUT_DIR").expect("cargo sets OUT_DIR");
    fs::write(Path::new(&out_dir).join("config.rs"), source).expect("OUT_DIR is writable");
}
