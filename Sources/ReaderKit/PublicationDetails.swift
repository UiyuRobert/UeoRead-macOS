import SwiftUI

/// Keep a recognizable file type even when a publication has no cover.
struct FileEmblem: View {
    let type: String
    @Environment(\.readerPalette) private var colors

    var body: some View {
        let pdf = type == "pdf"
        let ink = pdf ? colors.accent : colors.positive
        let paper = colors.isDark ? colors.raised : colors.canvas
        ZStack {
            FoldedSheet()
                .fill(paper)
                .overlay(FoldedSheet().fill(ink.opacity(0.085)))
                .overlay(FoldedSheet().stroke(ink.opacity(0.48), lineWidth: 0.85))
            FoldedSheet(flap: true).fill(ink.opacity(0.42))
            Text(pdf ? "PDF" : "EPUB")
                .font(.system(size: pdf ? 8 : 7, weight: .bold, design: .rounded))
                .foregroundStyle(ink).offset(y: 4)
        }
        .frame(width: 26, height: 32)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(type.uppercased())
    }

    private struct FoldedSheet: Shape {
        var flap = false
        func path(in r: CGRect) -> Path {
            let fold = r.width * 0.32
            var path = Path()
            path.move(to: CGPoint(x: r.maxX - fold, y: 0))
            path.addLine(to: CGPoint(x: r.maxX, y: fold))
            if flap {
                path.addArc(tangent1End: CGPoint(x: r.maxX - fold, y: fold),
                            tangent2End: CGPoint(x: r.maxX - fold, y: 0), radius: 2.5)
            } else {
                let radius = CGFloat(4)
                path.addArc(tangent1End: CGPoint(x: r.maxX, y: r.maxY),
                            tangent2End: CGPoint(x: 0, y: r.maxY), radius: radius)
                path.addArc(tangent1End: CGPoint(x: 0, y: r.maxY),
                            tangent2End: .zero, radius: radius)
                path.addArc(tangent1End: .zero, tangent2End: CGPoint(x: r.width - fold, y: 0), radius: radius)
            }
            path.closeSubpath()
            return path
        }
    }
}

struct ReadingProgressLine: View {
    let progress: Double
    @Environment(\.readerPalette) private var colors
    @Environment(\.backgroundProminence) private var prominence

    var body: some View {
        let selected = prominence == .increased
        GeometryReader { frame in
            Capsule().fill(selected ? Color.white.opacity(0.28) : colors.ink.opacity(0.12))
                .overlay(alignment: .leading) {
                    Capsule().fill(selected ? Color.white : colors.accent)
                        .frame(width: frame.size.width * min(1, max(0, progress)))
                }
        }
        .frame(height: 4)
        .accessibilityHidden(true)
    }
}

struct PublicationStatus: View {
    let item: Publication
    let job: Fields?
    @Environment(\.readerPalette) private var colors
    @Environment(\.backgroundProminence) private var prominence

    var body: some View {
        let selected = prominence == .increased
        Group {
            if let job, ["queued", "running"].contains(job.text("status")) {
                HStack(spacing: 6) {
                    ProgressView().controlSize(.mini)
                    Text(job.text("phase") == "learning" ? "解析中" : "翻译中")
                }
            } else if item.status == "done" {
                Label("已读", systemImage: "checkmark.circle.fill")
                    .foregroundStyle(selected ? Color.white : colors.positive)
            } else if item.progress > 0 && item.progress < 1 {
                HStack(spacing: 8) {
                    ReadingProgressLine(progress: item.progress).frame(minWidth: 19, idealWidth: 44, maxWidth: 51)
                    Text(item.progress, format: .percent.precision(.fractionLength(0)))
                        .fontDesign(.rounded).monospacedDigit()
                }.accessibilityElement(children: .combine).accessibilityLabel("阅读进度")
                    .accessibilityValue(Text(item.progress, format: .percent.precision(.fractionLength(0))))
            } else {
                Label(item.readingStatus, systemImage: item.status == "reading" ? "book" : "circle")
            }
        }
        .font(.system(size: 12, weight: .medium))
        .lineLimit(1)
        .foregroundStyle(selected ? Color.white : colors.muted)
    }
}

struct PublicationTitle: View {
    let item: Publication
    let showTranslation: Bool
    let compact: Bool
    @Environment(\.readerPalette) private var colors
    @Environment(\.backgroundProminence) private var prominence

    var body: some View {
        let translated = item.raw.fields("metadata").text("translatedTitle")
        let secondLine = showTranslation && !translated.isEmpty ? translated : item.author
        let citation = compact ? [item.venue, item.year].filter { !$0.isEmpty }.joined(separator: " · ") : ""
        HStack(spacing: 12) {
            FileEmblem(type: item.type)
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 5) {
                    Text(item.title).font(.system(size: 14, weight: .medium))
                        .truncationMode(.tail).lineLimit(1)
                    if item.favorite {
                        Image(systemName: "star.fill").font(.system(size: 11))
                            .foregroundStyle(prominence == .increased ? Color.white : colors.gold)
                            .accessibilityLabel("已收藏")
                    }
                    if item.raw.int("attachmentCount") > 0 {
                        Image(systemName: "paperclip").font(.system(size: 11))
                            .foregroundStyle(.secondary).accessibilityLabel("含附件")
                    }
                }
                if !secondLine.isEmpty || !citation.isEmpty {
                    HStack(spacing: 5) {
                        if !secondLine.isEmpty { Text(secondLine).lineLimit(1) }
                        if !citation.isEmpty {
                            if !secondLine.isEmpty { Text("·") }
                            Text(citation).lineLimit(1).truncationMode(.middle).layoutPriority(0.5)
                        }
                    }.font(.system(size: 12))
                    .foregroundStyle(prominence == .increased ? Color.white.opacity(0.86) : colors.muted)
                }
            }
        }
        .frame(height: 50)
        .frame(maxWidth: .infinity, alignment: .leading)
        .help([item.title, item.subtitle].filter { !$0.isEmpty }.joined(separator: "\n"))
    }
}

struct MarkCount: View {
    let item: Publication
    var body: some View {
        let total = item.notes + item.highlights
        Group {
            if total > 0 {
                HStack(spacing: 5) {
                    Image(systemName: "highlighter").font(.system(size: 11))
                    Text(String(total)).monospacedDigit()
                }
            } else { Text("—").foregroundStyle(.tertiary) }
        }
        .font(.system(size: 12.5)).foregroundStyle(.secondary)
        .help("\(item.highlights) 个标记，\(item.notes) 条笔记")
        .accessibilityElement(children: .ignore).accessibilityLabel("\(total) 处批注")
    }
}
