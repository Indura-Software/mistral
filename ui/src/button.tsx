import type { ComponentProps, ReactNode } from "react";

/** Evangelion UI's own button is see-through, which is hard to read over a moving background. `m-btn` makes it black. */
export function Button({ children, ...rest }: ComponentProps<"button"> & { "data-variant"?: string; "data-row"?: string }) {
  return (
    <button {...rest} className="eu-btn m-btn">
      {children}
    </button>
  );
}

/** What a key does. With `press`, clicking does the same, by sending that key to whatever has the keyboard. So there is one way everything works, and the keyboard stays where it was. */
export function Key({ k, press, children }: { k: string; press?: string; children: ReactNode }) {
  const click = () => {
    const at = document.activeElement ?? document.body;
    if (press === "Enter" && at instanceof HTMLButtonElement) at.click();
    else at.dispatchEvent(new KeyboardEvent("keydown", { key: press, bubbles: true, cancelable: true }));
  };
  return (
    <button className="m-key" type="button" tabIndex={-1} disabled={!press} onMouseDown={(e) => e.preventDefault()} onClick={click}>
      <kbd className="m-pane">{k}</kbd> {children}
    </button>
  );
}

/** A small sign at the top. With `onClick`, a button as well. */
export function Plate({ on, disabled, onClick, children }: { on?: boolean; disabled?: boolean; onClick?: () => void; children: ReactNode }) {
  return (
    <button className="m-pane m-plate" type="button" data-on={on} disabled={disabled || !onClick} onClick={onClick}>
      {children}
    </button>
  );
}
