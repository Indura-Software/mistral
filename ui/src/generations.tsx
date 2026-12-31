import { useEffect, useRef, useState } from "react";
import { Button } from "./button";
import { stamp } from "./clock";
import type { Entry } from "./daemon";
import { Card } from "./parts";

export interface StartProps {
  /** When the first one starts by itself. */
  startsAt: number | null;
  onBoot: (e: Entry, cmdline: string) => void;
}

export function Generations({ name, entries, startsAt, onBoot }: { name: string; entries: Entry[] } & StartProps) {
  const [chosen, setChosen] = useState(0);
  const rows = useRef<HTMLTableSectionElement>(null);
  const field = useRef<HTMLTextAreaElement>(null);
  const entry = entries[Math.min(chosen, entries.length - 1)]!;
  const start = () => onBoot(entry, (field.current?.value ?? entry.cmdline).trim().replace(/\s+/g, " "));
  return (
    <>
      <Card title={name} jp="世代">
        <table className="eu-table">
          <thead>
            <tr><th>GEN</th><th>KERNEL</th><th>BUILT</th><th /></tr>
          </thead>
          <tbody
            ref={rows}
            onKeyDown={(e) => {
              if (e.repeat) return;
              if (e.key === "Enter" || e.key === " ") start();
              else if (e.key === "e" || e.key === "E") {
                const end = field.current?.value.length ?? 0;
                field.current?.focus();
                field.current?.setSelectionRange(end, end);
              }
              else return;
              e.preventDefault();
            }}
          >
            {entries.map((e, i) => (
              <tr key={`${e.source} ${e.id}`} data-row="" tabIndex={0} aria-current={e === entry} onFocus={() => setChosen(i)} onDoubleClick={start}>
                <td className="m-gen">{e.generation}</td>
                <td>{e.label}{e.specialisation && <small>{e.specialisation}</small>}</td>
                <td className="eu-td-mono">{stamp(new Date(e.created * 1000))}</td>
                <td>{i === 0 && <span className="eu-badge" data-variant="mint">Latest</span>}</td>
              </tr>
            ))}
          </tbody>
        </table>
      </Card>
      <label className="eu-field">
        <span className="eu-field-label">Kernel parameters</span>
        {/* The key makes a new field for each row, so that edits never carry over to another kernel. */}
        <textarea
          key={`${entry.source} ${entry.id}`}
          className="eu-textarea"
          ref={field}
          rows={3}
          spellCheck={false}
          defaultValue={entry.cmdline}
          onKeyDown={(e) => {
            if (e.key === "Enter") {
              e.preventDefault();
              if (!e.repeat) start();
            } else if (e.key === "Escape") {
              e.stopPropagation();
              e.currentTarget.value = entry.cmdline;
              rows.current?.querySelector<HTMLElement>('[aria-current="true"]')?.focus();
            }
          }}
        />
      </label>
      <Button data-variant="primary" onClick={start}>Start{startsAt && <Left until={startsAt} />}</Button>
    </>
  );
}

/** A component of its own, so that counting down does not draw the whole table again. */
function Left({ until }: { until: number }) {
  const [now, setNow] = useState(Date.now);
  useEffect(() => {
    const timer = window.setInterval(() => setNow(Date.now()), 200);
    return () => window.clearInterval(timer);
  }, []);
  return <span className="m-left">{Math.max(0, Math.ceil((until - now) / 1000))}</span>;
}
