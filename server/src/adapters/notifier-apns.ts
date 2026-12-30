import type { Ask } from "../ask/ask.js";
import type { Memo, Summary } from "../memo/memo.js";
import {
  isDeadToken,
  isEnvironmentMismatch,
  isTransient,
  type ApnsFailure,
} from "../notify/apns-result.js";
import {
  buildAlert,
  buildAskAlert,
  buildAskClosed,
  buildLiveActivityDone,
  buildLiveActivityEnd,
  buildLiveActivityUpdate,
  buildNotice,
  buildPostAlert,
} from "../notify/payloads.js";
import type { ApnsMessage, ApnsResult, ApnsTransport } from "../ports/apns.js";
import type { Clock } from "../ports/clock.js";
import type { ApnsEnv, Device, DeviceStore } from "../ports/devices.js";
import type { Notifier } from "../ports/notifier.js";
import type { MacPresence } from "../ports/presence.js";
import { TransientError } from "../ports/transient.js";
import { log } from "../telemetry/log.js";

type Failure = ApnsFailure;
type Kind =
  | "alert"
  | "notice"
  | "post"
  | "ask_alert"
  | "ask_reminder"
  | "ask_closed"
  | "live_activity_update"
  | "live_activity_done"
  | "live_activity_end";

/** What the device was told, for the log: the Live Activity `event` and whether an alert and its sound went out (never their text). */
function describePayload(payload: Record<string, unknown>) {
  const aps = (payload["aps"] ?? {}) as { event?: unknown; alert?: unknown; sound?: unknown };
  const alert = typeof aps.alert === "object" && aps.alert !== null ? aps.alert : null;
  // oxlint-disable-next-line typescript/no-unnecessary-type-assertion -- tsc types `alert` as `object` and needs the cast
  const sound = aps.sound ?? (alert as { sound?: unknown } | null)?.sound ?? null;
  return {
    ...(typeof aps.event === "string" && { event: aps.event }),
    alert_present: alert !== null,
    sound: typeof sound === "string" ? sound : null,
  };
}

/**
 * Pushes through an `ApnsTransport`. A rejected token never fails the memo (it is logged, and
 * cleared when dead); a transient failure of the final push throws so the notify step fails and
 * `POST /retry` can re-drive it. Live Activity updates are best effort and never throw.
 */
