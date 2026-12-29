use crate::{cache_file, cache_read, cache_write};
use std::path::{Path, PathBuf};
use std::process::{Command, Stdio};

#[derive(Debug, PartialEq)]
pub enum Head {
    Branch(String),
    Detached(String),
}

#[derive(Debug, Default, PartialEq)]
pub struct Changes {
    pub dirty: bool,
    pub ahead: usize,
    pub behind: usize,
}

#[derive(Debug, PartialEq)]
pub struct Status {
    pub head: Head,
    pub changes: Changes,
}

pub fn status(cwd: &Path, fresh: bool) -> Option<Status> {
    let (root, git_dir) = discover(cwd)?;
    let file = cache_file("git", &root);
    if !fresh {
        let head = read_head(&git_dir)?;
        let changes = cached_changes(&cache_read(&file), &head_key(&head)).unwrap_or_default();
        return Some(Status { head, changes });
    }
    let status = work_tree_status(cwd).or_else(|| {
        Some(Status {
            head: read_head(&git_dir)?,
            changes: Changes::default(),
        })
    })?;
    cache_write(
        &file,
        &format!(
            "{}\n{} {} {}",
            head_key(&status.head),
            u8::from(status.changes.dirty),
            status.changes.ahead,
            status.changes.behind
        ),
    );
    Some(status)
}

fn head_key(head: &Head) -> String {
    match head {
        Head::Branch(name) => format!("branch {name}"),
        Head::Detached(commit) => format!("detached {commit}"),
    }
}

fn discover(cwd: &Path) -> Option<(PathBuf, PathBuf)> {
    if let Some(git_dir) = std::env::var_os("GIT_DIR") {
        let git_dir = cwd.join(git_dir);
        return Some((git_dir.clone(), git_dir));
    }
    cwd.ancestors().find_map(|dir| {
        let dot_git = dir.join(".git");
        let linked = std::fs::read_to_string(&dot_git)
            .ok()
            .and_then(|link| Some(dir.join(link.strip_prefix("gitdir:")?.trim())));
        [linked, Some(dot_git), Some(dir.to_path_buf())]
            .into_iter()
            .flatten()
            .find(|git_dir| is_git_dir(git_dir))
            .map(|git_dir| (dir.to_path_buf(), git_dir))
    })
}

fn is_git_dir(dir: &Path) -> bool {
    dir.join("HEAD").is_file()
        && (dir.join("commondir").is_file()
            || dir.join("objects").is_dir() && dir.join("refs").exists())
}

fn read_head(git_dir: &Path) -> Option<Head> {
    let head = std::fs::read_to_string(git_dir.join("HEAD")).ok()?;
    let head = head.trim();
    if head.contains(char::is_control) {
        return None;
    }
    match head.strip_prefix("ref:").map(str::trim) {
        // A reftable repository keeps its real HEAD elsewhere: https://git-scm.com/docs/reftable
        Some("refs/heads/.invalid") => None,
        Some(name) => Some(Head::Branch(
            name.strip_prefix("refs/heads/").unwrap_or(name).to_owned(),
        )),
        None => Some(Head::Detached(head.get(..7)?.to_owned())),
    }
}

fn work_tree_status(cwd: &Path) -> Option<Status> {
    let output = Command::new("git")
        .args([
            "--no-optional-locks",
            "status",
            "--porcelain=v2",
            "--branch",
        ])
        .current_dir(cwd)
        .stdin(Stdio::null())
        .stderr(Stdio::null())
        .output()
        .ok()
        .filter(|output| output.status.success())?;
    parse_status(&String::from_utf8_lossy(&output.stdout))
}

fn parse_status(output: &str) -> Option<Status> {
    let mut commit = "";
    let mut branch = None;
    let mut changes = Changes::default();
    for line in output.lines() {
        let Some(header) = line.strip_prefix("# ") else {
            changes.dirty = true;
            break;
        };
        match header.split_once(' ') {
            Some(("branch.oid", oid)) => commit = oid,
            Some(("branch.head", name)) => branch = Some(name),
            Some(("branch.ab", counts)) => {
                let (ahead, behind) = counts.split_once(' ')?;
                changes.ahead = ahead.strip_prefix('+')?.parse().ok()?;
                changes.behind = behind.strip_prefix('-')?.parse().ok()?;
            }
            _ => {}
        }
    }
    let head = match branch? {
        "(detached)" => Head::Detached(commit.get(..7)?.to_owned()),
        name => Head::Branch(name.to_owned()),
    };
    Some(Status { head, changes })
}

fn cached_changes(text: &str, head_key: &str) -> Option<Changes> {
    let (key, values) = text.split_once('\n')?;
    if key != head_key {
        return None;
    }
    let mut values = values.split(' ').map(str::parse::<usize>);
    Some(Changes {
        dirty: values.next()?.ok()? != 0,
        ahead: values.next()?.ok()?,
        behind: values.next()?.ok()?,
    })
}

#[cfg(test)]
mod tests {
    use super::*;

    struct Repo(PathBuf, std::cell::Cell<u32>);

