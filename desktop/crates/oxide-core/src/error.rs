use std::fmt;
use std::io;
use std::path::PathBuf;

#[derive(Debug)]
pub enum DataError {
    Io { path: PathBuf, source: io::Error },
    Parse { path: Option<PathBuf>, message: String },
    Invalid(String),
    NotFound(String),
}

impl fmt::Display for DataError {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        match self {
            DataError::Io { path, source } => write!(f, "io error at {}: {source}", path.display()),
            DataError::Parse { path: Some(p), message } => {
                write!(f, "parse error in {}: {message}", p.display())
            }
            DataError::Parse { path: None, message } => write!(f, "parse error: {message}"),
            DataError::Invalid(m) => write!(f, "invalid: {m}"),
            DataError::NotFound(m) => write!(f, "not found: {m}"),
        }
    }
}
impl std::error::Error for DataError {}
pub type Result<T> = std::result::Result<T, DataError>;

impl DataError {
    pub(crate) fn io(path: impl Into<PathBuf>, source: io::Error) -> Self {
        DataError::Io { path: path.into(), source }
    }
    pub(crate) fn parse(message: impl Into<String>) -> Self {
        DataError::Parse { path: None, message: message.into() }
    }
}
