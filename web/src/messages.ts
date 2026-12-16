/** Every user-visible string the page owns, in one place so it can be localised later. */
export const messages = {
  unavailable: "This content could not be displayed.",
  tone: {
    info: "Info",
    success: "Success",
    warning: "Warning",
    danger: "Problem",
  },
  meter: (fraction: number) => `${Math.round(fraction * 100)} %`,
  yes: "Yes",
  no: "No",
  emptyCell: "—",
} as const;
