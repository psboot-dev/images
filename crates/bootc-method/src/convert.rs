//! A root converted in place, on the devices the installer names: ext4 to btrfs (btrfs-convert), ostree to
//! composefs (the image installed beside the old install, whose /var and changes to /etc come along, as do the
//! kernel arguments added to an ostree install, with an ESP the platform makes after the root when there is none),
//! or both. The old install stays in /ps5-ostree, ext4's copy in ext2_saved, until `--finish`. Runs in the runtime,
//! which has the tools.
use crate::bootc::{self, Backend, EFI_MOUNT, EXT4, Filesystem, Install, TARGET, image_ref};
use crate::sys::{Res, ask, live, log, ok, out, platform_program, probe, run, unused, with_mounted, with_mounted_as};
use std::fs::{self, File};
use std::io;
use std::os::fd::AsRawFd;
use std::os::unix::fs::MetadataExt;
use std::path::{Component, Path, PathBuf};
use std::process::Command;
use std::time::SystemTime;

const SAVED: &str = "ext2_saved";
/// In [`old_dir`], beside the old install: its /etc changes are in the new deployment ([`carry_etc_once`]).
const ETC_CARRIED: &str = ".convert-etc-carried";
/// Top-level entries that are not the new install's.
const KEEP: [&str; 6] = ["ps5-ostree", "ps5-composefs", "ps5-ostree.tmp", "ps5-composefs.tmp", SAVED, "lost+found"];

/// Where the old install waits while the new one is tried.
fn old_dir(b: Backend) -> &'static str {
    match b {
        Backend::Ostree => "ps5-ostree",
        Backend::Composefs => "ps5-composefs",
    }
}

/// Where the old install is moved to: it takes [`old_dir`]'s name once all of it is there.
fn moving_dir(b: Backend) -> &'static str {
    match b {
        Backend::Ostree => "ps5-ostree.tmp",
        Backend::Composefs => "ps5-composefs.tmp",
    }
}

fn other(b: Backend) -> Backend {
    match b {
        Backend::Ostree => Backend::Composefs,
        Backend::Composefs => Backend::Ostree,
    }
}

/// The old install's default deployment.
struct Old {
    /// Relative to its root: ostree/deploy/<stateroot>/deploy/<checksum>.<serial>, or state/deploy/<id>.
    deploy: PathBuf,
    /// Its /var, relative to its root.
    var: PathBuf,
    image: Option<String>,
    options: String,
    packages: String,
    /// The kernel arguments that were added to it ([`added_args`]), or why they cannot be told.
    added: Res<Vec<String>>,
}

fn err(p: &Path) -> impl Fn(io::Error) -> String + '_ {
    move |e| format!("{}: {e}", p.display())
}

fn old_install(root: &Path, b: Backend, entries: &[Entry]) -> Res<Old> {
    match b {
        Backend::Ostree => ostree_install(root),
        Backend::Composefs => composefs_install(root, entries),
    }
}

/// A composefs boot entry on the ESP: its sort-key, and the deployment its options name.
type Entry = (Option<String>, String);

/// The deployment a composefs entry's options name, as state/deploy has it: `composefs=<id>` or
/// `composefs.digest=<algorithm>:<id>`.
fn composefs_id(options: &str) -> Option<String> {
    options.split_whitespace().find_map(|a| match a.split_once('=')? {
        ("composefs" | "composefs.digest", d) => d.trim_start_matches('?').rsplit(':').next().map(String::from),
        _ => None,
    })
}

/// The composefs entries in `dir`, an ESP's loader/entries.
fn composefs_entries(dir: &Path) -> Vec<Entry> {
    let mut v = vec![];
    let files = fs::read_dir(dir).into_iter().flatten().flatten().map(|e| e.path());
    for f in files.filter(|f| f.extension().is_some_and(|x| x == "conf")) {
        let text = fs::read_to_string(f).unwrap_or_default();
        let field = |k: &str| text.lines().find_map(|l| l.strip_prefix(k).map(|v| v.trim().to_string()));
        if let Some(id) = field("options ").as_deref().and_then(composefs_id) {
            v.push((field("sort-key "), id));
        }
    }
    v
}

/// The composefs entries on `esp`, which say which deployment is started by default.
fn esp_entries(esp: &str) -> Vec<Entry> {
    let mut v = vec![];
    let read = with_mounted_as(esp, &["-o", "ro"], |m| {
        v = composefs_entries(&m.join("loader/entries"));
        Ok(())
    });
    if read.is_err() || v.is_empty() {
        log(&format!("{esp}: no composefs boot entry read there: the old install's newest deployment is taken"));
    }
    v
}

/// Of `deployments`, state/deploy's with the time each was made, the one started by default: the loader's first
/// entry is the one with the lowest sort-key, and one with a sort-key is before one without. A deployment no entry
/// names (an upgrade not started yet) is not it. The newest among equals, and where no entry names any.
fn default_deployment(mut deployments: Vec<(String, SystemTime)>, entries: &[Entry]) -> Option<String> {
    let rank = |id: &str| entries.iter().filter(|e| e.1 == id).map(|e| (e.0.is_none(), e.0.as_deref())).min();
    if deployments.iter().any(|d| rank(&d.0).is_some()) {
        deployments.retain(|d| rank(&d.0).is_some());
    }
    deployments.into_iter().min_by(|a, b| rank(&a.0).cmp(&rank(&b.0)).then(b.1.cmp(&a.1))).map(|d| d.0)
}

/// The highest version BLS entry's deployment, as ostree boots by default.
fn ostree_install(root: &Path) -> Res<Old> {
    let dir = root.join("boot/loader/entries");
    let mut best: Option<(u64, String)> = None;
    for e in fs::read_dir(&dir).map_err(err(&dir))?.flatten() {
        let text = fs::read_to_string(e.path()).unwrap_or_default();
        let field = |k: &str| text.lines().find_map(|l| l.strip_prefix(k).map(|v| v.trim().to_string()));
        let (Some(v), Some(o)) = (field("version "), field("options ")) else { continue };
        let v = v.parse().unwrap_or(0);
        if best.as_ref().is_none_or(|b| v > b.0) {
            best = Some((v, o));
        }
    }
    let options = best.ok_or_else(|| format!("no ostree boot entries in {}", dir.display()))?.1;
    let link = options
        .split_whitespace()
        .find_map(|a| a.strip_prefix("ostree="))
        .ok_or_else(|| format!("no ostree= in the default entry: {options}"))?;
    let root = fs::canonicalize(root).map_err(err(root))?;
    let at = root.join(link.trim_start_matches('/'));
    let deploy = fs::canonicalize(&at).map_err(err(&at))?;
    let deploy = deploy.strip_prefix(&root).map_err(|_| format!("{link} leads out of the root"))?.to_path_buf();
    let stateroot = match deploy.iter().map(|c| c.to_string_lossy()).collect::<Vec<_>>()[..] {
        [ref o, ref d, ref s, ref d2, _] if o == "ostree" && d == "deploy" && d2 == "deploy" => s.to_string(),
        _ => return Err(format!("{} is not an ostree deployment", deploy.display())),
    };
    let mut o = root.join(&deploy).into_os_string();
    o.push(".origin");
    let origin = fs::read_to_string(&o).unwrap_or_default();
    let packages = origin
        .lines()
        .filter(|l| l.starts_with("requested=") || l.starts_with("remove=") || l.starts_with("override-"))
        .collect::<Vec<_>>()
        .join(" ");
    let var = Path::new("ostree/deploy").join(stateroot).join("var");
    let added = image_args(&root.join(&deploy)).and_then(|image| added_args(&options, &image));
    Ok(Old { deploy, var, image: image_ref(&origin), options, packages, added })
}

