import Foundation

/// The body of an `iris-show` fence as the asset route serves it (`application/json`, contract `artifacts.show-spec`): one typed
/// spec, discriminated by `type`. The renderer is the web page in IrisUI's bundle; this type is the Swift side of the contract.
public enum ShowSpec: Hashable, Sendable {
  case table(Table)
  case chart(Chart)
  case stat(Stat)
  case list(List)
  case callout(Callout)
  case meters(Meters)
  case board(Board)

  /// A status tone of a stat, a list item or a status cell. A callout keeps its own four.
  public enum Tone: String, Codable, Hashable, Sendable {
    case neutral, info, success, warning, danger
  }

  /// A table cell or a chart's x value: a string, a number, a boolean or `null` (a chart's x is never a boolean or `null`).
  public enum Scalar: Hashable, Sendable {
    case string(String)
    case number(Double)
    case bool(Bool)
    case null
  }

  public struct Table: Codable, Hashable, Sendable {
    public enum ColumnKind: String, Codable, Hashable, Sendable {
      case text, number, status, time
    }

    public var title: String?
    public var columns: [String]
    /// One kind per column when present. A `status` cell is the string `"<tone>:<label>"`, a `time` cell an instant or `null`.
    public var columnKinds: [ColumnKind]?
    /// One cell per column.
    public var rows: [[Scalar]]

    public init(title: String? = nil, columns: [String], columnKinds: [ColumnKind]? = nil, rows: [[Scalar]]) {
      self.title = title
      self.columns = columns
      self.columnKinds = columnKinds
      self.rows = rows
    }
  }

  public struct Chart: Codable, Hashable, Sendable {
    public enum Kind: String, Codable, Hashable, Sendable {
      case bar, line, area, pie
    }

    /// What the x values are: `time` means every one is an ISO 8601 instant, in ascending order, drawn on a time axis.
    public enum XKind: String, Codable, Hashable, Sendable {
      case time
    }

    public struct Series: Codable, Hashable, Sendable {
      public var name: String
      /// One per x value; `nil` is a gap.
      public var values: [Double?]
      /// The line's colour is the tone's, so it matches the meter row of the same tone.
      public var tone: Tone?

      public init(name: String, values: [Double?], tone: Tone? = nil) {
        self.name = name
        self.values = values
        self.tone = tone
      }
    }

    public var title: String?
    public var kind: Kind
    public var x: [Scalar]
    public var xKind: XKind?
    public var series: [Series]
    public var unit: String?
    /// `nil` keeps the default legend; `false` hides it.
    public var legend: Bool?

    public init(
      title: String? = nil, kind: Kind, x: [Scalar], xKind: XKind? = nil, series: [Series], unit: String? = nil,
      legend: Bool? = nil
    ) {
      self.title = title
      self.kind = kind
      self.x = x
      self.xKind = xKind
      self.series = series
      self.unit = unit
      self.legend = legend
    }
  }

  public struct Stat: Codable, Hashable, Sendable {
    public struct Item: Codable, Hashable, Sendable {
      public var label: String
      /// A number or a string.
      public var value: Scalar
      public var unit: String?
      public var delta: Double?
      public var hint: String?
      public var tone: Tone?
      /// A fraction from 0 to 1.
      public var meter: Double?
      /// An ISO 8601 instant with a zone, kept as the server sent it; the app words it ("in 2 h") when it is read.
      public var time: String?
      public var timeLabel: String?

      public init(
        label: String, value: Scalar, unit: String? = nil, delta: Double? = nil, hint: String? = nil,
        tone: Tone? = nil, meter: Double? = nil, time: String? = nil, timeLabel: String? = nil
      ) {
        self.label = label
        self.value = value
        self.unit = unit
        self.delta = delta
        self.hint = hint
        self.tone = tone
        self.meter = meter
        self.time = time
        self.timeLabel = timeLabel
      }
    }

    public var title: String?
    public var items: [Item]

    public init(title: String? = nil, items: [Item]) {
      self.title = title
      self.items = items
    }
  }

  public struct List: Codable, Hashable, Sendable {
    public struct Item: Codable, Hashable, Sendable {
      public var text: String
      public var detail: String?
      public var tone: Tone?
      /// Shown right-aligned.
      public var value: String?
      /// An ISO 8601 instant with a zone, kept as the server sent it.
      public var time: String?
      /// An `http` or `https` URL; the server refuses any other scheme.
      public var url: String?

      public init(
        text: String, detail: String? = nil, tone: Tone? = nil, value: String? = nil, time: String? = nil,
        url: String? = nil
      ) {
        self.text = text
        self.detail = detail
        self.tone = tone
        self.value = value
        self.time = time
        self.url = url
      }
    }

    public var title: String?
    public var ordered: Bool?
    public var items: [Item]

    public init(title: String? = nil, ordered: Bool? = nil, items: [Item]) {
      self.title = title
      self.ordered = ordered
      self.items = items
    }
  }

