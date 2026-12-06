"use client";

import { useActionState, useState } from "react";
import { miraTestAction, type TestState } from "@/lib/crm/actions";
import { SubmitButton } from "@/components/forms/ActionForm";

/** Try MIRA's tools as the voice agent would. Always a test: nothing is saved. */
export function MiraTest({ tools, examples }: { tools: readonly string[]; examples: Record<string, string> }) {
  const [state, action] = useActionState<TestState, FormData>(miraTestAction, {});
  const [tool, setTool] = useState(tools[0]);
  const [args, setArgs] = useState(examples[tools[0]] ?? "{}");
  return (
    <div>
      <form action={action} className="space-y-2">
        <select name="tool" className="field" value={tool} onChange={(e) => { setTool(e.target.value); setArgs(examples[e.target.value] ?? "{}"); }}>
          {tools.map((t) => <option key={t} value={t}>{t}</option>)}
        </select>
        <textarea name="args" rows={5} className="field font-mono text-xs" value={args} onChange={(e) => setArgs(e.target.value)} />
        <SubmitButton className="btn border border-black/10">Run test</SubmitButton>
      </form>
      {state.error && <p role="alert" className="mt-2 text-xs text-rose">{state.error}</p>}
      {state.result && <pre className="mt-3 max-h-80 overflow-auto rounded-xl bg-black/[0.04] p-3 text-[11px] leading-snug">{state.result}</pre>}
    </div>
  );
}
