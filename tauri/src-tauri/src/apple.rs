//! Reads from Apple's Passwords app through Accessibility, the way a screen reader would.
//! Ported from the Swift app's PasswordsApp.swift; only the parts the favorite flow needs.
//! Every call blocks while it waits on Passwords, so run them one at a time off the main thread.

use crate::ax::{El, Pair};
use crate::favorites::{AppError, Login, Source};
use crate::mac;
use std::thread::sleep;
use std::time::Duration;

fn ms(millis: u64) {
    sleep(Duration::from_millis(millis))
}

pub struct Passwords {
    no_username_label: String,
    reveal_label: String,
    /// Called right before Passwords comes forward for Touch ID, so the panel can step aside.
    pub on_unlock: Box<dyn Fn() + Send + Sync>,
    /// Called once Passwords is unlocked and hidden again, so the panel can come back while the
    /// rest of the action reads on.
    pub on_unlocked: Box<dyn Fn() + Send + Sync>,
}

impl Passwords {
    pub fn new(on_unlock: Box<dyn Fn() + Send + Sync>, on_unlocked: Box<dyn Fn() + Send + Sync>) -> Self {
        Self {
            no_username_label: mac::passwords_string("no user name (label)", "no user name"),
            reveal_label: mac::passwords_string("Reveal Password", "Reveal Password"),
            on_unlock,
            on_unlocked,
        }
    }

    fn root(&self) -> Option<El> {
        mac::passwords_pid().map(El::application)
    }

    fn windows(&self) -> Vec<El> {
        self.root().map(|r| r.elements("AXWindows")).unwrap_or_default()
    }

    /// Launches Passwords hidden if needed and makes sure it has a window to read.
    fn prepare(&self) {
        if mac::passwords_pid().is_none() {
            mac::launch_passwords_hidden();
            for _ in 0..50 {
                if mac::passwords_pid().is_some() {
                    break;
                }
                ms(100);
            }
            ms(500);
        }
        if self.windows().is_empty() {
            self.press_menu_item("N", 1); // File > New Window (⇧⌘N)
            for _ in 0..20 {
                if !self.windows().is_empty() {
                    break;
                }
                ms(100);
            }
            if mac::passwords_state().is_some_and(|s| !s.active) {
                mac::hide_passwords();
            }
        }
    }

    /// The lock screen has no outlines. Unlocked, the sidebar comes first and the login list second.
    fn outlines(&self) -> Vec<El> {
        for window in self.windows() {
            let mut found = vec![];
            find_outlines(&window, 9, &mut found);
            if found.len() >= 2 {
                return found;
            }
        }
        vec![]
    }

    fn list(&self) -> Option<El> {
        self.outlines().pop()
    }

    fn rows(&self) -> Vec<El> {
        self.list().map(|l| l.elements("AXRows")).unwrap_or_default()
    }

    fn login_of(&self, row: &El) -> Login {
        let texts = row.texts(6);
        let username = texts.get(1).cloned().unwrap_or_default();
        Login {
            title: texts.first().cloned().unwrap_or_default(),
            username: if username == self.no_username_label { String::new() } else { username },
        }
    }

    fn is_tile_selected(&self, tile: &str, sidebar: &El) -> bool {
        let Some(button) = sidebar.find_anywhere(tile, 8) else { return false };
        if button.bool("AXSelected") == Some(true) {
            return true;
        }
        // Some layouts put AXSelected on the enclosing sidebar row.
        let mut rows = sidebar.elements("AXRows");
        if rows.is_empty() {
            rows = sidebar.children();
        }
        rows.iter().any(|row| {
            row.role().as_deref() == Some("AXRow")
                && row.bool("AXSelected") == Some(true)
                && row.find_anywhere(tile, 8).as_ref() == Some(&button)
        })
    }

    /// An AX press can succeed while the previous list is still visible.
    fn show(&self, tile: &str) -> bool {
        let Some(sidebar) = self.outlines().into_iter().next() else { return false };
        if self.is_tile_selected(tile, &sidebar) {
            return true;
        }
        let Some(button) = sidebar.find_anywhere(tile, 8) else { return false };
        let titles = || self.windows().iter().filter_map(|w| w.string("AXTitle")).collect::<Vec<_>>();
        let before = titles();
        if !button.perform("AXPress") {
            return false;
        }
        for _ in 0..40 {
            if titles() != before
                && self.outlines().into_iter().next().is_some_and(|s| self.is_tile_selected(tile, &s))
            {
                return true;
            }
            ms(10);
        }
        false
    }

