// Where the keyboard goes by itself. Nothing else moves it, except the places
// that ask for a password, and the browser button once a network is joined.
import { useEffect, useRef, type RefObject } from "react";

const ROW = "[data-row]";

/** Focuses the current row of the pane, or else the first thing to use there. */
export function enter(pane: HTMLElement | null) {
  const to = pane?.querySelector<HTMLElement>(`${ROW}[aria-current="true"]`) ?? pane?.querySelector<HTMLElement>(`${ROW}, .eu-btn:not(:disabled)`);
  to?.focus();
}

/** Focuses the selected system in the list, or one `step` rows from it. */
export function focusList(list: HTMLElement | null, step: number) {
  const rows = [...(list?.querySelectorAll<HTMLElement>(ROW) ?? [])];
  const at = rows.findIndex((r) => r.getAttribute("aria-current") === "true");
  rows[Math.max(0, Math.min(rows.length - 1, at + step))]?.focus();
}

/** Up and Down walk the rows of a table, or a column of buttons. */
export function moveBetweenRows(e: React.KeyboardEvent<HTMLElement>) {
  const step = e.key === "ArrowDown" ? 1 : e.key === "ArrowUp" ? -1 : 0;
  if (!step) return;
  e.preventDefault();
  const rows = [...e.currentTarget.querySelectorAll<HTMLElement>(ROW)];
  const at = rows.indexOf(document.activeElement as HTMLElement);
  // Up from whatever is below the table goes back to its last row.
  const to = at < 0 ? (step < 0 ? rows.length - 1 : 0) : Math.max(0, Math.min(rows.length - 1, at + step));
  rows[to]?.focus();
}

/** Left and Right walk a row of buttons. */
export function moveBetweenButtons(e: React.KeyboardEvent<HTMLElement>) {
  const step = e.key === "ArrowRight" ? 1 : e.key === "ArrowLeft" ? -1 : 0;
  if (!step) return;
  e.preventDefault();
  const buttons = [...e.currentTarget.querySelectorAll<HTMLButtonElement>("button")];
  buttons[Math.max(0, Math.min(buttons.length - 1, buttons.indexOf(document.activeElement as HTMLButtonElement) + step))]?.focus();
}

export interface Situation {
  /** Something is being done, or a question is open. The keyboard waits. */
  blocked: boolean;
  /** What the pane shows, if it was opened to be used. Anything new here takes the keyboard. */
  page: unknown;
  /** The `page` the keyboard was last sent to. */
  last: unknown;
  /** Whatever had the keyboard is gone. */
  lost: boolean;
}

/** Whether the keyboard moves to the pane now. */
export const moves = ({ blocked, page, last, lost }: Situation) => !blocked && (lost || (page !== null && page !== last));

/** Sends the keyboard to the pane when it shows something new, and to the pane or the list when it would be nowhere. */
export function useFocus(pane: RefObject<HTMLElement | null>, list: RefObject<HTMLElement | null>, blocked: boolean, page: unknown) {
  const last = useRef<unknown>(null);
  // After every change, because any of them can take away what had it.
  useEffect(() => {
    const at = document.activeElement as HTMLButtonElement | null;
    const lost = !at || at === document.body || at.disabled;
    if (moves({ blocked, page, last: last.current, lost })) {
      enter(pane.current);
      if (document.activeElement === document.body) focusList(list.current, 0);
    }
    if (!blocked) last.current = page;
  });
}