    impl Repo {
        fn new(name: &str) -> Self {
            let dir = std::env::temp_dir().join(format!("zkit-git-{name}-{}", std::process::id()));
            let _ = std::fs::remove_dir_all(&dir);
            std::fs::create_dir_all(&dir).unwrap();
            let repo = Self(dir, std::cell::Cell::new(0));
            repo.git(&["init", "-q", "-b", "main"]);
            repo
        }

        fn git(&self, args: &[&str]) {
            let status = Command::new("git")
                .args([
                    "-c",
                    "user.name=t",
                    "-c",
                    "user.email=t@t",
                    "-c",
                    "commit.gpgsign=false",
                ])
                .args(args)
                .current_dir(&self.0)
                .status()
                .unwrap();
            assert!(status.success(), "git {args:?}");
        }

        fn commit(&self) {
            self.1.set(self.1.get() + 1);
            self.git(&[
                "commit",
                "-q",
                "--allow-empty",
                "-m",
                &self.1.get().to_string(),
            ]);
        }

        fn status(&self) -> Option<Status> {
            status(&self.0, true)
        }
    }

    impl Drop for Repo {
        fn drop(&mut self) {
            let _ = std::fs::remove_dir_all(&self.0);
        }
    }

    fn branch(name: &str, dirty: bool, ahead: usize, behind: usize) -> Option<Status> {
        Some(Status {
            head: Head::Branch(name.into()),
            changes: Changes {
                dirty,
                ahead,
                behind,
            },
        })
    }

    #[test]
    fn shows_branch_of_repository_without_commits() {
        let repo = Repo::new("unborn");
        assert_eq!(repo.status(), branch("main", false, 0, 0));
    }

    #[test]
    fn marks_untracked_staged_and_modified_files_as_changes() {
        let repo = Repo::new("dirty");
        repo.commit();
        assert_eq!(repo.status(), branch("main", false, 0, 0));
        std::fs::write(repo.0.join("file"), "a").unwrap();
        assert_eq!(repo.status(), branch("main", true, 0, 0));
        repo.git(&["add", "file"]);
        assert_eq!(repo.status(), branch("main", true, 0, 0));
        repo.git(&["commit", "-q", "-m", "file"]);
        assert_eq!(repo.status(), branch("main", false, 0, 0));
        std::fs::write(repo.0.join("file"), "b").unwrap();
        assert_eq!(repo.status(), branch("main", true, 0, 0));
    }

    #[test]
    fn ignores_ignored_files() {
        let repo = Repo::new("ignored");
        std::fs::write(repo.0.join(".gitignore"), "target\n").unwrap();
        repo.git(&["add", ".gitignore"]);
        repo.commit();
        std::fs::create_dir(repo.0.join("target")).unwrap();
        std::fs::write(repo.0.join("target/out"), "x").unwrap();
        assert_eq!(repo.status(), branch("main", false, 0, 0));
    }

    #[test]
    fn shows_short_commit_when_detached() {
        let repo = Repo::new("detached");
        repo.commit();
        repo.git(&["checkout", "-q", "--detach"]);
        let Some(Status {
            head: Head::Detached(commit),
            ..
        }) = repo.status()
        else {
            panic!()
        };
        assert_eq!(commit.len(), 7);
    }

    #[test]
    fn counts_commits_ahead_and_behind_upstream() {
        let repo = Repo::new("upstream");
        repo.commit();
        repo.git(&["branch", "base"]);
        repo.commit();
        repo.git(&["update-ref", "refs/remotes/origin/main", "base"]);
        repo.git(&["config", "branch.main.remote", "origin"]);
        repo.git(&["config", "branch.main.merge", "refs/heads/main"]);
        repo.git(&[
            "config",
            "remote.origin.fetch",
            "+refs/heads/*:refs/remotes/origin/*",
        ]);
        assert_eq!(repo.status(), branch("main", false, 1, 0));
        repo.git(&["reset", "-q", "--hard", "base"]);
        repo.git(&["update-ref", "refs/remotes/origin/main", "HEAD@{1}"]);
        repo.commit();
        repo.commit();
        assert_eq!(repo.status(), branch("main", false, 2, 1));
    }

    #[test]
    fn cached_render_reuses_changes_only_for_the_same_head() {
        let repo = Repo::new("cached");
        repo.commit();
        std::fs::write(repo.0.join("file"), "a").unwrap();
        assert_eq!(repo.status(), branch("main", true, 0, 0));
        assert_eq!(status(&repo.0, false), branch("main", true, 0, 0));
        repo.git(&["switch", "-q", "-c", "other"]);
        assert_eq!(status(&repo.0, false), branch("other", false, 0, 0));
    }

    #[test]
    fn returns_nothing_outside_a_repository() {
        let dir = std::env::temp_dir().join(format!("zkit-git-none-{}", std::process::id()));
        std::fs::create_dir_all(&dir).unwrap();
        assert_eq!(status(&dir, true), None);
        let _ = std::fs::remove_dir_all(&dir);
    }
}
