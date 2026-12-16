use pd_protocol::PowerAction;

pub fn execute_power_action(action: PowerAction, confirmed: bool) -> Result<String, String> {
    if !confirmed {
        return Err("power action requires explicit confirmation".into());
    }
    #[cfg(target_os = "windows")]
    {
        use std::process::Command;
        let result = match action {
            PowerAction::Lock => Command::new("rundll32.exe")
                .args(["user32.dll,LockWorkStation"])
                .status(),
            PowerAction::Sleep => Command::new("rundll32.exe")
                .args(["powrprof.dll,SetSuspendState", "0,1,0"])
                .status(),
            PowerAction::Restart => Command::new("shutdown")
                .args(["/r", "/t", "2"])
                .status(),
            PowerAction::Shutdown => Command::new("shutdown")
                .args(["/s", "/t", "2"])
                .status(),
        };
        return match result {
            Ok(s) if s.success() => Ok(format!("Executed {action:?}")),
            Ok(s) => Err(format!("Command exited with {s}")),
            Err(e) => Err(e.to_string()),
        };
    }
    #[cfg(target_os = "macos")]
    {
        use std::process::Command;
        let result = match action {
            PowerAction::Lock => Command::new("osascript")
                .args(["-e", "tell application \"System Events\" to keystroke \"q\" using {control down, command down}"])
                .status(),
            PowerAction::Sleep => Command::new("pmset").args(["sleepnow"]).status(),
            PowerAction::Restart => Command::new("osascript")
                .args(["-e", "tell application \"System Events\" to restart"])
                .status(),
            PowerAction::Shutdown => Command::new("osascript")
                .args(["-e", "tell application \"System Events\" to shut down"])
                .status(),
        };
        return match result {
            Ok(s) if s.success() => Ok(format!("Executed {action:?}")),
            Ok(s) => Err(format!("Command exited with {s}")),
            Err(e) => Err(e.to_string()),
        };
    }
    #[cfg(target_os = "linux")]
    {
        use std::process::Command;
        let result = match action {
            PowerAction::Lock => Command::new("loginctl").args(["lock-session"]).status(),
            PowerAction::Sleep => Command::new("systemctl").args(["suspend"]).status(),
            PowerAction::Restart => Command::new("systemctl").args(["reboot"]).status(),
            PowerAction::Shutdown => Command::new("systemctl").args(["poweroff"]).status(),
        };
        return match result {
            Ok(s) if s.success() => Ok(format!("Executed {action:?}")),
            Ok(s) => Err(format!("Command exited with {s}")),
            Err(e) => Err(e.to_string()),
        };
    }
    #[cfg(not(any(target_os = "windows", target_os = "macos", target_os = "linux")))]
    Ok(format!("Power action {action:?} queued"))
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn rejects_unconfirmed_power_actions() {
        let err = execute_power_action(PowerAction::Shutdown, false).unwrap_err();
        assert!(err.contains("confirmation"));
    }
}
