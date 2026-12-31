import { useCallback, useEffect, useRef, useState } from "react";
import { Ask, type Question } from "./ask";
import { Background } from "./background";
import { Button, Key, Plate } from "./button";
import { Clock } from "./clock";
import custom from "./custom";
import type { Entry } from "./daemon";
import { EvaEmergencyHex } from "./evangelion/emergency-hex";
import { EvaShell } from "./evangelion/shell";
import { focusList, moveBetweenRows, useFocus } from "./focus";
import { Lock } from "./lock";
import { Pane, PowerMenu } from "./pane";
import { Alert, State, Title } from "./parts";
import { Recovery, type Tool } from "./recovery";
import { useReveal } from "./reveal";
import { FINE } from "./scene";
import { useService, useStarting } from "./service";
import type { Slots } from "./slots";
import { SCENES, dress } from "./themes";
import { SystemList } from "./systemlist";
import { keyOf, nothing, pick, systems, type System } from "./systems";
import { Wifi } from "./wifi";

const { Header, Booting }: Slots = custom;

type Panel = "main" | "recovery" | "wifi" | "power";

export function App() {
  const [panel, setPanel] = useState<Panel>("main");
  const [booting, setBooting] = useState<Entry | null>(null);
  const [choice, setChoice] = useState<string | null>(null);
  /** The system whose kernels are on the left. An object, not just the key, so that opening the same one again counts as a change and sends the keyboard there. */
  const [entered, setEntered] = useState<{ key: string } | null>(null);
  const [question, setQuestion] = useState<Question | null>(null);
  /** The system the mouse is over. */
  const [over, setOver] = useState<string | null>(null);

  const { status, error, forgive, busy, looked, running, run, quietly } = useService(!!booting);
  const shut = status?.screen_locked;
  useReveal(!!status && (shut || looked));

  const choose = (key: string) => {
    setChoice(key);
    setEntered({ key });
  };
  const startsAt = useStarting({ status, run, quietly, onCount: (e) => choose(keyOf(e)), onStart: setBooting });

  const work = useRef<HTMLElement>(null);
  const list = useRef<HTMLElement>(null);

  const close = useCallback(() => {
    setQuestion(null);
    forgive();
  }, [forgive]);

  useEffect(() => {
    const onKey = (e: KeyboardEvent) => {
      if (booting || shut) return;
      // Function keys, because letters would end up in the passphrase field.
      const target = ({ Escape: "main", F9: "recovery", F10: "power" } as const)[e.key];
      if (!target) return;
      e.preventDefault();
      if (running.current) return;
      close();
      // Escape closes a question first, and leaves the page behind it alone.
      if (question && target === "main") return;
      setPanel(target);
    };
    window.addEventListener("keydown", onKey);
    return () => window.removeEventListener("keydown", onKey);
  }, [booting, shut, question, close]);

  const all = status ? systems(status) : [];
  const system = pick(all, choice);
  const inside = !!system && entered !== null && pick(all, entered.key)?.key === system.key;
  const page = booting ? null : panel !== "main" ? panel : status?.recovery ? "open" : inside ? entered : null;
  useFocus(work, list, !!busy || !!question, page);

  const boot = (entry: Entry, cmdline: string) => {
    const edited = cmdline !== entry.cmdline;
    const go = async (password: string) => {
      setBooting(entry);
      const ok = await run({ op: "boot", source: entry.source, id: entry.id, cmdline: edited ? cmdline : null, password }, "Verifying");
      if (!ok) setBooting(null);
      return ok;
    };
    // Without a passphrase in the way, changing parameters is as good as a root shell.
    if (edited && !entry.encrypted && status?.rescue_password) setQuestion({ jp: "復旧", title: "Recovery password", action: "Start", submit: go });
    else void go("");
  };

  /** From wherever it is called, the recovery page is shown, because that is where its progress and errors appear. */
  const openRecovery = (op: Tool, action: string) => {
    setPanel("recovery");
    const submit = async (password: string) => {
      const ok = await run({ op, password }, { terminal: "Opening terminal", browser: "Connecting", wifi_scan: "Looking for networks" }[op]);
      if (ok) setPanel(op === "wifi_scan" ? "wifi" : "main");
      return ok;
    };
    if (status?.rescue_password) setQuestion({ jp: "復旧", title: "Recovery password", action, submit });
    else void submit("");
  };

  /** Does whatever it takes to list a system's kernels: asks for its passphrase, or opens its partition. */
  const open = async (s: System) => {
    setChoice(s.key);
    if (s.kind === "locked" && s.supported) {
      setQuestion({
        jp: "解錠",
        title: s.name,
        action: "Unlock",
        submit: async (passphrase) => {
          const ok = await run({ op: "unlock", dataset: s.dataset, passphrase }, "Unlocking");
          if (ok) choose(s.key);
          return ok;
        },
      });
      return;
    }
    if (s.kind === "partition" && !s.partition.opened && !(await run({ op: "open_partition", device: s.partition.device }, "Opening"))) return;
    choose(s.key);
  };

  if (!status) {
    return (
      <EvaShell>
        <div className="m-center">{error && <Alert text={error} />}</div>
      </EvaShell>
    );
  }

  const listed = panel === "main" && !booting && !status.recovery && looked;
  // The selected one, or a damaged one under the mouse: selecting that does nothing, so hovering is how to learn what is wrong with it.
  const described = all.find((s) => s.key === over && s.kind === "damaged") ?? system;
  const secure = status.secure_boot === "on";
  const calm = status.config.motion === "reduced";
  const look = dress(status.config.theme);
  const scene = SCENES[status.config.theme];
  // The themes with a scene have no kanji.
  const plain = !status.config.kanji || !!scene;
  const shell = `${look.className} ${FINE ? "m-fine" : ""} ${calm ? "m-calm" : ""} ${plain ? "m-plain" : ""}`;
  const mood = error ? "error" : busy ? "busy" : system?.kind === "locked" ? "locked" : "idle";

  const secureBoot = <span className="m-secure"><i aria-hidden="true">保護</i> Secure Boot {secure ? "on" : "off"}</span>;

  if (shut) {
    return (
      <EvaShell theme={look.theme} className={shell}>
        <Lock calm={calm} onTry={(password) => run({ op: "enter", password }, "Checking")}>
          {Header ? <Header name={status.config.name} /> : <h1>{status.config.name}</h1>}
          <div className="m-foot">
            <Clock zone={status.config.time_zone} />
            {secureBoot}
          </div>
        </Lock>
      </EvaShell>
    );
  }

  return (
    <EvaShell theme={look.theme} className={shell}>
      <Background choice={status.config.backdrop} scene={scene} mood={mood} calm={calm} />
      <div className="m-page" inert={!!question}>
        <header className="m-top">
          {Header ? <Header name={status.config.name} /> : <h1>{status.config.name}</h1>}
          <div className="m-plates">
            {status.recovery && <Plate>Recovery open</Plate>}
            <Plate on={status.online} disabled={!!busy || !!booting} onClick={() => openRecovery("wifi_scan", "Network")}>{status.online ? "Online" : "Offline"}</Plate>
          </div>
        </header>

        <main className="m-body">
          <section
            className="m-work"
            ref={work}
            onKeyDown={(e) => {
              if (e.target instanceof HTMLTextAreaElement) return;
              if (listed && e.key === "ArrowRight") {
                e.preventDefault();
                focusList(list.current, 0);
              } else moveBetweenRows(e);
            }}
          >
            {error && !question ? <Alert text={error} /> : listed && described && <State system={described} />}
            {listed && !busy && nothing(all) && <Alert text="No bootable partitions found" />}
            {status.notes.map((n) => (
              <p className="m-note" key={n}>{n}</p>
            ))}

            {booting && Booting ? (
              <Booting entry={booting} calm={calm} />
            ) : booting ? (
              <div className="m-boot" role="status">
                <EvaEmergencyHex word="BOOT" tone="amber" lit ignite={!calm} size={180} decorative />
                <h2>Starting generation {booting.id}</h2>
                <p className="m-dim">{booting.label}</p>
              </div>
            ) : panel === "recovery" ? (
              <Recovery busy={busy} open={openRecovery} />
            ) : panel === "wifi" && status.wifi ? (
              <Wifi wifi={status.wifi} busy={busy} run={run} quietly={quietly} asking={!!question} ask={setQuestion} onDone={() => setPanel("main")} />
            ) : panel === "power" ? (
              <PowerMenu run={run} busy={busy} />
            ) : status.recovery ? (
              <div className="m-form">
                <Title jp="復旧">Recovery is open</Title>
                <Button data-variant="primary" disabled={!!busy} onClick={() => void run({ op: "leave" }, "Closing recovery")}>
                  {busy ?? "Close recovery"}
                </Button>
              </div>
            ) : (
              <Pane key={system?.key} system={system} inside={inside} busy={busy} run={run} startsAt={startsAt} onBoot={boot} />
            )}
          </section>

          {listed && (
            <SystemList
              ref={list}
              all={all}
              current={system}
              busy={!!busy}
              onSelect={(s) => {
                setChoice(s.key);
                if (s.key !== system?.key) setEntered(null);
              }}
              onEnter={(s) => void open(s)}
              onOver={(s) => setOver(s?.key ?? null)}
            />
          )}
          <Clock zone={status.config.time_zone} />
        </main>

        <footer className="m-keys">
          <Key k="↑ ↓">Choose</Key>
          {listed && <Key k="← →">Systems</Key>}
          {startsAt && <Key k="Any key">Stop</Key>}
          <Key k="Enter" press="Enter">{listed && !inside ? "Open" : "Start"}</Key>
          {listed && inside && "entries" in system && system.entries.length > 0 && <Key k="E" press="e">Edit parameters</Key>}
          {status.recovery && <Key k="F2">Open windows</Key>}
          <Key k="F9" press="F9">Recovery</Key>
          <Key k="F10" press="F10">Power</Key>
          <Key k="Esc" press="Escape">Back</Key>
          <span className="m-corner">
            {status.version}
            {secureBoot}
          </span>
        </footer>
      </div>
      {question && <Ask question={question} busy={busy} error={error} onClose={close} />}
    </EvaShell>
  );
}
