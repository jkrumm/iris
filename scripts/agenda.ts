#!/usr/bin/env bun
/**
 * The owner's appointments of both calendars in local time, the one command Hermes is told for a call's calendar question:
 * `bun scripts/agenda.ts [days | YYYY-MM]`: days counted from today (default 2: today and tomorrow) or one whole month. Exit 1 with the calendar that could
 * not be read; never half a list.
 */
import { createArgoAgenda } from "../server/src/adapters/argo-agenda.js";
import { agendaDays, monthSpan, readAgenda } from "../server/src/call/agenda.js";

const arg = process.argv[2] ?? "2";
const month = /^\d{4}-(0[1-9]|1[0-2])$/.test(arg) ? monthSpan(arg) : null;
const days = month?.days ?? Number(arg);
const first = month?.first;
if (!Number.isInteger(days) || days < 1 || days > 56) {
  process.stderr.write("usage: agenda.ts [days 1-56 | YYYY-MM for a whole month]\n");
  process.exit(2);
}

const now = new Date();
try {
  const appointments = await readAgenda({ agenda: createArgoAgenda(), now, days, first });
  process.stdout.write(`${agendaDays({ appointments, now, days, first, language: "de" })}\n`);
} catch (err) {
  process.stderr.write(`${err instanceof Error ? err.message : String(err)}\n`);
  process.exit(1);
}
