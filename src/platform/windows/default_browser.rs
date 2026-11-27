// SPDX-License-Identifier: GPL-3.0-only

//! Default web browser through Windows' Default Apps settings. Windows keeps the choice in the per-user
//! `UserChoice` key behind a hash it computes for each app, so an app cannot set it without the user and
//! cannot read the current choice reliably. Asking therefore opens the page where the user chooses.

use std::os::windows::process::CommandExt;
use std::process::Command;

/// Keeps `cmd` from flashing a console window while it opens the settings page.
const CREATE_NO_WINDOW: u32 = 0x0800_0000;

pub(crate) fn is_default() -> Option<bool> {
    None
}

pub(crate) fn make_default() -> Result<(), String> {
    Command::new("cmd")
        .args(["/C", "start", "", "ms-settings:defaultapps"])
        .creation_flags(CREATE_NO_WINDOW)
        .spawn()
        .map(|_| ())
        .map_err(|error| format!("Windows Default apps settings could not open: {error}"))
}
