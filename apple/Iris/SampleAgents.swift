import Foundation
import IrisCore

/// The sample questions and pins of the fake composition. Senders are "builder" and "reports"; every URL is example.com.
extension SampleData {
  nonisolated static let deployQuestion = "Soll Build 1742 heute live gehen?"
  nonisolated static let reportQuestion = "Welches Format soll der Wochenbericht haben?"
  nonisolated static let answeredQuestion = "Sollen die alten Aufnahmen gelöscht werden?"
  nonisolated static let usagePinKey = "usage"
  nonisolated static let buildPinKey = "builds"

  static func seedAgents(_ client: FakeAPIClient, now: Date) async {
    for ask in asks(now: now) { await client.seed(ask) }
    for pin in pins(now: now) { await client.seed(pin) }
  }

  static func asks(now: Date) -> [Ask] {
    let created = now.addingTimeInterval(-6 * 60)
    return [
      Ask(
        id: "ask-deploy", from: "builder", question: deployQuestion,
        context: "Alle Prüfungen sind grün. Zurückrollen dauert etwa **2 Minuten**.",
        options: [
          AskOption(
            id: "now", label: "Jetzt live schalten", detail: "In 4 Minuten für alle sichtbar", recommended: true),
          AskOption(id: "morning", label: "Erst morgen früh", detail: "Geht um 8:00 von selbst live"),
        ],
        text: .allowed, fallback: AskFallback(option: "morning", at: now.addingTimeInterval(4 * 3600)),
        createdAt: created),
      Ask(
        id: "ask-report", from: "reports", question: reportQuestion,
        options: [
          AskOption(id: "short", label: "Kurz, nur Zahlen"), AskOption(id: "long", label: "Ausführlich"),
          AskOption(id: "none", label: "Diese Woche keiner"),
        ], text: .allowed, expiresAt: now.addingTimeInterval(26 * 3600), createdAt: now.addingTimeInterval(-40 * 60)),
      Ask(
        id: "ask-cleanup", from: "builder", question: answeredQuestion,
        options: [
          AskOption(id: "keep", label: "Behalten"), AskOption(id: "delete", label: "Löschen", destructive: true),
        ],
        state: .answered, createdAt: now.addingTimeInterval(-3 * 3600), closedAt: now.addingTimeInterval(-2 * 3600),
        answer: AskAnswer(option: "keep", device: "iphone", at: now.addingTimeInterval(-2 * 3600)),
        outcome: AskOutcome(text: "Nichts gelöscht.", tone: .success, at: now.addingTimeInterval(-2 * 3600))),
    ]
  }

  static func pins(now: Date) -> [Pin] {
    let checked = now.addingTimeInterval(-4 * 60)
    let old = now.addingTimeInterval(-3 * 3600)
    return [
      Pin(
        key: usagePinKey, title: "Kontingent", from: "reports", summary: "92 % in 5 Stunden", tone: .warning,
        kind: .show, staleAfter: 3600, createdAt: old, updatedAt: checked, checkedAt: checked,
        content: .show(
          .stat(
            ShowSpec.Stat(items: [
              ShowSpec.Stat.Item(label: "5 Stunden", value: .string("92 %"), tone: .danger, meter: 0.92),
              ShowSpec.Stat.Item(label: "Woche", value: .string("60 %"), tone: .info, meter: 0.6),
            ])))),
      Pin(
        key: buildPinKey, title: "Builds", from: "builder", summary: "Zuletzt vor 3 Stunden", kind: .markdown,
        staleAfter: 3600, stale: true, createdAt: old, updatedAt: old, checkedAt: old,
        content: .document(format: .markdown, title: nil, content: "- **1742** bereit\n- **1741** live")),
    ]
  }
}
