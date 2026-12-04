import { redirect } from "next/navigation";
import { getUserContext, homeFor } from "@/lib/auth/context";

export default async function Home() {
  const ctx = await getUserContext();
  redirect(homeFor(ctx.role));
}
