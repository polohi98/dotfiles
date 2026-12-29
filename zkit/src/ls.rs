use crate::contents::{Contents, count_all};
use crate::system::{owner_name, terminal_columns};
use crate::width::width;
use crate::{GREY, GRUVBOX_RED};
use std::cmp::Reverse;
use std::collections::HashMap;
use std::ffi::OsString;
use std::io::Write;
use std::os::unix::ffi::OsStrExt;
use std::os::unix::fs::MetadataExt;
use std::os::unix::process::CommandExt;
use std::path::{Path, PathBuf};
use std::process::{Command, ExitCode};

const DIRECTORY: &str = "1;34";
const SYMLINK: &str = "36";
const EXECUTABLE: &str = "1;32";
const COUNT: &str = "35";
const SIZE: &str = "32";
const AGE: &str = "34";

const GAP: usize = 2;
const MINUTE: i64 = 60;
const HOUR: i64 = 60 * MINUTE;
const DAY: i64 = 24 * HOUR;
const WEEK: i64 = 7 * DAY;
const MONTH: i64 = 30 * DAY;
const YEAR: i64 = 365 * DAY;

pub fn run(args: &[OsString]) -> ExitCode {
    let Some(text) = listing(args) else {
        let error = Command::new("/bin/ls")
            .args(["-A", "--color=auto"])
            .args(args)
            .exec();
        eprintln!("zkit ls: /bin/ls: {error}");
        return ExitCode::FAILURE;
    };
    match std::io::stdout().write_all(text.as_bytes()) {
        Ok(()) => ExitCode::SUCCESS,
        Err(_) => ExitCode::FAILURE,
    }
}

fn listing(args: &[OsString]) -> Option<String> {
    let columns = columns()?;
    let mut long = false;
    let mut paths = Vec::new();
    for arg in args {
        match arg.as_bytes() {
            [b'-', flags @ ..] if !flags.is_empty() => {
                if !flags.iter().all(|flag| matches!(flag, b'l' | b'a')) {
                    return None;
                }
                long |= flags.contains(&b'l');
            }
            _ => paths.push(PathBuf::from(arg)),
        }
    }
    if paths.is_empty() {
        paths.push(PathBuf::from("."));
    }
    let titled = paths.len() > 1;
    let (directories, files): (Vec<_>, Vec<_>) = paths.into_iter().partition(|path| path.is_dir());

    let mut sections = Vec::new();
    if !files.is_empty() {
        let entries = files
            .into_iter()
            .map(|path| Entry::new(path.to_string_lossy().into_owned(), path))
            .collect::<Option<_>>()?;
        sections.push(render(entries, long, columns));
    }
    for directory in directories {
        let entries = std::fs::read_dir(&directory)
            .ok()?
            .map(|entry| {
                let entry = entry.ok()?;
                Entry::new(
                    entry.file_name().to_string_lossy().into_owned(),
                    entry.path(),
                )
            })
            .collect::<Option<_>>()?;
        let title = if titled {
            format!("{}:\n", printable(&directory.to_string_lossy()))
        } else {
            String::new()
        };
        sections.push(title + &render(entries, long, columns));
    }
    Some(sections.join("\n"))
}

fn columns() -> Option<usize> {
    std::env::var("FZF_PREVIEW_COLUMNS")
        .ok()
        .and_then(|columns| columns.parse().ok())
        .or_else(terminal_columns)
}

struct Entry {
    name: String,
    path: PathBuf,
    metadata: std::fs::Metadata,
    target: Option<String>,
    broken: bool,
    in_directory_group: bool,
}

impl Entry {
    fn new(name: String, path: PathBuf) -> Option<Self> {
        let metadata = path.symlink_metadata().ok()?;
        let mut entry = Self {
            name: printable(&name),
            path,
            in_directory_group: metadata.is_dir(),
            metadata,
            target: None,
            broken: false,
        };
        if entry.metadata.is_symlink() {
            entry.target = Some(printable(&entry.path.read_link().ok()?.to_string_lossy()));
            let followed = entry.path.metadata();
            entry.broken = followed.is_err();
            entry.in_directory_group = followed.is_ok_and(|target| target.is_dir());
        }
        Some(entry)
    }

    fn color(&self) -> Option<&'static str> {
        if self.broken {
            Some(GRUVBOX_RED)
        } else if self.metadata.is_symlink() {
            Some(SYMLINK)
        } else if self.metadata.is_dir() {
            Some(DIRECTORY)
        } else if self.metadata.is_file() && self.metadata.mode() & 0o111 != 0 {
            Some(EXECUTABLE)
        } else {
            None
        }
    }

    fn label(&self) -> String {
        let icon = if self.in_directory_group {
            directory_icon(&self.name)
        } else {
            file_icon(&self.name)
        };
        let label = format!("{icon} {}", self.name);
        match self.color() {
            Some(color) => paint(color, &label),
            None => label,
        }
    }

    fn label_width(&self) -> usize {
        width(&self.name) + 2
    }
}