/// The strings of the TOML array `key = [...]` in `t`, none where it has no such key; an error where it is not an
/// array of plain strings (one with an escape is bootc's to read).
fn toml_strings(t: &str, key: &str) -> Res<Vec<String>> {
    let Some(at) = t.lines().position(|l| l.split('=').next().is_some_and(|k| k.trim() == key)) else {
        return Ok(vec![]);
    };
    let rest = t.lines().skip(at).collect::<Vec<_>>().join("\n");
    let bad = || format!("{key} is not an array of plain strings");
    let array = rest.split_once('=').and_then(|(_, v)| v.trim_start().strip_prefix('[')).ok_or_else(bad)?;
    let (mut c, mut out) = (array.chars(), vec![]);
    loop {
        match c.next().ok_or_else(bad)? {
            ']' => return Ok(out),
            '#' => drop(c.by_ref().find(|&x| x == '\n')),
            q @ ('"' | '\'') => {
                let s: String = c.by_ref().take_while(|&x| x != q).collect();
                if q == '"' && s.contains('\\') {
                    return Err(bad());
                }
                out.push(s);
            }
            x if x == ',' || x.is_whitespace() => {}
            _ => return Err(bad()),
        }
    }
}

/// The kernel arguments the image of the deployment at `dep` sets on this machine: its kargs.d's and its install
/// configuration's.
fn image_args(dep: &Path) -> Res<Vec<String>> {
    if !dep.join("usr/lib").is_dir() {
        return Err(format!("{} has no /usr/lib to read its image's from", dep.display()));
    }
    let mut args = vec![];
    for dir in ["usr/lib/bootc/kargs.d", "usr/lib/bootc/install"] {
        let files = fs::read_dir(dep.join(dir)).into_iter().flatten().flatten().map(|e| e.path());
        for f in files.filter(|f| f.extension().is_some_and(|x| x == "toml")) {
            let t = fs::read_to_string(&f).map_err(err(&f))?;
            let read = |key| toml_strings(&t, key).map_err(|e| format!("{}: {e}", f.display()));
            let arches = read("match-architectures")?;
            if arches.is_empty() || arches.iter().any(|a| a == std::env::consts::ARCH) {
                args.extend(read("kargs")?);
            }
        }
    }
    Ok(args)
}

/// What of `options`, the old install's default entry's, is neither the install's (the root, how it is mounted,
/// ostree's deployment) nor of `image`, its image's: added by hand, or by a tool of the system's.
fn added_args(options: &str, image: &[String]) -> Res<Vec<String>> {
    if options.contains(['"', '\'']) {
        return Err("one of its arguments is quoted".into());
    }
    let installs = |a: &str| a == "rw" || ["root=", "rootflags=", "ostree="].iter().any(|p| a.starts_with(p));
    let mut added: Vec<String> = vec![];
    for a in options.split_whitespace().filter(|a| !installs(a) && !image.iter().any(|i| i == a)) {
        if !added.iter().any(|x| x == a) {
            added.push(a.into());
        }
    }
    Ok(added)
}

/// The deployment in state/deploy that `entries`, the ESP's, start by default ([`default_deployment`]).
fn composefs_install(root: &Path, entries: &[Entry]) -> Res<Old> {
    let dir = root.join("state/deploy");
    let mut all = vec![];
    for e in fs::read_dir(&dir).map_err(err(&dir))?.flatten().filter(|e| e.path().is_dir()) {
        let t = e.metadata().and_then(|m| m.modified()).unwrap_or(std::time::UNIX_EPOCH);
        all.push((e.file_name().to_string_lossy().into_owned(), t));
    }
    let id = default_deployment(all, entries).ok_or_else(|| format!("no deployment in {}", dir.display()))?;
    let deploy = Path::new("state/deploy").join(&id);
    let origin = fs::read_to_string(root.join(&deploy).join(format!("{id}.origin"))).unwrap_or_default();
    // composefs writes `key = value`.
    let origin: String = origin
        .lines()
        .map(|l| match l.split_once('=') {
            Some((k, v)) => format!("{}={}\n", k.trim(), v.trim()),
            None => format!("{l}\n"),
        })
        .collect();
    let var = PathBuf::from("state/os/default/var");
    // Its image's own arguments are in the image, which is not mounted here.
    let added = Err("a composefs install's cannot be told from its image's here".into());
    Ok(Old { deploy, var, image: image_ref(&origin), options: String::new(), packages: String::new(), added })
}

/// What changed in old, a deployment's /etc, against base, its /usr/etc:
/// what to copy and what to delete, relative to both.
fn etc_changes(old: &Path, base: &Path) -> io::Result<(Vec<PathBuf>, Vec<PathBuf>)> {
    let (mut copy, mut delete) = (vec![], vec![]);
    let mut dirs = vec![PathBuf::new()];
    while let Some(rel) = dirs.pop() {
        let mut names: Vec<_> = fs::read_dir(old.join(&rel))?.flatten().map(|e| e.file_name()).collect();
        names.sort();
        for n in names {
            let r = rel.join(&n);
            let om = fs::symlink_metadata(old.join(&r))?;
            match fs::symlink_metadata(base.join(&r)) {
                Ok(bm) if om.is_dir() && bm.is_dir() => dirs.push(r),
                Ok(bm) if same(&old.join(&r), &om, &base.join(&r), &bm) => {}
                _ => copy.push(r),
            }
        }
        for e in fs::read_dir(base.join(&rel))?.flatten() {
            let r = rel.join(e.file_name());
            if fs::symlink_metadata(old.join(&r)).is_err() {
                delete.push(r);
            }
        }
    }
    delete.sort();
    Ok((copy, delete))
}

fn same(a: &Path, am: &fs::Metadata, b: &Path, bm: &fs::Metadata) -> bool {
    if (am.mode(), am.uid(), am.gid()) != (bm.mode(), bm.uid(), bm.gid()) {
        return false;
    }
    if am.is_symlink() {
        return fs::read_link(a).ok() == fs::read_link(b).ok();
    }
    am.is_file() && am.len() == bm.len() && fs::read(a).ok() == fs::read(b).ok()
}

