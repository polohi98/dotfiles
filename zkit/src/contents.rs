use std::io::Read;
use std::os::macos::fs::MetadataExt;
use std::path::Path;

const LARGEST_FILE: u64 = 10_000_000;

// Reading a file that iCloud keeps online downloads it: https://github.com/apple-oss-distributions/xnu/blob/main/bsd/sys/stat.h
const SF_DATALESS: u32 = 0x4000_0000;

#[derive(Clone, Copy, Debug, PartialEq)]
pub enum Contents {
    Lines(usize),
    Items(usize),
    Unknown,
}

pub fn count_all(files: &[(&Path, &std::fs::Metadata)]) -> Vec<Contents> {
    let threads = std::thread::available_parallelism().map_or(1, usize::from);
    let share = files.len().div_ceil(threads).max(1);
    std::thread::scope(|scope| {
        let workers: Vec<_> = files
            .chunks(share)
            .map(|files| {
                scope.spawn(|| {
                    files
                        .iter()
                        .map(|(path, metadata)| count(path, metadata))
                        .collect::<Vec<_>>()
                })
            })
            .collect();
        workers
            .into_iter()
            .flat_map(|worker| worker.join().unwrap_or_default())
            .collect()
    })
}

fn count(path: &Path, metadata: &std::fs::Metadata) -> Contents {
    if metadata.st_flags() & SF_DATALESS != 0 {
        Contents::Unknown
    } else if metadata.is_dir() {
        std::fs::read_dir(path).map_or(Contents::Unknown, |items| Contents::Items(items.count()))
    } else if metadata.is_file() && metadata.len() <= LARGEST_FILE {
        std::fs::File::open(path)
            .ok()
            .and_then(text_lines)
            .map_or(Contents::Unknown, Contents::Lines)
    } else {
        Contents::Unknown
    }
}

fn text_lines(mut file: impl Read) -> Option<usize> {
    let mut buffer = [0; 64 * 1024];
    let mut lines = 0;
    let mut last = b'\n';
    loop {
        let chunk = match file.read(&mut buffer) {
            Ok(0) => return Some(lines + usize::from(last != b'\n')),
            Ok(length) => &buffer[..length],
            Err(error) if error.kind() == std::io::ErrorKind::Interrupted => continue,
            Err(_) => return None,
        };
        if chunk.contains(&0) {
            return None;
        }
        lines += chunk.iter().filter(|byte| **byte == b'\n').count();
        last = chunk[chunk.len() - 1];
    }
}
