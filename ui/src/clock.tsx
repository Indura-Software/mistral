import { useEffect, useState } from "react";

const two = (n: number) => String(n).padStart(2, "0");
const DAYS = ["Sun", "Mon", "Tue", "Wed", "Thu", "Fri", "Sat"];

const day = (d: Date) => `${two(d.getMonth() + 1)}/${two(d.getDate())}/${two(d.getFullYear() % 100)}`;

/** 12/24/26 21:05, in the computer's time zone. */
export const stamp = (d: Date) => `${day(d)} ${two(d.getHours())}:${two(d.getMinutes())}`;

/** Each digit in a cell of its own: the display font's digits differ in width, which would push the date about. */
function Digits({ n }: { n: number }) {
  return [...two(n)].map((d, i) => <i key={i}>{d}</i>);
}

export function Clock({ zone }: { zone: string }) {
  const [now, setNow] = useState(() => new Date());
  useEffect(() => {
    let timer = 0;
    const tick = () => {
      setNow(new Date());
      timer = window.setTimeout(tick, 1000 - (Date.now() % 1000));
    };
    tick();
    return () => window.clearTimeout(timer);
  }, []);
  return (
    <time className="m-clock" dateTime={now.toISOString()}>
      <b>
        <Digits n={now.getHours()} />:<Digits n={now.getMinutes()} />
        <small>
          <Digits n={now.getSeconds()} />
        </small>
      </b>
      <span>
        {day(now)} {DAYS[now.getDay()]}
        <small>{zone.replace(/_/g, " ")}</small>
      </span>
    </time>
  );
}
