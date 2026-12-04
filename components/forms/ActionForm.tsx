"use client";

import { useActionState } from "react";
import { useFormStatus } from "react-dom";
import type { ActionState } from "@/lib/actions";

type Action = (prev: ActionState, formData: FormData) => Promise<ActionState>;

/** A form bound to a server action that shows its error or success message inline. */
export function ActionForm({
  action,
  children,
  className,
}: {
  action: Action;
  children: React.ReactNode;
  className?: string;
}) {
  const [state, formAction] = useActionState<ActionState, FormData>(action, {});
  return (
    <form action={formAction} className={className}>
      {children}
      {state.error && <p role="alert" className="mt-2 w-full text-xs text-rose">{state.error}</p>}
      {state.success && <p role="status" className="mt-2 w-full text-xs text-emerald">{state.success}</p>}
    </form>
  );
}

/** Submit button that disables itself while its form is being sent. */
export function SubmitButton({
  children,
  className = "btn-primary",
  name,
  value,
}: {
  children: React.ReactNode;
  className?: string;
  name?: string;
  value?: string;
}) {
  const { pending } = useFormStatus();
  return (
    <button type="submit" name={name} value={value} disabled={pending} className={className}>
      {pending ? "Working…" : children}
    </button>
  );
}
