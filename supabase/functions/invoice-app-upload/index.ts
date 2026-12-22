import { makeHandler } from "./handler.mjs";
import { PILOT_STORE_ID } from "./deployment-config.ts";
Deno.serve(makeHandler({
 base: Deno.env.get("SUPABASE_URL") ?? "",
 anon: Deno.env.get("SUPABASE_ANON_KEY") ?? "",
 service: Deno.env.get("SUPABASE_SERVICE_ROLE_KEY") ?? "",
 allowedStore: PILOT_STORE_ID,
 allowedOrigin: "https://ad19811114-cyber.github.io"
}));