  public struct Callout: Codable, Hashable, Sendable {
    public enum Tone: String, Codable, Hashable, Sendable {
      case info, success, warning, danger
    }

    public var tone: Tone
    public var title: String?
    public var body: String

    public init(tone: Tone, title: String? = nil, body: String) {
      self.tone = tone
      self.title = title
      self.body = body
    }
  }

  /// Rows of meters, one line each. With `columns` a head line names the cells (and the time column, the last, when a row has a
  /// `time`); without, each row is a progress row: its label, a quiet `note` under it, a meter and its text.
  public struct Meters: Codable, Hashable, Sendable {
    /// A fraction from 0 to 1 with its text and a meter, or only a text (`value` is `nil`).
    public struct Cell: Codable, Hashable, Sendable {
      public var value: Double?
      public var text: String

      public init(value: Double? = nil, text: String) {
        self.value = value
        self.text = text
      }
    }

    public struct Row: Codable, Hashable, Sendable {
      public var label: String
      public var tone: Tone?
      /// The same number of cells in every row.
      public var cells: [Cell]
      public var note: String?
      /// An ISO 8601 instant with a zone, kept as the server sent it; the page words it as a short distance ("6 d").
      public var time: String?

      public init(label: String, tone: Tone? = nil, cells: [Cell], note: String? = nil, time: String? = nil) {
        self.label = label
        self.tone = tone
        self.cells = cells
        self.note = note
        self.time = time
      }
    }

    public var title: String?
    public var columns: [String]?
    public var rows: [Row]

    public init(title: String? = nil, columns: [String]? = nil, rows: [Row]) {
      self.title = title
      self.columns = columns
      self.rows = rows
    }
  }

  /// One to six blocks on a card. The server refuses a board inside a board, so `blocks` holds none.
  public struct Board: Codable, Hashable, Sendable {
    public var title: String?
    public var blocks: [ShowSpec]

    public init(title: String? = nil, blocks: [ShowSpec]) {
      self.title = title
      self.blocks = blocks
    }
  }

  /// The spec's own title, if it has one.
  public var title: String? {
    switch self {
    case .table(let spec): spec.title
    case .chart(let spec): spec.title
    case .stat(let spec): spec.title
    case .list(let spec): spec.title
    case .callout(let spec): spec.title
    case .meters(let spec): spec.title
    case .board(let spec): spec.title
    }
  }
}

extension ShowSpec: Codable {
  private enum TypeKey: String, CodingKey {
    case type
  }

  private enum Discriminator: String, Codable {
    case table, chart, stat, list, callout, meters, board
  }

  public init(from decoder: any Decoder) throws {
    let type = try decoder.container(keyedBy: TypeKey.self).decode(Discriminator.self, forKey: .type)
    switch type {
    case .table: self = .table(try Table(from: decoder))
    case .chart: self = .chart(try Chart(from: decoder))
    case .stat: self = .stat(try Stat(from: decoder))
    case .list: self = .list(try List(from: decoder))
    case .callout: self = .callout(try Callout(from: decoder))
    case .meters: self = .meters(try Meters(from: decoder))
    case .board: self = .board(try Board(from: decoder))
    }
  }

  public func encode(to encoder: any Encoder) throws {
    var container = encoder.container(keyedBy: TypeKey.self)
    switch self {
    case .table(let spec):
      try container.encode(Discriminator.table, forKey: .type)
      try spec.encode(to: encoder)
    case .chart(let spec):
      try container.encode(Discriminator.chart, forKey: .type)
      try spec.encode(to: encoder)
    case .stat(let spec):
      try container.encode(Discriminator.stat, forKey: .type)
      try spec.encode(to: encoder)
    case .list(let spec):
      try container.encode(Discriminator.list, forKey: .type)
      try spec.encode(to: encoder)
    case .callout(let spec):
      try container.encode(Discriminator.callout, forKey: .type)
      try spec.encode(to: encoder)
    case .meters(let spec):
      try container.encode(Discriminator.meters, forKey: .type)
      try spec.encode(to: encoder)
    case .board(let spec):
      try container.encode(Discriminator.board, forKey: .type)
      try spec.encode(to: encoder)
    }
  }
}

extension ShowSpec.Scalar: Codable {
  public init(from decoder: any Decoder) throws {
    let container = try decoder.singleValueContainer()
    if container.decodeNil() {
      self = .null
    } else if let value = try? container.decode(Bool.self) {
      self = .bool(value)
    } else if let value = try? container.decode(Double.self) {
      self = .number(value)
    } else {
      self = .string(try container.decode(String.self))
    }
  }

  public func encode(to encoder: any Encoder) throws {
    var container = encoder.singleValueContainer()
    switch self {
    case .null: try container.encodeNil()
    case .bool(let value): try container.encode(value)
    case .number(let value): try container.encode(value)
    case .string(let value): try container.encode(value)
    }
  }
}
