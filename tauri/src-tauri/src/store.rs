//! Local storage: passwords in the login Keychain, titles and usernames in JSON files.

use crate::favorites::{AppError, Login, Pins, Secrets};
use security_framework::passwords::{delete_generic_password, get_generic_password, set_generic_password};
use std::collections::HashMap;
use std::path::PathBuf;

const SERVICE: &str = "nl.webwerf.snelwachtwoord";
/// Not "favorite-passwords": the former Swift app kept its copies there in another format.
const ACCOUNT: &str = "favorites";
const ITEM_NOT_FOUND: i32 = -25300;

/// One file-based login Keychain item scoped to the app's code signature by its creator ACL.
pub struct Keychain;

impl Secrets for Keychain {
    fn read(&self) -> Result<HashMap<String, String>, AppError> {
        match get_generic_password(SERVICE, ACCOUNT) {
            Ok(data) => serde_json::from_slice(&data).map_err(|e| AppError::Store(e.to_string())),
            Err(e) if e.code() == ITEM_NOT_FOUND => Ok(HashMap::new()),
            Err(e) => Err(AppError::Store(e.to_string())),
        }
    }

    fn write(&self, passwords: &HashMap<String, String>) -> Result<(), AppError> {
        if passwords.is_empty() {
            return match delete_generic_password(SERVICE, ACCOUNT) {
                Err(e) if e.code() != ITEM_NOT_FOUND => Err(AppError::Store(e.to_string())),
                _ => Ok(()),
            };
        }
        let data = serde_json::to_vec(passwords).map_err(|e| AppError::Store(e.to_string()))?;
        set_generic_password(SERVICE, ACCOUNT, &data).map_err(|e| AppError::Store(e.to_string()))
    }
}

pub struct JsonFile(pub PathBuf);

impl JsonFile {
    pub fn load_logins(&self) -> Vec<Login> {
        std::fs::read(&self.0).ok().and_then(|data| serde_json::from_slice(&data).ok()).unwrap_or_default()
    }

    pub fn save_logins(&self, logins: &[Login]) -> Result<(), AppError> {
        if let Some(dir) = self.0.parent() {
            std::fs::create_dir_all(dir).map_err(|e| AppError::Store(e.to_string()))?;
        }
        let data = serde_json::to_vec_pretty(logins).map_err(|e| AppError::Store(e.to_string()))?;
        // Write then rename, so a crash never leaves half a file.
        let temporary = self.0.with_extension("tmp");
        std::fs::write(&temporary, data).map_err(|e| AppError::Store(e.to_string()))?;
        std::fs::rename(&temporary, &self.0).map_err(|e| AppError::Store(e.to_string()))
    }
}

impl Pins for JsonFile {
    fn load(&self) -> Result<Vec<Login>, AppError> {
        match std::fs::read(&self.0) {
            Err(e) if e.kind() == std::io::ErrorKind::NotFound => Ok(Vec::new()),
            Err(e) => Err(AppError::Store(e.to_string())),
            Ok(data) => serde_json::from_slice(&data).map_err(|e| AppError::Store(e.to_string())),
        }
    }

    fn save(&self, pins: &[Login]) -> Result<(), AppError> {
        self.save_logins(pins)
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn unreadable_favorites_refuse_to_load_instead_of_reading_as_empty() {
        let dir = std::env::temp_dir().join(format!("snelwachtwoord-pins-{}", std::process::id()));
        std::fs::create_dir_all(&dir).unwrap();
        let file = JsonFile(dir.join("favorites.json"));
        assert_eq!(file.load().unwrap(), Vec::<Login>::new(), "a missing file is an empty list");
        std::fs::write(&file.0, b"{ not json").unwrap();
        assert!(file.load().is_err(), "a damaged file must not read as empty, or the next star overwrites it");
        std::fs::remove_dir_all(&dir).unwrap();
    }
}