/// Applies to new, the new deployment's /etc, what old, the old one's /etc, changed against base, its /usr/etc.
fn carry_etc(old: &Path, base: &Path, new: &Path) -> Res {
    let (copy, delete) = etc_changes(old, base).map_err(|e| format!("/etc changes: {e}"))?;
    log(&format!("/etc: {} changed or added, {} deleted", copy.len(), delete.len()));
    let rm = |p: &Path| match fs::symlink_metadata(p) {
        Ok(m) if m.is_dir() => fs::remove_dir_all(p).map_err(err(p)),
        Ok(_) => fs::remove_file(p).map_err(err(p)),
        Err(_) => Ok(()),
    };
    for d in &delete {
        out(&format!("  deleted: /etc/{}", d.display()));
        rm(&new.join(d))?;
    }
    for c in &copy {
        out(&format!("  copied: /etc/{}", c.display()));
        let (src, dst) = (fs::symlink_metadata(old.join(c)), fs::symlink_metadata(new.join(c)));
        if let (Ok(s), Ok(d)) = (src, dst)
            && (s.is_dir() != d.is_dir() || !s.is_dir())
        {
            rm(&new.join(c))?;
        }
    }
    // GNU cp keeps owners, modes and xattrs (SELinux labels).
    for chunk in copy.chunks(200) {
        let o = Command::new("cp")
            .args(["-a", "--parents", "-t"])
            .arg(new)
            .arg("--")
            .args(chunk)
            .current_dir(old)
            .output()
            .map_err(|e| format!("cp: {e}"))?;
        String::from_utf8_lossy(&o.stderr).lines().for_each(out);
        if !o.status.success() {
            return Err(format!("copying /etc changes failed ({})", o.status));
        }
    }
    Ok(())
}

/// [`carry_etc`], once: `done`, a file made when it is through, says so to a later run, which leaves the new /etc as
/// the user has it by then.
fn carry_etc_once(done: &Path, old: &Path, base: &Path, new: &Path) -> Res {
    if done.exists() {
        log("/etc: the old install's changes came along in an earlier run; not again");
        return Ok(());
    }
    carry_etc(old, base, new)?;
    // What was copied is on the disk before the file that says so.
    let dir = File::open(new).map_err(err(new))?;
    if unsafe { libc::syncfs(dir.as_raw_fd()) } != 0 {
        return Err(format!("{}: {}", new.display(), io::Error::last_os_error()));
    }
    File::create(done).map(drop).map_err(err(done))
}

const FS_IOC_GETFLAGS: libc::Ioctl = 0x8008_6601u32 as _;
const FS_IOC_SETFLAGS: libc::Ioctl = 0x4008_6602u32 as _;
const FS_IMMUTABLE_FL: i32 = 0x10;

/// chattr -i.
fn mutable(p: &Path) -> Res {
    let f = File::open(p).map_err(err(p))?;
    let mut flags: i32 = 0;
    if unsafe { libc::ioctl(f.as_raw_fd(), FS_IOC_GETFLAGS, &mut flags) } != 0 || flags & FS_IMMUTABLE_FL == 0 {
        return Ok(());
    }
    flags &= !FS_IMMUTABLE_FL;
    match unsafe { libc::ioctl(f.as_raw_fd(), FS_IOC_SETFLAGS, &flags) } {
        0 => Ok(()),
        _ => Err(format!("{}: {}", p.display(), io::Error::last_os_error())),
    }
}

/// Top-level entries but [`KEEP`].
fn new_entries(root: &Path) -> Res<Vec<PathBuf>> {
    let rd = fs::read_dir(root).map_err(err(root))?;
    Ok(rd.flatten().filter(|e| !KEEP.iter().any(|k| e.file_name() == *k)).map(|e| e.path()).collect())
}

/// The old install of `from`, at the top of `t`, moved into [`old_dir`] by way of [`moving_dir`], which a run that
/// stopped half way leaves: what is at the top then is still the old install's, and follows the rest.
fn move_old(t: &Path, from: Backend) -> Res {
    let (moving, old_root) = (t.join(moving_dir(from)), t.join(old_dir(from)));
    mutable(t)?;
    if !moving.is_dir() {
        fs::create_dir(&moving).map_err(err(&moving))?;
    }
    for e in new_entries(t)? {
        let to = moving.join(e.file_name().unwrap());
        fs::rename(&e, &to).map_err(err(&e))?;
    }
    fs::rename(&moving, &old_root).map_err(err(&moving))?;
    log(&format!("the old install is in /{} now", old_dir(from)));
    Ok(())
}

/// A move of the old install that an earlier run did not finish, finished.
fn resume_move(m: &Path) -> Res {
    for b in Backend::ALL.into_iter().filter(|&b| m.join(moving_dir(b)).is_dir()) {
        log(&format!("an earlier convert stopped while it moved the old install to /{}: going on", old_dir(b)));
        move_old(m, b)?;
    }
    Ok(())
}

fn remove(p: &Path) -> Res {
    let m = fs::symlink_metadata(p).map_err(err(p))?;
    if m.is_dir() { fs::remove_dir_all(p) } else { fs::remove_file(p) }.map_err(err(p))
}

fn subdirs(d: PathBuf) -> impl Iterator<Item = PathBuf> {
    fs::read_dir(d).into_iter().flatten().flatten().map(|e| e.path()).filter(|p| p.is_dir())
}

/// root's ostree/deploy/<stateroot>/deploy/<deployment>.
fn ostree_deployments(root: &Path) -> impl Iterator<Item = PathBuf> {
    subdirs(root.join("ostree/deploy")).flat_map(|s| subdirs(s.join("deploy")))
}

/// chattr -i on root and its ostree deployments, which ostree makes immutable.
fn unlock_ostree(root: &Path) -> Res {
    mutable(root)?;
    ostree_deployments(root).try_for_each(|d| mutable(&d))
}

/// The new install's deployment, if bootc got that far: in state/deploy, or ostree/deploy/<stateroot>/deploy.
fn deployment(root: &Path, b: Backend) -> Option<PathBuf> {
    match b {
        Backend::Composefs => subdirs(root.join("state/deploy")).next(),
        Backend::Ostree => ostree_deployments(root).next(),
    }
}

/// The new install's /var, beside its deployment dep.
fn var_of(root: &Path, dep: &Path, b: Backend) -> PathBuf {
    match b {
        Backend::Composefs => root.join("state/os/default/var"),
        // ostree/deploy/<stateroot>/deploy/<deployment>
        Backend::Ostree => dep.parent().and_then(Path::parent).unwrap_or(root).join("var"),
    }
}