fn printable(text: &str) -> String {
    text.replace(char::is_control, "?")
}

fn paint(sgr: &str, text: &str) -> String {
    format!("\x1b[{sgr}m{text}\x1b[0m")
}

fn render(mut entries: Vec<Entry>, long: bool, columns: usize) -> String {
    entries.sort_by_cached_key(|entry| {
        (
            Reverse(entry.in_directory_group),
            entry.name.to_lowercase(),
            entry.name.clone(),
        )
    });
    if long {
        table(&entries)
    } else {
        grid(&entries, columns)
    }
}

fn grid(entries: &[Entry], columns: usize) -> String {
    if entries.is_empty() {
        return String::new();
    }
    let widths: Vec<usize> = entries
        .iter()
        .map(|entry| entry.label_width() + GAP)
        .collect();
    let available = columns + GAP;
    let column_width = |column: &[usize]| column.iter().copied().max().unwrap_or(0);
    let fewest_rows = widths.iter().sum::<usize>().div_ceil(available);
    let rows = (fewest_rows..entries.len())
        .find(|rows| widths.chunks(*rows).map(column_width).sum::<usize>() <= available)
        .unwrap_or(entries.len());
    let column_widths: Vec<usize> = widths.chunks(rows).map(column_width).collect();

    let mut text = String::new();
    for row in 0..rows {
        let mut padding = 0;
        for (index, column_width) in (row..entries.len()).step_by(rows).zip(&column_widths) {
            text.push_str(&" ".repeat(padding));
            text.push_str(&entries[index].label());
            padding = column_width - entries[index].label_width();
        }
        text.push('\n');
    }
    text
}

struct Column {
    cells: Vec<String>,
    color: &'static str,
    align_right: bool,
    gap: usize,
}

impl Column {
    fn width(&self) -> usize {
        self.cells.iter().map(|cell| width(cell)).max().unwrap_or(0)
    }
}

fn table(entries: &[Entry]) -> String {
    let mut owners = HashMap::new();
    let owner_names = entries
        .iter()
        .map(|entry| {
            let uid = entry.metadata.uid();
            owners.entry(uid).or_insert_with(|| owner_name(uid)).clone()
        })
        .collect();
    let files: Vec<_> = entries
        .iter()
        .map(|entry| (entry.path.as_path(), &entry.metadata))
        .collect();
    let (counts, units) = count_all(&files).into_iter().map(count_label).unzip();
    let now = std::time::SystemTime::now()
        .duration_since(std::time::UNIX_EPOCH)
        .map_or(0, |now| now.as_secs() as i64);
    let columns = [
        Column {
            cells: counts,
            color: COUNT,
            align_right: true,
            gap: 1,
        },
        Column {
            cells: units,
            color: GREY,
            align_right: false,
            gap: GAP,
        },
        Column {
            cells: entries.iter().map(|entry| size(&entry.metadata)).collect(),
            color: SIZE,
            align_right: true,
            gap: GAP,
        },
        Column {
            cells: owner_names,
            color: GREY,
            align_right: false,
            gap: GAP,
        },
        Column {
            cells: entries
                .iter()
                .map(|entry| age(entry.metadata.mtime(), now))
                .collect(),
            color: AGE,
            align_right: false,
            gap: GAP,
        },
    ];
    let columns: Vec<_> = columns
        .iter()
        .map(|column| (column, column.width()))
        .filter(|(_, column_width)| *column_width > 0)
        .collect();

    let mut text = String::new();
    for (row, entry) in entries.iter().enumerate() {
        for (column, column_width) in &columns {
            let cell = &column.cells[row];
            let padding = " ".repeat(column_width - width(cell));
            let cell = paint(column.color, cell);
            if column.align_right {
                text.push_str(&padding);
                text.push_str(&cell);
            } else {
                text.push_str(&cell);
                text.push_str(&padding);
            }
            text.push_str(&" ".repeat(column.gap));
        }
        text.push_str(&entry.label());
        if let Some(target) = &entry.target {
            text.push_str(&paint(GREY, &format!(" -> {target}")));
        }
        text.push('\n');
    }
    text
}

fn count_label(contents: Contents) -> (String, String) {
    let (count, unit) = match contents {
        Contents::Lines(count) => (count, "line"),
        Contents::Items(count) => (count, "item"),
        Contents::Unknown => return Default::default(),
    };
    (count.to_string(), unit.to_owned())
}

