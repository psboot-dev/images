//! Commands, mounts and the installer's platform steps.
use std::fs::{self, OpenOptions};
use std::io::Write;
use std::os::unix::fs::{FileTypeExt, OpenOptionsExt};
use std::path::Path;
use std::process::{Command, Stdio};

pub type Res<T = ()> = Result<T, String>;

pub fn out(line: &str) {
    println!("{line}");
}

pub fn log(msg: &str) {
    out(&format!("method: {msg}"));
}

pub fn ask(yes: bool, what: &str, word: &str) -> Res {
    if yes {
        return Ok(());
    }
    print!("{what} Type {word} to go on: ");
    let _ = std::io::stdout().flush();
    let mut answer = String::new();
    let _ = std::io::stdin().read_line(&mut answer);
    (answer.trim() == word).then_some(()).ok_or_else(|| "nothing written".into())
}

/// Runs cmd, then logs its output.
pub fn run(cmd: &str, args: &[&str]) -> Res {
    let o = Command::new(cmd).args(args).output().map_err(|e| format!("{cmd}: {e}"))?;
    String::from_utf8_lossy(&[o.stdout, o.stderr].concat()).lines().for_each(out);
    match o.status.success() {
        true => Ok(()),
        false => Err(format!("{cmd} {} failed ({})", args.join(" "), o.status)),
    }
}

pub fn ok(cmd: &str, args: &[&str]) -> bool {
    Command::new(cmd).args(args).stdout(Stdio::null()).stderr(Stdio::null()).status().is_ok_and(|s| s.success())
}

/// Runs cmd with its output going straight to ours, which the installer logs as it comes.
pub fn live(cmd: &str, args: &[&str]) -> Res {
    live_env(cmd, args, &[])
}

pub fn live_env(cmd: &str, args: &[&str], env: &[(&str, &str)]) -> Res {
    match Command::new(cmd).args(args).envs(env.iter().copied()).status() {
        Ok(s) if s.success() => Ok(()),
        Ok(s) => Err(format!("{cmd} {} failed ({s})", args.join(" "))),
        Err(e) => Err(format!("{cmd}: {e}")),
    }
}

/// Fails while anything on dev is mounted: O_EXCL on a block device.
pub fn unused(dev: &str) -> Res {
    let block = fs::metadata(dev).map_err(|_| format!("no {dev}"))?.file_type().is_block_device();
    let mut o = OpenOptions::new();
    o.read(true);
    if block {
        o.custom_flags(libc::O_EXCL);
    }
    o.open(dev).map(drop).map_err(|e| match e.raw_os_error() {
        Some(libc::EBUSY) => format!("{dev} is in use: something on it is mounted"),
        _ => format!("{dev}: {e}"),
    })
}

/// dev's file system and its label, as blkid finds them.
pub fn probe(dev: &str) -> Res<(String, String)> {
    let o = Command::new("blkid").args(["-p", "-o", "export", dev]).output().map_err(|e| format!("blkid: {e}"))?;
    let text = String::from_utf8_lossy(&o.stdout);
    let tag = |k: &str| text.lines().find_map(|l| l.strip_prefix(k)?.strip_prefix('=')).map(String::from);
    let kind = tag("TYPE").ok_or_else(|| format!("{dev}: no file system"))?;
    Ok((kind, tag("LABEL").unwrap_or_default()))
}

/// Runs f with dev mounted on a new directory in /run.
pub fn with_mounted(dev: &str, f: impl FnOnce(&Path) -> Res) -> Res {
    with_mounted_as(dev, &[], f)
}

/// [`with_mounted`] with mount's options, such as `-o ro`.
pub fn with_mounted_as(dev: &str, opts: &[&str], f: impl FnOnce(&Path) -> Res) -> Res {
    static N: std::sync::atomic::AtomicU32 = std::sync::atomic::AtomicU32::new(0);
    let n = N.fetch_add(1, std::sync::atomic::Ordering::Relaxed);
    let m = Path::new("/run").join(format!("method.{}.{n}", std::process::id()));
    fs::create_dir_all("/run").and_then(|_| fs::create_dir(&m)).map_err(|e| format!("{}: {e}", m.display()))?;
    let dir = m.to_string_lossy().into_owned();
    let r = run("mount", &[opts, &[dev, &dir]].concat()).and_then(|_| {
        let r = f(&m);
        r.and(run("umount", &[&dir]))
    });
    let _ = fs::remove_dir(&m);
    r
}

/// The installer's step for what the method cannot do itself (the method contract's METHOD_PLATFORM); none
/// where it names none.
pub fn platform(step: &[&str]) -> Res {
    match std::env::var("METHOD_PLATFORM") {
        Ok(p) if !p.is_empty() => live(&p, step),
        _ => Ok(()),
    }
}
