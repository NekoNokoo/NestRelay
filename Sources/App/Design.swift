import AppKit
import CoreText
import SwiftUI

// Dictello Design System v1. Resolve colors per window, including secondary sheets.
enum DS {
  private static func rgb(_ value: Int) -> NSColor {
    NSColor(
      srgbRed: CGFloat(value >> 16) / 255, green: CGFloat((value >> 8) & 255) / 255,
      blue: CGFloat(value & 255) / 255, alpha: 1)
  }
  private static func pair(_ light: Int, _ dark: Int) -> Color {
    Color(
      nsColor: NSColor(name: nil) { appearance in
        rgb(appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua ? dark : light)
      })
  }
  static let frame = Color(nsColor: rgb(0x0a0a0b))
  static let canvas = pair(0xffffff, 0x1f1f1e)
  static let surface = pair(0xf4f3ef, 0x252524)
  static let raised = pair(0xffffff, 0x2a2a28)
  static let hover = pair(0xe9e8e3, 0x34342f)
  static let ink = pair(0x1f1f1e, 0xf2f1ec)
  static let muted = pair(0x5a5954, 0xa8a69e)
  static let line = ink.opacity(0.11)
  static let brand = Color(nsColor: rgb(0x4ade80))
  static let ok = pair(0x2e7d32, 0x4ade80)
  static let info = pair(0x1964be, 0x60a5fa)
  static let warning = pair(0xa64b08, 0xfbbf24)
  static let fault = pair(0xc53030, 0xfca5a5)
  static let registered: Void = {
    for file in ["Manrope-Variable", "JetBrainsMono-Variable"] {
      if let url = Bundle.main.url(forResource: file, withExtension: "ttf") {
        CTFontManagerRegisterFontsForURL(url as CFURL, .process, nil)
      }
    }
  }()
  static func text(_ size: CGFloat, _ weight: Font.Weight = .regular) -> Font {
    _ = registered
    return .custom("Manrope", fixedSize: size).weight(weight)
  }
  static func number(_ size: CGFloat, _ weight: Font.Weight = .regular) -> Font {
    _ = registered
    return .custom("JetBrains Mono", fixedSize: size).weight(weight)
  }
  static let body = text(13)
  static let caption = text(11, .medium)
  static let heading = text(15, .bold)
  static let title = text(19, .bold)
  static let mono = number(12)
}

struct DSButtonStyle: ButtonStyle {
  var primary = false
  var accented = false
  func makeBody(configuration: Configuration) -> some View {
    Content(primary: primary, accented: accented, config: configuration)
  }
  private struct Content: View {
    let primary: Bool
    let accented: Bool
    let config: ButtonStyle.Configuration
    @Environment(\.isEnabled) var enabled
    @Environment(\.colorSchemeContrast) var contrast
    @State var hovered = false
    var body: some View {
      config.label.font(DS.text(13, .semibold))
        .foregroundStyle(
          config.role == .destructive
            ? DS.fault : accented ? DS.frame : primary ? DS.canvas : DS.ink
        )
        .padding(.horizontal, 13).padding(.vertical, 6).frame(minHeight: 30)
        .background(
          accented && config.role != .destructive
            ? DS.brand : primary ? DS.ink : hovered ? DS.hover : DS.raised, in: Capsule()
        )
        .overlay(
          Capsule().strokeBorder(
            contrast == .increased ? DS.ink : DS.ink.opacity(0.19),
            lineWidth: contrast == .increased ? 2 : 1)
        )
        .clipShape(Capsule()).contentShape(Capsule())
        .opacity(!enabled ? 0.45 : config.isPressed ? 0.67 : primary && hovered ? 0.86 : 1)
        .onHover { hovered = $0 }
    }
  }
}

