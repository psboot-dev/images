//! `install --shared-esp ESP`: composefs's kernels and entries on an ESP that holds the platform's loader (psboot's,
//! on a Mac) and keeps it. It is never formatted; bootc's `bootctl install` writes nothing there ([`Bootctl`]); and
//! every file that was on it before bootc ran is there after it, the same, or the install fails.
use crate::sys::{Res, log, output, probe, with_mounted_as};
use std::ffi::CString;
use std::fs;
use std::os::unix::ffi::OsStrExt;
use std::os::unix::fs::PermissionsExt;
use std::path::{Path, PathBuf};

/// The least room free on the shared ESP: a kernel and its initrd are about 80 MB, and an upgrade keeps up to three
/// sets. psboot's installer checks the same (psboot-images' `settings::ESP_ROOM`).
pub const ROOM: u64 = 256 << 20;
/// bootc's entries, which a composefs system owns, its upgrades' staged ones, and the loader's config, which bootc
/// writes over with the image's when it ships one.
const ENTRIES: &str = "loader/entries";
const STAGED: &str = "loader/entries.staged";
const LOADER_CONF: &str = "loader/loader.conf";
/// How the ESP is mounted here.
const RO: &[&str] = &["-o", "ro,nodev,nosuid,noexec"];
const RW: &[&str] = &["-o", "nodev,nosuid,noexec"];

/// Each file on the ESP, from its top, and its SHA-256.
pub type Files = Vec<(String, String)>;

/// Before anything is written: `esp` is FAT, no system's entries are there, no loader.conf, and [`ROOM`] is free.
/// Its files and their hashes.
pub fn before(esp: &str) -> Res<Files> {
    match probe(esp)?.0.as_str() {
        "vfat" => {}
        k => return Err(format!("{esp} has {k}, not FAT: not an ESP; not installing")),
    }
    let mut files = vec![];
    with_mounted_as(esp, RO, |top| {
        refused(top, free(top)?).map_err(|e| format!("{esp}: {e}; not installing"))?;
        files = hashed(top)?;
        Ok(())
    })?;
    log(&format!("{esp}: {} files, each to be there as it is after bootc", files.len()));
    Ok(files)
}

/// Why an ESP mounted at `top` with `free` bytes free takes no composefs system.
fn refused(top: &Path, free: u64) -> Res {
    if has_conf(&top.join(ENTRIES)) || top.join(STAGED).exists() {
        return Err(format!(
            "another system's boot entries are in {ENTRIES}, which a composefs system owns: one composefs system per ESP"
        ));
    }
    if top.join(LOADER_CONF).exists() {
        return Err(format!("it has {LOADER_CONF}, which bootc writes over with the image's when the image ships one"));
    }
    if free < ROOM {
        return Err(format!("{} MiB free, and a composefs system needs {} MiB there", free >> 20, ROOM >> 20));
    }
    Ok(())
}

/// A `.conf` in dir.
fn has_conf(dir: &Path) -> bool {
    fs::read_dir(dir).into_iter().flatten().flatten().any(|e| e.path().extension().is_some_and(|x| x == "conf"))
}

fn free(top: &Path) -> Res<u64> {
    let c = CString::new(top.as_os_str().as_bytes()).map_err(|e| e.to_string())?;
    let mut s: libc::statvfs = unsafe { std::mem::zeroed() };
    match unsafe { libc::statvfs(c.as_ptr(), &mut s) } {
        0 => Ok(s.f_bavail as u64 * s.f_frsize as u64),
        _ => Err(format!("{}: {}", top.display(), std::io::Error::last_os_error())),
    }
}

/// Every file under `top`, by its path from there, sorted.
fn files(top: &Path) -> Res<Vec<String>> {
    let mut v = vec![];
    let mut dirs = vec![PathBuf::new()];
    while let Some(d) = dirs.pop() {
        let list = fs::read_dir(top.join(&d)).map_err(|e| format!("{}: {e}", top.join(&d).display()))?;
        for e in list.flatten() {
            let rel = d.join(e.file_name());
            match e.file_type() {
                Ok(t) if t.is_dir() => dirs.push(rel),
                _ => v.push(rel.to_string_lossy().into_owned()),
            }
        }
    }
    v.sort();
    Ok(v)
}

