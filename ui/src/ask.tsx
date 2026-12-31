import { useEffect, useRef, type FormEvent } from "react";
import { Button } from "./button";

export interface Question {
  jp: string;
  title: string;
  action: string;
  /** Resolves to whether the password was right. */
  submit: (password: string) => Promise<boolean>;
}

/** The one place a password is typed, other than the lock screen. */
export function Ask({ question, busy, error, onClose }: { question: Question; busy: string | null; error: string | null; onClose: () => void }) {
  // Uncontrolled: React would keep the password in its state, and earlier versions of it too.
  const input = useRef<HTMLInputElement>(null);
  useEffect(() => {
    if (!busy) input.current?.focus();
  }, [busy]);

  const submit = async (e: FormEvent) => {
    e.preventDefault();
    const field = input.current;
    if (!field?.value || busy) return;
    const password = field.value;
    field.value = "";
    if (await question.submit(password)) onClose();
  };

  return (
    <>
      <div className="eu-dialog-backdrop" onClick={() => !busy && onClose()} />
      <form className="eu-dialog" role="dialog" aria-modal="true" aria-label={question.title} onSubmit={submit}>
        <div className="eu-dialog-inner">
          <span className="eu-dialog-jp" aria-hidden="true">{question.jp}</span>
          <h2 className="eu-dialog-title">{question.title}</h2>
          <input className="eu-input" ref={input} type="password" autoComplete="off" aria-label="Password" aria-invalid={!!error} />
          <p className="m-ask-error" role="alert">{error}</p>
          <div className="eu-dialog-actions">
            <Button type="button" disabled={!!busy} onClick={onClose}>Cancel</Button>
            <Button data-variant="primary" disabled={!!busy}>{busy ?? question.action}</Button>
          </div>
        </div>
      </form>
    </>
  );
}
