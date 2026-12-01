import base from "basalt-config/oxfmt.json" with { type: "json" };

// The repo keeps double quotes and semicolons; the base's single quotes and no-semicolon style would reformat every file.
export default { ...base, singleQuote: false, semi: true };
