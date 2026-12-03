import { recordingTelemetry } from "basalt-server/test";

/** The spans and log records emitted while `work` runs. */
export async function recorded<T>(work: () => Promise<T>) {
  const telemetry = recordingTelemetry();
  try {
    const result = await work();
    return { result, spans: telemetry.spans, logs: telemetry.logs };
  } finally {
    telemetry.stop();
  }
}
