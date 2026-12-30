/** The owner's appointments, both calendars in one list. */
export interface Appointment {
  title: string;
  /** `YYYY-MM-DD` for an all-day one, else an ISO timestamp. */
  start: string;
  /** Exclusive, in the same form as `start`. */
  end: string;
  allDay: boolean;
  calendar: "personal" | "work";
}

export interface Agenda {
  /**
   * The appointments of `[from, from + days)`, cancelled and declined ones left out. Throws when either calendar cannot be read:
   * half a list would be spoken as the whole day.
   */
  read(params: { from: Date; days: number; signal?: AbortSignal }): Promise<Appointment[]>;
}
