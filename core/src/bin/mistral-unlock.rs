//! What someone connected over SSH gets instead of a shell: unlock the system and
//! start it. It runs as an ordinary user and only passes requests on, so a hole
//! in it gives nobody more than mistrald allows.
//!
//! With a dataset as argument, it only unlocks that. nix/image/network-unlock.nix
//! uses this; sshd never passes an argument on.

use anyhow::{bail, Context, Result};
use rustix::termios::{isatty, tcgetattr, tcsetattr, LocalModes, OptionalActions};
use serde_json::{json, Value};
use std::io::{stderr, stdin, BufRead, BufReader, Write};
use std::os::unix::net::UnixStream;
use zeroize::Zeroizing;

fn main() {
    let dataset = std::env::args().nth(1);
    let r = dataset.as_deref().map_or_else(unlock, only);
    if let Err(e) = r {
        eprintln!("{e:#}");
        // Tells network-unlock.nix not to try again. After any other failure, such as
        // a menu that is still busy, it does.
        std::process::exit(if dataset.is_some() && e.to_string() == WRONG { 3 } else { 1 });
    }
}

const WRONG: &str = "Wrong passphrase";

fn only(dataset: &str) -> Result<()> {
    let passphrase = line()?;
    let now = send(json!({"op": "look"}))?;
    if now["locked"].as_array().into_iter().flatten().any(|l| l["dataset"] == dataset) {
        send(json!({"op": "unlock", "dataset": dataset, "passphrase": passphrase.as_str()}))?;
        println!("unlocked {dataset} over the network");
    }
    Ok(())
}

fn unlock() -> Result<()> {
    let terminal = isatty(stdin());
    let mut now = send(json!({"op": "look"}))?;
    let default = now["default"].as_str().unwrap_or_default().to_owned();

    // The dataset that holds the default system. Any other only if someone is there
    // to choose: a script would send its passphrase to the wrong one.
    let locked: Vec<String> = now["locked"].as_array().into_iter().flatten()
        .filter(|l| l["supported"] == true).filter_map(|l| l["dataset"].as_str().map(String::from)).collect();
    let usual = now["locked"].as_array().into_iter().flatten().find(|l| l["default"] == true && l["supported"] == true).and_then(|l| l["dataset"].as_str());
    let dataset = match usual {
        Some(d) => Some(d.to_owned()),
        None if !terminal || locked.is_empty() || !entries(&now, &default).is_empty() => None,
        None => choose("Unlock", &locked)?,
    };
    if let Some(dataset) = dataset {
        now = loop {
            let passphrase = ask(&format!("Passphrase for {dataset}: "), terminal)?;
            match send(json!({"op": "unlock", "dataset": dataset, "passphrase": passphrase.as_str()})) {
                Err(e) if terminal && e.to_string() == WRONG => eprintln!("{e}"),
                r => break r?,
            }
        };
    }

    let mut found = entries(&now, &default);
    if found.is_empty() && terminal {
        found = now["entries"].as_array().map(|a| a.iter().collect()).unwrap_or_default();
    }
    if found.is_empty() {
        bail!("Nothing to start");
    }
    let names: Vec<String> = found.iter().map(|e| {
        format!("{} {} {}", e["root"].as_str().unwrap_or_default(), e["id"].as_str().unwrap_or_default(), e["label"].as_str().unwrap_or_default())
    }).collect();
    let at = match terminal {
        true => choose("Start", &names)?.and_then(|n| names.iter().position(|x| *x == n)).unwrap_or(0),
        false => 0,
    };
    send(json!({"op": "boot", "source": found[at]["source"], "id": found[at]["id"]}))?;
    println!("Starting {}", names[at]);
    Ok(())
}

/// The generations of one system. The service sorts them, newest first.
fn entries<'a>(status: &'a Value, root: &str) -> Vec<&'a Value> {
    status["entries"].as_array().into_iter().flatten().filter(|e| e["root"] == root).collect()
}

fn send(request: Value) -> Result<Value> {
    let mut s = UnixStream::connect("/run/mistral/daemon.sock").context("The menu is not running")?;
    s.write_all(&Zeroizing::new(format!("{request}\n").into_bytes()))?;
    let mut line = String::new();
    BufReader::new(s).read_line(&mut line)?;
    let mut reply: Value = serde_json::from_str(&line).context("The menu did not answer")?;
    if let Some(e) = reply["error"].as_str() {
        bail!("{e}");
    }
    Ok(reply["ok"].take())
}

/// One of a list, by number. Enter takes the first.
fn choose(what: &str, names: &[String]) -> Result<Option<String>> {
    for (i, n) in names.iter().enumerate() {
        eprintln!("{:3}  {n}", i + 1);
    }
    loop {
        eprint!("{what} [1]: ");
        let answer = line()?;
        match answer.trim() {
            "" => return Ok(names.first().cloned()),
            n => if let Some(name) = n.parse::<usize>().ok().and_then(|n| names.get(n.checked_sub(1)?)) {
                return Ok(Some(name.clone()));
            },
        }
    }
}

fn ask(question: &str, terminal: bool) -> Result<Zeroizing<String>> {
    if !terminal {
        return line();
    }
    eprint!("{question}");
    stderr().flush()?;
    let before = tcgetattr(stdin())?;
    let mut quiet = before.clone();
    quiet.local_modes.remove(LocalModes::ECHO);
    tcsetattr(stdin(), OptionalActions::Flush, &quiet)?;
    let answer = line();
    tcsetattr(stdin(), OptionalActions::Now, &before)?;
    eprintln!();
    answer
}

fn line() -> Result<Zeroizing<String>> {
    let mut text = Zeroizing::new(String::new());
    if stdin().lock().read_line(&mut text)? == 0 {
        bail!("Nothing was typed");
    }
    let end = text.trim_end_matches(['\r', '\n']).len();
    text.truncate(end);
    Ok(text)
}
