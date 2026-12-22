// Server-only configuration. The pilot is disabled unless a specific store is authorized.
export const PILOT_STORE_ID = Deno.env.get("INVOICE_APP_PILOT_STORE_ID") ?? "";
