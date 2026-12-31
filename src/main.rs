// No unsafe code in this crate: keep it that way.
// (`define_windows_service!` expands unsafe code from the windows-service
// crate's own macro, which the lint does not count against this crate.)
#![forbid(unsafe_code)]

mod quarantine_release;
mod server;
#[cfg(target_os = "windows")]
mod windows;
#[cfg(not(target_os = "windows"))]
use crate::server::start_server;
#[cfg(all(target_os = "windows", debug_assertions))]
use crate::server::start_server;
use edamame_foundation::version::FOUNDATION_VERSION;
use envcrypt::envc;

#[cfg(all(target_os = "windows", not(debug_assertions)))]
fn main() -> windows_service::Result<()> {
    quarantine_release::run_if_asked();
    let url = envc!("EDAMAME_HELPER_SENTRY");
    // Needs to be gathered within the target executable's crate
    let release = env!("CARGO_PKG_VERSION");
    let branch = envc!("VERGEN_GIT_BRANCH");
    let info_string = format!(
        "Helper has version {}, is using Foundation version {} and has been built on {} with branch {} and signature {} on {} by {}",
        env!("CARGO_PKG_VERSION"),
        FOUNDATION_VERSION,
        envc!("VERGEN_BUILD_TIMESTAMP"),
        branch,
        envc!("VERGEN_GIT_SHA"),
        envc!("VERGEN_RUSTC_HOST_TRIPLE"),
        envc!("EDAMAME_BUILD_USER")
    );
    windows::run(branch, url, release, &info_string)
}

#[cfg(all(target_os = "windows", debug_assertions))]
fn main() {
    quarantine_release::run_if_asked();
    let url = envc!("EDAMAME_HELPER_SENTRY");
    // Needs to be gathered within the target executable's crate
    let release = env!("CARGO_PKG_VERSION");
    let branch = envc!("VERGEN_GIT_BRANCH");
    let info_string = format!(
        "Helper has version {}, is using Foundation version {} and has been built on {} with branch {} and signature {} on {} by {}",
        env!("CARGO_PKG_VERSION"),
        FOUNDATION_VERSION,
        envc!("VERGEN_BUILD_TIMESTAMP"),
        envc!("VERGEN_GIT_BRANCH"),
        envc!("VERGEN_GIT_SHA"),
        envc!("VERGEN_RUSTC_HOST_TRIPLE"),
        envc!("EDAMAME_BUILD_USER")
    );
    start_server(branch, url, release, &info_string);
}

#[cfg(not(target_os = "windows"))]
fn main() {
    quarantine_release::run_if_asked();
    let url = envc!("EDAMAME_HELPER_SENTRY");
    // Needs to be gathered within the target executable's crate
    let release = env!("CARGO_PKG_VERSION");
    let branch = envc!("VERGEN_GIT_BRANCH");
    let info_string = format!(
        "Helper has version {}, is using Foundation version {} and has been built on {} with branch {} and signature {} on {} by {}",
        env!("CARGO_PKG_VERSION"),
        FOUNDATION_VERSION,
        envc!("VERGEN_BUILD_TIMESTAMP"),
        envc!("VERGEN_GIT_BRANCH"),
        envc!("VERGEN_GIT_SHA"),
        envc!("VERGEN_RUSTC_HOST_TRIPLE"),
        envc!("EDAMAME_BUILD_USER")
    );
    start_server(branch, url, release, &info_string);
}
