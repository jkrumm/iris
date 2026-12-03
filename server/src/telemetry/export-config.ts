import { parseOtlpHeaders } from "basalt-server/telemetry";

export interface ExportEnv {
  NODE_ENV?: string | undefined;
  OTEL_EXPORTER_OTLP_ENDPOINT?: string | undefined;
  OTEL_EXPORTER_OTLP_HEADERS?: string | undefined;
  OTEL_EXPORTER_OTLP_AUTHORIZATION?: string | undefined;
  OTEL_EXPORTER_OTLP_AUTH_SCHEME?: string | undefined;
}

/**
 * Where the server's own records and the relayed client records go, and the headers they carry. A test process never
 * exports, whatever its environment holds: a shell that carried the production endpoint once shipped fixture error
 * spans to the prod collector and fired the iris-server errors alert.
 */
export function exportConfig(env: ExportEnv): {
  endpoint: string | undefined;
  headers: Record<string, string>;
} {
  const token = env.OTEL_EXPORTER_OTLP_AUTHORIZATION;
  const scheme = env.OTEL_EXPORTER_OTLP_AUTH_SCHEME;
  return {
    endpoint: env.NODE_ENV === "test" ? undefined : env.OTEL_EXPORTER_OTLP_ENDPOINT,
    headers: {
      ...parseOtlpHeaders(env.OTEL_EXPORTER_OTLP_HEADERS),
      ...(token && { authorization: scheme ? `${scheme} ${token}` : token }),
    },
  };
}
