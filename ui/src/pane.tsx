// What the left side shows for a system, and the power menu.
import { Button } from "./button";
import { Generations, type StartProps } from "./generations";
import { Alert, Title, type Run } from "./parts";
import type { System } from "./systems";

interface PaneProps extends StartProps {
  system: System | undefined;
  /** It was opened, not just selected. */
  inside: boolean;
  busy: string | null;
  run: Run;
}

export function Pane({ system, inside, busy, run, startsAt, onBoot }: PaneProps) {
  if (busy) return <p className="m-wait">{busy}</p>;
  if (!system || !inside || system.kind === "damaged") return null;
  if (system.kind === "locked") return <Alert text={`${system.dataset} uses a key file. Only passphrases can be entered here; use the recovery terminal.`} />;
  if (system.kind === "other") {
    return (
      <Button data-variant="primary" onClick={() => void run({ op: "other", id: system.id }, "Restarting")}>
        Restart into {system.name}
      </Button>
    );
  }
  if (system.entries.length === 0) return <p className="m-text">Nothing to start here.</p>;
  return <Generations name={system.name} entries={system.entries} startsAt={startsAt} onBoot={onBoot} />;
}

export function PowerMenu({ run, busy }: { run: Run; busy: string | null }) {
  const go = (action: "reboot" | "poweroff" | "firmware") => () => void run({ op: "power", action }, "Goodbye");
  return (
    <div className="m-form">
      <Title jp="電源">Power</Title>
      <Button data-row="" disabled={!!busy} onClick={go("reboot")}>Restart</Button>
      <Button data-row="" disabled={!!busy} onClick={go("poweroff")}>Shut down</Button>
      <Button data-row="" disabled={!!busy} onClick={go("firmware")}>Firmware settings</Button>
    </div>
  );
}
