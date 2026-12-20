import SwiftUI

/// A deterministic bookplate for documents without embedded cover art.
/// Nothing is downloaded or written to the book or library.
struct Bookplate {
    let ink: Color
    let paper: Color
    let motif: Int
    let heading: String

    init(document: Publication, dark: Bool) {
        let swatches = [
            ("#7F432F", "#F0DED1", "#F5B796", "#51372F"),
            ("#275B53", "#DDEAE4", "#AACFC1", "#283F3D"),
            ("#354E74", "#DDE5F0", "#B5C9EB", "#2A394E"),
            ("#675078", "#E9E1EE", "#D1BDDF", "#403347"),
            ("#745629", "#EFE5CB", "#E4CE92", "#463C2C"),
            ("#7C4353", "#EEDDE0", "#F0B6C1", "#50303A")
        ]
        // Publication IDs are hex digests. Unlike hashValue these choices
        // survive a restart and stay put when the library is reordered.
        let seed = Int(document.id.suffix(6), radix: 16) ?? 0
        let (lightInk, lightPaper, darkInk, darkPaper) = swatches[seed % swatches.count]
        ink = Color(readerHex: dark ? darkInk : lightInk)
        paper = Color(readerHex: dark ? darkPaper : lightPaper)
        motif = seed % 4
        let venue = document.venue.trimmingCharacters(in: .whitespacesAndNewlines)
        heading = venue.isEmpty ? document.title : venue
    }
}

struct BookplateView: View {
    let document: Publication
    @Environment(\.readerPalette) private var colors

