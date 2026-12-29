use crate::{GOOGLE_YELLOW, home};
use std::ffi::OsString;
use std::fs::{File, OpenOptions};
use std::io::{ErrorKind, IsTerminal, Write};
use std::path::{Path, PathBuf};
use std::process::{Command, ExitCode, Stdio};

const CANCELLED: u8 = 130;

#[derive(Debug, PartialEq)]
pub struct KubeContext {
    pub name: String,
    pub namespace: Option<String>,
}

pub fn current(home: &Path) -> Option<KubeContext> {
    let config = Kubeconfig::load(config_files(home));
    config
        .contexts
        .into_iter()
        .map(|(context, _)| context)
        .find(|context| context.name == config.current)
}

pub fn kctx(args: &[&str]) -> ExitCode {
    report("kctx", switch_context(args))
}

pub fn kns(args: &[&str]) -> ExitCode {
    report("kns", switch_namespace(args))
}

fn report(command: &str, result: Result<ExitCode, String>) -> ExitCode {
    result.unwrap_or_else(|error| {
        eprintln!("{command}: {error}");
        ExitCode::FAILURE
    })
}

fn switch_context(args: &[&str]) -> Result<ExitCode, String> {
    let home = home();
    let config = Kubeconfig::load(config_files(&home));
    let previous = home.join(".kube/kubectx");
    let names: Vec<&str> = config
        .contexts
        .iter()
        .map(|(context, _)| context.name.as_str())
        .collect();
    let name = match args {
        [] => match choose(&names, &config.current)? {
            Choice::Picked(name) => name,
            Choice::Done(code) => return Ok(code),
        },
        ["-"] => read_previous(&previous).ok_or("no previous context")?,
        [name] if !name.starts_with('-') => (*name).to_owned(),
        _ => return Err("usage: kctx [name | -]".to_owned()),
    };
    if !names.contains(&name.as_str()) {
        return Err(format!("no context named {name}"));
    }
    if name != config.current {
        let edited = match &config.current_file {
            Some(file) => update(file, |content| with_current(content, &name))?,
            None => false,
        };
        if !edited {
            kubectl(&["config", "use-context", &name])?;
        }
        write_previous(&previous, &config.current)?;
    }
    println!("Context: {name}");
    Ok(ExitCode::SUCCESS)
}

fn switch_namespace(args: &[&str]) -> Result<ExitCode, String> {
    let home = home();
    let config = Kubeconfig::load(config_files(&home));
    let (context, file) = config
        .contexts
        .iter()
        .find(|(context, _)| context.name == config.current)
        .ok_or("no current context")?;
    let current = context.namespace.as_deref().unwrap_or("default");
    let previous = home.join(".kube/kubens").join(&context.name);
    let in_context = ["--context", &context.name];
    let name = match args {
        [] => {
            let listed =
                kubectl(&[&in_context[..], &["get", "namespaces", "-o", "name"]].concat())?;
            let names: Vec<&str> = listed
                .lines()
                .filter_map(|line| line.strip_prefix("namespace/"))
                .collect();
            match choose(&names, current)? {
                Choice::Picked(name) => name,
                Choice::Done(code) => return Ok(code),
            }
        }
        ["-"] => read_previous(&previous).ok_or("no previous namespace")?,
        ["-f", name] if !name.starts_with('-') => (*name).to_owned(),
        [name] if !name.starts_with('-') => {
            kubectl(&[&in_context[..], &["get", "namespace", name, "-o", "name"]].concat())?;
            (*name).to_owned()
        }
        _ => {
            return Err(
                "usage: kns [[-f] name | -]\n  -f  skip the check that it exists".to_owned(),
            );
        }
    };
    if name != current {
        if !update(file, |content| {
            with_namespace(content, &context.name, &name)
        })? {
            let namespace = format!("--namespace={name}");
            kubectl(&["config", "set-context", &context.name, &namespace])?;
        }
        write_previous(&previous, current)?;
    }
    println!("Namespace: {name}");
    Ok(ExitCode::SUCCESS)
}

enum Choice {
    Picked(String),
    Done(ExitCode),
}