fn sha256(file: &Path) -> Res<String> {
    let path = file.to_string_lossy();
    let out = output("sha256sum", &["--", &path])?;
    out.split_whitespace().next().map(String::from).ok_or_else(|| format!("sha256sum {path}: no sum"))
}

fn hashed(top: &Path) -> Res<Files> {
    files(top)?.into_iter().map(|f| sha256(&top.join(&f)).map(|h| (f, h))).collect()
}

/// The files of `was` that are not on the ESP at `top` as they were.
fn changed(top: &Path, was: &Files) -> Vec<String> {
    let differs = |(f, h): &&(String, String)| sha256(&top.join(f)).ok().as_ref() != Some(h);
    was.iter().filter(differs).map(|(f, _)| f.clone()).collect()
}

/// After bootc: every file of `was` there as it was, and bootc's entries there. A loader.conf bootc put there (there
/// was none, [`refused`]) is removed: the platform's loader reads it, for every system on the ESP.
pub fn after(esp: &str, was: &Files) -> Res {
    let mut conf = false;
    with_mounted_as(esp, RO, |top| {
        let changed = changed(top, was);
        if !changed.is_empty() {
            return Err(format!(
                "bootc changed or removed what was on {esp}, which it was to keep: {}; check them before you start \
                 from it",
                changed.join(", ")
            ));
        }
        if !has_conf(&top.join(ENTRIES)) {
            return Err(format!("bootc wrote no boot entry in {ENTRIES} on {esp}"));
        }
        conf = top.join(LOADER_CONF).exists();
        Ok(())
    })?;
    if conf {
        with_mounted_as(esp, RW, |top| {
            fs::remove_file(top.join(LOADER_CONF)).map_err(|e| format!("{esp}: {LOADER_CONF}: {e}"))
        })?;
        log(&format!("{esp}: the image's {LOADER_CONF} removed: it would be the loader's for every system there"));
    }
    log(&format!("{esp}: its {} files as they were, and the new system's entries beside them", was.len()));
    Ok(())
}

/// A directory with a `bootctl` for bootc to find first in PATH: `install` and `update` (systemd-boot itself)
/// write nothing and succeed, as the ESP keeps the platform's loader; `status`, `is-installed`, `list` and options
/// alone (`--version`) are the real bootctl's, which only read; anything else is refused, as it could write there.
/// Removed when this goes.
pub struct Bootctl(PathBuf);

impl Bootctl {
    pub fn new() -> Res<Bootctl> {
        let real = which("bootctl").unwrap_or_default();
        if real.contains('\'') {
            return Err(format!("{real}: a bootctl with a quote in its path"));
        }
        let dir = Path::new("/tmp").join(format!("method.bootctl.{}", std::process::id()));
        let file = dir.join("bootctl");
        fs::create_dir_all(&dir)
            .and_then(|_| fs::write(&file, script(&real)))
            .and_then(|_| fs::set_permissions(&file, fs::Permissions::from_mode(0o755)))
            .map_err(|e| format!("{}: {e}", file.display()))?;
        Ok(Bootctl(dir))
    }

    /// PATH with it first.
    pub fn path(&self) -> String {
        let rest = std::env::var("PATH").unwrap_or_else(|_| "/usr/sbin:/usr/bin".into());
        format!("{}:{rest}", self.0.display())
    }
}

impl Drop for Bootctl {
    fn drop(&mut self) {
        let _ = fs::remove_dir_all(&self.0);
    }
}

/// The program `name` in PATH.
fn which(name: &str) -> Option<String> {
    let path = std::env::var("PATH").ok()?;
    path.split(':').map(|d| Path::new(d).join(name)).find(|p| p.is_file()).map(|p| p.to_string_lossy().into_owned())
}

