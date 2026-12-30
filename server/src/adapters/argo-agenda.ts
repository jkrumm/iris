import { z } from "zod";
import type { Agenda, Appointment } from "../ports/agenda.js";

// The `argo` CLI holds the calendar token and reads both calendars: `productivity get-calendar` (personal) answers a list,
// `m365 get-m365-calendar-upcoming` (work) the same shape plus fields nobody here reads. A failure says which calendar and the
// exit code, never the output, which holds appointment titles.

const SOURCES = [
  { calendar: "personal", args: ["productivity", "get-calendar"] },
  { calendar: "work", args: ["m365", "get-m365-calendar-upcoming"] },
] as const;

const Events = z.array(
  z.object({
    title: z.string().nullish(),
    start: z.string(),
    end: z.string(),
    isAllDay: z.boolean(),
    isCancelled: z.boolean().nullish(),
    response: z.string().nullish(),
  }),
);
const Answer = z.union([Events, z.object({ data: Events }).transform((body) => body.data)]);

/** Runs a command and resolves its stdout; rejects on a non-zero exit. */
export type RunCommand = (args: string[], signal?: AbortSignal) => Promise<string>;

const runArgo: RunCommand = async (args, signal) => {
  // Only what argo needs: the server's secrets are not its business. A caller that already holds argo's token (Hermes' terminal)
  // saves it the lookup.
  const env = Object.fromEntries(
    Object.entries(Bun.env).filter(
      (entry): entry is [string, string] =>
        entry[1] !== undefined && /^(HOME|PATH|ARGO_(TOKEN|URL))$/.test(entry[0]),
    ),
  );
  const child = Bun.spawn(["argo", ...args], {
    env,
    stdout: "pipe",
    stderr: "ignore",
    ...(signal && { signal }),
  });
  const [text, code] = await Promise.all([new Response(child.stdout).text(), child.exited]);
  if (code !== 0) throw new Error(`argo exited ${code}`);
  return text;
};

export function createArgoAgenda(opts: { run?: RunCommand } = {}): Agenda {
  const run = opts.run ?? runArgo;
  return {
    async read({ from, days, signal }) {
      const window = ["--from", from.toISOString(), "--days", String(days)];
      const lists = await Promise.all(
        SOURCES.map(async ({ calendar, args }): Promise<Appointment[]> => {
          let events: z.infer<typeof Events>;
          try {
            events = Answer.parse(JSON.parse(await run([...args, ...window], signal)));
          } catch (err) {
            // A parse error quotes its input: keep its name only.
            const why =
              err instanceof SyntaxError
                ? "not JSON"
                : err instanceof z.ZodError
                  ? "unexpected shape"
                  : String(err);
            throw new Error(`${calendar} calendar could not be read: ${why}`, { cause: err });
          }
          return events
            .filter((event) => event.isCancelled !== true && event.response !== "declined")
            .map((event) => ({
              title: event.title?.trim() || "?",
              start: event.start,
              end: event.end,
              allDay: event.isAllDay,
              calendar,
            }));
        }),
      );
      return lists.flat();
    },
  };
}