/// The installer's devices: the root, and the ESP for composefs (it may hold the platform's loader).
pub struct Drive {
    pub root: String,
    pub esp: String,
    /// The ESP holds nothing to keep: a composefs install makes its file system.
    pub format_esp: bool,
    /// There is no ESP yet: the root shrinks to this many sectors for the one the platform makes after it.
    pub shrink_for_esp: Option<u64>,
    /// The user's command for convert on this drive, for the hints.
    pub again: String,
}

/// What `convert` is asked for: None keeps what the root has.
pub struct Want {
    pub fs: Option<&'static Filesystem>,
    pub backend: Option<Backend>,
    pub image: Option<String>,
    /// The OCI image layout image is installed from ([`bootc::oci_dir`]).
    pub source: Option<String>,
}

/// The root's backend, and the old install's when a conversion is half way (it waits in [`old_dir`]).
fn backend_of(root: &str) -> Res<(Backend, Option<Backend>)> {
    let mut r = Err(format!("{root} holds neither an ostree nor a composefs install"));
    with_mounted_as(root, &["-o", "ro"], |m| {
        let half = Backend::ALL.into_iter().find(|&b| m.join(old_dir(b)).is_dir());
        r = match (half, m.join("ostree/deploy").is_dir(), m.join("state/deploy").is_dir()) {
            (Some(b), _, _) => Ok((b, Some(b))),
            (_, true, _) => Ok((Backend::Ostree, None)),
            (_, _, true) => Ok((Backend::Composefs, None)),
            _ => return Ok(()),
        };
        Ok(())
    })?;
    r
}

/// What the root has now.
struct Now {
    fs: &'static str,
    /// Its install's backend; half way, the old install's.
    backend: Backend,
    /// Half way to the other backend: the old install waits in [`old_dir`].
    half_way: bool,
    /// btrfs-convert's copy of the ext4 it was.
    saved: bool,
    /// An ESP for composefs: the M.2 SSD's, the USB drive's FAT.
    esp: bool,
}

#[derive(Debug, PartialEq)]
enum FsStep {
    /// btrfs-convert.
    ToBtrfs,
    /// btrfs-convert -r: the ext4 in ext2_saved, without what was written since.
    BackToExt4,
}

#[derive(Debug, PartialEq)]
struct Plan {
    fs: Option<FsStep>,
    /// The backend to install beside the old install.
    backend: Option<Backend>,
    /// The root gives its last GiB for an ESP.
    shrink: bool,
}

/// Whether fs on backend is in reach of now in place, and how.
fn plan(now: &Now, fs: &str, backend: Backend) -> Res<Plan> {
    let (from, to) = (now.fs, fs);
    if now.half_way && backend == now.backend {
        return Err(format!(
            "the root is half way from {} to {}: --rollback goes back, or convert to {1} again",
            now.backend.name(),
            other(now.backend).name()
        ));
    }
    let fs = match (from, to) {
        _ if from == to => None,
        ("ext4", "btrfs") => Some(FsStep::ToBtrfs),
        ("btrfs", "ext4") if !now.saved => {
            return Err(format!(
                "btrfs -> ext4: only back to the ext4 btrfs-convert kept in {SAVED}, and there is none"
            ));
        }
        ("btrfs", "ext4") if now.half_way || backend != now.backend => {
            return Err("btrfs -> ext4: only on its own, the install as it was (--rollback first)".into());
        }
        ("btrfs", "ext4") => Some(FsStep::BackToExt4),
        _ => return Err(format!("{from} -> {to}: not in place (ext4 -> btrfs, and btrfs back to the ext4 it was)")),
    };
    let to_backend = (backend != now.backend || now.half_way).then_some(backend);
    if fs.is_none() && to_backend.is_none() {
        return Err(format!("the root is {from} on {} already: nothing to convert", now.backend.name()));
    }
    let shrink = to_backend == Some(Backend::Composefs) && !now.esp;
    if shrink && from != "ext4" && from != "btrfs" {
        return Err(format!("{from} cannot shrink for the ESP the composefs backend needs"));
    }
    if shrink && from == "btrfs" && now.saved {
        // Shrinking moves btrfs's data, ext4's copy in it included.
        return Err(format!("btrfs cannot shrink for the ESP while {SAVED} is kept: --finish the earlier conversion"));
    }
    Ok(Plan { fs, backend: to_backend, shrink })
}

