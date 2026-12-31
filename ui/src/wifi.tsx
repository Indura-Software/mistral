import { useEffect, useRef, useState } from "react";
import type { Question } from "./ask";
import { Button } from "./button";
import type { Network, Request, Status } from "./daemon";
import { Card, type Run } from "./parts";

interface WifiProps {
  wifi: NonNullable<Status["wifi"]>;
  busy: string | null;
  run: Run;
  quietly: (request: Request) => Promise<void>;
  asking: boolean;
  ask: (q: Question) => void;
  onDone: () => void;
}

export function Wifi({ wifi, busy, run, quietly, asking, ask, onDone }: WifiProps) {
  const browser = useRef<HTMLButtonElement>(null);
  const [joined, setJoined] = useState(false);

  useEffect(() => {
    if (asking) return;
    const timer = window.setInterval(() => void quietly({ op: "wifi_look" }), 5000);
    return () => window.clearInterval(timer);
  }, [asking, quietly]);

  useEffect(() => {
    if (joined && !busy && !asking) browser.current?.focus();
  }, [busy, asking, joined]);

  const join = async (n: Network, password: string) => {
    setJoined(false);
    const ok = await run({ op: "wifi_join", id: n.id, password }, `Joining ${n.name}`);
    if (ok) setJoined(true);
    return ok;
  };
  const choose = (n: Network) => {
    if (busy || n.security === "unsupported") return;
    if (n.security === "open") void join(n, "");
    else ask({ jp: "無線", title: n.name, action: "Join", submit: (password) => join(n, password) });
  };

  return (
    <>
      <Card title="NETWORK" jp="通信">
        <table className="eu-table">
          <thead>
            <tr><th>NAME</th><th>SIGNAL</th><th>STATUS</th></tr>
          </thead>
          <tbody>
            {wifi.networks.map((n) => {
              const here = n.name === wifi.connected;
              const usable = n.security !== "unsupported";
              const [label, tone] = here ? ["Joined", "mint"] : { open: ["Open", "amber"], password: ["Password", "blue"], unsupported: ["Unsupported", "monolith"] }[n.security];
              return (
                <tr
                  key={n.id}
                  data-row={usable ? "" : undefined}
                  tabIndex={usable ? 0 : undefined}
                  aria-current={here}
                  aria-disabled={!usable}
                  onClick={() => choose(n)}
                  onKeyDown={(e) => {
                    if (e.key !== "Enter" && e.key !== " ") return;
                    e.preventDefault();
                    if (!e.repeat) choose(n);
                  }}
                >
                  <td>{n.name}</td>
                  <td className="eu-td-mono">{n.bars * 25}%</td>
                  <td><span className="eu-badge" data-variant={tone}>{label}</span></td>
                </tr>
              );
            })}
          </tbody>
        </table>
      </Card>
      {wifi.connected && (
        <Button data-variant="primary" ref={browser} disabled={!!busy} onClick={async () => { if (await run({ op: "browser", password: "" }, "Opening browser")) onDone(); }}>
          Browser
        </Button>
      )}
      {busy && <p className="m-wait">{busy}</p>}
    </>
  );
}
