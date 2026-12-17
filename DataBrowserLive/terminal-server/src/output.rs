//! The output of one terminal, kept on disk.
//!
//! Every byte has a position: the count of bytes that the terminal produced before it. The bytes
//! are in a folder of block files of `BLOCK` bytes each, and the name of a block file is the
//! position of its first byte. Dropping the oldest output deletes the oldest block file.

use std::fs::{self, File, OpenOptions};
use std::io::{self, Write};
use std::os::unix::fs::FileExt;
use std::path::PathBuf;

/// The size of one block file, and the most bytes that one read returns.
pub const BLOCK: u64 = 4 << 20;

pub struct Output {
    folder: PathBuf,
    /// The first position still kept. It is always the first position of a block.
    pub start: u64,
    /// The position after the last byte.
    pub end: u64,
    /// The most bytes to keep; 0 keeps everything.
    pub limit: u64,
    /// The block file that holds the position `end`, once it is open.
    last: Option<File>,
    /// True after `remove`: a process that still prints has nowhere to write.
    removed: bool,
}

impl Output {
    /// Open the output kept in `folder`, which is empty for a new terminal.
    pub fn open(folder: PathBuf, limit: u64) -> io::Result<Output> {
        fs::create_dir_all(&folder)?;
        // The names of the block files give the first position kept and the last block.
        let mut blocks: Vec<u64> = fs::read_dir(&folder)?
            .filter_map(|entry| entry.ok()?.file_name().to_str()?.parse().ok())
            .collect();
        blocks.sort();
        let start = blocks.first().copied().unwrap_or(0);
        let end = match blocks.last() {
            Some(&block) => block + fs::metadata(folder.join(name(block)))?.len(),
            None => 0,
        };
        Ok(Output { folder, start, end, limit, last: None, removed: false })
    }

    /// Add `bytes` after the last position, then drop the oldest blocks beyond the limit.
    pub fn append(&mut self, mut bytes: &[u8]) -> io::Result<()> {
        while !bytes.is_empty() && !self.removed {
            // A block that is full is followed by a new file.
            let block = self.end / BLOCK * BLOCK;
            if self.last.is_none() || self.end == block {
                let path = self.folder.join(name(block));
                self.last = Some(OpenOptions::new().create(true).append(true).open(path)?);
            }
            let room = (block + BLOCK - self.end) as usize;
            let (now, later) = bytes.split_at(room.min(bytes.len()));
            self.last.as_mut().unwrap().write_all(now)?;
            self.end += now.len() as u64;
            bytes = later;
        }
        // The block being written is always kept.
        while self.limit > 0 && self.end - self.start > self.limit && self.start + BLOCK <= self.end {
            fs::remove_file(self.folder.join(name(self.start)))?;
            self.start += BLOCK;
        }
        Ok(())
    }

    /// Read the kept part of the positions `from..to`, at most `BLOCK` bytes of it.
    pub fn read(&self, from: u64, to: u64) -> io::Result<Vec<u8>> {
        let from = from.max(self.start);
        let to = to.min(self.end).min(from + BLOCK);
        let mut bytes = vec![0; to.saturating_sub(from) as usize];
        let mut done = 0;
        // Each block file gives the part of the range that it holds.
        while done < bytes.len() {
            let position = from + done as u64;
            let block = position / BLOCK * BLOCK;
            let count = ((block + BLOCK - position) as usize).min(bytes.len() - done);
            let file = File::open(self.folder.join(name(block)))?;
            file.read_exact_at(&mut bytes[done..done + count], position - block)?;
            done += count;
        }
        Ok(bytes)
    }

    /// Delete the output from disk.
    pub fn remove(&mut self) {
        self.removed = true;
        self.last = None;
        let _ = fs::remove_dir_all(&self.folder);
    }
}

/// The name of the block file whose first byte has the position `block`.
fn name(block: u64) -> String {
    format!("{block:020}")
}
