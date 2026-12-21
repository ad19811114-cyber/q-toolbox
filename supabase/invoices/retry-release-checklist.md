# Invoice receive retry: staging and release checklist

Reusable, bounded retry utility: `retry-idempotent.mjs`. Run the unit tests with `node --test tests/invoice-retry.test.mjs` (Node 22+).

## Integration scope

- Only retry transient HTTP failures (408, 429, 500, 502, 503, 504) and network/timeout failures, bounded to three calls and a per-operation time budget. Respect Retry-After within the remaining budget; do not override it.
- For image GET, use a request factory returning the original URL and authorization headers, with a 15 s total budget and 6 s per-attempt cap.
- For storage writes, retry only if the object path is deterministically derived from the image SHA-256 and retries use identical bytes and media type. Preserve the existing private bucket and its policies.
- For inbox insertion, retry only if the existing unique keys and ignore-duplicate semantics are intact; reuse the exact same row.
- Never retry a LINE reply/push with this helper. Do not store sender IDs, tokens, image contents, or private configuration in logs or in this repository.
- Preserve signature validation, all existing post/verification rules, and the current response behavior. On exhausted retry, do not treat the failure as success. A timeout following a successful insert can leave notification delivery uncertain; do not send duplicate replies.
- This helper retries the HTTP request up to response headers. Interrupted image-body downloads must still fail safely; full body/read retry and durable queueing are separate work.
- LINE webhook redelivery is not guaranteed and requires channel settings confirmation: https://developers.line.biz/en/docs/messaging-api/receiving-messages. Long-running webhooks are not a substitute for a durable receive queue.

## Verification and release gates

Unit tests cover success, transient network/HTTP failure, bounded retry, permanent failure, Retry-After, time budget, timeout, and replayable bodies. A local mock integration of the current receiver with the helper passed signature rejection, transient GET/storage/DB recovery, permanent error, exhausted storage retry, and empty webhook tests. No real LINE requests were made.

Before production release: re-read the deployed function and compare its active version with the integration target, preserve a private rollback snapshot, verify actual idempotency constraints, check redelivery settings, deploy without changing existing secret values or public/private access, test a newly received approved sample, compare inbox/storage/ledger totals, and inspect logs. Revert on any regression. Do not publicly publish actual store identifiers or the production function's configuration.

Release state before deployment: helper and tests in GitHub; integration mock-tested. See the release record below for current status.

## Release record — 2026-12-22

- Existing receipt endpoint updated from version 3 to version 4. Exact previous deployment backed up privately; no secret values or production store identifiers are published here.
- Three-attempt bounded retry helper integrated for image GET, content-addressed upload, and idempotent inbox insertion. Error-stage logging contains no sender identifiers or document content; reply/push sends are not retried.
- Re-read the deployed source and verified it matches the intended four files. Unsigned empty request returned 401 before and after release. Local mock tests: 19 passed, including duplicate/redelivery, timeout after committed insert, and single-attempt notification. This is not proof of real LINE delivery after release.
- Existing unique constraints on store/message and store/image hash verified; existing invoice counts, original-object references, private bucket and inbox RLS unchanged. Read-only readiness check also validates missing original references and old unlinked photo objects.
- Pending: real newly delivered signed event, provider-side webhook redelivery setting, interrupted body recovery, durable receive/OCR worker with retry queue, actual byte-integrity/restore drill. No claim of independent full OCR or 24-hour stable operation. Do not reopen or re-post historical receipts to test this release.
