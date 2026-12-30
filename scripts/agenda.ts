#!/usr/bin/env bun
/**
 * The owner's appointments of both calendars in local time, the one command Hermes is told for a call's calendar question:
 * `bun scripts/agenda.ts [days]`, days counted from today (default 2: today and tomorrow). Exit 1 with the calendar that could
 * not be read; never half a list.
 */
import { createArgoAgenda } from "../server/src/adapters/argo-agenda.js";
import { agendaDays, readAgenda } from "../server/src/call/agenda.js";

const days = Number(process.argv[2] ?? 2);
if (!Number.isInteger(days) || days < 1 || days > 56) {
  process.stderr.write("usage: agenda.ts [days 1-56]\n");
  process.exit(2);
}

const now = new Date();
try {
  const appointments = await readAgenda({ agenda: createArgoAgenda(), now, days });
  process.stdout.write(`${agendaDays({ appointments, now, days, language: "de" })}\n`);
} catch (err) {
  process.stderr.write(`${err instanceof Error ? err.message : String(err)}\n`);
  process.exit(1);
}
