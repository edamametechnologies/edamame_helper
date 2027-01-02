use edamame_foundation::helper_rx::*;
use edamame_foundation::helper_rx_utility::*;
use edamame_foundation::logger::*;
use envcrypt::envc;
use flodbadd::mdns::*;
use lazy_static::lazy_static;
use tracing::{error, info};

// This server runs threat-model scripts as root / SYSTEM from the helper's
// own copy of the model: it must load only models an Ed25519-signed manifest
// covers. The app reads a helper at or above
// FIRST_VERIFYING_HELPER_VERSION as a verifying one and warns about an older
// helper; a build without the feature would break that silently.
const _: () = assert!(
    edamame_foundation::model_authenticity::ENFORCED,
    "edamame_helper must be built with edamame_foundation's model-signatures feature (Cargo.toml)"
);

// This server checks which process calls it (helper_peer_rule). A build
// without the lookup cannot measure any caller, so the rule would have
// nothing to check.
const _: () = assert!(
    edamame_foundation::helper_peer_rule::CALLER_LOOKUP,
    "edamame_helper must be built with edamame_foundation's caller-lookup feature (Cargo.toml)"
);

lazy_static! {
    // No lock around it: `start_server` borrows it for as long as the server
    // runs, and the Windows Stop control must reach `stop_server` meanwhile.
    // Behind a mutex the serving call held the guard, the stop waited for it,
    // and a stop through the SCM never completed.
    static ref SERVER_CONTROL: ServerControl = ServerControl::new();
}

lazy_static! {
    pub static ref EDAMAME_HELPER_SENTRY: String = envc!("EDAMAME_HELPER_SENTRY").to_string();
    pub static ref EDAMAME_SERVER: String = envc!("EDAMAME_SERVER").trim_matches('"').to_string();
    pub static ref EDAMAME_SERVER_PEM: String =
        envc!("EDAMAME_SERVER_PEM").trim_matches('"').to_string();
    pub static ref EDAMAME_SERVER_KEY: String =
        envc!("EDAMAME_SERVER_KEY").trim_matches('"').to_string();
    pub static ref EDAMAME_CLIENT_CA_PEM: String =
        envc!("EDAMAME_CLIENT_CA_PEM").trim_matches('"').to_string();
}

/// The stack the server starts and serves on, on Windows: what the main
/// thread has on macOS and Linux. Windows gives the main thread, and the one
/// the service manager starts us on, 1 MB. Reading the published lists takes
/// half of that in a debug build, and it grows with them: a helper that
/// overflows ends without a word, and the app is left without one.
#[cfg(any(target_os = "windows", test))]
const SERVER_STACK_BYTES: usize = 8 * 1024 * 1024;

/// Run `server` to its end on a thread with [`SERVER_STACK_BYTES`]. Its panic
/// goes on in the caller, as if it had run there.
#[cfg(any(target_os = "windows", test))]
fn on_server_stack(server: impl FnOnce() + Send) {
    std::thread::scope(|scope| {
        let served = std::thread::Builder::new()
            .name("helper-server".to_string())
            .stack_size(SERVER_STACK_BYTES)
            .spawn_scoped(scope, server)
            .expect("the server's thread starts");
        if let Err(panic) = served.join() {
            std::panic::resume_unwind(panic);
        }
    });
}

/// Start the server and serve until it is stopped.
pub fn start_server(branch: &str, url: &str, release: &str, info_string: &str) {
    #[cfg(target_os = "windows")]
    on_server_stack(|| serve(branch, url, release, info_string));
    #[cfg(not(target_os = "windows"))]
    serve(branch, url, release, info_string);
}

fn serve(branch: &str, url: &str, release: &str, info_string: &str) {
    // The helper runs as root / SYSTEM and cannot read the user's settings:
    // it sends nothing to Sentry until the app's core tells it the user's
    // crash-report setting (`set_error_reporting` utility order, 2.0.3).
    init_logger("helper", url, release, "", &[]);
    info!("{}", info_string);

    // A crash of this run in native code is reported by the next start, once
    // the app's core allows reports there.
    #[cfg(target_os = "windows")]
    edamame_foundation::native_crash::follow_this_run("helper", release);

    // launchd starts the helper with 256 open files, too few at a wake or a
    // network change (EMFILE): raise the soft limit before mDNS,
    // capture and the gRPC server open anything. Logged once; no-op on
    // Windows.
    edamame_foundation::open_files_limit::raise_open_files_limit();

    // Must be after sentry
    edamame_foundation::runtime::init();

    // mDNS discovery
    edamame_foundation::runtime::block_on(async { mdns_start().await });

    // Interface monitor
    start_interface_monitor();

    let branch = branch.to_string();
    edamame_foundation::runtime::block_on(async move {
        // RPC server
        serve_logged(SERVER_CONTROL.start_server(
            &EDAMAME_SERVER_PEM,
            &EDAMAME_SERVER_KEY,
            &EDAMAME_CLIENT_CA_PEM,
            &EDAMAME_SERVER,
            &branch,
        ))
        .await
    });
}

