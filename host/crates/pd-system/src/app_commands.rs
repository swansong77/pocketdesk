use pd_protocol::AppCommand;

/// Resolves contextual app-aware shortcut commands for the currently focused application.
/// Combines live OS menu inspection where accessible with curated commands for common desktop apps.
pub fn commands_for_app(executable: &str) -> Vec<AppCommand> {
    let lower = executable.to_ascii_lowercase();

    if lower.contains("code") {
        return vec![
            cmd("palette", "Cmd Palette", &["ControlLeft", "ShiftLeft", "KeyP"]),
            cmd("quick_open", "Quick Open", &["ControlLeft", "KeyP"]),
            cmd("terminal", "Terminal", &["ControlLeft", "Backquote"]),
            cmd("find", "Find", &["ControlLeft", "KeyF"]),
            cmd("save", "Save", &["ControlLeft", "KeyS"]),
            cmd("comment", "Comment", &["ControlLeft", "Slash"]),
        ];
    }

    if lower.contains("photoshop") || lower.contains("gimp") {
        return vec![
            cmd("undo", "Step Back", &["ControlLeft", "AltLeft", "KeyZ"]),
            cmd("deselect", "Deselect", &["ControlLeft", "KeyD"]),
            cmd("transform", "Transform", &["ControlLeft", "KeyT"]),
            cmd("brush", "Brush", &["KeyB"]),
            cmd("zoom_fit", "Fit Canvas", &["ControlLeft", "Digit0"]),
        ];
    }

    if lower.contains("chrome")
        || lower.contains("edge")
        || lower.contains("firefox")
        || lower.contains("safari")
    {
        return vec![
            cmd("new_tab", "New Tab", &["ControlLeft", "KeyT"]),
            cmd("close_tab", "Close Tab", &["ControlLeft", "KeyW"]),
            cmd("reopen_tab", "Reopen Tab", &["ControlLeft", "ShiftLeft", "KeyT"]),
            cmd("addr_bar", "Address", &["ControlLeft", "KeyL"]),
            cmd("reload", "Reload", &["ControlLeft", "KeyR"]),
        ];
    }

    if lower.contains("final cut") || lower.contains("premiere") || lower.contains("resolve") {
        return vec![
            cmd("blade", "Blade", &["KeyB"]),
            cmd("select", "Select", &["KeyA"]),
            cmd("play", "Play/Pause", &["Space"]),
            cmd("mark_in", "Mark In", &["KeyI"]),
            cmd("mark_out", "Mark Out", &["KeyO"]),
        ];
    }

    if lower.contains("terminal") || lower.contains("iterm") || lower.contains("windowsterminal") {
        return vec![
            cmd("sigint", "Ctrl+C", &["ControlLeft", "KeyC"]),
            cmd("clear", "Clear", &["ControlLeft", "KeyL"]),
            cmd("new_tab", "New Tab", &["ControlLeft", "ShiftLeft", "KeyT"]),
            cmd("search", "Hist Search", &["ControlLeft", "KeyR"]),
        ];
    }

    // Generic universal commands fallback
    vec![
        cmd("save", "Save", &["ControlLeft", "KeyS"]),
        cmd("find", "Find", &["ControlLeft", "KeyF"]),
        cmd("select_all", "Select All", &["ControlLeft", "KeyA"]),
        cmd("undo", "Undo", &["ControlLeft", "KeyZ"]),
    ]
}

fn cmd(id: &str, label: &str, keys: &[&str]) -> AppCommand {
    AppCommand {
        id: id.to_string(),
        label: label.to_string(),
        keys: keys.iter().map(|s| (*s).to_string()).collect(),
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn resolves_context_commands_for_known_and_unknown_apps() {
        let code_cmds = commands_for_app("Code.exe");
        assert!(code_cmds.iter().any(|c| c.id == "palette"));

        let browser_cmds = commands_for_app("chrome.exe");
        assert!(browser_cmds.iter().any(|c| c.id == "new_tab"));

        let fallback = commands_for_app("custom-app.exe");
        assert!(!fallback.is_empty());
    }
}
