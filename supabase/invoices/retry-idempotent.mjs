// Retries only explicitly idempotent operations. Never use for LINE reply/push.
// The request factory must return a fresh, replayable body for each attempt.
const transient = new Set([408, 429, 500, 502, 503, 504]);
const sleep = ms => new Promise(resolve => setTimeout(resolve, ms));
function retryAfterMs(value, now) {
  if (value == null || value.trim() === "") return 0;
  if (/^\d+(?:\.\d+)?$/.test(value)) return Math.max(0, Number(value) * 1000);
  const date = Date.parse(value);
  return Number.isFinite(date) ? Math.max(0, date - now) : 0;
}
export async function retryIdempotent(request, {
  fetcher = fetch, now = Date.now, wait = sleep, budgetMs = 15000,
  attemptMs = 6000, maxAttempts = 3, baseDelayMs = 200,
} = {}) {
  if (typeof request !== "function" || !Number.isInteger(maxAttempts) ||
      maxAttempts < 1 || maxAttempts > 3 || !Number.isFinite(budgetMs) ||
      budgetMs <= 0 || !Number.isFinite(attemptMs) || attemptMs <= 0 ||
      !Number.isFinite(baseDelayMs) || baseDelayMs < 0) throw new TypeError("Invalid retry configuration");
  const deadline = now() + budgetMs;
  for (let attempt = 0; attempt < maxAttempts; attempt++) {
    const remaining = deadline - now();
    if (remaining <= 0) throw new Error("Time budget exhausted");
    const [url, init] = request();
    let response;
    try {
      response = await fetcher(url, { ...init, signal: AbortSignal.timeout(Math.max(1, Math.floor(Math.min(remaining, attemptMs)))) });
    } catch (error) {
      // Invalid configuration/programming errors must not be blindly retried.
      if (!(error instanceof TypeError) && error?.name !== "TimeoutError" && error?.name !== "AbortError") throw error;
      const delay = baseDelayMs * 2 ** attempt;
      if (attempt + 1 >= maxAttempts || now() + delay >= deadline) throw error;
      await wait(delay);
      continue;
    }
    if (!transient.has(response.status) || attempt + 1 >= maxAttempts) return response;
    const delay = Math.max(baseDelayMs * 2 ** attempt, retryAfterMs(response.headers.get("retry-after"),now()));
    if (now() + delay >= deadline) return response;
    // Release resources from the failed attempt; never consume / log the body.
    try { await response.body?.cancel(); } catch {}
    await wait(delay);
  }
  throw new Error("Retry attempts exhausted");
}