fn script(real: &str) -> String {
    let run = match real {
        "" => "echo \"bootctl $*: no bootctl here\" >&2\nexit 1".to_string(),
        r => format!("exec '{r}' \"$@\""),
    };
    format!(
        "#!/bin/sh\n# bootc's bootctl on a shared ESP, which keeps the platform's loader (bootc-method).\n\
         for a; do case $a in install|update) echo \"bootctl $a: not run: the ESP keeps the platform's loader\" >&2; \
         exit 0;; esac; done\n\
         for a; do case $a in -*|status|is-installed|list) ;; *) echo \"bootctl $*: not run on an ESP that keeps the \
         platform's loader\" >&2; exit 1;; esac; done\n{run}\n"
    )
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::process::Command;

    #[test]
    fn refusals() {
        let t = std::env::temp_dir().join(format!("bootc-method-shared-{}", std::process::id()));
        fs::create_dir_all(t.join(ENTRIES)).unwrap();
        fs::write(t.join(ENTRIES).join("README"), "").unwrap();
        assert_eq!(refused(&t, ROOM), Ok(()));
        assert_eq!(refused(&t, ROOM - 1), Err("255 MiB free, and a composefs system needs 256 MiB there".into()));
        fs::write(t.join(LOADER_CONF), "timeout 3\n").unwrap();
        assert!(refused(&t, ROOM).unwrap_err().starts_with("it has loader/loader.conf"));
        fs::remove_file(t.join(LOADER_CONF)).unwrap();
        fs::create_dir_all(t.join(STAGED)).unwrap();
        assert!(refused(&t, ROOM).unwrap_err().ends_with("one composefs system per ESP"));
        fs::remove_dir(t.join(STAGED)).unwrap();
        fs::write(t.join(ENTRIES).join("other.conf"), "").unwrap();
        assert!(refused(&t, ROOM).unwrap_err().ends_with("one composefs system per ESP"));
        fs::remove_dir_all(&t).unwrap();
    }

    #[test]
    fn kept_files() {
        let t = std::env::temp_dir().join(format!("bootc-method-kept-{}", std::process::id()));
        fs::create_dir_all(t.join("EFI/BOOT")).unwrap();
        fs::create_dir_all(t.join("m1n1")).unwrap();
        fs::write(t.join("EFI/BOOT/BOOTAA64.EFI"), "psboot").unwrap();
        fs::write(t.join("m1n1/boot.bin"), "m1n1").unwrap();
        let was = hashed(&t).unwrap();
        assert_eq!(was.iter().map(|f| f.0.as_str()).collect::<Vec<_>>(), ["EFI/BOOT/BOOTAA64.EFI", "m1n1/boot.bin"]);
        assert!(was.iter().all(|f| f.1.len() == 64 && f.1.bytes().all(|c| c.is_ascii_hexdigit())));
        assert_ne!(was[0].1, was[1].1);
        fs::create_dir_all(t.join("EFI/Linux/bootc_composefs-ab")).unwrap();
        fs::write(t.join("EFI/Linux/bootc_composefs-ab/vmlinuz"), "k").unwrap();
        assert!(changed(&t, &was).is_empty());
        fs::write(t.join("m1n1/boot.bin"), "other").unwrap();
        fs::remove_file(t.join("EFI/BOOT/BOOTAA64.EFI")).unwrap();
        assert_eq!(changed(&t, &was), ["EFI/BOOT/BOOTAA64.EFI", "m1n1/boot.bin"]);
        fs::remove_dir_all(&t).unwrap();
    }

    #[test]
    fn stand_in() {
        let t = std::env::temp_dir().join(format!("bootc-method-bootctl-{}", std::process::id()));
        fs::create_dir_all(&t).unwrap();
        let (file, real) = (t.join("bootctl"), t.join("real"));
        fs::write(&real, "#!/bin/sh\necho \"$*\"\n").unwrap();
        fs::set_permissions(&real, fs::Permissions::from_mode(0o755)).unwrap();
        fs::write(&file, script(&real.to_string_lossy())).unwrap();
        let run = |args: &[&str]| {
            let o = Command::new("sh").arg(&file).args(args).output().unwrap();
            (o.status.code(), String::from_utf8_lossy(&o.stdout).trim().to_string())
        };
        assert_eq!(run(&["install", "--root", "/r", "--esp-path", "/boot", "--no-variables"]), (Some(0), "".into()));
        assert_eq!(run(&["--root=/r", "update"]), (Some(0), "".into()));
        assert_eq!(run(&["--version"]), (Some(0), "--version".into()));
        assert_eq!(run(&["status", "--esp-path=/boot"]), (Some(0), "status --esp-path=/boot".into()));
        assert_eq!(run(&["remove"]).0, Some(1));
        assert_eq!(run(&["random-seed"]).0, Some(1));
        assert_eq!(run(&["--esp-path", "/boot", "status"]).0, Some(1));
        fs::write(&file, script("")).unwrap();
        assert_eq!(run(&["--version"]).0, Some(1));
        assert_eq!(run(&["install"]).0, Some(0));
        fs::remove_dir_all(&t).unwrap();
    }
}
