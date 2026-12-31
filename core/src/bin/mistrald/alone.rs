//! What happens when nobody asks for anything: the disks are looked at once,
//! and the default system starts after a countdown.

use super::*;
use systems::Entry;

/// What happens if nobody asks for anything first.
pub enum Alone {
    /// The first look at the disks failed, so try once more.
    Look,
    Start { source: String, id: String },
}

impl Daemon {
    /// Called when the time in `alone` has passed.
    pub fn act_alone(&mut self) -> Result<()> {
        match self.alone.take() {
            Some((_, Alone::Look)) => self.first_look(),
            Some((_, Alone::Start { source, id })) => {
                eprintln!("starting {source} {id} by itself");
                let r = self.prepare(&source, &id, None, String::new()).and_then(|()| self.jump());
                if let Err(e) = &r {
                    self.found.notes.push(format!("{e:#}"));
                }
                r
            }
            None => Ok(()),
        }
    }

    /// The first look at the disks, on a thread, because one that is slow or missing
    /// takes seconds. Meanwhile `status` is answered with what is known without
    /// them, so that the menu can already be drawn. Returns everyone who asked for
    /// anything else.
    pub fn look_first(mut self, listener: &UnixListener) -> Result<(Self, Vec<Call>)> {
        use rustix::event::{poll, PollFd, PollFlags};
        let settings = self.settings.clone();
        let early = json!({"ok": self.status(Asker::Screen)});
        let (over, end) = UnixStream::pair()?;
        let look = thread::spawn(move || {
            let _end = end; // closes when the thread ends, even by a panic, which wakes the loop below
            if let Err(e) = self.first_look() {
                eprintln!("first look: {e:#}");
                self.alone = self.settings.auto_start.map(|_| (Instant::now() + Duration::from_secs(5), Alone::Look));
            }
            self
        });
        let mut waiting = vec![];
        loop {
            let mut fds = [PollFd::new(&over, PollFlags::IN), PollFd::new(listener, PollFlags::IN)];
            match poll(&mut fds, None) {
                Err(rustix::io::Errno::INTR) => continue,
                r => r?,
            };
            if !fds[0].revents().is_empty() {
                break;
            }
            let answered = receive(listener, &settings).and_then(|call| {
                if call.asker == Asker::Screen && matches!(call.request, Some(Request::Status)) {
                    return reply(&call.stream, &early);
                }
                waiting.push(call);
                Ok(())
            });
            if let Err(e) = answered {
                eprintln!("request: {e:#}");
            }
        }
        let daemon = look.join().map_err(|_| anyhow::anyhow!("looking at the disks crashed"))?;
        Ok((daemon, waiting))
    }

    pub fn first_look(&mut self) -> Result<()> {
        // Systemd started both along with this service. Starting them again only
        // waits until they are done.
        systemctl(&["start", "mistral-devices.service", "mistral-zfs.service"])?;
        self.look()?;
        // Partitions are mounted only when someone chooses them. For this one, the
        // owner did so by installing the menu from it.
        let device = self.settings.default.as_ref().and_then(|d| fs::canonicalize(d.partition.as_ref()?).ok());
        if let Some(p) = self.found.partitions.iter().find(|p| !p.opened && device.is_some() && fs::canonicalize(&p.partition.device).ok() == device) {
            let device = p.partition.device.clone();
            self.open_partition(&device)?;
        }
        self.count_down();
        Ok(())
    }

    /// Starts the countdown to the newest generation of the default system, unless
    /// that is still locked.
    pub fn count_down(&mut self) {
        let Some(seconds) = self.settings.auto_start else { return };
        self.alone = self.default_entry()
            .filter(|e| e.manifest.root.lock().is_none_or(|r| self.found.passphrases.contains_key(r)))
            .map(|e| (Instant::now() + Duration::from_secs(seconds), Alone::Start { source: e.source.clone(), id: e.manifest.id() }));
    }

    /// Entries are sorted, so the first one is the newest.
    pub fn default_entry(&self) -> Option<&Entry> {
        let root = &self.settings.default.as_ref()?.root;
        self.found.entries.iter().find(|e| e.manifest.root.dataset == *root)
    }
}
