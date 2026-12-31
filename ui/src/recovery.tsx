import { Button } from "./button";
import { moveBetweenButtons } from "./focus";
import { Title } from "./parts";

export type Tool = "terminal" | "browser" | "wifi_scan";

export function Recovery({ busy, open }: { busy: string | null; open: (op: Tool, action: string) => void }) {
  return (
    <div className="m-form">
      <Title jp="復旧">Recovery</Title>
      <div className="m-actions" onKeyDown={moveBetweenButtons}>
        <Button data-variant="primary" disabled={!!busy} onClick={() => open("terminal", "Terminal")}>Terminal</Button>
        <Button disabled={!!busy} onClick={() => open("wifi_scan", "Network")}>Network</Button>
        <Button disabled={!!busy} onClick={() => open("browser", "Browser")}>Browser</Button>
      </div>
      {busy && <p className="m-wait">{busy}</p>}
    </div>
  );
}