    /// Passwords' own search box filters the list, and setting its text through Accessibility
    /// doesn't refresh the list. Its clear button does, like a click on it. If that fails, a new
    /// window starts unfiltered: open one and close the filtered ones. Opening first matters:
    /// closing the last window locks Passwords.
    fn clear_search(&self) -> bool {
        let has_search = |w: &El| search_field(w, 8).and_then(|s| s.string("AXValue")).is_some_and(|v| !v.is_empty());
        let filtered: Vec<El> = self.windows().into_iter().filter(|w| has_search(w)).collect();
        if filtered.is_empty() {
            return true;
        }
        for window in &filtered {
            // The field holds a search button and then the clear button.
            let clear = search_field(window, 8)
                .map(|field| field.children())
                .and_then(|buttons| buttons.into_iter().filter(|b| b.role().as_deref() == Some("AXButton")).last());
            if let Some(clear) = clear {
                clear.perform("AXPress");
            }
        }
        for _ in 0..40 {
            if !self.windows().iter().any(|w| has_search(w)) {
                return true;
            }
            ms(25);
        }
        crate::diag("clear search: the clear button left a search, opening a new window");
        let count = self.windows().len();
        self.press_menu_item("N", 1);
        for _ in 0..20 {
            if self.windows().len() > count {
                break;
            }
            ms(100);
        }
        if self.windows().len() <= count {
            return false;
        }
        for window in &filtered {
            if let Some(close) = window.element("AXCloseButton") {
                close.perform("AXPress");
            }
        }
        ms(300);
        !self.windows().iter().any(|w| has_search(w))
    }

    /// Matches by keyboard shortcut rather than title so it works in any system language.
    fn press_menu_item(&self, char: &str, modifiers: i64) {
        let Some(bar) = self.root().and_then(|r| r.element("AXMenuBar")) else { return };
        for top in bar.children() {
            for menu in top.children() {
                for item in menu.children() {
                    if item.string("AXMenuItemCmdChar").as_deref() == Some(char)
                        && item.int("AXMenuItemCmdModifiers") == Some(modifiers)
                    {
                        item.perform("AXPress");
                        return;
                    }
                }
            }
        }
    }

    /// Rows that load while Passwords is hidden can stay blank. Bringing it forward with its
    /// windows parked off-screen for a moment lets them fill in.
    fn fill_blank_rows(&self) {
        let blank: Vec<usize> = self.rows().iter().enumerate().filter(|(_, r)| self.is_blank(r)).map(|(i, _)| i).collect();
        if blank.is_empty() {
            return;
        }
        let parked: Vec<(El, Pair)> = self.windows().into_iter().map(|w| { let p = w.position(); (w, p) }).collect();
        mac::unhide_passwords();
        mac::activate_passwords();
        for _ in 0..100 {
            for (window, _) in &parked {
                window.move_to(Pair { a: 30_000.0, b: 30_000.0 });
            }
            let rows = self.rows();
            if blank.iter().all(|&i| rows.get(i).is_some_and(|r| !self.is_blank(r))) {
                break;
            }
            ms(10);
        }
        mac::hide_passwords();
        ms(50);
        for (window, position) in parked {
            window.move_to(position);
        }
    }

    fn is_blank(&self, row: &El) -> bool {
        row.texts(6).first().is_none_or(|t| t.is_empty())
    }

    /// Passwords shows its Touch ID prompt by itself when its locked window comes forward.
    /// Moving the window or pressing its unlock button while the prompt is up cancels Touch ID,
    /// so center the window once and leave it alone.
    fn unlock(&self) -> bool {
        self.prepare();
        if self.list().is_some() {
            return true;
        }
        (self.on_unlock)();
        mac::activate_passwords();
        let mut was_active = false;
        let mut inactive_checks = 0;
        let unlocked = (|| {
            for attempt in 0..240 {
                if self.list().is_some() {
                    self.wait_for_list_to_fill();
                    return true;
                }
                if mac::passwords_state().is_some_and(|s| s.active) {
                    was_active = true;
                    inactive_checks = 0;
                } else {
                    inactive_checks += 1;
                }
                // Once Passwords came forward and stepped back (a click elsewhere, or Cancel),
                // there is nothing left to wait for.
                if was_active && inactive_checks >= 3 {
                    return false;
                }
                if !was_active && attempt >= 80 {
                    return false;
                }
                ms(250);
            }
            false
        })();
        mac::hide_passwords();
        if unlocked {
            (self.on_unlocked)();
        }
        unlocked
    }

    /// Right after an unlock Passwords fills its list in over a moment.
    fn wait_for_list_to_fill(&self) {
        let mut last = usize::MAX;
        for _ in 0..20 {
            let count = self.rows().len();
            if count > 0 && count == last {
                return;
            }
            last = count;
            ms(250);
        }
    }

