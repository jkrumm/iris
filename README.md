<!-- about:start -->
# Iris

Native iPhone and Mac voice dictation for your Hermes agent.

[![CI](https://github.com/jkrumm/iris/actions/workflows/check.yml/badge.svg)](https://github.com/jkrumm/iris/actions/workflows/check.yml) [![Scan](https://github.com/jkrumm/iris/actions/workflows/security.yml/badge.svg)](https://github.com/jkrumm/iris/actions/workflows/security.yml)

[GitHub](https://github.com/jkrumm/iris)

Built with [Basalt UI](https://basalt-ui.com).
<!-- about:end -->

Talk to your phone and an AI agent acts on the memo and reports back.

iPhone and Mac record in 10-second segments, so a crash loses at most 10 seconds. The server transcribes the memo, hands it to Hermes (the agent that acts), then summarizes and notifies you.

A personal tool with one user, its owner; iPhone is internal TestFlight only.

AI agents: to connect and ask questions over HTTP, with options and a deadline, see [docs/integrations.md](docs/integrations.md).

## How it is built

- [Product requirements](docs/PRD.md)
- [Server design](docs/server-design.md)
- [Release and operations](docs/release-and-ops.md)
