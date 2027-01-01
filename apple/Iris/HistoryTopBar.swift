import IrisUI
import SwiftUI

/// History's top row. At rest: the Chats, Transcripts, All switch with a magnifier and the filter button (its badge counts the sheet
/// filters) to its right. The magnifier turns the whole row into the search field with Cancel; while a search text is set the field
/// stays, whatever the keyboard does. A search covers every kind, so the switch is out of the row while one runs. A typed memo
/// starts from the record buttons' Text, the one entry.
struct HistoryTopBar: View {
  @Binding var scope: HistoryScope
  @Binding var searchText: String
  let filterCount: Int
  let onFilter: () -> Void
  let filterFocus: AccessibilityFocusState<Bool>.Binding
  /// The field has the keyboard: the screen hides the record buttons then, so they do not ride up over the list.
  @Binding var isEditing: Bool
  @State private var isSearchOpen = false
  @FocusState private var isFocused: Bool

  private var showsField: Bool { isSearchOpen || !searchText.isEmpty }

  var body: some View {
    Group {
      if showsField { searchRow } else { switchRow }
    }
    .padding(.horizontal, Theme.Spacing.screenMargin)
    .padding(.vertical, Theme.Spacing.sm)
    .basaltAnimation(.snappy, value: showsField)
    .onChange(of: isFocused) { isEditing = isFocused }
  }

  private var switchRow: some View {
    HStack(spacing: Theme.Spacing.snug) {
      Picker(
        String(localized: "Show", comment: "Accessibility label of History's Chats, Transcripts, All switch"),
        selection: $scope
      ) {
        ForEach(HistoryScope.allCases, id: \.self) { scope in
          Text(verbatim: scope.title).tag(scope)
        }
      }
      .pickerStyle(.segmented)
      .accessibilityIdentifier("history.scope")
      Button {
        isSearchOpen = true
        isFocused = true
      } label: {
        glyph("magnifyingglass")
      }
      .accessibilityLabel(String(localized: "Search", comment: "Opens the search field on the memo list"))
      .accessibilityIdentifier("history.search.open")
      Button(action: onFilter) {
        glyph("line.3.horizontal.decrease")
          .overlay(alignment: .topTrailing) { badge }
      }
      .accessibilityLabel(String(localized: "Filter", comment: "Opens the filter sheet"))
      .accessibilityValue(filterCount > 0 ? Text("\(filterCount)") : Text(verbatim: ""))
      .accessibilityIdentifier("history.filter")
      .accessibilityFocused(filterFocus)
    }
  }

  private var searchRow: some View {
    HStack(spacing: Theme.Spacing.barGap) {
      HStack(spacing: Theme.Spacing.sm) {
        Image(systemName: "magnifyingglass")
          .foregroundStyle(Theme.Ink.muted)
          .accessibilityHidden(true)
        TextField(
          String(localized: "Search transcripts", comment: "Search field prompt on the memo list"), text: $searchText
        )
        .themeFont(.callout)
        .focused($isFocused)
        .submitLabel(.search)
        .autocorrectionDisabled()
        .accessibilityIdentifier("history.search")
        if !searchText.isEmpty {
          Button {
            searchText = ""
          } label: {
            Image(systemName: "xmark.circle.fill")
              .foregroundStyle(Theme.Ink.faint)
              .frame(width: Theme.Spacing.tapTarget, height: Theme.Spacing.tapTarget)
              .contentShape(.rect)
          }
          .buttonStyle(.plain)
          // The 44 pt area reaches into the capsule's padding and the field; the glyph keeps its place.
          .padding(.horizontal, -Theme.Spacing.md)
          .accessibilityLabel(String(localized: "Clear search", comment: "Empties the search field"))
        }
      }
      .padding(.horizontal, Theme.Spacing.lg)
      .padding(.vertical, Theme.Spacing.sm)
      .frame(minHeight: Theme.Spacing.barControlSize)
      .glassEffect(.regular, in: .capsule)
      Button(String(localized: "Cancel", comment: "Closes the search field on the memo list")) {
        searchText = ""
        isSearchOpen = false
        isFocused = false
      }
      .themeFont(.body)
      .foregroundStyle(Theme.Accent.tint)
      .frame(minHeight: Theme.Spacing.tapTarget)
      .accessibilityIdentifier("history.search.cancel")
    }
    .onAppear { isFocused = true }
  }

  /// A plain glyph in the accent on a 44 pt target: no glass, no fill.
  private func glyph(_ name: String) -> some View {
    Image(systemName: name).accessibilityHidden(true)
      // A fixed size: the 44 pt target does not grow with Dynamic Type, and neither does its glyph.
      .font(.system(size: 18))
      .foregroundStyle(Theme.Accent.tint)
      .frame(width: Theme.Spacing.barControlSize, height: Theme.Spacing.barControlSize)
      .contentShape(.rect)
  }

  @ViewBuilder private var badge: some View {
    if filterCount > 0 {
      Text(verbatim: "\(filterCount)")
        .themeFont(.micro, weight: .bold)
        .foregroundStyle(Theme.Accent.onFill)
        .padding(.horizontal, Theme.Spacing.xs)
        .frame(minWidth: 18, minHeight: 18)
        .background(Theme.Accent.fill, in: .capsule)
        .offset(x: -Theme.Spacing.xs, y: Theme.Spacing.xs)
        .accessibilityHidden(true)
    }
  }
}
