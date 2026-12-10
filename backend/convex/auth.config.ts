import type { AuthConfig } from "convex/server";
import { clerkIssuer } from "./lib/config";

const issuer = clerkIssuer(process.env);
export default {
  providers: issuer ? [{ domain: issuer, applicationID: "convex" }] : [],
} satisfies AuthConfig;