    /// Every login's title and username, for search. Never passwords. May ask for Touch ID.
    pub fn load_logins(&self) -> Result<Vec<Login>, AppError> {
        self.require_access()?;
        self.prepare();
        if self.list().is_none() && !self.unlock() {
            return Err(AppError::UnlockFailed);
        }
        if !self.clear_search() || !self.show("AllTile") {
            return Err(AppError::ListUnavailable);
        }
        let mut rows = self.rows();
        for _ in 0..20 {
            if !rows.is_empty() {
                break;
            }
            ms(50);
            rows = self.rows();
        }
        let mut logins: Vec<Login> = rows.iter().map(|r| self.login_of(r)).collect();
        if logins.iter().any(|l| l.title.is_empty()) {
            self.fill_blank_rows();
            logins = self.rows().iter().map(|r| self.login_of(r)).collect();
        }
        if logins.iter().any(|l| l.title.is_empty()) {
            return Err(AppError::ListUnavailable);
        }
        Ok(logins)
    }

    fn require_access(&self) -> Result<(), AppError> {
        if crate::ax::is_trusted() { Ok(()) } else { Err(AppError::NoAccess) }
    }

    /// Waits until a window's detail pane shows this login.
    fn shows(&self, window: &El, login: &Login) -> bool {
        window.find("TitleField", 14).and_then(|f| f.string("AXValue")).as_deref() == Some(login.title.as_str())
            && window.find("UserNameField", 14).and_then(|f| f.string("AXValue")).unwrap_or_default() == login.username
    }

    /// Selects the login in a window the user left open with a search that already lists it, so
    /// that window and its search stay as they are. None when no open window lists it.
    fn select_in_open_window(&self, login: &Login) -> Result<Option<El>, AppError> {
        for window in self.windows() {
            let mut outlines = vec![];
            find_outlines(&window, 9, &mut outlines);
            if outlines.len() < 2 || !self.is_tile_selected("AllTile", &outlines[0]) {
                continue;
            }
            let query = search_field(&window, 8).and_then(|s| s.string("AXValue")).unwrap_or_default();
            if !filter_includes(&query, login) {
                continue;
            }
            let list = &outlines[outlines.len() - 1];
            let mut found = None;
            for row in list.elements("AXRows") {
                let current = self.login_of(&row);
                if current.title.is_empty() {
                    crate::diag("select: blank row in the open window, using a new window");
                    return Ok(None);
                }
                if &current == login {
                    if found.is_some() {
                        return Err(AppError::Ambiguous);
                    }
                    found = Some(row);
                }
            }
            let Some(row) = found else { continue };
            if list.set_selected_rows(std::slice::from_ref(&row)) {
                for _ in 0..40 {
                    if self.shows(&window, login) {
                        crate::diag("select: found in an open window");
                        return Ok(Some(window));
                    }
                    ms(25);
                }
            }
        }
        Ok(None)
    }

    /// Selects the only row with this title and username and waits until the detail pane shows it.
    fn select_unique(&self, login: &Login) -> Result<El, AppError> {
        if self.list().is_none() {
            return Err(AppError::Locked);
        }
        if let Some(window) = self.select_in_open_window(login)? {
            return Ok(window);
        }
        if !self.clear_search() {
            crate::diag(&format!("select: clearing the search failed, {} windows", self.windows().len()));
            return Err(AppError::ListUnavailable);
        }
        if !self.show("AllTile") {
            crate::diag("select: All could not be shown");
            return Err(AppError::ListUnavailable);
        }
        let find = || -> Result<Option<El>, AppError> {
            let rows = self.rows();
            let logins: Vec<Login> = rows.iter().map(|row| self.login_of(row)).collect();
            Ok(unique_row(&logins, login)?.and_then(|index| rows.into_iter().nth(index)))
        };
        let row = match find() {
            Ok(Some(row)) => row,
            Err(AppError::Ambiguous) => return Err(AppError::Ambiguous),
            _ => {
                self.fill_blank_rows();
                find().inspect_err(|_| crate::diag("select: rows still blank after filling"))?.ok_or(AppError::NotFound)?
            }
        };
        let list = self.list().ok_or(AppError::Locked)?;
        if !list.set_selected_rows(std::slice::from_ref(&row)) {
            return Err(AppError::NotFound);
        }
        for _ in 0..40 {
            if let Some(window) = self.windows().into_iter().find(|w| self.shows(w, login)) {
                return Ok(window);
            }
            ms(25);
        }
        Err(AppError::NotFound)
    }