fn choose(names: &[&str], current: &str) -> Result<Choice, String> {
    if names.is_empty() {
        return Err("nothing to choose from".to_owned());
    }
    if !std::io::stdout().is_terminal() {
        println!("{}", names.join("\n"));
        return Ok(Choice::Done(ExitCode::SUCCESS));
    }
    let mut fzf = Command::new("fzf")
        .args(["--ansi", "--no-preview"])
        .stdin(Stdio::piped())
        .stdout(Stdio::piped())
        .spawn()
        .map_err(|error| format!("fzf: {error}"))?;
    if let Some(mut input) = fzf.stdin.take() {
        for name in names {
            let written = if *name == current {
                writeln!(input, "\x1b[{GOOGLE_YELLOW}m{name}\x1b[0m")
            } else {
                writeln!(input, "{name}")
            };
            if written.is_err() {
                break;
            }
        }
    }
    let output = fzf
        .wait_with_output()
        .map_err(|error| format!("fzf: {error}"))?;
    let picked = String::from_utf8_lossy(&output.stdout)
        .trim_end()
        .to_owned();
    Ok(if output.status.success() && !picked.is_empty() {
        Choice::Picked(picked)
    } else {
        Choice::Done(ExitCode::from(CANCELLED))
    })
}

fn kubectl(args: &[&str]) -> Result<String, String> {
    let output = Command::new("kubectl")
        .args(args)
        .stderr(Stdio::inherit())
        .output()
        .map_err(|error| format!("kubectl: {error}"))?;
    if !output.status.success() {
        return Err(format!("kubectl {} failed", args.join(" ")));
    }
    Ok(String::from_utf8_lossy(&output.stdout).into_owned())
}

fn read_previous(file: &Path) -> Option<String> {
    let name = std::fs::read_to_string(file).ok()?.trim().to_owned();
    (!name.is_empty()).then_some(name)
}

fn write_previous(file: &Path, name: &str) -> Result<(), String> {
    if name.is_empty() {
        return Ok(());
    }
    file.parent()
        .map_or(Ok(()), std::fs::create_dir_all)
        .and_then(|()| std::fs::write(file, name))
        .map_err(|error| format!("{}: {error}", file.display()))
}

fn config_files(home: &Path) -> Vec<PathBuf> {
    match std::env::var_os("KUBECONFIG") {
        Some(list) if !list.is_empty() => std::env::split_paths(&list).collect(),
        _ => vec![home.join(".kube/config")],
    }
}

#[derive(Default)]
struct Kubeconfig {
    current: String,
    current_file: Option<PathBuf>,
    contexts: Vec<(KubeContext, PathBuf)>,
}

impl Kubeconfig {
    /// Merges the files the way kubectl merges KUBECONFIG: the first file that sets a key wins.
    fn load(files: Vec<PathBuf>) -> Self {
        let mut merged = Self::default();
        let mut first_file = None;
        for file in files {
            let Ok(content) = std::fs::read_to_string(&file) else {
                continue;
            };
            let parsed = parse(&content);
            if merged.current.is_empty()
                && let Some((_, current)) = parsed.current.filter(|(_, name)| !name.is_empty())
            {
                merged.current = current;
                merged.current_file = Some(file.clone());
            }
            for entry in parsed.contexts {
                if merged
                    .contexts
                    .iter()
                    .all(|(known, _)| known.name != entry.name)
                {
                    let context = KubeContext {
                        name: entry.name,
                        namespace: entry
                            .namespace
                            .map(|(_, namespace)| namespace)
                            .filter(|namespace| !namespace.is_empty()),
                    };
                    merged.contexts.push((context, file.clone()));
                }
            }
            first_file.get_or_insert(file);
        }
        merged.current_file = merged.current_file.or(first_file);
        merged
    }
}

struct Lock(PathBuf);

impl Lock {
    // kubectl takes the same lock: https://github.com/kubernetes/client-go/blob/master/tools/clientcmd/loader.go
    fn acquire(file: &Path) -> Result<Self, String> {
        let path = with_suffix(file, ".lock");
        match File::create_new(&path) {
            Ok(_) => Ok(Self(path)),
            Err(error) if error.kind() == ErrorKind::AlreadyExists => Err(format!(
                "{} exists. Another command is changing the config. If none is, delete that file.",
                path.display()
            )),
            Err(error) => Err(format!("{}: {error}", path.display())),
        }
    }
}

impl Drop for Lock {
    fn drop(&mut self) {
        let _ = std::fs::remove_file(&self.0);
    }
}

fn with_suffix(file: &Path, suffix: &str) -> PathBuf {
    let mut path = OsString::from(file);
    path.push(suffix);
    path.into()
}