export function createApnsNotifier(deps: {
  transport: ApnsTransport;
  devices: DeviceStore;
  /** The app bundle id; Live Activity pushes use `<topic>.push-type.liveactivity`. */
  topic: string;
  clock: Clock;
  /** Which Macs are in use now. Unset: no Mac is ever active, every banner goes where it always went. */
  presence?: MacPresence;
  logger?: typeof log;
}): Notifier {
  const { transport, devices, topic, clock, presence } = deps;
  const logger = deps.logger ?? log;

  /** What a log line names: a memo's push carries its id, a notice or an ask push has none. */
  type Subject = { memo_id?: string; device: string };
  const memoSubject = (memo: Memo): Subject => ({ memo_id: memo.id, device: memo.device });

  async function push(params: {
    kind: Kind;
    subject: Subject;
    token: string;
    message: ApnsMessage;
    clearToken: () => void;
  }): Promise<ApnsResult> {
    const { kind, subject, token, message, clearToken } = params;
    // An unregistered environment is pushed to the sandbox as a guess; see `isEnvironmentMismatch`.
    const apnsEnv: ApnsEnv | null = devices.getDevice(subject.device)?.apnsEnv ?? null;
    const result = await transport.send({
      ...message,
      environment: apnsEnv ?? "sandbox",
      deviceToken: token,
    });
    if (result.ok) {
      logger("notify.apns_sent", {
        ...subject,
        kind,
        push_type: message.headers.pushType,
        priority: message.headers.priority,
        environment: apnsEnv ?? "sandbox",
        ...describePayload(message.payload),
        status: 200,
      });
      return result;
    }
    const fields = {
      ...subject,
      kind,
      status: result.status,
      reason: result.reason,
    };
    if (isTransient(result)) {
      logger("notify.apns_transient", fields);
      return result;
    }
    if (isEnvironmentMismatch(result, apnsEnv)) {
      logger("notify.apns_rejected", {
        ...fields,
        hint: "apnsEnv is unknown, BadDeviceToken may be a sandbox/production mismatch; token kept",
      });
      return result;
    }
    logger("notify.apns_rejected", fields);
    if (isDeadToken(result)) clearToken();
    return result;
  }

  // The device may have re-registered a fresh token while the push was in flight; only clear the one we used.
  const clearDeviceToken = (memo: Memo, token: string) => () => {
    devices.clearApnsToken({ device: memo.device, expected: token });
  };

  const clearActivityToken = (memo: Memo, token: string) => () => {
    if (devices.getActivityToken(memo.id) === token) devices.clearActivityToken(memo.id);
  };

  /** The Macs in use now: while one is, a banner that is only news (a reply, a notice) is held back from the phone. */
  function activeMacs(): Device[] {
    const active = new Set(presence?.activeDevices() ?? []);
    if (active.size === 0) return [];
    return devices.listDevices().filter((d) => d.platform === "macos" && active.has(d.device));
  }

  /** One push to each of `targets` that has an APNs token. A failure is logged, never thrown; the count is the accepted sends. */
  async function toEveryDevice(
    kind: Kind,
    message: ApnsMessage,
    targets: Device[] = devices.listDevices(),
  ): Promise<number> {
    let delivered = 0;
    for (const device of targets) {
      const token = device.apnsToken;
      if (!token) continue;
      try {
        const result = await push({
          kind,
          subject: { device: device.device },
          token,
          message,
          clearToken: () => {
            devices.clearApnsToken({ device: device.device, expected: token });
          },
        });
        if (result.ok) delivered++;
      } catch (err) {
        logger("notify.apns_transient", { device: device.device, kind, error: String(err) });
      }
    }
    return delivered;
  }

  /**
   * A memo whose reply holds an open ask is announced by the ask's alert (category `ASK`, the options as actions) alone: the Live Activity
   * ends without an alert of its own and no memo banner goes out, so the user hears of it once. The alert reaches every device, as an
   * ask's does; a failed send is logged, like every ask push.
   */
  async function notifyAsk(params: {
    memo: Memo;
    summary: Summary;
    ask: { ask: Ask; badge: number };
    activityToken: string | null;
  }) {
    const { memo, summary, ask, activityToken } = params;
    // Read before the sends: a refused push clears the token, and that failure has its own line.
    const held = devices.listDevices().some((d) => d.apnsToken);
    if (activityToken) {
      await push({
        kind: "live_activity_end",
        subject: memoSubject(memo),
        token: activityToken,
        message: buildLiveActivityEnd({ topic, memo, summary, now: clock.now() }),
        clearToken: clearActivityToken(memo, activityToken),
      });
    }
    await toEveryDevice("ask_alert", buildAskAlert({ topic, ask: ask.ask, badge: ask.badge }));
    if (!held) logger("notify.no_token", { memo_id: memo.id, device: memo.device });
  }

  async function endStopped(params: {
    memo: Memo;
    summary: Summary;
    activityToken: string | null;
  }) {
    const { memo, summary, activityToken } = params;
    if (!activityToken) return;
    const result = await push({
      kind: "live_activity_end",
      subject: memoSubject(memo),
      token: activityToken,
      message: buildLiveActivityEnd({ topic, memo, summary, now: clock.now() }),
      clearToken: clearActivityToken(memo, activityToken),
    });
    if (!result.ok && isTransient(result)) {
      throw new TransientError(`apns: ${result.status} ${result.reason}`, "after_send");
    }
  }

  return {
    async notify({ memo, summary, ask }) {
      const activityToken = devices.getActivityToken(memo.id);
      const alertToken = devices.getDevice(memo.device)?.apnsToken ?? null;
      if (ask) return notifyAsk({ memo, summary, ask, activityToken });
      // He stopped this turn himself, or sent the memo to a factory chat where nothing answers it: the Live Activity only ends.
      if (memo.stopped || memo.to) return endStopped({ memo, summary, activityToken });
      if (!activityToken && !alertToken) {
        logger("notify.no_token", { memo_id: memo.id, device: memo.device });
        return;
      }

      const now = clock.now();
      const results: ApnsResult[] = [];
      // A memo with a Live Activity is announced by a final `update` carrying the alert and its sound (Apple documents the alert sound for
      // `update`, not `end`; Issue 223), then the `end` without one: no separate banner. Without an activity token, or when the done push
      // is finally refused (the activity is gone), the alert push is the only way the device hears of the memo.
      if (activityToken) {
        const done = await push({
          kind: "live_activity_done",
          subject: memoSubject(memo),
          token: activityToken,
          message: buildLiveActivityDone({ topic, memo, summary, now }),
          clearToken: clearActivityToken(memo, activityToken),
        });
        results.push(done);
        if (done.ok) {
          results.push(
            await push({
              kind: "live_activity_end",
              subject: memoSubject(memo),
              token: activityToken,
              message: buildLiveActivityEnd({ topic, memo, summary, now }),
              clearToken: clearActivityToken(memo, activityToken),
            }),
          );
        }
      }
      const announced = results[0]?.ok === true;
      const doneTransient = results[0] !== undefined && !results[0].ok && isTransient(results[0]);
      if (alertToken && !announced && !doneTransient) {
        results.push(
          await push({
            kind: "alert",
            subject: memoSubject(memo),
            token: alertToken,
            message: buildAlert({ topic, memo, summary }),
            clearToken: clearDeviceToken(memo, alertToken),
          }),
        );
      }

      const transient = results.find((r): r is Failure => !r.ok && isTransient(r));
      if (transient) {
        throw new TransientError(`apns: ${transient.status} ${transient.reason}`, "after_send");
      }
    },

    async announce({ title, body, key }) {
      const message = buildNotice({ topic, title, body, ...(key !== undefined && { key }) });
      // While a Mac is in use the banner is for the Mac alone. A Mac that holds no APNs token cannot receive it, and then the
      // banner goes to every device as before: held back for nobody is lost.
      const reachable = activeMacs().filter((d) => d.apnsToken);
      if (reachable.length === 0) {
        if (activeMacs().length > 0) logger("notify.hold_unreachable", { kind: "notice" });
        return { delivered: await toEveryDevice("notice", message) };
      }
      logger("notify.held_for_mac", { kind: "notice" });
      return { delivered: await toEveryDevice("notice", message, reachable) };
    },

    async post(params) {
      const message = buildPostAlert({ topic, ...params });
      // A Mac in use banners a post itself, from the event stream, so it needs no token to keep the phone quiet.
      const active = activeMacs();
      if (active.length === 0) return { delivered: await toEveryDevice("post", message) };
      logger("notify.held_for_mac", { kind: "post" });
      return { delivered: await toEveryDevice("post", message, active) };
    },

    async askAlert({ ask, badge, reminder }) {
      const message = buildAskAlert({ topic, ask, badge });
      return { delivered: await toEveryDevice(reminder ? "ask_reminder" : "ask_alert", message) };
    },

    async askClosed({ id, badge }) {
      return { delivered: await toEveryDevice("ask_closed", buildAskClosed({ topic, id, badge })) };
    },

    async phase({ memo, stepTitle }) {
      try {
        const token = devices.getActivityToken(memo.id);
        if (!token) return;
        await push({
          kind: "live_activity_update",
          subject: memoSubject(memo),
          token,
          message: buildLiveActivityUpdate({
            topic,
            memo,
            now: clock.now(),
            ...(stepTitle !== undefined && { stepTitle }),
          }),
          clearToken: clearActivityToken(memo, token),
        });
      } catch (err) {
        logger("notify.phase_failed", { memo_id: memo.id, error: String(err) });
      }
    },
  };
}
