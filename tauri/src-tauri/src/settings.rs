//! App settings that are not secrets, in one JSON file.

use serde::{Deserialize, Serialize};
use std::path::PathBuf;

#[derive(Clone, Debug, PartialEq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase", default)]
pub struct Settings {
    pub show_dock_icon: bool,
}

impl Default for Settings {
    fn default() -> Self {
        Self { show_dock_icon: true }
    }
}

pub struct SettingsFile(pub PathBuf);

impl SettingsFile {
    pub fn load(&self) -> Settings {
        std::fs::read(&self.0).ok().and_then(|data| serde_json::from_slice(&data).ok()).unwrap_or_default()
    }

    pub fn save(&self, settings: &Settings) -> std::io::Result<()> {
        if let Some(dir) = self.0.parent() {
            std::fs::create_dir_all(dir)?;
        }
        std::fs::write(&self.0, serde_json::to_vec_pretty(settings)?)
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn temp_file(name: &str) -> SettingsFile {
        let dir = std::env::temp_dir().join(format!("snelwachtwoord-proef-{name}-{}", std::process::id()));
        let _ = std::fs::remove_dir_all(&dir);
        SettingsFile(dir.join("settings.json"))
    }

    #[test]
    fn the_dock_icon_shows_by_default() {
        assert!(temp_file("default").load().show_dock_icon);
    }

    #[test]
    fn a_saved_choice_comes_back() {
        let file = temp_file("saved");
        file.save(&Settings { show_dock_icon: false }).unwrap();
        assert!(!file.load().show_dock_icon);
    }
}
