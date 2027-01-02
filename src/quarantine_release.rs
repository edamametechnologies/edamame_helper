//! `edamame_helper agent-quarantine-release-all`: make every AI agent program
//! the agent kill switch quarantined runnable again, start the background
//! service it ended with its agent (Windows), then exit.
//!
//! The uninstall script runs it after the helper stopped and before its files
//! are deleted: with the helper gone nothing could lift a quarantine, and the
//! agent would stay unusable. What was locked is read from the privileged
//! ledger and from the marks on the files, so it needs neither the running
//! helper nor the app.

use edamame_foundation::process_control::{
    release_every_quarantine, start_every_agent_service, AgentQuarantineReport, AgentStopReport,
    AGENT_QUARANTINE_UNSUPPORTED, OUTCOME_FAILED, OUTCOME_STARTED, QUARANTINE_AWAY,
    QUARANTINE_MACOS_REFUSES, QUARANTINE_MISSING, QUARANTINE_OPEN,
};

/// The one argument the helper takes. The service managers start it without
/// any.
const RELEASE_ALL_COMMAND: &str = "agent-quarantine-release-all";

/// What still frees an application macOS did not let EDAMAME release.
const BY_HAND_ON_MACOS: &str = "Agent quarantine: to use such an application again, install it again, or run \"chmod a+x\" on the file named above from a terminal that has Full Disk Access (System Settings > Privacy & Security)";

fn asked(mut arguments: impl Iterator<Item = String>) -> bool {
    // The first is the program's own path.
    arguments.next();
    arguments.next().as_deref() == Some(RELEASE_ALL_COMMAND)
}

/// Release every quarantine and exit when the command line asks for it;
/// return at once otherwise.
pub fn run_if_asked() {
    // `args_os`: an argument that is not Unicode is not ours, and must not
    // stop the helper from starting.
    if !asked(std::env::args_os().map(|argument| argument.to_string_lossy().into_owned())) {
        return;
    }
    let (code, lines) = result(&release_every_quarantine());
    for line in lines {
        println!("{line}");
    }
    // Once its programs run again.
    for line in services(&start_every_agent_service()) {
        println!("{line}");
    }
    std::process::exit(code);
}

/// What became of the agents' background services, in words. One that does
/// not start does so with the machine: it is no failure of the release.
fn services(report: &AgentStopReport) -> Vec<String> {
    report
        .processes
        .iter()
        .filter_map(|row| match row.outcome.as_str() {
            OUTCOME_STARTED => Some(format!(
                "Agent kill switch: the background service of {} runs again",
                row.agent
            )),
            OUTCOME_FAILED => Some(format!(
                "Agent kill switch: the background service of {} was not started ({}). It starts with the machine",
                row.agent, row.detail
            )),
            _ => None,
        })
        .collect()
}

/// The exit code and the words. A report that measured nothing is a failure:
/// it never reads as "nothing was locked".
fn result(report: &AgentQuarantineReport) -> (i32, Vec<String>) {
    if !report.measured {
        let code = i32::from(report.detail != AGENT_QUARANTINE_UNSUPPORTED);
        return (code, vec![format!("Agent quarantine: {}", report.detail)]);
    }
    // Its folder could not be reached (a home that is not mounted): a lock may
    // be there when it comes back, whatever the state says.
    let (away, reached): (Vec<_>, Vec<_>) = report
        .files
        .iter()
        .partition(|file| file.says(QUARANTINE_AWAY));
    let left: Vec<_> = reached
        .into_iter()
        // A program removed since is not a lock that is left.
        .filter(|file| file.state != QUARANTINE_OPEN && file.state != QUARANTINE_MISSING)
        .collect();
    let released = report
        .files
        .iter()
        .filter(|file| file.state == QUARANTINE_OPEN)
        .count();
    let mut lines: Vec<String> = left
        .iter()
        .map(|file| {
            format!(
                "Agent quarantine: {} was not released ({})",
                file.path, file.detail
            )
        })
        .collect();
    lines.extend(away.iter().map(|file| {
        format!(
            "Agent quarantine: a program could not be reached and is still locked. It was at {} when it was locked: give the file back its permission to run once its folder is back",
            file.path
        )
    }));
    if left.iter().any(|file| file.says(QUARANTINE_MACOS_REFUSES)) {
        lines.push(BY_HAND_ON_MACOS.to_string());
    }
    lines.push(format!(
        "Agent quarantine: {} program(s) released, {} left, {} not reached",
        released,
        left.len(),
        away.len()
    ));
    (i32::from(!left.is_empty() || !away.is_empty()), lines)
}