    var body: some View {
        let design = Bookplate(document: document, dark: colors.isDark)
        GeometryReader { region in
            let width = region.size.width
            ZStack(alignment: .topLeading) {
                design.paper
                pattern(design)
                VStack(alignment: .leading, spacing: width * 0.062) {
                    if width >= 100 {
                        HStack {
                            Text(document.type.uppercased()).tracking(1.15)
                            Spacer()
                            Text(document.year).monospacedDigit()
                        }.font(.system(size: width * 0.062, weight: .semibold, design: .rounded))
                    } else {
                        Text(document.type.uppercased()).font(.system(size: 8, weight: .bold, design: .rounded))
                    }
                    Rectangle().frame(height: 0.7).opacity(0.55)
                    let compact = design.heading.count > 18 || design.heading.utf8.count > 30
                    Text(design.heading)
                        .font(.system(size: width * (compact ? 0.104 : 0.145), weight: .semibold, design: .serif))
                        .lineLimit(3).truncationMode(.tail).minimumScaleFactor(0.82)
                        .frame(maxHeight: region.size.height * 0.30, alignment: .topLeading)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .foregroundStyle(design.ink)
                .padding(.leading, width * 0.115).padding(.trailing, width * 0.09)
                .padding(.top, width * 0.12)
                LinearGradient(stops: [
                    .init(color: .black.opacity(0.12), location: 0),
                    .init(color: .clear, location: 0.38),
                    .init(color: .black.opacity(0.04), location: 0.67),
                    .init(color: .white.opacity(0.17), location: 0.81),
                    .init(color: .clear, location: 1)
                ], startPoint: .leading, endPoint: .trailing).frame(width: width * 0.075)
            }.clipped()
        }.accessibilityHidden(true)
    }

    private func pattern(_ design: Bookplate) -> some View {
        Canvas { context, size in
            let w = size.width, h = size.height
            let line = max(0.65, w * 0.005)
            var paths = Path()
            for i in 0..<19 {
                let t = CGFloat(i) / 18
                switch design.motif {
                case 0:
                    let radius = w * (0.11 + 0.54 * t)
                    paths.addEllipse(in: CGRect(x: w * (0.70 - 0.12 * t) - radius, y: h * 1.02 - radius,
                                                width: radius * 2, height: radius * 2))
                case 1:
                    let y = h * (0.64 + t * 0.36)
                    paths.move(to: CGPoint(x: -w * 0.1, y: y + w * 0.22))
                    paths.addCurve(to: CGPoint(x: w * 1.1, y: y - w * 0.1),
                                   control1: CGPoint(x: w * 0.43, y: y - w * (0.47 - 0.28 * t)),
                                   control2: CGPoint(x: w * 0.64, y: y + w * (0.51 - 0.30 * t)))
                case 2:
                    let x = w * (0.135 + t * 0.5), y = h * (0.55 + t * 0.28)
                    let r = w * (0.54 - t * 0.34)
                    paths.move(to: CGPoint(x: x, y: h * 1.1))
                    paths.addLine(to: CGPoint(x: x, y: y + r))
                    paths.addCurve(to: CGPoint(x: x + r, y: y),
                                   control1: CGPoint(x: x, y: y + r * 0.448),
                                   control2: CGPoint(x: x + r * 0.448, y: y))
                    paths.addLine(to: CGPoint(x: w * 1.05, y: y))
                default:
                    let x = w * (0.14 + t * 0.62)
                    paths.move(to: CGPoint(x: x - w * 0.72, y: h + 8))
                    paths.addLine(to: CGPoint(x: x, y: h * (0.54 + t * 0.30)))
                    paths.addLine(to: CGPoint(x: x + w * 0.72, y: h + 5))
                }
            }
            context.stroke(paths, with: .color(design.ink.opacity(0.65)), lineWidth: line)
        }
    }
}

@MainActor
struct PublicationCard: View {
    let doc: Publication
    let model: LibraryModel
    @State private var hovered = false
    @Environment(\.readerPalette) private var colors
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let selected = model.selected.contains(doc.id)
        let job = model.jobs[doc.id]
        let active = job.map { ["running", "queued"].contains($0.text("status")) } ?? false
        let animation: Animation? = reduceMotion || model.settings.flag("reducedMotion") ? nil : .easeOut(duration: 0.18)
        VStack(alignment: .leading, spacing: 0) {
            PublicationCover(api: model.api, document: doc)
                .aspectRatio(0.75, contentMode: .fit)
                .clipShape(RoundedRectangle(cornerRadius: 6))
                .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(colors.line, lineWidth: 0.7))
                .shadow(color: .black.opacity(colors.isDark ? 0.18 : 0.075), radius: 4, y: 2)
                .overlay(alignment: .bottomLeading) {
                    if active {
                        PublicationStatus(item: doc, job: job)
                            .padding(.horizontal, 9).padding(.vertical, 6)
                            .background(colors.raised, in: Capsule()).padding(9)
                            .transition(.asymmetric(insertion: .opacity,
                                                   removal: .opacity.combined(with: .offset(y: -9))))
                    }
                }
                .animation(animation, value: active)
            HStack(alignment: .firstTextBaseline, spacing: 4) {
                Text(doc.title)
                    .font(.system(size: 13.5, weight: .medium))
                    .lineSpacing(2).lineLimit(2, reservesSpace: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
                if doc.favorite {
                    Image(systemName: "star.fill").font(.system(size: 11)).foregroundStyle(colors.gold)
                        .accessibilityLabel("已收藏")
                }
            }.foregroundStyle(colors.ink).padding(.top, 12)
            let translation = doc.raw.fields("metadata").text("translatedTitle")
            let subtitle = model.preferences.flag("showBilingualTitles") && !translation.isEmpty ? translation : doc.author
            Text(subtitle.isEmpty ? doc.type.uppercased() : subtitle)
                .lineLimit(1).font(.system(size: 12)).foregroundStyle(selected ? colors.secondary : colors.muted).padding(.top, 5)
            HStack(spacing: 6) {
                PublicationStatus(item: doc, job: nil)
                Spacer(minLength: 0)
                if doc.highlights + doc.notes > 0 { MarkCount(item: doc) }
            }.frame(height: 16).padding(.top, 9)
        }
        .padding(10)
        .background(selected ? colors.selection : hovered ? colors.hover : .clear, in: RoundedRectangle(cornerRadius: 12))
        .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(selected ? colors.accent.opacity(0.62) : .clear))
        .contentShape(Rectangle())
        .onHover { hovered = $0 }
        .help(doc.title)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}