/// Run the RPC server to its end, logging its start before it serves and its
/// stop, or its failure, once it returns: `start_server` returns only when
/// the server stops (the "Server started" logged on its return used to
/// appear at shutdown).
async fn serve_logged<F, E>(server: F)
where
    F: std::future::Future<Output = Result<(), E>>,
    E: std::fmt::Display,
{
    info!("Server starting");
    match server.await {
        Ok(()) => info!("Server stopped"),
        Err(e) => error!("Server error: {}", e),
    }
}

#[cfg(target_os = "windows")]
pub fn stop_server() {
    mdns_stop();

    // Bounded by a wall-clock budget, not a tokio timer: a service stop that
    // waited on a wedged runtime would hold the Windows service in
    // STOP_PENDING indefinitely (same class as the 2026-09-28 posture hang).
    edamame_foundation::runtime::block_on(async {
        let stop = async {
            match SERVER_CONTROL.stop_server().await {
                Ok(_) => info!("Server stopped"),
                Err(e) => error!("Server stop error: {}", e),
            }
        };
        if edamame_foundation::runtime::wall_clock_timeout(std::time::Duration::from_secs(15), stop)
            .await
            .is_err()
        {
            error!("Server stop did not complete within 15s; continuing the service stop");
        }
    });
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::sync::mpsc::{channel, Receiver, Sender};

    /// Records the message of every event logged on its thread.
    struct Recorder(Sender<String>);

    impl tracing::Subscriber for Recorder {
        fn enabled(&self, _: &tracing::Metadata<'_>) -> bool {
            true
        }
        fn new_span(&self, _: &tracing::span::Attributes<'_>) -> tracing::span::Id {
            tracing::span::Id::from_u64(1)
        }
        fn record(&self, _: &tracing::span::Id, _: &tracing::span::Record<'_>) {}
        fn record_follows_from(&self, _: &tracing::span::Id, _: &tracing::span::Id) {}
        fn event(&self, event: &tracing::Event<'_>) {
            struct Message(String);
            impl tracing::field::Visit for Message {
                fn record_debug(
                    &mut self,
                    field: &tracing::field::Field,
                    value: &dyn std::fmt::Debug,
                ) {
                    if field.name() == "message" {
                        self.0 = format!("{value:?}");
                    }
                }
            }
            let mut message = Message(String::new());
            event.record(&mut message);
            let _ = self.0.send(message.0);
        }
        fn enter(&self, _: &tracing::span::Id) {}
        fn exit(&self, _: &tracing::span::Id) {}
    }

    /// Run `serve_logged` over a server that marks when it serves and ends
    /// with `outcome`; the server lines and that mark, in order.
    fn lines_around_serving(outcome: Result<(), &'static str>) -> Vec<String> {
        let (sender, receiver): (Sender<String>, Receiver<String>) = channel();
        let serving = sender.clone();
        tracing::subscriber::with_default(Recorder(sender), || {
            tokio::runtime::Builder::new_current_thread()
                .build()
                .unwrap()
                .block_on(serve_logged(async move {
                    serving.send("serving".to_string()).unwrap();
                    outcome
                }))
        });
        receiver
            .try_iter()
            .filter(|line| line == "serving" || line.starts_with("Server"))
            .collect()
    }

    /// More than Windows gives a main thread, used for real.
    #[test]
    fn the_server_has_more_stack_than_a_windows_main_thread() {
        const WANTED: usize = 3 * 1024 * 1024;
        /// Calls itself until its frames reach `WANTED` below `top`.
        #[inline(never)]
        fn descend(top: usize) -> usize {
            let frame = [0u8; 1024];
            let here = std::hint::black_box(&frame).as_ptr() as usize;
            let used = top.abs_diff(here);
            if used >= WANTED {
                return used;
            }
            descend(top).max(std::hint::black_box(&frame).len())
        }
        let mut used = 0;
        on_server_stack(|| {
            let top = 0u8;
            used = descend(std::hint::black_box(&top) as *const u8 as usize);
        });
        assert!(used >= WANTED, "{used}");
    }

    #[test]
    fn a_panic_of_the_server_reaches_the_caller() {
        let caught = std::panic::catch_unwind(|| on_server_stack(|| panic!("the server's own")));
        let panic = caught.expect_err("the panic goes on");
        assert_eq!(
            panic.downcast_ref::<&str>().copied(),
            Some("the server's own")
        );
    }

    /// `start_server` returns when the server stops: the start is logged
    /// before it serves, the stop (or the failure) after it returns.
    #[test]
    fn the_server_start_is_logged_before_serving_and_its_end_after() {
        assert_eq!(
            lines_around_serving(Ok(())),
            ["Server starting", "serving", "Server stopped"]
        );
        assert_eq!(
            lines_around_serving(Err("address in use")),
            ["Server starting", "serving", "Server error: address in use"]
        );
    }

    /// Windows: this run is noted once the logger is there, which knows
    /// whether a report can leave at all. Read from the source: the start
    /// returns only when the server stops.
    #[test]
    fn the_start_notes_its_run_once_the_logger_is_set_up() {
        let source = include_str!("server.rs").replace("\r\n", "\n");
        let at = |needle: &str| source.find(needle).expect(needle);
        let noted = at("#[cfg(target_os = \"windows\")]\n    \
                        edamame_foundation::native_crash::follow_this_run(\"helper\", release);\n");
        assert!(at("init_logger(\"helper\", url, release") < noted);
        assert!(noted < at("edamame_foundation::runtime::init();"));
    }
}
