import { cronJobs } from "convex/server";
import { internal } from "./_generated/api";

const crons = cronJobs();
crons.interval("prune expired link codes", { minutes: 5 }, internal.devices.pruneLinkCodes);
export default crons;