pub fn start(d: &Drive, w: &Want, yes: bool) -> Res {
    let root = d.root.as_str();
    // Not the running system's: nothing on it may be mounted.
    unused(root)?;
    let (kind, _) = probe(root)?;
    let fs_now = Filesystem::named(&kind)?;
    let mut moving = false;
    with_mounted_as(root, &["-o", "ro"], |m| {
        moving = Backend::ALL.into_iter().any(|b| m.join(moving_dir(b)).is_dir());
        Ok(())
    })?;
    if moving {
        with_mounted(root, resume_move)?;
    }
    let (backend_now, half) = backend_of(root)?;
    let mut saved = false;
    with_mounted_as(root, &["-o", "ro"], |m| {
        saved = m.join(SAVED).is_dir();
        Ok(())
    })?;
    let esp = d.shrink_for_esp.is_none();
    let now = Now { fs: fs_now.name, backend: backend_now, half_way: half.is_some(), saved, esp };
    let fs = w.fs.unwrap_or(fs_now);
    let backend = w.backend.unwrap_or(if half.is_some() { other(backend_now) } else { backend_now });
    let p = plan(&now, fs.name, backend).map_err(|e| format!("{root}: {e}"))?;
    if p.backend.is_none() && w.source.is_some() {
        return Err("--source: only another backend installs an image".into());
    }
    let shrink = d.shrink_for_esp.filter(|_| p.shrink);
    let entries = match backend_now {
        Backend::Composefs if p.backend.is_some() => esp_entries(&d.esp),
        _ => vec![],
    };
    if shrink.is_some() {
        // The ESP after the root is the installer's to make: asked for before anything shrinks.
        platform_program().map_err(|e| format!("{e}: nothing would make the ESP"))?;
    }
    let (image, added) = match p.backend {
        Some(_) => {
            let mut old = None;
            with_mounted_as(root, &["-o", "ro"], |m| {
                let at = if half.is_some() { m.join(old_dir(backend_now)) } else { m.to_path_buf() };
                old = Some(old_install(&at, backend_now, &entries)?);
                Ok(())
            })?;
            let old = old.unwrap();
            let image = w.image.clone().or(old.image.clone()).ok_or("name the image to install")?;
            log(&format!("old install: /{} of {image}", old.deploy.display()));
            if !old.options.is_empty() {
                log(&format!("its arguments: {}", old.options));
            }
            if !old.packages.is_empty() {
                log(&format!("NOT carried over, the old install's package changes: {}", old.packages));
            }
            let added = old.added.unwrap_or_else(|e| {
                log(&format!("NOT carried over: kernel arguments added by hand ({e})"));
                vec![]
            });
            if !added.is_empty() {
                log(&format!("carried over, the kernel arguments added to it: {}", added.join(" ")));
            }
            (Some(image), added)
        }
        None => (None, vec![]),
    };
    let mut what = vec![];
    if let Some(s) = shrink {
        what.push(format!("shrinks {root} to {} MiB for an ESP on {}", s >> 11, d.esp));
    }
    match p.fs {
        Some(FsStep::ToBtrfs) => what.push(format!("makes {root} btrfs (ext4's copy stays in {SAVED} until --finish)")),
        Some(FsStep::BackToExt4) => {
            what.push(format!("puts back the ext4 in {SAVED} on {root}, LOSING what was written since btrfs-convert"))
        }
        None => {}
    }
    if let (Some(i), Some(b)) = (&image, p.backend) {
        let old = old_dir(backend_now);
        let from = w.source.as_ref().map_or(String::new(), |s| format!(" from {s}"));
        what.push(format!(
            "installs {i}{from} on {} beside the old install, which stays in /{old} until --finish",
            b.name()
        ));
        if !added.is_empty() {
            what.push(format!("gives it the kernel arguments added to the old install ({})", added.join(" ")));
        }
    }
    ask(yes, &format!("This {}.", what.join(", ")), "CONVERT")?;

    if let Some(sectors) = shrink {
        if fs_now.name == EXT4.name {
            // Whatever it fixes: the check after it must find nothing.
            let _ = live("e2fsck", &["-f", "-y", root]);
            live("e2fsck", &["-f", "-n", root])?;
            log(&format!("shrinking {root}'s ext4 to {} MiB", sectors >> 11));
            live("resize2fs", &[root, &format!("{}K", sectors / 2)])?;
        } else {
            log(&format!("shrinking {root}'s btrfs to {} MiB", sectors >> 11));
            with_mounted(root, |m| {
                live("btrfs", &["filesystem", "resize", &(sectors * 512).to_string(), &m.to_string_lossy()])
            })?;
        }
        // The platform's: the partition table, and the kernel told.
        live(&platform_program()?, &["esp"])?;
    }
    match p.fs {
        Some(FsStep::ToBtrfs) => {
            log(&format!("converting {root} to btrfs; ext4's copy stays in {SAVED} until --finish"));
            // ext4's label and UUID: the entries that stay name the root by them.
            live("btrfs-convert", &["-L", "--uuid", "copy", root])?;
        }
        Some(FsStep::BackToExt4) => {
            log(&format!("putting back {root}'s ext4 from {SAVED}"));
            live("btrfs-convert", &["-r", root])?;
        }
        None => {}
    }
    ok("udevadm", &["settle", "--timeout=10"]);
    let (Some(image), Some(to)) = (image, p.backend) else {
        unsafe { libc::sync() };
        log(&format!("done: the same install, now on {}", fs.name));
        return Ok(());
    };
    if to == Backend::Composefs && fs.name == EXT4.name {
        // composefs wants fs-verity.
        live("tune2fs", &["-O", "verity", root])?;
    }
    let source = w.source.as_deref();
    let args: Vec<String> = added.into_iter().flat_map(|a| ["--karg".into(), a]).collect();
    let b =
        Beside { image: &image, source, root, esp: &d.esp, fs, from: backend_now, to, entries: &entries, args: &args };
    beside(&b, d.format_esp)?;
    if to == Backend::Composefs && !d.format_esp {
        // bootctl put systemd-boot on an ESP that is the platform's loader's too: the new install's tree, for it.
        bootc::mount_deployment("/deployment")?;
        bootc::write_tree("/deployment")?;
    }
    unsafe { libc::sync() };
    log(&format!("done: start Linux from it; when it works: {} --finish", d.again));
    log(&format!("if it does not: {} --rollback, from the other drive", d.again));
    Ok(())
}

struct Beside<'a> {
    image: &'a str,
    source: Option<&'a str>,
    root: &'a str,
    esp: &'a str,
    fs: &'static Filesystem,
    from: Backend,
    to: Backend,
    /// The old install's boot entries, where they are on the ESP.
    entries: &'a [Entry],
    /// More for bootc install: the kernel arguments that come along.
    args: &'a [String],
}

/// The install beside the old one, whose /etc changes and /var come along; each step skipped when done.
fn beside(b: &Beside, fresh_esp: bool) -> Res {
    bootc::mount_target(b.root, b.fs)?;
    let t = Path::new(TARGET);
    let old_name = old_dir(b.from);
    let old_root = t.join(old_name);
    if !old_root.exists() {
        move_old(t, b.from)?;
    }
    let old = old_install(&old_root, b.from, b.entries)?;

    if deployment(t, b.to).is_none_or(|d| !d.join("etc").is_dir()) {
        // A run that stopped in bootc install: start that over.
        let _ = fs::remove_file(old_root.join(ETC_CARRIED));
        unlock_ostree(t)?;
        for e in new_entries(t)? {
            remove(&e)?;
        }
        if fresh_esp && b.to == Backend::Composefs {
            bootc::mkfs_esp(b.esp)?;
        }
        // bootc wants an empty root: directories that are mount points pass.
        let hide: Vec<PathBuf> = KEEP.iter().map(|n| t.join(n)).filter(|p| p.is_dir()).collect();
        for h in &hide {
            run("mount", &["-t", "tmpfs", "-o", "size=1M,mode=0700", "tmpfs", &h.to_string_lossy()])?;
        }
        let i = Install {
            image: b.image,
            source: b.source,
            part: b.root,
            esp: Some(b.esp),
            shared_esp: None,
            fs: b.fs,
            backend: b.to,
            args: b.args,
        };
        let d = bootc::deploy(&i);
        for h in &hide {
            let _ = Command::new("umount").arg(h).status();
        }
        d?;
        // bootc leaves it read-only.
        run("mount", &["-o", "remount,rw", TARGET])?;
        if b.to == Backend::Ostree {
            // boot-efi.mount's mount point: /boot is read-only once booted.
            fs::create_dir_all(t.join(EFI_MOUNT)).map_err(|e| format!("{EFI_MOUNT}: {e}"))?;
        }
    }
    let dep = deployment(t, b.to).ok_or("bootc made no deployment")?;

    let od = old_root.join(&old.deploy);
    // What /etc changed against: ostree keeps it in /usr/etc; composefs's is in its image, which is the new
    // deployment's when both are the same image.
    let base = match b.from {
        Backend::Ostree => od.join("usr/etc"),
        Backend::Composefs => {
            log(
                "/etc: changes against the new install's image; a newer image than the old install's counts its own changes too",
            );
            dep.join("usr/etc")
        }
    };
    carry_etc_once(&old_root.join(ETC_CARRIED), &od.join("etc"), &base, &dep.join("etc"))?;

    let old_var = old_root.join(&old.var);
    let new_var = var_of(t, &dep, b.to);
    if old_var.is_dir() {
        if new_var.exists() {
            let image_var = new_var.with_file_name("var.image");
            fs::rename(&new_var, &image_var).map_err(err(&new_var))?;
            mutable(&image_var)?;
            fs::remove_dir_all(&image_var).map_err(err(&image_var))?;
        }
        fs::rename(&old_var, &new_var).map_err(err(&old_var))?;
        log("/var: the old install's, moved");
    }
    Ok(())
}

