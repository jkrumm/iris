---
product: iris
title: visual
---

The conversation, streaming and artifacts plan (owner sign-off 2026-11-10). Format: software-factory docs/plan.md.
Decision A: prose stays native SwiftUI; a bundled web renderer in sandboxed WebView islands is for artifacts only.
No React Native. Server and web rows never touch Xcode; Apple rows take at most one targeted local Apple run each.
