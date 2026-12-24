use crate::error::{Error, Result};
use aes_gcm::{
    Aes256Gcm, KeyInit, Nonce,
    aead::{Aead, Payload},
};
use base64::{Engine, engine::general_purpose::URL_SAFE_NO_PAD};
use rand::{RngCore, rngs::OsRng};
use serde::{Serialize, de::DeserializeOwned};
use sha2::{Digest, Sha256};
use subtle::ConstantTimeEq;

pub fn opaque_token() -> String {
    let mut bytes = [0; 32];
    OsRng.fill_bytes(&mut bytes);
    URL_SAFE_NO_PAD.encode(bytes)
}
pub fn digest(value: &str) -> String {
    hex::encode(Sha256::digest(value.as_bytes()))
}
pub fn challenge(value: &str) -> String {
    URL_SAFE_NO_PAD.encode(Sha256::digest(value.as_bytes()))
}
pub fn secret_equal(a: &str, b: &str) -> bool {
    bool::from(Sha256::digest(a.as_bytes()).ct_eq(&Sha256::digest(b.as_bytes())))
}

pub struct SecretBox {
    cipher: Aes256Gcm,
}
impl SecretBox {
    pub fn new(key: &str) -> Result<Self> {
        let bytes = hex::decode(key).map_err(|_| Error::Invalid("Invalid encryption key."))?;
        Ok(Self {
            cipher: Aes256Gcm::new_from_slice(&bytes)
                .map_err(|_| Error::Invalid("Invalid encryption key."))?,
        })
    }
    pub fn seal<T: Serialize + ?Sized>(&self, value: &T, context: &str) -> Result<String> {
        let mut iv = [0u8; 12];
        OsRng.fill_bytes(&mut iv);
        let input = zeroize::Zeroizing::new(serde_json::to_vec(value)?);
        let encrypted = self
            .cipher
            .encrypt(
                Nonce::from_slice(&iv),
                Payload {
                    msg: &input,
                    aad: context.as_bytes(),
                },
            )
            .map_err(|_| Error::Internal)?;
        let (ciphertext, tag) = encrypted.split_at(encrypted.len() - 16);
        Ok(format!(
            "{}.{}.{}",
            URL_SAFE_NO_PAD.encode(iv),
            URL_SAFE_NO_PAD.encode(tag),
            URL_SAFE_NO_PAD.encode(ciphertext)
        ))
    }
    pub fn open<T: DeserializeOwned>(&self, value: &str, context: &str) -> Result<T> {
        let parts: Vec<_> = value.split('.').collect();
        if parts.len() != 3 {
            return Err(Error::Internal);
        }
        let iv = URL_SAFE_NO_PAD
            .decode(parts[0])
            .map_err(|_| Error::Internal)?;
        let tag = URL_SAFE_NO_PAD
            .decode(parts[1])
            .map_err(|_| Error::Internal)?;
        let mut ciphertext = URL_SAFE_NO_PAD
            .decode(parts[2])
            .map_err(|_| Error::Internal)?;
        if iv.len() != 12 || tag.len() != 16 {
            return Err(Error::Internal);
        }
        ciphertext.extend(tag);
        let plaintext = zeroize::Zeroizing::new(
            self.cipher
                .decrypt(
                    Nonce::from_slice(&iv),
                    Payload {
                        msg: &ciphertext,
                        aad: context.as_bytes(),
                    },
                )
                .map_err(|_| Error::Internal)?,
        );
        serde_json::from_slice(&plaintext).map_err(|_| Error::Internal)
    }
}
