/** How long a Mac stays active without a new report, whatever `activeUntil` it sent. */
export const PRESENCE_TTL_MS = 5 * 60 * 1000;

/**
 * Which Macs are being used right now, as each Mac reports it (`PUT /v1/devices/presence`). Only a time is kept, never what the
 * user does. In memory: a restart forgets it, and the Mac reports again within two minutes.
 */
export interface MacPresence {
  /** The Mac is active until `activeUntil` (at most `PRESENCE_TTL_MS` from now); `null`, or a time already past, clears it. */
  set(params: { device: string; activeUntil: Date | null }): void;
  /** The devices that are active now. */
  activeDevices(): string[];
}
