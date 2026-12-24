use axum::{
    Json,
    http::StatusCode,
    response::{IntoResponse, Response},
};
use serde_json::json;

#[derive(Debug, Clone)]
pub enum Error {
    Invalid(&'static str),
    Message(u16, String),
    Format,
    Internal,
}
pub type Result<T> = std::result::Result<T, Error>;
impl Error {
    pub fn status(&self) -> u16 {
        match self {
            Self::Invalid(_) => 400,
            Self::Message(status, _) => *status,
            Self::Format | Self::Internal => 500,
        }
    }
    pub fn message(&self) -> &str {
        match self {
            Self::Invalid(message) => message,
            Self::Message(_, message) => message,
            Self::Format => "Unexpected data format.",
            Self::Internal => "Meridian could not complete this request.",
        }
    }
    pub fn http(status: u16, message: &str) -> Self {
        Self::Message(status, message.to_owned())
    }
}
impl std::fmt::Display for Error {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        f.write_str(self.message())
    }
}
impl std::error::Error for Error {}
impl IntoResponse for Error {
    fn into_response(self) -> Response {
        let mut response = (
            StatusCode::from_u16(self.status()).unwrap_or(StatusCode::INTERNAL_SERVER_ERROR),
            Json(json!({"error": self.message()})),
        )
            .into_response();
        if self.status() == 429 {
            response
                .headers_mut()
                .insert("retry-after", "60".parse().expect("static header"));
        }
        response
    }
}
impl From<std::io::Error> for Error {
    fn from(_: std::io::Error) -> Self {
        Self::Internal
    }
}
impl From<serde_json::Error> for Error {
    fn from(_: serde_json::Error) -> Self {
        Self::Format
    }
}
