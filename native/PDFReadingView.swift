import AppKit
import PDFKit

@MainActor
final class PDFReadingView: NSView, PDFViewDelegate {
    private let pdf = PDFView()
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

        let toolbar = NSStackView(views: [back, heading, fit])
        toolbar.spacing = 12
        let footer = NSStackView(views: [previous, status, next])
        footer.spacing = 16
        status.alignment = .center
        status.font = .monospacedDigitSystemFont(ofSize: 12, weight: .regular)

        pdf.delegate = self
        pdf.displayMode = .singlePage
        pdf.displayDirection = .vertical
        pdf.displayBox = .cropBox
        pdf.backgroundColor = .windowBackgroundColor
        pdf.minScaleFactor = 0.1
        pdf.maxScaleFactor = 8
        pdf.document = document

        for view in [toolbar, pdf, footer] {
            view.translatesAutoresizingMaskIntoConstraints = false
            addSubview(view)
        }
        NSLayoutConstraint.activate([
            toolbar.topAnchor.constraint(equalTo: topAnchor, constant: 10),
            toolbar.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 14),
            toolbar.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -14),
            pdf.topAnchor.constraint(equalTo: toolbar.bottomAnchor, constant: 8),
            pdf.leadingAnchor.constraint(equalTo: leadingAnchor),
            pdf.trailingAnchor.constraint(equalTo: trailingAnchor),
            footer.topAnchor.constraint(equalTo: pdf.bottomAnchor, constant: 8),
            footer.centerXAnchor.constraint(equalTo: centerXAnchor),
            footer.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -10)
        ])
        NotificationCenter.default.addObserver(self, selector: #selector(pageChanged),
                                               name: .PDFViewPageChanged, object: pdf)
    }

    required init?(coder: NSCoder) { nil }

    override func layout() {
        super.layout()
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