fn age(modified: i64, now: i64) -> String {
    match now - modified {
        ..0 => "future".to_owned(),
        0..MINUTE => "now".to_owned(),
        age @ MINUTE..HOUR => format!("{}m", age / MINUTE),
        age @ HOUR..DAY => format!("{}h", age / HOUR),
        age @ DAY..WEEK => format!("{}d", age / DAY),
        age @ WEEK..MONTH => format!(">{}w", age / WEEK),
        age @ MONTH..YEAR => format!(">{}mo", age / MONTH),
        age => format!(">{}y", age / YEAR),
    }
}

fn size(metadata: &std::fs::Metadata) -> String {
    if !metadata.is_file() {
        return String::new();
    }
    let bytes = metadata.len();
    if bytes < 1000 {
        return format!("{bytes}B");
    }
    let mut value = bytes as f64;
    let mut unit = "";
    for next in ["K", "M", "G", "T", "P"] {
        if value < 999.5 {
            break;
        }
        value /= 1000.0;
        unit = next;
    }
    if value < 9.95 {
        format!("{value:.1}{unit}")
    } else {
        format!("{value:.0}{unit}")
    }
}

fn directory_icon(name: &str) -> char {
    match name {
        ".git" => '\u{e5fb}',
        ".github" => '\u{e5fd}',
        ".config" => '\u{e5fc}',
        "node_modules" => '\u{e5fa}',
        _ => '\u{e5ff}',
    }
}

fn file_icon(name: &str) -> char {
    let path = Path::new(name);
    let name = path
        .file_name()
        .unwrap_or_default()
        .to_string_lossy()
        .to_lowercase();
    match name.as_str() {
        ".ds_store" => return '\u{f179}',
        ".env" => return '\u{f462}',
        ".gitignore" | ".gitmodules" | ".gitattributes" => return '\u{f02a2}',
        "brewfile" => return '\u{f1116}',
        "cargo.lock" => return '\u{e68b}',
        "dockerfile" | ".dockerignore" | "docker-compose.yml" | "docker-compose.yaml" => {
            return '\u{e650}';
        }
        "go.mod" | "go.sum" | "go.work" => return '\u{e65e}',
        "justfile" => return '\u{f0ad}',
        "license" => return '\u{f02d}',
        "makefile" => return '\u{e673}',
        "package.json" => return '\u{e71e}',
        ".zshrc" | ".zshenv" | ".zprofile" | ".bashrc" | ".bash_profile" => return '\u{f1183}',
        _ => {}
    }
    match Path::new(&name)
        .extension()
        .and_then(|extension| extension.to_str())
        .unwrap_or_default()
    {
        "bash" | "fish" | "sh" | "zsh" => '\u{f489}',
        "c" | "h" => '\u{e61e}',
        "cc" | "cpp" | "hpp" => '\u{e61d}',
        "conf" | "ini" => '\u{f107b}',
        "crt" | "pem" => '\u{eafa}',
        "css" => '\u{e749}',
        "csv" => '\u{eefc}',
        "db" | "sql" | "sqlite" => '\u{f1c0}',
        "diff" | "patch" => '\u{f440}',
        "dmg" => '\u{e271}',
        "gif" | "heic" | "jpeg" | "jpg" | "png" | "webp" => '\u{f1c5}',
        "go" => '\u{e65e}',
        "gz" | "tar" | "tgz" | "xz" | "zip" | "zst" => '\u{f410}',
        "html" => '\u{f13b}',
        "ipynb" => '\u{e678}',
        "java" => '\u{e256}',
        "js" | "cjs" | "mjs" => '\u{e74e}',
        "json" | "jsonc" | "jsonl" => '\u{e60b}',
        "jsx" | "tsx" => '\u{e7ba}',
        "key" => '\u{eb11}',
        "lock" => '\u{f023}',
        "log" => '\u{f18d}',
        "lua" => '\u{e620}',
        "md" => '\u{f48a}',
        "mkv" | "mov" | "mp4" => '\u{f03d}',
        "mp3" | "wav" => '\u{f001}',
        "otf" | "ttf" | "woff2" => '\u{f031}',
        "pdf" => '\u{f1c1}',
        "py" => '\u{e606}',
        "rb" => '\u{e739}',
        "rs" => '\u{e68b}',
        "svg" => '\u{f0559}',
        "swift" => '\u{e755}',
        "tf" | "tfvars" => '\u{f1062}',
        "toml" => '\u{e6b2}',
        "ts" => '\u{e628}',
        "txt" => '\u{f15c}',
        "vim" => '\u{e7c5}',
        "vue" => '\u{f0844}',
        "xml" => '\u{f05c0}',
        "yaml" | "yml" => '\u{e8eb}',
        "zig" => '\u{e6a9}',
        _ => '\u{f086f}',
    }
}
