import { describe, expect, it } from "bun:test";
import { createSqliteAskStore } from "../adapters/sqlite-asks.js";
import { createSqliteDeviceStore } from "../adapters/sqlite-devices.js";
import { type AskInput, type Ask } from "../ask/ask.js";
import { createAskService } from "../ask/service.js";
import { testStore } from "../memo/test-support.js";
import { fakeNotifier } from "../ports/fakes.js";
import { createAskPushes } from "./asks.js";

const T0 = Date.parse("2026-01-01T00:00:00.000Z");
const MINUTE = 60 * 1000;
const HOUR = 60 * MINUTE;
const at = (ms: number) => new Date(T0 + ms).toISOString();

function setup() {
  const { db } = testStore();
  let now = T0;
  const clock = { now: () => new Date(now) };
  const devices = createSqliteDeviceStore({ db, clock });
  devices.registerDevice({ device: "iphone", name: "iPhone", platform: "ios" });
  const asks = createAskService({ store: createSqliteAskStore({ db }), devices, clock });
  const notifier = fakeNotifier();
  // The timer is never started: a test runs a reminder pass by hand, at the time it sets.
  const pushes = createAskPushes({ asks, notifier, clock, reminderEveryMs: HOUR });
  let made = 0;
  const create = (input: Partial<AskInput> = {}): Ask =>
    asks.create({
      caller: "builder-token",
      key: `key-${++made}`,
      input: {
        from: "builder",
        question: "Deploy?",
        options: [
          { id: "deploy", label: "Deploy" },
          { id: "wait", label: "Wait" },
        ],
        ...input,
      },
    }).ask;
  const reminders = () => notifier.askAlerts.filter((alert) => alert.reminder);
  return {
    asks,
    notifier,
    pushes,
    create,
    reminders,
    setTime: (ms: number) => {
      now = T0 + ms;
    },
  };
}

describe("ask pushes", () => {
  it("alerts once per new open ask, with the open count as the badge", () => {
    const { create, notifier } = setup();
    const first = create();
    const second = create();
    expect(notifier.askAlerts.map(({ ask, badge, reminder }) => [ask.id, badge, reminder])).toEqual(
      [
        [first.id, 1, false],
        [second.id, 2, false],
      ],
    );
  });

  it("clears an answered ask once, with the badge that is left; an outcome sends nothing more", () => {
    const { asks, create, notifier } = setup();
    const answered = create();
    create();
    asks.answer({ id: answered.id, device: "iphone", option: "deploy" });
    asks.setOutcome({ id: answered.id, text: "Deployed", tone: "success" });
    expect(notifier.askClosings).toEqual([{ id: answered.id, badge: 1 }]);
  });

  it("clears a withdrawn ask and a lapsed one", () => {
    const { asks, create, notifier, setTime } = setup();
    const withdrawn = create();
    asks.withdraw({ id: withdrawn.id, caller: "builder-token" });
    const lapsed = create({ fallback: { option: "wait", at: at(HOUR) } });
    setTime(HOUR + MINUTE);
    asks.sweep();
    expect(notifier.askClosings.map((closing) => closing.id)).toEqual([withdrawn.id, lapsed.id]);
  });

  it("sends one reminder 30 minutes before expiry to an ask open over two hours", () => {
    const { create, notifier, pushes, reminders, setTime } = setup();
    const ask = create({ expiresAt: at(4 * HOUR) });
    setTime(3 * HOUR + 29 * MINUTE);
    pushes.remind();
    expect(reminders()).toEqual([]);
    setTime(3 * HOUR + 30 * MINUTE);
    pushes.remind();
    setTime(3 * HOUR + 31 * MINUTE);
    pushes.remind();
    expect(reminders().map(({ ask: reminded, badge }) => [reminded.id, badge])).toEqual([
      [ask.id, 1],
    ]);
    expect(notifier.askAlerts).toHaveLength(2);
  });

  it("gives no reminder to an ask open under two hours by its reminder time", () => {
    const { create, pushes, reminders, setTime } = setup();
    create({ expiresAt: at(HOUR) });
    setTime(30 * MINUTE);
    pushes.remind();
    expect(reminders()).toEqual([]);
  });

  it("gives no reminder to an ask answered before its reminder time", () => {
    const { asks, create, pushes, reminders, setTime } = setup();
    const ask = create({ expiresAt: at(4 * HOUR) });
    asks.answer({ id: ask.id, device: "iphone", option: "deploy" });
    setTime(3.5 * HOUR);
    pushes.remind();
    expect(reminders()).toEqual([]);
  });

  it("stops sending once stopped", () => {
    const { create, notifier, pushes } = setup();
    pushes.stop();
    create();
    expect(notifier.askAlerts).toEqual([]);
  });
});