/// The root mounted, for f, with the backend whose old install waits there, if any.
fn with_root(root: &str, f: impl FnOnce(&Path, Option<Backend>) -> Res) -> Res {
    unused(root)?;
    with_mounted(root, |m| {
        resume_move(m)?;
        let half = Backend::ALL.into_iter().find(|&b| m.join(old_dir(b)).is_dir());
        if half.is_none() && !m.join(SAVED).is_dir() {
            return Err(format!("{root} has no old install and no {SAVED}: nothing converted"));
        }
        f(m, half)
    })
}

/// Back to the old install; the file system stays (btrfs -> ext4 is a convert of its own).
pub fn rollback(d: &Drive, yes: bool) -> Res {
    let mut dropped = None;
    with_root(&d.root, |m, half| {
        let Some(from) = half else {
            return Err("no old install waits there: --filesystem ext4 brings back ext4".into());
        };
        let old_root = m.join(old_dir(from));
        let old = old_install(&old_root, from, &[])?;
        let to = other(from);
        dropped = Some(to);
        ask(
            yes,
            &format!("This deletes the {} install and puts the old {} one back.", to.name(), from.name()),
            "ROLLBACK",
        )?;
        put_back(m, from, &old)?;
        unsafe { libc::sync() };
        log(&format!("the old {} install is back", from.name()));
        Ok(())
    })?;
    if dropped == Some(Backend::Composefs) {
        drop_composefs_boot(&d.esp)?;
    }
    Ok(())
}

/// The new install deleted, and old, from's install waiting in [`old_dir`], moved back with its /var.
fn put_back(m: &Path, from: Backend, old: &Old) -> Res {
    let (old_root, to) = (m.join(old_dir(from)), other(from));
    let old_var = old_root.join(&old.var);
    if let Some(dep) = deployment(m, to) {
        let new_var = var_of(m, &dep, to);
        if !old_var.exists() && new_var.is_dir() {
            fs::rename(&new_var, &old_var).map_err(err(&new_var))?;
        }
    }
    unlock_ostree(m)?;
    for e in new_entries(m)? {
        remove(&e)?;
    }
    let _ = fs::remove_file(old_root.join(ETC_CARRIED));
    for e in fs::read_dir(&old_root).map_err(err(&old_root))?.flatten() {
        fs::rename(e.path(), m.join(e.file_name())).map_err(err(&e.path()))?;
    }
    fs::remove_dir(&old_root).map_err(err(&old_root))
}

pub fn finish(d: &Drive, yes: bool) -> Res {
    let mut from = None;
    with_root(&d.root, |m, half| {
        from = half;
        if let Some(from) = half {
            let old_root = m.join(old_dir(from));
            if deployment(m, other(from)).is_none() {
                return Err(format!("no {} deployment: run convert first", other(from).name()));
            }
            let old = old_install(&old_root, from, &[])?;
            if old_root.join(&old.var).is_dir() {
                return Err(format!("{} is still there: run convert again to move /var", old.var.display()));
            }
        }
        ask(yes, "This deletes the old install and ext4's copy, where there are, for good.", "DELETE")?;
        if let Some(from) = half {
            let old_root = m.join(old_dir(from));
            unlock_ostree(&old_root)?;
            fs::remove_dir_all(&old_root).map_err(err(&old_root))?;
        }
        if m.join(SAVED).is_dir() {
            run("btrfs", &["subvolume", "delete", &m.join(SAVED).to_string_lossy()])?;
        }
        log("the old install and ext4's copy are gone");
        Ok(())
    })?;
    if from == Some(Backend::Composefs) {
        drop_composefs_boot(&d.esp)?;
    }
    Ok(())
}

/// An entry's linux or initrd file, if it stays inside the ESP at m.
fn esp_file(m: &Path, f: &str) -> Option<PathBuf> {
    let rel = Path::new(f.trim().trim_start_matches('/'));
    rel.components().all(|c| matches!(c, Component::Normal(_) | Component::CurDir)).then(|| m.join(rel))
}

