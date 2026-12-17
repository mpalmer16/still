import AppKit
import PDFKit

@MainActor
final class PDFReadingView: NSView, PDFViewDelegate {
    private let pdf = PDFView()
    private let readingWidth: CGFloat = 832
    private let toolbar = NSStackView()
    private let footer = NSStackView()
    private let document: PDFDocument
    private let status = NSTextField(labelWithString: "")
    private lazy var previous = NSButton(title: "← Previous", target: self, action: #selector(previousPage))
    private lazy var next = NSButton(title: "Next →", target: self, action: #selector(nextPage))
    private var lastWidth: CGFloat = 0
    private var shownPage: Int?
    private var opening = true
    private let resumePage: Int
    private let onPage: (Int) -> Void
    private let onClose: () -> Void

    init(document: PDFDocument, title: String, page: Int, onPage: @escaping (Int) -> Void,
         onClose: @escaping () -> Void) {
        self.document = document
        resumePage = min(max(0, page), document.pageCount - 1)
        self.onPage = onPage
        self.onClose = onClose
        super.init(frame: .zero)
        wantsLayer = true

        let back = NSButton(title: "← Library", target: self, action: #selector(close))
        let fit = NSButton(title: "Fit width", target: self, action: #selector(fitWidth))
        let heading = NSTextField(labelWithString: title)
        heading.font = NSFont(name: "Baskerville", size: 19) ?? .systemFont(ofSize: 17)
        heading.lineBreakMode = .byTruncatingTail
        heading.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        for button in [back, fit, previous, next] {
            button.isBordered = false
            button.font = .systemFont(ofSize: 14)
            button.contentTintColor = .labelColor
            button.setContentCompressionResistancePriority(.required, for: .horizontal)
        }
        heading.toolTip = title
        [back, heading, fit].forEach(toolbar.addArrangedSubview)
        toolbar.spacing = 12
        [previous, status, next].forEach(footer.addArrangedSubview)
        footer.spacing = 24
        status.alignment = .center
        status.font = .monospacedDigitSystemFont(ofSize: 13, weight: .regular)
        status.textColor = .secondaryLabelColor

        pdf.delegate = self
        pdf.displayMode = .singlePage
        pdf.displayDirection = .vertical
        pdf.displayBox = .cropBox
        pdf.backgroundColor = .windowBackgroundColor
        pdf.minScaleFactor = 0.1
        pdf.maxScaleFactor = 8
        pdf.document = document

        [toolbar, pdf, footer].forEach(addSubview)
        pdf.addTrackingArea(NSTrackingArea(rect: .zero,
            options: [.activeInKeyWindow, .mouseEnteredAndExited, .inVisibleRect],
            owner: self, userInfo: nil))
        NotificationCenter.default.addObserver(self, selector: #selector(pageChanged),
                                               name: .PDFViewPageChanged, object: pdf)
    }

    required init?(coder: NSCoder) { nil }

    override func layout() {
        super.layout()
        // The reader takes the window's available space as input. Its column
        // width must not become a preferred size for the enclosing window.
        let column = min(readingWidth, max(0, bounds.width - 28))
        let x = (bounds.width - column) / 2
        let controlHeight: CGFloat = 32
        let footerY: CGFloat = 10
        let toolbarY = max(footerY + controlHeight, bounds.height - controlHeight - 10)
        toolbar.frame = NSRect(x: x, y: toolbarY, width: column, height: controlHeight)
        let footerWidth = min(column, footer.fittingSize.width)
        footer.frame = NSRect(x: (bounds.width - footerWidth) / 2, y: footerY,
                              width: footerWidth, height: controlHeight)
        let pageY = footerY + controlHeight + 8
        pdf.frame = NSRect(x: x, y: pageY, width: column, height: max(0, toolbarY - 8 - pageY))
        guard pdf.bounds.width > 24 else { return }
        if opening, let page = document.page(at: resumePage) {
            pdf.go(to: page)
            opening = false
            pageChanged()
        }
        if lastWidth != pdf.bounds.width {
            lastWidth = pdf.bounds.width
            fitWidth()
        }
    }

    override func mouseEntered(with event: NSEvent) { setReading(true) }
    override func mouseExited(with event: NSEvent) { setReading(false) }

    private func setReading(_ reading: Bool) {
        let accessibility = NSWorkspace.shared
        let dim = reading && !accessibility.accessibilityDisplayShouldIncreaseContrast
            && !accessibility.accessibilityDisplayShouldReduceMotion
        NSAnimationContext.runAnimationGroup { context in
            context.duration = accessibility.accessibilityDisplayShouldReduceMotion ? 0 : 0.18
            for bar in [toolbar, footer] {
                bar.animator().alphaValue = dim ? 0.7 : 1
            }
        }
    }

    override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        needsLayout = true
    }

    override var wantsUpdateLayer: Bool { true }

    override func updateLayer() {
        layer?.backgroundColor = NSColor.windowBackgroundColor.cgColor
    }

    @objc private func fitWidth() {
        guard let page = pdf.currentPage, pdf.bounds.width > 24 else { return }
        let width = page.bounds(for: pdf.displayBox).width
        guard width > 0 else { return }
        pdf.scaleFactor = min(pdf.maxScaleFactor, max(pdf.minScaleFactor, (pdf.bounds.width - 24) / width))
    }

    @objc private func pageChanged() {
        guard !opening, let page = pdf.currentPage else { return }
        let index = document.index(for: page)
        guard index >= 0 && index < document.pageCount else { return }
        status.stringValue = "Page \(index + 1) of \(document.pageCount)"
        needsLayout = true
        previous.isEnabled = index > 0
        next.isEnabled = index + 1 < document.pageCount
        guard shownPage != index else { return }
        shownPage = index
        fitWidth()
        onPage(index)
    }

    override var acceptsFirstResponder: Bool { true }
    override func keyDown(with event: NSEvent) {
        guard event.modifierFlags.intersection([.command, .option, .control, .shift]).isEmpty else {
            return super.keyDown(with: event)
        }
        switch event.keyCode {
        case 123, 116: previousPage()
        case 124, 121: nextPage()
        case 53: close()
        default: super.keyDown(with: event)
        }
    }

    @objc private func previousPage() { pdf.goToPreviousPage(nil) }
    @objc private func nextPage() { pdf.goToNextPage(nil) }
    @objc private func close() { onClose() }

    nonisolated func pdfViewWillClick(onLink sender: PDFView, with url: URL) {}
    nonisolated func pdfViewOpenPDF(_ sender: PDFView, forRemoteGoTo action: PDFActionRemoteGoTo) {}
}