extension View {
  func dsSheet() -> some View {
    self.font(DS.body).foregroundStyle(DS.ink).tint(DS.ink)
      .environment(\.locale, RelayLanguage.locale)
      .background(DS.canvas, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
      .padding(10).background(DS.frame)
  }
}

struct Panel<Content: View>: View {
  let title: String
  let icon: String
  @ViewBuilder let content: () -> Content
  @Environment(\.colorSchemeContrast) var contrast
  init(_ title: String, _ icon: String, @ViewBuilder content: @escaping () -> Content) {
    self.title = title
    self.icon = icon
    self.content = content
  }
  var body: some View {
    VStack(alignment: .leading, spacing: 14) {
      HStack(spacing: 9) {
        Image(systemName: icon).font(.system(size: 15)).accessibilityHidden(true)
        Text(title).font(DS.heading).accessibilityAddTraits(.isHeader)
      }
      content()
    }
    .padding(18).frame(maxWidth: .infinity, alignment: .leading)
    .background(DS.raised, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
    .overlay(
      RoundedRectangle(cornerRadius: 16, style: .continuous).strokeBorder(
        contrast == .increased ? DS.muted : DS.line))
  }
}

struct DragStrip: NSViewRepresentable {
  final class Handle: NSView {
    override func mouseDown(with event: NSEvent) { window?.performDrag(with: event) }
  }
  func makeNSView(context: Context) -> Handle { Handle() }
  func updateNSView(_ nsView: Handle, context: Context) {}
}

struct RailButton: View {
  let page: Page
  let selected: Bool
  let action: () -> Void
  @Environment(\.accessibilityReduceMotion) private var reduceMotion
  @State private var hover = false
  @Environment(\.colorSchemeContrast) var contrast
  var body: some View {
    Button(action: action) {
      Image(systemName: page.symbol).font(
        .system(size: 16, weight: selected ? .semibold : .regular)
      )
      .frame(width: 32, height: 32).contentShape(Rectangle())
      .foregroundStyle(
        selected
          ? DS.brand : Color.white.opacity(hover ? 0.85 : contrast == .increased ? 0.75 : 0.55))
    }
    .animation(reduceMotion ? nil : .easeOut(duration: 0.16), value: selected)
    .buttonStyle(.plain).help(page.title + "  ⌘" + String(page.id + 1))
    .keyboardShortcut(KeyEquivalent(Character(String(page.id + 1))), modifiers: .command)
    .accessibilityLabel(page.title).accessibilityAddTraits(selected ? .isSelected : [])
    .accessibilityIdentifier("relay.page." + String(page.id))
    .onHover { hover = $0 }
  }
}

// Keep the active track visible even when another macOS window has focus.
struct RelaySwitchStyle: ToggleStyle {
  @Environment(\.isEnabled) private var enabled
  @Environment(\.accessibilityReduceMotion) private var reduceMotion
  @Environment(\.colorSchemeContrast) private var contrast

  func makeBody(configuration: Configuration) -> some View {
    Button {
      configuration.isOn.toggle()
    } label: {
      HStack(spacing: 8) {
        configuration.label
        Capsule()
          .fill(configuration.isOn ? DS.brand : DS.ink.opacity(0.21))
          .overlay {
            Capsule().strokeBorder(DS.ink.opacity(contrast == .increased ? 0.8 : 0.18))
          }
          .overlay(alignment: configuration.isOn ? .trailing : .leading) {
            Circle().fill(.white).shadow(color: .black.opacity(0.2), radius: 1, y: 1)
              .frame(width: 18, height: 18).padding(2)
          }
          .frame(width: 38, height: 22)
          .animation(reduceMotion ? nil : .easeInOut(duration: 0.18), value: configuration.isOn)
      }
      .frame(minHeight: 24)
      .contentShape(Rectangle())
    }
    .buttonStyle(.plain)
    .opacity(enabled ? 1 : 0.5)
    .accessibilityRepresentation {
      Toggle(isOn: configuration.$isOn) { configuration.label }.toggleStyle(.switch)
    }
  }
}
