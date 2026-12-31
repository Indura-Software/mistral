// What the system service says, and asking it for things.
import { useCallback, useEffect, useRef, useState } from "react";
import { send, type Entry, type Request, type Status } from "./daemon";
import type { Run } from "./parts";

/** `still`: a system is starting, so the disks are left alone. */
export function useService(still: boolean) {
  const [status, setStatus] = useState<Status | null>(null);
  const [error, setError] = useState<string | null>(null);
  const [busy, setBusy] = useState<string | null>("Looking for systems");
  /** The disks have been looked at once. Until then only the firmware's entries are known, and Enter must not restart into one of those. */
  const [looked, setLooked] = useState(false);
  const running = useRef(false);

  const run: Run = useCallback(async (request, label) => {
    running.current = true;
    setBusy(label);
    setError(null);
    try {
      const next = await send(request);
      // Boot and power replies carry no status: the machine is about to go.
      if (next.config) setStatus(next);
      return true;
    } catch (e) {
      setError(e instanceof Error ? e.message : String(e));
      return false;
    } finally {
      running.current = false;
      setBusy(null);
    }
  }, []);

  /** Asks without showing it. Never while something else is being done, or its older answer could replace the newer one. */
  const quietly = useCallback(async (request: Request) => {
    if (running.current) return;
    const next = await send(request).catch(() => null);
    if (next && !running.current) setStatus((now) => (JSON.stringify(now) === JSON.stringify(next) ? now : next));
  }, []);

  useEffect(() => {
    void run({ op: "status" }, "");
  }, [run]);

  const shut = status?.screen_locked;
  const recovery = !!status?.recovery;
  useEffect(() => {
    if (shut !== false) return;
    // The interface was started again while recovery is open. The service would refuse, and looks by itself when recovery is closed.
    if (recovery) return setLooked(true);
    void run({ op: "look" }, "Looking for systems").then(() => setLooked(true));
  }, [run, shut]);

  // Disks can come and go at any time. While recovery is open, a cable can be plugged in or a network joined.
  const watched = recovery ? "status" : shut === false && !still ? "look" : null;
  useEffect(() => {
    if (!watched) return;
    const timer = window.setInterval(() => void quietly({ op: watched }), 3000);
    return () => window.clearInterval(timer);
  }, [watched, quietly]);

  const forgive = useCallback(() => setError(null), []);
  return { status, error, forgive, busy, looked, running, run, quietly };
}

interface Starting {
  status: Status | null;
  run: Run;
  quietly: (request: Request) => Promise<void>;
  /** The countdown began. */
  onCount: (e: Entry) => void;
  /** The service is starting it, or null: it could not. */
  onStart: (e: Entry | null) => void;
}

/** When the default system starts by itself. Any key or click stops that. */
export function useStarting({ status, run, quietly, onCount, onStart }: Starting) {
  const [startsAt, setStartsAt] = useState<number | null>(null);
  const starting = status?.starting;
  const first = status?.entries.find((e) => e.source === starting?.source && e.id === starting.id);
  useEffect(() => {
    if (!starting || !first) return setStartsAt(null);
    setStartsAt(Date.now() + starting.ms);
    onCount(first);
    // The service does the starting, not this page. If it still answers afterwards, that has failed.
    const timer = window.setTimeout(async () => {
      onStart(first);
      await run({ op: "status" }, "Starting");
      onStart(null);
    }, starting.ms + 300);
    // Anyone at the keyboard or mouse decides for themselves.
    const stay = () => {
      window.clearTimeout(timer);
      setStartsAt(null);
      void quietly({ op: "stay" });
    };
    window.addEventListener("keydown", stay, { capture: true, once: true });
    window.addEventListener("pointerdown", stay, { capture: true, once: true });
    return () => {
      window.clearTimeout(timer);
      window.removeEventListener("keydown", stay, { capture: true });
      window.removeEventListener("pointerdown", stay, { capture: true });
    };
  }, [first?.source, first?.id, run, quietly]);
  return startsAt;
}
