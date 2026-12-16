import { type Ask, type AskLink, type AskRequest, dueAtOf } from "./ask.js";

/** An open ask for tests: a sender's question with two options, unless the request says otherwise. */
export function sampleAsk(
  params: {
    id?: string;
    createdAt?: string;
    request?: Partial<AskRequest>;
    link?: AskLink;
  } = {},
): Ask {
  const id = params.id ?? "ask-1";
  const request: AskRequest = {
    from: "builder",
    question: "Deploy the build to production?",
    context: null,
    attachment: null,
    options: [
      { id: "deploy", label: "Deploy", detail: null, recommended: false, destructive: false },
      { id: "wait", label: "Wait", detail: null, recommended: false, destructive: false },
    ],
    text: "optional",
    fallback: null,
    expiresAt: null,
    url: null,
    ...params.request,
  };
  return {
    id,
    origin: params.link ? "reply" : "api",
    link: params.link ?? null,
    caller: "builder-token",
    key: id,
    request,
    dueAt: dueAtOf(request),
    state: "open",
    createdAt: params.createdAt ?? "2026-01-01T00:00:00.000Z",
    closedAt: null,
    answer: null,
    outcome: null,
  };
}
