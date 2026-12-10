"use server";

import { revalidatePath } from "next/cache";
import { requireRole } from "@/lib/auth/context";
import { createClient } from "@/lib/supabase/server";
import { fail, type ActionState } from "@/lib/actions";

/** Server actions for Marketing (campaigns, content calendar) and Competitors. Owner and manager; the database enforces who may do what. */

const str = (f: FormData, k: string) => {
  const v = f.get(k);
  return v === null || String(v).trim() === "" ? undefined : String(v).trim();
};
const fields = (f: FormData, keys: string[]) => Object.fromEntries(keys.map((k) => [k, str(f, k) ?? ""]));
const mk = () => revalidatePath("/owner/marketing");
const comp = () => revalidatePath("/owner/competitors");

const CAMPAIGN_ACTIONS: Record<string, string> = {
  submit: "Sent to the owner for approval.", approve: "Approved.", reject: "Sent back with your note.",
  go_live: "Marked live.", complete: "Marked completed.", withdraw: "Withdrawn to draft.",
};
const POST_ACTIONS: Record<string, string> = {
  submit: "Sent for approval.", approve: "Approved.", reject: "Sent back with your note.", publish: "Marked published.",
  skip: "Skipped.", reopen: "Reopened as a draft.",
};

export async function saveCampaignAction(_p: ActionState, f: FormData): Promise<ActionState> {
  await requireRole("owner", "manager");
  const p = fields(f, ["id", "name", "channel", "branch_id", "objective", "start_date", "end_date", "budget", "brief", "offer", "audience", "landing_url"]);
  const { data, error } = await (await createClient()).rpc("save_campaign", { p });
  if (error) return { error: fail(error).error };
  mk();
  return { success: `Saved as draft ${(data as { code: string }).code}.` };
}

export async function campaignAction(_p: ActionState, f: FormData): Promise<ActionState> {
  await requireRole("owner", "manager");
  const action = str(f, "action") ?? "";
  const { error } = await (await createClient()).rpc("campaign_action", { p_id: str(f, "id"), p_action: action, p_note: str(f, "note") ?? null });
  if (error) return { error: fail(error).error };
  mk();
  return { success: CAMPAIGN_ACTIONS[action] ?? "Done." };
}

export async function saveContentAction(_p: ActionState, f: FormData): Promise<ActionState> {
  await requireRole("owner", "manager");
  const p = fields(f, ["id", "campaign_id", "branch_id", "channel", "format", "planned_for", "title", "caption", "script", "hashtags", "asset_url", "language", "status"]);
  const { error } = await (await createClient()).rpc("save_content", { p });
  if (error) return { error: fail(error).error };
  mk();
  return { success: p.id ? "Saved. Changes need approval again." : "Added to the calendar." };
}

export async function contentAction(_p: ActionState, f: FormData): Promise<ActionState> {
  await requireRole("owner", "manager");
  const action = str(f, "action") ?? "";
  const { error } = await (await createClient()).rpc("content_action", {
    p_id: str(f, "id"), p_action: action, p_note: str(f, "note") ?? null, p_url: str(f, "url") ?? null,
  });
  if (error) return { error: fail(error).error };
  mk();
  return { success: POST_ACTIONS[action] ?? "Done." };
}

export async function contentResultsAction(_p: ActionState, f: FormData): Promise<ActionState> {
  await requireRole("owner", "manager");
  const n = (k: string) => (str(f, k) === undefined ? null : Number(str(f, k)));
  const vals = [n("reach"), n("engagement"), n("enquiries")];
  if (vals.some((x) => x !== null && (!Number.isInteger(x) || x < 0))) return { error: "Use whole numbers." };
  const { error } = await (await createClient()).rpc("record_content_results", {
    p_id: str(f, "id"), p_reach: vals[0], p_engagement: vals[1], p_enquiries: vals[2],
  });
  if (error) return { error: fail(error).error };
  mk();
  return { success: "Results saved." };
}

export async function saveCompetitorAction(_p: ActionState, f: FormData): Promise<ActionState> {
  await requireRole("owner", "manager");
  const p = fields(f, ["id", "name", "nearest_branch", "distance_km", "price_tier", "rating", "review_count", "specialities", "website", "instagram", "maps_url", "notes"]);
  const { error } = await (await createClient()).rpc("save_competitor", { p: { ...p, active: f.get("inactive") === "on" ? false : true } });
  if (error) return { error: fail(error).error };
  comp();
  return { success: "Saved." };
}

export async function addObservationAction(_p: ActionState, f: FormData): Promise<ActionState> {
  await requireRole("owner", "manager");
  const p = fields(f, ["competitor_id", "observed_on", "kind", "channel", "observation", "suggested_response", "source_url"]);
  const { error } = await (await createClient()).rpc("add_competitor_observation", { p });
  if (error) return { error: fail(error).error };
  comp();
  revalidatePath("/owner/marketing");
  return { success: "Observation saved." };
}

export async function observationResponseAction(_p: ActionState, f: FormData): Promise<ActionState> {
  await requireRole("owner");
  const { error } = await (await createClient()).rpc("set_observation_response", {
    p_id: str(f, "id"), p_status: str(f, "status"), p_note: str(f, "note") ?? null,
  });
  if (error) return { error: fail(error).error };
  comp();
  return { success: "Updated." };
}

export async function addPriceAction(_p: ActionState, f: FormData): Promise<ActionState> {
  await requireRole("owner", "manager");
  const p = fields(f, ["competitor_id", "service_id", "their_service", "price", "observed_on", "source_url"]);
  const { error } = await (await createClient()).rpc("add_competitor_price", { p });
  if (error) return { error: fail(error).error };
  comp();
  return { success: "Price saved." };
}
