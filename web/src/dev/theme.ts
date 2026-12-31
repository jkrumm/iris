// DEV ONLY. What the host emits (apple/Packages/IrisUI/Sources/IrisUI/Components/Artifact/ArtifactTheme.swift): theme.json
// holds the values, and ArtifactThemeTests.swift holds that file equal to the host. The real host sets these on <html> itself
// and never sends `vars`; the harness and the tests do.
import type { Scheme, Theme } from "../payload";
import values from "./theme.json";

export const devVars = (scheme: Scheme): Record<string, string> => ({ ...values[scheme] });

export const devTheme = (scheme: Scheme): Theme => ({ scheme, vars: devVars(scheme) });