/// Returns false when `edit` declines, and leaves the file as it was.
fn update(file: &Path, edit: impl FnOnce(&str) -> Option<String>) -> Result<bool, String> {
    let _lock = Lock::acquire(file)?;
    let replace = || -> std::io::Result<bool> {
        let target = file.canonicalize()?;
        let Some(edited) = edit(&std::fs::read_to_string(&target)?) else {
            return Ok(false);
        };
        let temporary = with_suffix(&target, &format!(".{}", std::process::id()));
        let written = write_private(&temporary, &edited)
            .and_then(|()| std::fs::set_permissions(&temporary, target.metadata()?.permissions()))
            .and_then(|()| std::fs::rename(&temporary, &target));
        if written.is_err() {
            let _ = std::fs::remove_file(&temporary);
        }
        written.map(|()| true)
    };
    replace().map_err(|error| format!("{}: {error}", file.display()))
}

fn write_private(file: &Path, text: &str) -> std::io::Result<()> {
    use std::os::unix::fs::OpenOptionsExt;
    let mut file = OpenOptions::new()
        .write(true)
        .create_new(true)
        .mode(0o600)
        .open(file)?;
    file.write_all(text.as_bytes())?;
    file.sync_all()
}

fn with_current(content: &str, name: &str) -> Option<String> {
    let line = format!("current-context: {}", quoted(name)?);
    let mut lines: Vec<&str> = content.lines().collect();
    match parse(content).current {
        Some((index, _)) => lines[index] = &line,
        None => lines.push(&line),
    }
    let edited = joined(&lines);
    let written = parse(&edited).current.is_some_and(|(_, now)| now == name);
    written.then_some(edited)
}

fn with_namespace(content: &str, context: &str, namespace: &str) -> Option<String> {
    let find = |content: &str| {
        parse(content)
            .contexts
            .into_iter()
            .find(|entry| entry.name == context)
    };
    let entry = find(content)?;
    let (first_key, indent) = entry.first_key?;
    let line = format!("{}namespace: {}", " ".repeat(indent), quoted(namespace)?);
    let mut lines: Vec<&str> = content.lines().collect();
    match entry.namespace {
        Some((index, _)) => lines[index] = &line,
        None => lines.insert(first_key, &line),
    }
    let edited = joined(&lines);
    let written = find(&edited)?
        .namespace
        .is_some_and(|(_, now)| now == namespace);
    written.then_some(edited)
}

fn quoted(value: &str) -> Option<String> {
    let needs_escape = value.contains(|c: char| c == '"' || c == '\\' || c.is_control());
    (!needs_escape).then(|| format!("\"{value}\""))
}

fn joined(lines: &[&str]) -> String {
    lines.join("\n") + "\n"
}

type Located = (usize, String);

#[derive(Default)]
struct Parsed {
    current: Option<Located>,
    contexts: Vec<Entry>,
}

#[derive(Default)]
struct Entry {
    name: String,
    namespace: Option<Located>,
    first_key: Option<(usize, usize)>,
}

/// Reads the block-style YAML that kubectl and the cloud CLIs write.
fn parse(content: &str) -> Parsed {
    let mut parsed = Parsed::default();
    let mut section = "";
    let mut list_indent = None;
    let mut entry_indent = 0;
    let mut in_context = false;
    for (index, line) in content.lines().enumerate() {
        let mut text = line.trim_start();
        let mut indent = line.len() - text.len();
        if text.is_empty() || text.starts_with('#') {
            continue;
        }
        if indent == 0 && !text.starts_with('-') {
            let (key, value) = text.split_once(':').unwrap_or((text, ""));
            section = key;
            if key == "current-context" {
                parsed.current = Some((index, yaml_scalar(value)));
            }
            continue;
        }
        if section != "contexts" {
            continue;
        }
        if let Some(item) = text.strip_prefix("- ")
            && *list_indent.get_or_insert(indent) == indent
        {
            text = item.trim_start();
            indent = line.len() - text.len();
            entry_indent = indent;
            parsed.contexts.push(Entry::default());
        }
        let (Some(entry), Some((key, value))) = (parsed.contexts.last_mut(), text.split_once(':'))
        else {
            continue;
        };
        if indent == entry_indent {
            in_context = key == "context";
            if key == "name" {
                entry.name = yaml_scalar(value);
            }
        } else if in_context {
            let (_, key_indent) = *entry.first_key.get_or_insert((index, indent));
            if indent == key_indent && key == "namespace" {
                entry.namespace = Some((index, yaml_scalar(value)));
            }
        }
    }
    parsed
}