    /// Passwords' own Reveal Password works while Passwords stays hidden and keeps the password
    /// off the clipboard. The selection is cleared afterwards, which hides it again.
    fn reveal_password(&self, window: &El) -> Option<String> {
        let field = window.find("PasswordField", 12)?;
        let masked = field.string("AXValue")?;
        let prefix = format!("Name:{}", self.reveal_label);
        let reveal = field.action_names().into_iter().find(|name| name.starts_with(&prefix))?;
        field.perform(&reveal);
        let shown = (|| {
            for _ in 0..40 {
                if let Some(value) = window.find("PasswordField", 12).and_then(|f| f.string("AXValue")) {
                    if value != masked {
                        return Some(value);
                    }
                }
                ms(25);
            }
            None
        })();
        // Clear the selection in this window, which may not be the first one.
        let mut outlines = vec![];
        find_outlines(window, 9, &mut outlines);
        if let Some(list) = outlines.last() {
            list.set_selected_rows(&[]);
        }
        shown
    }
}

impl Source for Passwords {
    /// Reads exactly this one login. Unlocks Passwords with Touch ID when it is locked.
    fn read_password(&self, login: &Login) -> Result<String, AppError> {
        self.require_access()?;
        let was_running = mac::passwords_pid().is_some();
        self.prepare();
        let result = match self.select_unique(login) {
            Err(AppError::Locked) => {
                if !self.unlock() {
                    Err(AppError::UnlockFailed)
                } else {
                    self.select_unique(login)
                }
            }
            other => other,
        }
        .and_then(|window| self.reveal_password(&window).filter(|p| !p.is_empty()).ok_or(AppError::ReadFailed));
        // Copying only uses the local copy, so a Passwords opened for this read can go away.
        if !was_running && mac::passwords_state().is_some_and(|s| !s.active) {
            mac::quit_passwords();
        }
        result
    }
}

/// The index of the only row showing this login. A blank row may still hide a second one, so
/// the list has to be complete before a single match counts.
fn unique_row(rows: &[Login], login: &Login) -> Result<Option<usize>, AppError> {
    let mut matches = rows.iter().enumerate().filter(|(_, row)| *row == login).map(|(index, _)| index);
    let (first, second) = (matches.next(), matches.next());
    if second.is_some() {
        return Err(AppError::Ambiguous);
    }
    if rows.iter().any(|row| row.title.is_empty()) {
        return Err(AppError::ListUnavailable);
    }
    Ok(first)
}

fn find_outlines(element: &El, depth: usize, found: &mut Vec<El>) {
    if depth == 0 {
        return;
    }
    for child in element.children() {
        if child.role().as_deref() == Some("AXOutline") {
            found.push(child);
        } else {
            find_outlines(&child, depth - 1, found);
        }
    }
}

fn search_field(element: &El, depth: usize) -> Option<El> {
    if depth == 0 {
        return None;
    }
    for child in element.children() {
        if child.role().as_deref() == Some("AXOutline") {
            continue;
        }
        if child.string("AXSubrole").as_deref() == Some("AXSearchField") {
            return Some(child);
        }
        if let Some(found) = search_field(&child, depth - 1) {
            return Some(found);
        }
    }
    None
}

/// Whether Passwords' own search `query` keeps `login` in its list. Passwords filters on every
/// word in the title or username, so a covering query also keeps every identical login.
fn filter_includes(query: &str, login: &Login) -> bool {
    let (title, username) = (login.title.to_lowercase(), login.username.to_lowercase());
    query.to_lowercase().split_whitespace().all(|word| title.contains(word) || username.contains(word))
}

#[cfg(test)]
mod tests {
    use super::*;

    fn login() -> Login {
        Login { title: "Gmail (wouter@webwerf.nl)".into(), username: "wouter@webwerf.nl".into() }
    }

    #[test]
    fn a_blank_row_keeps_a_single_match_from_counting() {
        let blank = Login { title: String::new(), username: String::new() };
        assert_eq!(unique_row(&[login(), blank], &login()), Err(AppError::ListUnavailable));
        assert_eq!(unique_row(&[login(), login()], &login()), Err(AppError::Ambiguous));
        assert_eq!(unique_row(&[Login { title: "x".into(), username: String::new() }, login()], &login()), Ok(Some(1)));
    }

    #[test]
    fn an_empty_search_keeps_every_login() {
        assert!(filter_includes("", &login()));
    }

    #[test]
    fn every_word_must_be_in_title_or_username() {
        assert!(filter_includes("gmail WOU", &login()));
        assert!(filter_includes("webwerf.nl", &login()));
        assert!(!filter_includes("gmail lynn", &login()));
        assert!(!filter_includes("google", &login()));
    }
}
