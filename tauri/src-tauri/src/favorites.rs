//! Favorites and their local password copies, independent of macOS so the rules can be tested.

use serde::{Deserialize, Serialize};
use std::collections::HashMap;

#[derive(Clone, Debug, PartialEq, Eq, Hash, Serialize, Deserialize)]
pub struct Login {
    pub title: String,
    pub username: String,
}

impl Login {
    /// Apple Passwords tells logins apart by title and username, so the local copy does too.
    pub fn key(&self) -> String {
        format!("{}\u{1f}{}", self.title, self.username)
    }
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub enum AppError {
    NoAccess,
    Locked,
    UnlockFailed,
    ListUnavailable,
    NotFound,
    Ambiguous,
    ReadFailed,
    NotFavorite,
    NoLocalCopy,
    AuthDenied,
    Busy,
    NoUsername,
    Store(String),
}

impl std::fmt::Display for AppError {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        let text = match self {
            AppError::NoAccess => "SnelWachtwoord heeft nog geen toegang tot Toegankelijkheid.",
            AppError::Locked => "Wachtwoorden is vergrendeld.",
            AppError::UnlockFailed => "Wachtwoorden is niet ontgrendeld.",
            AppError::ListUnavailable => "De Apple-lijst kon niet worden gelezen. Open Wachtwoorden, kies All en probeer opnieuw.",
            AppError::NotFound => "Deze inloggegevens zijn niet gevonden in Wachtwoorden.",
            AppError::Ambiguous => "Meerdere inloggegevens hebben dezelfde titel en gebruikersnaam. Geef ze verschillende titels in Wachtwoorden.",
            AppError::ReadFailed => "Het wachtwoord kon niet uit Wachtwoorden worden gelezen.",
            AppError::NotFavorite => "Voeg deze inloggegevens eerst toe aan je favorieten.",
            AppError::NoLocalCopy => "Er is geen lokale kopie van dit wachtwoord.",
            AppError::AuthDenied => "De lokale favorieten zijn vergrendeld.",
            AppError::Busy => "Even geduld, de vorige actie loopt nog.",
            AppError::NoUsername => "Deze inloggegevens hebben geen gebruikersnaam.",
            AppError::Store(_) => "De lokale kopie kon niet worden bijgewerkt.",
        };
        f.write_str(text)
    }
}

impl Serialize for AppError {
    fn serialize<S: serde::Serializer>(&self, serializer: S) -> Result<S::Ok, S::Error> {
        serializer.serialize_str(&self.to_string())
    }
}

/// Where a password comes from when a favorite is added, such as Apple Passwords.
pub trait Source {
    fn read_password(&self, login: &Login) -> Result<String, AppError>;
}

/// The local secure copy of every favorite password, as one map.
pub trait Secrets {
    fn read(&self) -> Result<HashMap<String, String>, AppError>;
    fn write(&self, passwords: &HashMap<String, String>) -> Result<(), AppError>;
}

/// The starred logins, without passwords.
pub trait Pins {
    /// An unreadable list is an error, never an empty one: the next save would overwrite it.
    fn load(&self) -> Result<Vec<Login>, AppError>;
    fn save(&self, pins: &[Login]) -> Result<(), AppError>;
}

pub struct Favorites<S: Secrets, P: Pins> {
    secrets: S,
    pins: P,
}

impl<S: Secrets, P: Pins> Favorites<S, P> {
    pub fn new(secrets: S, pins: P) -> Self {
        Self { secrets, pins }
    }

    pub fn list(&self) -> Result<Vec<Login>, AppError> {
        self.pins.load()
    }

    /// Reads this one login from the source and stores it locally before it is starred, so a
    /// star always has a copy behind it. A failed read leaves an earlier copy as it was.
    pub fn add(&self, login: &Login, source: &dyn Source) -> Result<Vec<Login>, AppError> {
        let password = source.read_password(login)?;
        if password.is_empty() {
            return Err(AppError::ReadFailed);
        }
        let mut passwords = self.secrets.read()?;
        passwords.insert(login.key(), password);
        self.secrets.write(&passwords)?;
        let mut pins = self.pins.load()?;
        if !pins.contains(login) {
            pins.push(login.clone());
            pins.sort_by(|a, b| a.title.to_lowercase().cmp(&b.title.to_lowercase()));
            self.pins.save(&pins)?;
        }
        Ok(pins)
    }

    /// Removes the star and the local copy only; the source is never touched.
    pub fn remove(&self, login: &Login) -> Result<Vec<Login>, AppError> {
        let mut passwords = self.secrets.read()?;
        if passwords.remove(&login.key()).is_some() {
            self.secrets.write(&passwords)?;
        }
        let mut pins = self.pins.load()?;
        pins.retain(|pin| pin != login);
        self.pins.save(&pins)?;
        Ok(pins)
    }

