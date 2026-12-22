import { makeHandler } from "./handler.mjs";
Deno.serve(makeHandler({
 base: Deno.env.get("SUPABASE_URL") ?? "",
 anon: Deno.env.get("SUPABASE_ANON_KEY") ?? "",
 service: Deno.env.get("SUPABASE_SERVICE_ROLE_KEY") ?? "",
 allowedOrigin: "https://ad19811114-cyber.github.io"
}));
