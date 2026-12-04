import type { Branch, UserContext } from "@/lib/auth/context";

/** The branch chosen with ?branch=CODE, or the user's first branch. */
export function pickBranch(ctx: UserContext, code?: string): Branch | undefined {
  return ctx.branches.find((b) => b.code === code) ?? ctx.branches[0];
}