fn yaml_scalar(value: &str) -> String {
    let value = value.trim();
    for quote in ['"', '\''] {
        if let Some((quoted, _)) = value
            .strip_prefix(quote)
            .and_then(|rest| rest.split_once(quote))
        {
            return quoted.to_owned();
        }
    }
    value
        .split_once(" #")
        .map_or(value, |(value, _)| value.trim_end())
        .to_owned()
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::os::unix::fs::PermissionsExt;

    const TWO_CONTEXTS: &str = "contexts:\n- context:\n    cluster: c\n    namespace: shop\n  name: prod\n- context:\n    cluster: d\n  name: dev\ncurrent-context: prod\nkind: Config\nusers:\n- name: prod\n  user:\n    token: secret\n";

    #[test]
    fn merges_kubeconfig_files_in_order() {
        let dir = std::env::temp_dir().join(format!("zkit-kube-{}", std::process::id()));
        std::fs::create_dir_all(&dir).unwrap();
        let first = dir.join("first");
        let second = dir.join("second");
        std::fs::write(&first, "current-context: prod\ncontexts: []\n").unwrap();
        std::fs::write(
            &second,
            "current-context: dev\ncontexts:\n- name: dev\n  context: {cluster: c}\n- context:\n    cluster: c\n    extensions:\n    - extension:\n        namespace: wrong\n      name: info\n    namespace: shop\n  name: prod\n",
        )
        .unwrap();
        let config = Kubeconfig::load(vec![dir.join("missing"), first.clone(), second.clone()]);
        assert_eq!(config.current, "prod");
        assert_eq!(config.current_file, Some(first));
        assert_eq!(
            config.contexts[1],
            (
                KubeContext {
                    name: "prod".into(),
                    namespace: Some("shop".into())
                },
                second
            )
        );
        std::fs::remove_dir_all(dir).unwrap();
    }

    #[test]
    fn changes_only_the_current_context_line() {
        assert_eq!(
            with_current(TWO_CONTEXTS, "dev").unwrap(),
            TWO_CONTEXTS.replace("current-context: prod", "current-context: \"dev\"")
        );
        assert_eq!(
            with_current("contexts: []", "dev").unwrap(),
            "contexts: []\ncurrent-context: \"dev\"\n"
        );
    }

    #[test]
    fn changes_or_adds_only_the_namespace_line() {
        assert_eq!(
            with_namespace(TWO_CONTEXTS, "prod", "web").unwrap(),
            TWO_CONTEXTS.replace("namespace: shop", "namespace: \"web\"")
        );
        assert_eq!(
            with_namespace(TWO_CONTEXTS, "dev", "web").unwrap(),
            TWO_CONTEXTS.replace("    cluster: d", "    namespace: \"web\"\n    cluster: d")
        );
    }

    #[test]
    fn declines_yaml_it_cannot_edit() {
        let flow = "contexts:\n- name: dev\n  context: {cluster: c}\n";
        assert_eq!(with_namespace(flow, "dev", "web"), None);
        assert_eq!(with_current(TWO_CONTEXTS, "a\\b"), None);
    }

    #[test]
    fn update_keeps_links_and_permissions_and_respects_the_lock() {
        let dir = std::env::temp_dir().join(format!("zkit-update-{}", std::process::id()));
        std::fs::create_dir_all(&dir).unwrap();
        let target = dir.join("target");
        let link = dir.join("config");
        std::fs::write(&target, "old").unwrap();
        std::fs::set_permissions(&target, PermissionsExt::from_mode(0o640)).unwrap();
        std::os::unix::fs::symlink(&target, &link).unwrap();

        assert_eq!(update(&link, |_| None), Ok(false));
        assert_eq!(update(&link, |old| Some(format!("{old} new"))), Ok(true));
        assert_eq!(std::fs::read_to_string(&target).unwrap(), "old new");
        assert_eq!(
            target.metadata().unwrap().permissions().mode() & 0o777,
            0o640
        );
        assert!(link.is_symlink());

        let lock = Lock::acquire(&link).unwrap();
        assert!(update(&link, |_| Some(String::new())).is_err());
        drop(lock);
        assert_eq!(std::fs::read_dir(&dir).unwrap().count(), 2);
        std::fs::remove_dir_all(dir).unwrap();
    }
}
