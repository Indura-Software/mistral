import type { Ref } from "react";
import { moveBetweenRows } from "./focus";
import { Card } from "./parts";
import type { System } from "./systems";

interface SystemListProps {
  ref: Ref<HTMLElement>;
  all: System[];
  current: System | undefined;
  busy: boolean;
  onSelect: (s: System) => void;
  onEnter: (s: System) => void;
  onOver: (s: System | null) => void;
}

/** Moving through the list selects. Enter or Left opens. */
export function SystemList({ ref, all, current, busy, onSelect, onEnter, onOver }: SystemListProps) {
  return (
    <nav
      className="m-systems"
      ref={ref}
      aria-label="Systems"
      onKeyDown={(e) => {
        if (["Enter", " ", "ArrowLeft"].includes(e.key) && current) {
          e.preventDefault();
          if (!busy && !e.repeat) onEnter(current);
        } else moveBetweenRows(e);
      }}
    >
      <Card title="SYSTEMS" jp="系統監視">
        <table className="eu-table">
          <thead>
            <tr><th>SYSTEM</th><th>TYPE</th><th>SIZE</th><th>STATUS</th></tr>
          </thead>
          <tbody>
            {all.map((s) => (
              <tr key={s.key} data-row="" tabIndex={0} aria-current={s.key === current?.key} onFocus={() => onSelect(s)} onClick={() => !busy && onEnter(s)} onMouseEnter={() => onOver(s)} onMouseLeave={() => onOver(null)}>
                <td>{s.name}{s.note && <small>{s.note}</small>}</td>
                <td>{s.type}</td>
                <td className="eu-td-mono">{s.size ?? "–"}</td>
                <td><span className="eu-badge" data-variant={s.state[1]}>{s.state[0]}</span></td>
              </tr>
            ))}
          </tbody>
        </table>
      </Card>
    </nav>
  );
}
