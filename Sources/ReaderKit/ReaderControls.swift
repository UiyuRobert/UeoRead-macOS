import SwiftUI

struct ReaderSegments<Option: Hashable>: View {
    let options: [Option]
    @Binding var selection: Option
    let title: (Option) -> String
    var symbol: (Option) -> String? = { _ in nil }
    var hint: ((Option) -> String)?
    var iconsOnly = false
    var height: CGFloat = 27

    @Environment(\.readerPalette) private var colors
    @FocusState private var focused: Option?
    @State private var hovered: Option?

    var body: some View {
        HStack(spacing: 2) {
            ForEach(options, id: \.self) { option in
                let selected = option == selection
                let name = title(option)
                Button {
                    if !selected { selection = option }
                } label: {
                    HStack(spacing: 5) {
                        if let icon = symbol(option) {
                            Image(systemName: icon).font(.system(size: iconsOnly ? 13 : 12, weight: .medium))
                        }
                        if !iconsOnly {
                            Text(name).lineLimit(1).font(.system(size: 12.5, weight: selected ? .semibold : .regular))
                        }
                    }
                    .foregroundStyle(selected ? colors.accent : hovered == option ? colors.ink : colors.secondary)
                    .frame(maxWidth: .infinity).frame(height: height)
                    .background {
                        RoundedRectangle(cornerRadius: 7)
                            .fill(selected ? colors.raised : hovered == option ? colors.hover : .clear)
                            .shadow(color: .black.opacity(selected ? 0.09 : 0), radius: 1.5, y: 1)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .focused($focused, equals: option)
                .accessibilityLabel(name)
                .accessibilityAddTraits(selected ? .isSelected : [])
                .help(hint?(option) ?? name)
                .onHover { inside in
                    if inside { hovered = option }
                    else if hovered == option { hovered = nil }
                }
            }
        }
        .padding(3)
        .background(colors.well, in: RoundedRectangle(cornerRadius: 10))
        .onMoveCommand { command in
            guard let focused, let current = options.firstIndex(of: focused),
                  command == .left || command == .right else { return }
            let next = current + (command == .right ? 1 : -1)
            guard options.indices.contains(next) else { return }
            self.focused = options[next]
            selection = options[next]
        }
    }
}

/// Keep pointer changes local to the row, especially in long lists of tags.
struct ReaderRowStyle: ButtonStyle {
    let selected: Bool
    @Environment(\.readerPalette) private var colors
    @State private var hovered = false

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .background(selected ? colors.selection : hovered || configuration.isPressed ? colors.hover : .clear,
                        in: RoundedRectangle(cornerRadius: 8))
            .contentShape(Rectangle())
            .onHover { hovered = $0 }
    }
}

struct ReaderSwatch: View {
    let name: String
    let hex: String
    let selected: Bool
    var outline: Color?
    let action: () -> Void
    @Environment(\.readerPalette) private var colors

    var body: some View {
        let tint = Color(readerHex: hex)
        Button(action: action) {
            Circle().fill(tint).frame(width: 21, height: 21)
                .overlay(Circle().strokeBorder(colors.line, lineWidth: 0.7))
                .overlay {
                    if selected {
                        Image(systemName: "checkmark").font(.system(size: 11, weight: .bold))
                            .foregroundStyle(ReaderPalette.foreground(on: hex))
                    }
                }
                .padding(3)
                .overlay(Circle().strokeBorder(selected ? outline ?? tint : .clear, lineWidth: 1.5))
                .contentShape(Rectangle())
        }.buttonStyle(.plain).accessibilityLabel(name).accessibilityAddTraits(selected ? .isSelected : [])
    }
}

struct ReaderSearchField: View {
    let prompt: String
    @Binding var text: String
    var focus: FocusState<Bool>.Binding
    var shortcut: String?
    var busy = false
    @Environment(\.readerPalette) private var colors

    var body: some View {
        HStack(spacing: 7) {
            Image(systemName: "magnifyingglass").font(.system(size: 13, weight: .medium))
            TextField("", text: $text, prompt: Text(prompt).foregroundColor(colors.muted))
                .textFieldStyle(.plain).focused(focus).accessibilityLabel(prompt)
                .foregroundStyle(colors.ink)
                .onExitCommand { text = ""; focus.wrappedValue = false }
            if busy {
                ProgressView().controlSize(.mini)
            } else if !text.isEmpty {
                Button { text = ""; focus.wrappedValue = true } label: { Image(systemName: "xmark.circle.fill") }
                    .buttonStyle(.plain).accessibilityLabel("清空搜索")
            } else if let shortcut, !focus.wrappedValue {
                Text(shortcut).font(.system(size: 11, weight: .medium, design: .rounded)).accessibilityHidden(true)
            }
        }
        .foregroundStyle(focus.wrappedValue ? colors.accent : colors.muted)
        .padding(.horizontal, 10).frame(height: 31)
        .background(focus.wrappedValue ? colors.raised : colors.well, in: RoundedRectangle(cornerRadius: 9))
        .overlay(RoundedRectangle(cornerRadius: 9)
            .strokeBorder(focus.wrappedValue ? colors.accent.opacity(0.55) : .clear, lineWidth: 1))
        .contentShape(Rectangle()).onTapGesture { focus.wrappedValue = true }
    }
}

struct ReaderEmptyState: View {
    let title: String
    let symbol: String
    @Environment(\.readerPalette) private var colors

    var body: some View {
        VStack(spacing: 13) {
            Image(systemName: symbol).symbolRenderingMode(.hierarchical)
                .font(.system(size: 24, weight: .medium))
                .foregroundStyle(colors.accent).frame(width: 52, height: 52)
                .background(colors.selection, in: RoundedRectangle(cornerRadius: 15))
            Text(title).font(.system(size: 13, weight: .medium))
                .foregroundStyle(colors.secondary).multilineTextAlignment(.center)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .accessibilityElement(children: .combine)
    }
}
