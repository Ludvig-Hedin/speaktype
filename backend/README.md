# Hum Pro development

The authorized deployment is [Hum in Ludvig Hedin’s personal Convex team](https://dashboard.convex.dev/t/ludvig-hedin/hum-b3074/graceful-pony-469), hosted in Ireland. Its HTTP actions use `https://graceful-pony-469.eu-west-1.convex.site`.

Install with `bun install --frozen-lockfile` from `backend/` and run `bun run typecheck` and `bun run test`. The tests use an in-memory Convex database, synthetic identities and intercepted upstream requests. They run without a logged-in CLI or live credentials.

## Sandbox setup

1. Confirm `npx convex login status` includes the personal `ludvig-hedin` team. Select `ludvig-hedin:hum-b3074:dev/hum-pro` and use `npx convex dev --once` to update that dev deployment.
2. Store the values listed in [.env.example](.env.example) in the dev deployment. Generate a random account-trial pepper and keep it stable. Leaving the Clerk issuer as `unconfigured` keeps sign-in disabled until the development instance is ready.
3. In the personal Clerk development instance, enable Google, Apple and email verification codes and disable passwords. Create a 60-second JWT template named `convex` with these claims.

   ```json
   {
     "aud": "convex",
     "email": "{{user.primary_email_address}}",
     "email_verified": "{{user.email_verified}}"
   }
   ```

4. Serve `site/` on localhost port 8765 and provide this public config at `site/account/dev-config.json`. Git ignores the file.

   ```json
   {
     "backendUrl": "https://graceful-pony-469.eu-west-1.convex.site",
     "clerkPublishableKey": "pk_test_YOUR_HUM_DEVELOPMENT_KEY"
   }
   ```

5. Create the $8 monthly and $72 yearly recurring USD products in the Polar sandbox. Configure the sandbox scoped access token and webhook secret. Subscribe `/polar/webhook` to `customer.state_changed`, subscription activation, updates, cancellation, renewal, past due and revocation, and `order.paid` and `order.refunded`.
6. Use a dedicated OpenRouter sandbox key with a verified non-resetting $5 limit. Put the key in `OPENROUTER_SANDBOX_KEY`. The relay uses only the approved transcription and polish models. Upstream usage determines billable seconds, token counts and cost. A request missing provider usage after an ambiguous failure retains its conservative reservation.

## Mac integration

All timestamps are Unix milliseconds. The connect page keeps the app’s state through Clerk sign-in and returns it in the `speaktype://connected` callback. Use Base64URL without padding for the SHA-256 PKCE challenge and a 64-character hex or unpadded Base64URL SHA-256 device hash. The code survives for 60 seconds and only the first matching verifier can exchange it. The app should serialize calls to `GET /v1/me` and replace its token immediately on receipt of `rotatedToken`.

The annual plan’s monthly quota resets on the subscription’s UTC monthly anniversary. Shorter months use their final day. A failed renewal keeps the last paid usage allocation for seven days. The global trial spend cap uses UTC calendar months.

Settings and dictionary sync use per-entry timestamps. History starts off. To re-enable history after deletion, send `X-Hum-History-Revision` from a fresh `GET /v1/sync` in the opt-in `PUT`. The server discards entries dated on or before the deletion cutoff. `GET /v1/sync/history` returns `{ items, cursor }`. Pass `?cursor=<cursor>` for another page. A null cursor indicates the last page.

## Production handoff

The production Clerk instance, Apple OAuth credentials, Polar approval and products, and domain are separate setup. Before publishing the site's privacy copy, confirm OpenRouter’s route-specific policy. [OpenAI’s current API data controls](https://developers.openai.com/api/docs/guides/your-data#data-retention-controls-for-abuse-monitoring) list `/v1/audio/transcriptions` with no default abuse-monitoring or application-state retention. The plan’s 30-day claim requires route-specific confirmation.
