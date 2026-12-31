import { useEffect, useState } from "react";
import { shown } from "./daemon";

/** Runs `then` once what is on the page now has been drawn. The first callback comes before that, so it takes a second. */
const drawn = (then: () => void) => requestAnimationFrame(() => requestAnimationFrame(then));

/** Takes the logo away once the menu is `filled` and drawn with its fonts, so that nobody sees it assemble itself. */
export function useReveal(filled: boolean) {
  const [ready, setReady] = useState(false);
  useEffect(() => {
    if (ready) return;
    // A slow disk or a missing font must not keep the menu away for good.
    const timer = window.setTimeout(() => setReady(true), filled ? 1000 : 4000);
    // The browser asks for a font only when it draws text with it, so before that `fonts.ready` means nothing.
    if (filled) drawn(() => void document.fonts.ready.then(() => setReady(true)));
    return () => window.clearTimeout(timer);
  }, [filled, ready]);
  useEffect(() => {
    if (ready) drawn(shown);
  }, [ready]);
}