/// The composefs install's entries on the ESP and the kernels they name; the root's own entries are the
/// ones booted now.
fn drop_composefs_boot(esp: &str) -> Res {
    with_mounted(esp, |m| {
        for e in fs::read_dir(m.join("loader/entries")).into_iter().flatten().flatten() {
            let text = fs::read_to_string(e.path()).unwrap_or_default();
            let composefs = |w: &str| w.starts_with("composefs=") || w.starts_with("composefs.digest=");
            if !text.lines().any(|l| l.strip_prefix("options ").is_some_and(|o| o.split_whitespace().any(composefs))) {
                continue;
            }
            for l in text.lines() {
                let Some(("linux" | "initrd", f)) = l.split_once(char::is_whitespace) else { continue };
                if let Some(f) = esp_file(m, f).filter(|f| f.is_file()) {
                    remove(&f)?;
                    // Its directory, when that held only its kernel.
                    if let Some(d) = f.parent().filter(|d| *d != m) {
                        let _ = fs::remove_dir(d);
                    }
                }
            }
            remove(&e.path())?;
        }
        for e in fs::read_dir(m.join("EFI/Linux")).into_iter().flatten().flatten() {
            if e.file_name().to_string_lossy().starts_with("bootc_composefs-") {
                remove(&e.path())?;
            }
        }
        log(&format!("{esp}: the composefs install's kernels and entries are gone"));
        Ok(())
    })
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn plans() {
        use Backend::{Composefs, Ostree};
        let now = |fs, backend, half_way, saved, esp| Now { fs, backend, half_way, saved, esp };
        let ok = |fs, backend, shrink| Ok(Plan { fs, backend, shrink });
        let ext4_ostree = now("ext4", Ostree, false, false, false);
        assert_eq!(plan(&ext4_ostree, "btrfs", Composefs), ok(Some(FsStep::ToBtrfs), Some(Composefs), true));
        assert_eq!(plan(&ext4_ostree, "btrfs", Ostree), ok(Some(FsStep::ToBtrfs), None, false));
        assert_eq!(plan(&ext4_ostree, "ext4", Composefs), ok(None, Some(Composefs), true));
        assert!(plan(&ext4_ostree, "ext4", Ostree).unwrap_err().contains("nothing to convert"));
        assert!(plan(&ext4_ostree, "xfs", Ostree).unwrap_err().contains("not in place"));
        let xfs = now("xfs", Ostree, false, false, false);
        assert!(plan(&xfs, "xfs", Composefs).unwrap_err().contains("cannot shrink"));
        let converted = now("btrfs", Ostree, false, true, false);
        assert!(plan(&converted, "btrfs", Composefs).unwrap_err().contains("--finish"));
        assert_eq!(plan(&Now { saved: false, ..converted }, "btrfs", Composefs), ok(None, Some(Composefs), true));
        assert_eq!(plan(&Now { esp: true, ..xfs }, "xfs", Composefs), ok(None, Some(Composefs), false));
        let btrfs = now("btrfs", Ostree, false, true, true);
        assert_eq!(plan(&btrfs, "ext4", Ostree), ok(Some(FsStep::BackToExt4), None, false));
        assert!(plan(&btrfs, "ext4", Composefs).unwrap_err().contains("only on its own"));
        assert!(plan(&Now { saved: false, ..btrfs }, "ext4", Ostree).unwrap_err().contains("there is none"));
        let half = now("btrfs", Ostree, true, true, true);
        assert_eq!(plan(&half, "btrfs", Composefs), ok(None, Some(Composefs), false));
        assert!(plan(&half, "btrfs", Ostree).unwrap_err().contains("half way"));
        let cfs = now("btrfs", Composefs, false, false, true);
        assert_eq!(plan(&cfs, "btrfs", Ostree), ok(None, Some(Ostree), false));
        assert!(plan(&cfs, "ext4", Ostree).unwrap_err().contains("there is none"));
        let cfs_saved = now("btrfs", Composefs, false, true, true);
        assert!(plan(&cfs_saved, "ext4", Ostree).unwrap_err().contains("only on its own"));
        assert_eq!(plan(&cfs_saved, "ext4", Composefs), ok(Some(FsStep::BackToExt4), None, false));
    }

    #[test]
    fn etc() {
        let d = std::env::temp_dir().join(format!("ps5-convert-etc-{}", std::process::id()));
        let _ = fs::remove_dir_all(&d);
        let (old, base) = (d.join("etc"), d.join("usr/etc"));
        for root in [&old, &base] {
            fs::create_dir_all(root.join("a/b")).unwrap();
            fs::write(root.join("same"), "x").unwrap();
            fs::write(root.join("a/b/same"), "x").unwrap();
            std::os::unix::fs::symlink("same", root.join("link")).unwrap();
        }
        fs::write(old.join("changed"), "new").unwrap();
        fs::write(base.join("changed"), "old").unwrap();
        fs::write(old.join("a/added"), "").unwrap();
        fs::create_dir(old.join("newdir")).unwrap();
        fs::write(old.join("newdir/f"), "").unwrap();
        fs::write(base.join("a/b/gone"), "").unwrap();
        fs::create_dir(base.join("gonedir")).unwrap();
        let (copy, delete) = etc_changes(&old, &base).unwrap();
        let s = |v: Vec<PathBuf>| {
            let mut v: Vec<String> = v.into_iter().map(|p| p.display().to_string()).collect();
            v.sort();
            v
        };
        assert_eq!(s(copy), ["a/added", "changed", "newdir"]);
        assert_eq!(s(delete), ["a/b/gone", "gonedir"]);
        fs::remove_dir_all(&d).unwrap();
    }

    #[test]
    fn old_install_moved_over_two_runs() {
        let m = std::env::temp_dir().join(format!("ps5-convert-move-{}", std::process::id()));
        let _ = fs::remove_dir_all(&m);
        // A run stopped when it had moved home: boot and ostree are the old install's still.
        for d in ["boot/loader/entries", "ostree/deploy", "lost+found", "ps5-ostree.tmp/home"] {
            fs::create_dir_all(m.join(d)).unwrap();
        }
        let names = |d: &Path| {
            let mut v: Vec<_> = fs::read_dir(d).unwrap().map(|e| e.unwrap().file_name()).collect();
            v.sort();
            v
        };
        assert_eq!(new_entries(&m).unwrap().len(), 2);
        resume_move(&m).unwrap();
        assert_eq!(names(&m), ["lost+found", "ps5-ostree"]);
        assert_eq!(names(&m.join("ps5-ostree")), ["boot", "home", "ostree"]);
        assert!(m.join("ps5-ostree/boot/loader/entries").is_dir());
        resume_move(&m).unwrap();
        assert_eq!(names(&m), ["lost+found", "ps5-ostree"]);
        // Nothing of an install that is there twice is written over.
        fs::create_dir_all(m.join("ps5-composefs.tmp/state")).unwrap();
        fs::create_dir_all(m.join("ps5-composefs/state")).unwrap();
        assert!(resume_move(&m).is_err());
        assert!(m.join("ps5-composefs.tmp/state").is_dir() && m.join("ps5-ostree/ostree").is_dir());
        fs::remove_dir_all(&m).unwrap();
    }

    #[test]
    fn etc_named_like_an_option() {
        let d = std::env::temp_dir().join(format!("ps5-convert-etc-dash-{}", std::process::id()));
        let _ = fs::remove_dir_all(&d);
        let (old, base, new) = (d.join("old/etc"), d.join("old/usr/etc"), d.join("new/etc"));
        for etc in [&old, &base, &new] {
            fs::create_dir_all(etc).unwrap();
        }
        fs::write(old.join("-n"), "kept").unwrap();
        carry_etc(&old, &base, &new).unwrap();
        assert_eq!(fs::read_to_string(new.join("-n")).unwrap(), "kept");
        fs::remove_dir_all(&d).unwrap();
    }

    #[test]
    fn etc_carried_once() {
        let d = std::env::temp_dir().join(format!("ps5-convert-etc-once-{}", std::process::id()));
        let _ = fs::remove_dir_all(&d);
        let (old, base, new, done) = (d.join("old/etc"), d.join("old/usr/etc"), d.join("new/etc"), d.join("done"));
        for (etc, shadow) in [(&old, "old password"), (&base, "image"), (&new, "image")] {
            fs::create_dir_all(etc).unwrap();
            fs::write(etc.join("shadow"), shadow).unwrap();
        }
        carry_etc_once(&done, &old, &base, &new).unwrap();
        assert_eq!(fs::read_to_string(new.join("shadow")).unwrap(), "old password");
        assert!(done.is_file());
        // The new system was started and the password changed there: convert again keeps it.
        fs::write(new.join("shadow"), "new password").unwrap();
        carry_etc_once(&done, &old, &base, &new).unwrap();
        assert_eq!(fs::read_to_string(new.join("shadow")).unwrap(), "new password");
        fs::remove_dir_all(&d).unwrap();
    }

    #[test]
    fn composefs_default() {
        let at = |s| std::time::UNIX_EPOCH + std::time::Duration::from_secs(s);
        let deployments = || vec![("staged".to_string(), at(30)), ("old".into(), at(10)), ("new".into(), at(20))];
        let e = |key: Option<&str>, id: &str| (key.map(String::from), id.to_string());
        let default = |entries: &[Entry]| default_deployment(deployments(), entries);
        // An upgrade that was not started yet is the newest directory, and no entry's.
        assert_eq!(
            default(&[e(Some("bootc-fedora-1"), "old"), e(Some("bootc-fedora-0"), "new")]).as_deref(),
            Some("new")
        );
        assert_eq!(
            default(&[e(Some("bootc-fedora-0"), "old"), e(Some("bootc-fedora-1"), "new")]).as_deref(),
            Some("old")
        );
        assert_eq!(default(&[e(None, "new"), e(Some("z"), "old")]).as_deref(), Some("old"));
        assert_eq!(default(&[e(None, "old"), e(None, "new")]).as_deref(), Some("new"));
        assert_eq!(default(&[e(Some("a"), "gone")]).as_deref(), Some("staged"));
        assert_eq!(default(&[]).as_deref(), Some("staged"));
        assert_eq!(default_deployment(vec![], &[e(Some("a"), "gone")]), None);

        assert_eq!(composefs_id("root=UUID=1 rw composefs=ab quiet").as_deref(), Some("ab"));
        assert_eq!(composefs_id("composefs.digest=v1-sha512-12:fed").as_deref(), Some("fed"));
        assert_eq!(composefs_id("root=UUID=1 ostree=/ostree/boot.1/default/a/0"), None);
        let d = std::env::temp_dir().join(format!("ps5-convert-entries-{}", std::process::id()));
        fs::create_dir_all(&d).unwrap();
        fs::write(d.join("a.conf"), "title A\nsort-key bootc-fedora-0\noptions root=UUID=1 rw composefs=ab\n").unwrap();
        fs::write(d.join("other.conf"), "title Other\noptions root=UUID=2\n").unwrap();
        fs::write(d.join("b.conf.bak"), "options composefs=cd\n").unwrap();
        assert_eq!(composefs_entries(&d), [e(Some("bootc-fedora-0"), "ab")]);
        fs::remove_dir_all(&d).unwrap();
    }

    #[test]
    fn arguments_added_by_hand() {
        let s = |v: &[&str]| Ok(v.iter().map(|a| a.to_string()).collect::<Vec<_>>());
        let t =
            "# Why.\nkargs = [\n    \"console=tty0\", # ]\n    'idle=halt',\n]\nmatch-architectures = [\"x86_64\"]\n";
        assert_eq!(toml_strings(t, "kargs"), s(&["console=tty0", "idle=halt"]));
        assert_eq!(toml_strings(t, "match-architectures"), s(&["x86_64"]));
        assert_eq!(toml_strings(t, "other"), s(&[]));
        for bad in ["kargs = [\"a\", \"b", "kargs = [\"a\"", "kargs = \"a\"", "kargs = [\"a\\\"b\"]", "kargs = [1]"] {
            assert_eq!(toml_strings(bad, "kargs"), Err("kargs is not an array of plain strings".into()), "{bad}");
        }

        let d = std::env::temp_dir().join(format!("ps5-convert-kargs-{}", std::process::id()));
        let _ = fs::remove_dir_all(&d);
        assert!(image_args(&d).is_err());
        fs::create_dir_all(d.join("usr/lib/bootc/kargs.d")).unwrap();
        fs::create_dir_all(d.join("usr/lib/bootc/install")).unwrap();
        assert_eq!(image_args(&d), s(&[]));
        fs::write(d.join("usr/lib/bootc/kargs.d/10-a.toml"), t.replace("x86_64", std::env::consts::ARCH)).unwrap();
        fs::write(d.join("usr/lib/bootc/kargs.d/20-b.toml"), "kargs = [\"z\"]\nmatch-architectures = [\"other\"]\n")
            .unwrap();
        fs::write(d.join("usr/lib/bootc/install/00-i.toml"), "[install]\nkargs = [\"nosmt\"]\n").unwrap();
        let image = image_args(&d).unwrap();
        assert_eq!(image, ["console=tty0", "idle=halt", "nosmt"]);
        fs::write(d.join("usr/lib/bootc/kargs.d/30-c.toml"), "kargs = [\"a\\tb\"]\n").unwrap();
        assert!(image_args(&d).unwrap_err().ends_with("30-c.toml: kargs is not an array of plain strings"));
        fs::remove_dir_all(&d).unwrap();

        let options = "root=UUID=1 rw rootflags=compress=zstd:1 console=tty0 idle=halt nosmt \
                       ostree=/ostree/boot.1/default/ab/0 mitigations=off quiet quiet";
        assert_eq!(added_args(options, &image), s(&["mitigations=off", "quiet"]));
        assert_eq!(added_args("root=UUID=1 rw console=tty0", &image), s(&[]));
        assert!(added_args("root=UUID=1 a=\"b c\"", &image).is_err());
    }

    #[test]
    fn esp_files() {
        let m = Path::new("/mnt");
        assert_eq!(esp_file(m, " /EFI/Linux/a/vmlinuz "), Some(m.join("EFI/Linux/a/vmlinuz")));
        assert_eq!(esp_file(m, "./initrd"), Some(m.join("initrd")));
        assert_eq!(esp_file(m, "/../etc/shadow"), None);
        assert_eq!(esp_file(m, "EFI/../../etc/shadow"), None);
    }

    #[test]
    fn rollback_from_ostree() {
        let m = std::env::temp_dir().join(format!("ps5-convert-rollback-{}", std::process::id()));
        let _ = fs::remove_dir_all(&m);
        let old = m.join("ps5-composefs");
        fs::create_dir_all(old.join("state/deploy/abc")).unwrap();
        fs::create_dir_all(old.join("state/os/default")).unwrap();
        fs::create_dir_all(old.join("composefs")).unwrap();
        fs::write(old.join(ETC_CARRIED), "").unwrap();
        let dep = m.join("ostree/deploy/default/deploy/123.0");
        fs::create_dir_all(dep.join("etc")).unwrap();
        fs::write(dep.with_extension("0.origin"), "").unwrap();
        fs::create_dir_all(m.join("ostree/deploy/default/var/home")).unwrap();
        fs::create_dir_all(m.join("boot/loader/entries")).unwrap();
        fs::create_dir(m.join("lost+found")).unwrap();
        assert_eq!(ostree_deployments(&m).collect::<Vec<_>>(), [dep]);

        let o = old_install(&old, Backend::Composefs, &[]).unwrap();
        put_back(&m, Backend::Composefs, &o).unwrap();
        let mut top: Vec<_> = fs::read_dir(&m).unwrap().map(|e| e.unwrap().file_name()).collect();
        top.sort();
        assert_eq!(top, ["composefs", "lost+found", "state"]);
        assert!(m.join("state/deploy/abc").is_dir() && m.join("state/os/default/var/home").is_dir());
        fs::remove_dir_all(&m).unwrap();
    }
}