    /// The local copy only, so copying works with the source app closed.
    pub fn password(&self, login: &Login) -> Result<String, AppError> {
        if !self.pins.load()?.contains(login) {
            return Err(AppError::NotFavorite);
        }
        self.secrets.read()?.remove(&login.key()).ok_or(AppError::NoLocalCopy)
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::cell::{Cell, RefCell};

    #[derive(Default)]
    struct MemorySecrets {
        map: RefCell<HashMap<String, String>>,
        fail_write: Cell<bool>,
    }
    impl Secrets for &MemorySecrets {
        fn read(&self) -> Result<HashMap<String, String>, AppError> {
            Ok(self.map.borrow().clone())
        }
        fn write(&self, passwords: &HashMap<String, String>) -> Result<(), AppError> {
            if self.fail_write.get() {
                return Err(AppError::Store("refused".into()));
            }
            *self.map.borrow_mut() = passwords.clone();
            Ok(())
        }
    }

    #[derive(Default)]
    struct MemoryPins(RefCell<Vec<Login>>);
    impl Pins for &MemoryPins {
        fn load(&self) -> Result<Vec<Login>, AppError> {
            Ok(self.0.borrow().clone())
        }
        fn save(&self, pins: &[Login]) -> Result<(), AppError> {
            *self.0.borrow_mut() = pins.to_vec();
            Ok(())
        }
    }

    struct FakeSource(Result<String, AppError>);
    impl Source for FakeSource {
        fn read_password(&self, _: &Login) -> Result<String, AppError> {
            self.0.clone()
        }
    }

    fn login() -> Login {
        Login { title: "Testlogin".into(), username: "proef@example.com".into() }
    }

    #[test]
    fn add_stores_the_copy_before_starring() {
        let (secrets, pins) = (MemorySecrets::default(), MemoryPins::default());
        let favorites = Favorites::new(&secrets, &pins);
        let list = favorites.add(&login(), &FakeSource(Ok("fictief-1".into()))).unwrap();
        assert_eq!(list, vec![login()]);
        assert_eq!(favorites.password(&login()).unwrap(), "fictief-1");
    }

    #[test]
    fn a_refused_store_leaves_the_login_unstarred() {
        let (secrets, pins) = (MemorySecrets::default(), MemoryPins::default());
        secrets.fail_write.set(true);
        let favorites = Favorites::new(&secrets, &pins);
        assert!(favorites.add(&login(), &FakeSource(Ok("fictief-1".into()))).is_err());
        assert!(favorites.list().unwrap().is_empty());
    }

    #[test]
    fn a_failed_read_keeps_the_previous_copy() {
        let (secrets, pins) = (MemorySecrets::default(), MemoryPins::default());
        let favorites = Favorites::new(&secrets, &pins);
        favorites.add(&login(), &FakeSource(Ok("oud".into()))).unwrap();
        assert_eq!(favorites.add(&login(), &FakeSource(Err(AppError::UnlockFailed))), Err(AppError::UnlockFailed));
        assert_eq!(favorites.add(&login(), &FakeSource(Ok(String::new()))), Err(AppError::ReadFailed));
        assert_eq!(favorites.password(&login()).unwrap(), "oud");
        assert_eq!(favorites.list().unwrap(), vec![login()]);
    }

    #[test]
    fn remove_drops_star_and_copy_only() {
        let (secrets, pins) = (MemorySecrets::default(), MemoryPins::default());
        let favorites = Favorites::new(&secrets, &pins);
        let other = Login { title: "Ander".into(), username: "x".into() };
        favorites.add(&login(), &FakeSource(Ok("een".into()))).unwrap();
        favorites.add(&other, &FakeSource(Ok("twee".into()))).unwrap();
        assert_eq!(favorites.remove(&login()).unwrap(), vec![other.clone()]);
        assert_eq!(favorites.password(&login()), Err(AppError::NotFavorite));
        assert!(!secrets.map.borrow().contains_key(&login().key()));
        assert_eq!(favorites.password(&other).unwrap(), "twee");
    }

    #[test]
    fn copying_needs_a_star_and_a_local_copy() {
        let (secrets, pins) = (MemorySecrets::default(), MemoryPins::default());
        let favorites = Favorites::new(&secrets, &pins);
        assert_eq!(favorites.password(&login()), Err(AppError::NotFavorite));
        (&pins).save(&[login()]).unwrap();
        assert_eq!(favorites.password(&login()), Err(AppError::NoLocalCopy));
    }
}
