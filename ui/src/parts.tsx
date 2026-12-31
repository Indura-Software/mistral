// Small pieces that several pages share.
import type { ReactNode } from "react";
import type { Request } from "./daemon";
import type { System, Tone } from "./systems";

/** Sends a request and shows `label` meanwhile. Resolves to whether it worked. */
export type Run = (request: Request, label: string) => Promise<boolean>;

export function Title({ jp, children }: { jp: string; children: ReactNode }) {
  return (
    <h2 className="m-title">
      {children} <i aria-hidden="true">{jp}</i>
    </h2>
  );
}

interface AlertProps {
  text: string;
  /** What it is about. */
  name?: string;
  tone?: Tone;
}

export function Alert({ text, name, tone = "emergency" }: AlertProps) {
  return (
    <div className="eu-alert m-state" data-variant={tone} role={tone === "emergency" ? "alert" : "status"}>
      <span className="eu-alert-hazard" />
      <div className="eu-alert-body">
        <p className="eu-alert-desc">{name && <b>{name}</b>}{text}</p>
      </div>
    </div>
  );
}

/** Shown for every system, even a healthy one, and in one size, so that nothing below it moves. */
export function State({ system }: { system: System }) {
  return <Alert name={system.name} text={system.kind === "damaged" ? system.reason : system.state[0]} tone={system.state[1]} />;
}

/** The Sector Telemetry panel: a titled card around a table. */
export function Card({ title, jp, children }: { title: string; jp: string; children: ReactNode }) {
  return (
    <div className="eu-dash-card">
      <div className="eu-dash-card-head">
        <span className="eu-dash-card-title">
          {title}<span className="m-jp"> // <i>{jp}</i></span>
        </span>
      </div>
      {children}
    </div>
  );
}
