# Hum Pro development

The authorized deployment is [Hum in Ludvig Hedin’s personal Convex team](https://dashboard.convex.dev/t/ludvighedin15/hum/earnest-greyhound-204), hosted in Ireland. Its HTTP actions use `https://earnest-greyhound-204.eu-west-1.convex.site`.

Install with `bun install --frozen-lockfile` from `backend/` and run `bun run typecheck` and `bun run test`. The tests use an in-memory Convex database, synthetic identities and intercepted upstream requests. They run without a logged-in CLI or live credentials.

## Sandbox setup

1. Confirm `convex-private login status` includes the personal `ludvighedin15` team. Select `convex-private deployment select ludvighedin15:hum:dev/hum-pro` and use `convex-private dev --once` to update that dev deployment.
2. Store the values listed in [.env.example](.env.example) in the dev deployment. Generate a random account-trial pepper and keep it stable. Leaving the Clerk issuer as `unconfigured` keeps sign-in disabled until the development instance is ready.
3. In the personal Clerk development instance, enable Google, Apple and email verification codes and disable passwords. Create a 60-second JWT template named `convex` with these claims.

   ```json
   {
     "aud": "convex",
     "email": "{{user.primary_email_address}}",
     "email_verified": "{{user.email_verified}}"
   }
   ```

4. Serve `site/` on localhost port 8767 (Agent Mail holds 8765) and provide this public config at `site/account/dev-config.json`. Git ignores the file.

   ```json
   {
     "backendUrl": "https://earnest-greyhound-204.eu-west-1.convex.site",
     "clerkPublishableKey": "pk_test_YOUR_HUM_DEVELOPMENT_KEY"
   }
   ```

5. Create the $8 monthly and $72 yearly recurring USD products in the Polar sandbox. Configure the sandbox scoped access token and webhook secret. Subscribe `/polar/webhook` to `customer.state_changed`, subscription activation, updates, cancellation, renewal, past due and revocation, `order.paid`, `order.refunded`, and `refund.updated`.
6. Use a dedicated OpenRouter sandbox key with a verified non-resetting $5 limit. Put the key in `OPENROUTER_SANDBOX_KEY`. The relay uses only the approved transcription and polish models. Upstream usage determines billable seconds, token counts and cost. A request missing provider usage after an ambiguous failure retains its conservative reservation.

## iPhone sign-in on the dev backend

The normal account server accepts loopback HTTP. For a physical iPhone, run the private Tailscale HTTPS relay with both devices connected to the same tailnet. From the repository root, using the existing dev config from step 4:

```sh
python3 scripts/serve-hum-phone-signin.py --origin https://macbook-pro-2.taileab5f0.ts.net:8768
/Applications/Tailscale.app/Contents/MacOS/Tailscale serve --https=8768 http://127.0.0.1:8769
```

Run the two commands in separate terminals. Use `https://macbook-pro-2.taileab5f0.ts.net:8768/account/connect?scheme=hum&state=<nonce>&challenge=<S256>&device=<name>` in the iPhone app's `ASWebAuthenticationSession` with callback scheme `hum`. The relay exposes the dev connect page and forwards its link request to the fixed dev backend. If the Mac's tailnet hostname changes, replace the origin in both the server command and the iPhone URL.

## Mac integration

All timestamps are Unix milliseconds. The connect page keeps the app’s state through Clerk sign-in and returns it in the `speaktype://connected` callback. Use Base64URL without padding for the SHA-256 PKCE challenge and a 64-character hex or unpadded Base64URL SHA-256 device hash. The code survives for 60 seconds and only the first matching verifier can exchange it. The app should serialize calls to `GET /v1/me` and replace its token immediately on receipt of `rotatedToken`.

The annual plan’s monthly quota resets on the subscription’s UTC monthly anniversary. Shorter months use their final day. A failed renewal keeps the last paid usage allocation for seven days. The global trial spend cap uses UTC calendar months.

Settings and dictionary sync use per-entry timestamps. Deletion markers stay for 90 days. History starts off. Include the Unix-millisecond `historyEnabledUpdatedAt` when changing the opt-in. The server timestamps a boolean-only change from an older client and discards entries dated on or before the deletion cutoff. `GET /v1/sync/history` returns `{ items, cursor }`. Pass `?cursor=<cursor>` for another page. A null cursor indicates the last page.

## Production handoff

Set `HUM_ENV=production` and `HUM_PROD_SITE_URL` to the production Convex HTTP URL. Supply `ACCOUNT_PROD_ORIGIN`, `CLERK_PROD_ISSUER`, `CLERK_PROD_SECRET`, `OPENROUTER_PROD_KEY` and the matching `POLAR_PROD_*` values. Set `TRIAL_ACCOUNT_PEPPER` and `DEVICE_ROTATION_SECRET` to separate stable random secrets. The public `site/account/production-config.json` contains `siteOrigin`, `backendUrl` and the live Clerk publishable key. Git ignores it. Verify the domains and credential isolation during release.

Turn off **Allow Multiple Subscriptions** in the production Polar organization and enable subscription and refund access for billing reconciliation. Hum reuses an unexpired checkout for the same account and billing interval. Polar's public checkout API exposes a fixed expiration date. If two Hum checkouts are paid, reconciliation keeps the oldest active subscription, revokes the newer one immediately and refunds its orders in full. Account deletion clears the local checkout and revokes existing subscriptions. A signed late-payment event for a deleted or unknown Hum account also triggers revocation and a refund of the remaining charge. Verify both flows in the sandbox before release. [Polar checkout update reference](https://polar.sh/docs/api-reference/checkouts/update-session)

Subscribe to `refund.updated` so Hum can retry failed or canceled refunds. The daily cron catches missed retry work. After three unsuccessful retries, Convex stores one open `ownerAlerts` record for the order. The internal query `billing:listOpenOwnerAlerts` lists unresolved alerts using standard Convex pagination. A later successful refund resolves its alert.

The production Clerk instance, Apple OAuth credentials, Polar approval and products, and domain are separate setup. Before publishing the site's privacy copy, confirm OpenRouter’s route-specific policy. [OpenAI’s current API data controls](https://developers.openai.com/api/docs/guides/your-data#data-retention-controls-for-abuse-monitoring) list `/v1/audio/transcriptions` with no default abuse-monitoring or application-state retention. The plan’s 30-day claim requires route-specific confirmation.