#[cfg(test)]
mod tests {
    use super::*;
    use edamame_foundation::process_control::{
        AgentProcessOutcome, AgentQuarantineFile, OUTCOME_GONE, OUTCOME_REFUSED, OUTCOME_RUNNING,
        ROLE_SERVICE,
    };

    fn report(states: &[&str]) -> AgentQuarantineReport {
        AgentQuarantineReport {
            measured: true,
            detail: String::new(),
            files: states
                .iter()
                .map(|state| AgentQuarantineFile {
                    agent: "claude_code".to_string(),
                    path: format!("/opt/{state}"),
                    state: state.to_string(),
                    detail: "why".to_string(),
                })
                .collect(),
        }
    }

    fn arguments(list: &[&str]) -> impl Iterator<Item = String> {
        list.iter()
            .map(|argument| argument.to_string())
            .collect::<Vec<_>>()
            .into_iter()
    }

    #[test]
    fn only_the_exact_command_releases_and_every_other_start_serves() {
        assert!(asked(arguments(&["edamame_helper", RELEASE_ALL_COMMAND])));
        for other in [
            &["edamame_helper"][..],
            &[],
            &["edamame_helper", "--help"],
            &["edamame_helper", "", RELEASE_ALL_COMMAND],
            // The path of the program is not an argument.
            &[RELEASE_ALL_COMMAND],
        ] {
            assert!(!asked(arguments(other)), "{other:?}");
        }
    }

    /// Only a service that was started, or could not be, is told of.
    #[test]
    fn a_service_that_was_ended_is_started_and_said() {
        let report = AgentStopReport {
            measured: true,
            detail: String::new(),
            processes: [
                OUTCOME_STARTED,
                OUTCOME_FAILED,
                OUTCOME_RUNNING,
                OUTCOME_GONE,
                OUTCOME_REFUSED,
            ]
            .iter()
            .map(|outcome| AgentProcessOutcome {
                agent: "claude_desktop".to_string(),
                pid: 0,
                start_ms: 0,
                image: String::new(),
                role: ROLE_SERVICE.to_string(),
                outcome: outcome.to_string(),
                detail: "service S: why".to_string(),
            })
            .collect(),
        };
        assert_eq!(
            services(&report),
            [
                "Agent kill switch: the background service of claude_desktop runs again",
                "Agent kill switch: the background service of claude_desktop was not started (service S: why). It starts with the machine"
            ]
        );
    }

    #[test]
    fn a_lock_that_is_left_is_a_failure_and_is_named() {
        assert_eq!(result(&report(&[])).0, 0);
        let (code, lines) = result(&report(&["open", "missing"]));
        assert_eq!(code, 0);
        assert_eq!(
            lines,
            ["Agent quarantine: 1 program(s) released, 0 left, 0 not reached"]
        );
        for state in ["locked", "failed", "refused", "a state of a later version"] {
            let (code, lines) = result(&report(&["open", state]));
            assert_eq!(code, 1, "{state}");
            assert!(lines[0].contains(state), "{state}");
            assert_eq!(
                lines[1],
                "Agent quarantine: 1 program(s) released, 1 left, 0 not reached"
            );
        }
    }

    #[test]
    fn an_application_macos_did_not_release_is_told_with_what_still_frees_it() {
        let mut refused = report(&["failed"]);
        refused.files[0].detail = QUARANTINE_MACOS_REFUSES.to_string();
        let (code, lines) = result(&refused);
        assert_eq!(code, 1);
        assert_eq!(lines.len(), 3);
        assert_eq!(lines[1], BY_HAND_ON_MACOS);
        // Not said of any other failure.
        assert_eq!(result(&report(&["failed"])).1.len(), 2);
    }

    #[test]
    fn a_program_that_could_not_be_reached_is_named_and_is_a_failure() {
        for state in ["missing", "failed"] {
            let mut report = report(&["open", state]);
            report.files[1].detail = QUARANTINE_AWAY.to_string();
            let (code, lines) = result(&report);
            assert_eq!(code, 1, "{state}");
            assert!(lines[0].contains(&format!("/opt/{state}")), "{state}");
            assert_eq!(
                lines[1],
                "Agent quarantine: 1 program(s) released, 0 left, 1 not reached"
            );
        }
    }

    #[test]
    fn a_release_that_measured_nothing_is_a_failure_except_where_nothing_is_ever_locked() {
        let mut unmeasured = report(&[]);
        unmeasured.measured = false;
        unmeasured.detail = "the ledger could not be read".to_string();
        assert_eq!(
            result(&unmeasured),
            (
                1,
                vec!["Agent quarantine: the ledger could not be read".to_string()]
            )
        );
        unmeasured.detail = AGENT_QUARANTINE_UNSUPPORTED.to_string();
        assert_eq!(result(&unmeasured).0, 0);
    }
}
