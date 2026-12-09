import { cronJobs } from "convex/server";
import { internal } from "./_generated/api";

const crons = cronJobs();
crons.interval("prune expired link codes", { minutes: 5 }, internal.devices.pruneLinkCodes);
crons.daily("reconcile recent Polar renewals", { hourUTC: 2, minuteUTC: 0 }, internal.billingRefresh.daily, {});
crons.daily("retry duplicate Polar subscription cleanup", { hourUTC: 2, minuteUTC: 10 }, internal.billingRefresh.retryDuplicates, {});
crons.daily("retry failed Polar refunds", { hourUTC: 2, minuteUTC: 15 }, internal.billingRefresh.retryRefunds, {});
crons.daily("prune dictionary deletion markers", { hourUTC: 3, minuteUTC: 0 }, internal.sync.pruneDictionaryMarkers);
crons.daily("prune expired trial rate counters", { hourUTC: 3, minuteUTC: 5 }, internal.devices.pruneTrialRate);
crons.daily("prune deleted billing accounts", { hourUTC: 3, minuteUTC: 10 }, internal.billing.pruneDeletedAccounts);
export default crons;
