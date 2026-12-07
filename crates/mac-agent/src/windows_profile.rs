//! Windows current-user DPAPI. No machine-wide key, plaintext file or crypto of our own.
#[cfg(not(windows))]
use anyhow::Result;
#[cfg(windows)]
mod platform {
    use anyhow::{Result, ensure};
    use std::{
        ffi::c_void,
        fs,
        io::{Read, Write},
        os::windows::fs::{MetadataExt, OpenOptionsExt},
        path::PathBuf,
    };
    use zeroize::{Zeroize, Zeroizing};
    const LIMIT: usize = zvyaz_protocol::CONFIG_LIMIT;
    const UI_FORBIDDEN: u32 = 1;
    const OPEN_REPARSE_POINT: u32 = 0x00200000;
    #[repr(C)]
    struct Blob {
        len: u32,
        data: *mut u8,
    }
    #[link(name = "crypt32")]
    unsafe extern "system" {
        fn CryptProtectData(
            input: *const Blob,
            description: *const u16,
            entropy: *const Blob,
            reserved: *mut c_void,
            prompt: *const c_void,
            flags: u32,
            output: *mut Blob,
        ) -> i32;
        fn CryptUnprotectData(
            input: *const Blob,
            description: *mut *mut u16,
            entropy: *const Blob,
            reserved: *mut c_void,
            prompt: *const c_void,
            flags: u32,
            output: *mut Blob,
        ) -> i32;
    }
    #[link(name = "kernel32")]
    unsafe extern "system" {
        fn LocalFree(value: *mut c_void) -> *mut c_void;
    }
    fn transform(bytes: &[u8], protect: bool) -> Result<Zeroizing<Vec<u8>>> {
        ensure!(
            !bytes.is_empty() && bytes.len() <= if protect { LIMIT } else { LIMIT + 65536 },
            "DPAPI input size refused"
        );
        let input = Blob {
            len: bytes.len() as u32,
            data: bytes.as_ptr().cast_mut(),
        };
        let mut output = Blob {
            len: 0,
            data: std::ptr::null_mut(),
        };
        // SAFETY: documented DATA_BLOB layouts, live input, writable output;
        // no UI or CRYPTPROTECT_LOCAL_MACHINE. DPAPI authenticates ciphertext.
        let ok = unsafe {
            if protect {
                CryptProtectData(
                    &input,
                    std::ptr::null(),
                    std::ptr::null(),
                    std::ptr::null_mut(),
                    std::ptr::null(),
                    UI_FORBIDDEN,
                    &mut output,
                )
            } else {
                CryptUnprotectData(
                    &input,
                    std::ptr::null_mut(),
                    std::ptr::null(),
                    std::ptr::null_mut(),
                    std::ptr::null(),
                    UI_FORBIDDEN,
                    &mut output,
                )
            }
        };
        ensure!(
            ok != 0,
            "Windows DPAPI refused this user/machine or protected data"
        );
        struct Owned(Blob);
        impl Drop for Owned {
            fn drop(&mut self) {
                if !self.0.data.is_null() {
                    // SAFETY: DPAPI returned this allocation/length, exclusively owned.
                    unsafe {
                        std::slice::from_raw_parts_mut(self.0.data, self.0.len as usize).zeroize();
                        LocalFree(self.0.data.cast());
                    }
                }
            }
        }
        let output = Owned(output);
        ensure!(
            !output.0.data.is_null()
                && output.0.len > 0
                && output.0.len as usize <= if protect { LIMIT + 65536 } else { LIMIT },
            "DPAPI output size refused"
        );
        // SAFETY: validated non-null bounded DPAPI allocation, copied before drop.
        Ok(Zeroizing::new(
            unsafe { std::slice::from_raw_parts(output.0.data, output.0.len as usize) }.to_vec(),
        ))
    }
    fn path(create: bool) -> Result<PathBuf> {
        let root = PathBuf::from(
            std::env::var_os("LOCALAPPDATA")
                .ok_or_else(|| anyhow::anyhow!("LOCALAPPDATA missing"))?,
        );
        ensure!(root.is_absolute(), "LOCALAPPDATA must be absolute");
        let directory = root.join("ORIUM").join("credentials");
        let mut current = PathBuf::new();
        for part in directory.components() {
            current.push(part);
            if create && !current.exists() {
                fs::create_dir(&current)?;
            }
            let meta = fs::symlink_metadata(&current)?;
            ensure!(
                meta.is_dir()
                    && !meta.file_type().is_symlink()
                    && meta.file_attributes() & 0x400 == 0,
                "credential path contains a reparse point"
            );
        }
        Ok(directory.join("host.dpapi"))
    }
    pub fn verify(bytes: &[u8]) -> Result<()> {
        let protected = transform(bytes, true)?;
        let decrypted = transform(&protected, false)?;
        ensure!(decrypted.as_slice() == bytes, "DPAPI roundtrip failed");
        Ok(())
    }
    pub fn save(bytes: &[u8]) -> Result<()> {
        let protected = transform(bytes, true)?;
        let path = path(true)?;
        let mut file = fs::OpenOptions::new()
            .write(true)
            .create_new(true)
            .custom_flags(OPEN_REPARSE_POINT)
            .open(path)?;
        file.write_all(&protected)?;
        file.sync_all()?;
        Ok(())
    }
    pub fn load() -> Result<Zeroizing<Vec<u8>>> {
        let path = path(false)?;
        let mut file = fs::OpenOptions::new()
            .read(true)
            .custom_flags(OPEN_REPARSE_POINT)
            .open(path)?;
        let meta = file.metadata()?;
        ensure!(
            meta.is_file()
                && meta.file_attributes() & 0x400 == 0
                && meta.len() > 0
                && meta.len() <= (LIMIT + 65536) as u64,
            "protected profile file refused"
        );
        let mut data = Zeroizing::new(Vec::new());
        Read::by_ref(&mut file)
            .take((LIMIT + 65537) as u64)
            .read_to_end(&mut data)?;
        transform(&data, false)
    }
    #[cfg(test)]
    mod tests {
        use super::*;
        #[test]
        fn current_user_roundtrip_and_tamper_refusal() -> Result<()> {
            let original = b"DPAPI fixture, not an application profile";
            let encrypted = transform(original, true)?;
            assert_ne!(encrypted.as_slice(), original);
            assert_eq!(transform(&encrypted, false)?.as_slice(), original);
            let mut corrupted = encrypted.to_vec();
            let i = corrupted.len() / 2;
            corrupted[i] ^= 1;
            assert!(transform(&corrupted, false).is_err());
            Ok(())
        }
    }
}
#[cfg(windows)]
pub use platform::{load, save, verify};
#[cfg(not(windows))]
pub fn save(_: &[u8]) -> Result<()> {
    anyhow::bail!("DPAPI profile storage requires Windows")
}
#[cfg(not(windows))]
pub fn load() -> Result<zeroize::Zeroizing<Vec<u8>>> {
    anyhow::bail!("DPAPI profile storage requires Windows")
}

#[cfg(not(windows))]
pub fn verify(_: &[u8]) -> Result<()> {
    anyhow::bail!("DPAPI requires Windows")
}
