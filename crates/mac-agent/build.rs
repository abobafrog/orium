fn main() {
    println!("cargo:rerun-if-changed=assets/ORIUM.ico");
    if std::env::var("CARGO_CFG_TARGET_OS").as_deref() != Ok("windows") {
        return;
    }
    let out = std::path::PathBuf::from(std::env::var_os("OUT_DIR").expect("OUT_DIR"));
    let icon = std::path::PathBuf::from(std::env::var_os("CARGO_MANIFEST_DIR").expect("manifest"))
        .join("assets/ORIUM.ico");
    let rc = out.join("orium.rc");
    std::fs::write(
        &rc,
        format!(
            "1 ICON \"{}\"\n",
            icon.display().to_string().replace('\\', "/")
        ),
    )
    .expect("write icon resource");
    let gnu = std::env::var("CARGO_CFG_TARGET_ENV").as_deref() == Ok("gnu");
    let object = out.join(if gnu {
        "orium-icon.o"
    } else {
        "orium-icon.res"
    });
    let status = if gnu {
        std::process::Command::new("x86_64-w64-mingw32-windres")
            .arg("-i")
            .arg(&rc)
            .arg("-o")
            .arg(&object)
            .arg("-O")
            .arg("coff")
            .status()
    } else {
        std::process::Command::new("rc.exe")
            .arg("/nologo")
            .arg(format!("/fo{}", object.display()))
            .arg(&rc)
            .status()
    }
    .expect("Windows SDK resource compiler required");
    assert!(status.success(), "ORIUM icon resource compilation failed");
    println!("cargo:rustc-link-arg-bins={}", object.display());
}
