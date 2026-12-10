function textNodes(doc) {
  const walker = doc.createTreeWalker(doc.body, NodeFilter.SHOW_TEXT)
  const nodes = []
  while (walker.nextNode()) {
    if (!walker.currentNode.parentElement.closest("style, title")) nodes.push(walker.currentNode)
  }
  return nodes
}

function selectionIn(doc) {
  const selection = doc.getSelection()
  if (!selection?.rangeCount || selection.isCollapsed) return null

  const range = selection.getRangeAt(0)
  const nodes = textNodes(doc)
  const index = nodes.indexOf(range.startContainer)
  if (index === -1) return null

  const start = nodes.slice(0, index).reduce((length, node) => length + node.length, range.startOffset)
  const quote = range.toString()
  return {start, quote, top: range.getBoundingClientRect().top}
}

function highlight(doc, marks) {
  const win = doc.defaultView
  if (!win.CSS?.highlights || !win.Highlight) return

  const nodes = textNodes(doc)
  const text = nodes.map(node => node.data).join("")
  const ranges = []
  for (const mark of marks) {
    if (!mark.quote || mark.start == null || text.slice(mark.start, mark.start + mark.quote.length) !== mark.quote) continue

    let offset = 0
    let range
    for (const node of nodes) {
      const end = offset + node.length
      if (!range && mark.start < end) {
        range = doc.createRange()
        range.setStart(node, mark.start - offset)
      }
      const finish = mark.start + mark.quote.length
      if (range && finish <= end) {
        range.setEnd(node, finish - offset)
        ranges.push(range)
        break
      }
      offset = end
    }
  }
  win.CSS.highlights.set("still-passages", new win.Highlight(...ranges))
}

export const EpubReader = {
  mounted() {
    this.frames = Array.from(this.el.querySelectorAll("iframe[data-file]"))
    this.frameByFile = new Map(this.frames.map(frame => [frame.dataset.file, frame]))
    this.documents = new Map()
    this.listeners = new AbortController()
    const signal = this.listeners.signal

    this.observer = new IntersectionObserver(entries => {
      for (const {target, isIntersecting} of entries) {
        if (isIntersecting) this.load(target)
      }
    }, {rootMargin: "800px 0px"})

    for (const frame of this.frames) {
      frame.addEventListener("load", () => this.loaded(frame), {signal})
      this.observer.observe(frame)
    }

    this.drawer = this.el.querySelector(".read-drawer")
    this.contentsButton = this.el.querySelector("[data-read-drawer]")
    this.contentsEntries = Array.from(this.drawer.querySelectorAll(".read-contents [data-jump-file]"))
    this.typeOutput = this.el.querySelector("#read-text-size")
    this.textSize = 100
    try {
      const value = Number(localStorage.getItem("still-read-text-size"))
      if (value >= 80 && value <= 160) this.textSize = value
    } catch {}
    this.typeOutput.textContent = this.textSize + "%"
    try { this.setContents(localStorage.getItem("still-read-contents") === "open") } catch {}
    this.toolbar = this.el.querySelector(".read-toolbar")
    this.paperButton = this.el.querySelector("[data-read-paper]")
    let light = false
    try { light = localStorage.getItem("still-read-paper") === "light" } catch {}
    this.setPaper(light)
    this.pageWindow = this.el.querySelector(".read-page-window")
    this.modeButton = this.el.querySelector("[data-read-mode]")
    this.pageStatus = this.el.querySelector(".read-page-status")
    this.turnButtons = Array.from(this.el.querySelectorAll("[data-turn]"))
    let pages = true
    try { pages = localStorage.getItem("still-read-mode") !== "scroll" } catch {}
    this.setPageMode(pages)

    this.viewportResize = new ResizeObserver(() => {
      this.el.style.setProperty("--read-toolbar-edge", this.toolbar.offsetHeight + "px")
      const current = this.documents.get(this.pageFrame)
      if (this.paged && current) current.fit()
    })
    this.viewportResize.observe(this.toolbar)
    this.viewportResize.observe(this.pageWindow)
    this.pageKeys = event => {
      if (event.key === "Escape" && !this.drawer.hidden && !event.defaultPrevented) {
        event.preventDefault()
        this.setContents(false)
        this.contentsButton.focus()
        return
      }
      if (!this.paged || event.defaultPrevented ||
          event.altKey || event.ctrlKey || event.metaKey || event.shiftKey ||
          event.target.closest?.("input, textarea, button, summary, .read-drawer, [contenteditable]")) return
      const direction = {ArrowLeft: -1, ArrowRight: 1, PageUp: -1, PageDown: 1}[event.key]
      if (!direction) return
      event.preventDefault()
      this.turnPage(direction)
    }
    document.addEventListener("keydown", this.pageKeys, {signal})
    const releaseScrollPlace = event => {
      if (!this.paged && !event.target.closest?.(".read-toolbar, .read-drawer")) {
        this.scrollPlace = null
      }
    }
    for (const type of ["wheel", "touchstart", "pointerdown", "keydown"]) {
      document.addEventListener(type, releaseScrollPlace, {signal, passive: true})
    }
    this.releaseScrollPlace = releaseScrollPlace

    this.el.addEventListener("click", event => {
      if (event.target.closest("[data-read-mode]")) this.togglePageMode()
      const turn = event.target.closest("[data-turn]")
      if (turn) this.turnPage(Number(turn.dataset.turn))
      if (event.target.closest("[data-read-drawer]")) this.setContents(this.drawer.hidden)
      if (event.target.closest("[data-close-contents]")) {
        this.setContents(false)
        this.contentsButton.focus()
      }
      const size = event.target.closest("[data-read-size]")
      if (size) this.changeTextSize(Number(size.dataset.readSize))
      if (event.target.closest("[data-read-paper]")) {
        const light = this.el.dataset.paper !== "light"
        this.setPaper(light)
        try { localStorage.setItem("still-read-paper", light ? "light" : "dark") } catch {}
      }
      const button = event.target.closest("[data-jump-file]")
      if (button) {
        this.jump(button.dataset.jumpFile, button.dataset.jumpFragment, Number(button.dataset.jumpOffset || 0))
      }
    }, {signal})

    this.el.addEventListener("mousedown", event => {
      if (this.selected && event.target.closest("[data-annotation-form] button")) event.preventDefault()
    }, {signal})

    this.el.addEventListener("submit", event => {
      if (!event.target.matches("[data-annotation-form]")) return
      event.preventDefault()
      const kind = event.submitter?.value
      const selected = this.selected
      const position = kind === "bookmark" ? this.visiblePosition() : selected || this.visiblePosition()
      const note = kind === "note" ? event.target.elements.note.value : ""
      if (!kind || !position) return

      this.pushEvent("annotate", {...position, kind, note}, ({saved}) => {
        if (saved && kind === "note" && note.trim() && event.target.elements.note.value === note) {
          event.target.elements.note.value = ""
          event.target.closest(".read-mark-menu").open = false
        }
      })
    }, {signal})

    window.addEventListener("scroll", () => {
      clearTimeout(this.timer)
      this.timer = setTimeout(() => this.save(), 250)
    }, {passive: true, signal})

    this.el.addEventListener("focusout", event => {
      if (!this.el.contains(event.relatedTarget)) this.save()
    }, {signal})

    const resume = JSON.parse(this.el.dataset.position)
    if (resume) this.jump(resume.file, null, resume.offset)
    else if (this.frames[0]) {
      if (this.paged) this.jump(this.frames[0].dataset.file, null, 0)
      else this.load(this.frames[0])
    }
  },

  updated() {
    if (this.paged && !this.pending) this.showPage(this.pageOffset)
    for (const [frame, {doc}] of this.documents) this.paint(frame, doc)
  },

  destroyed() {
    clearTimeout(this.timer)
    this.listeners.abort()
    this.observer.disconnect()
    this.viewportResize.disconnect()
    for (const {resize} of this.documents.values()) resize.disconnect()
  },

  load(frame) {
    if (frame.hasAttribute("src")) return
    this.observer.unobserve(frame)
    frame.src = frame.dataset.src
  },

  loaded(frame) {
    const doc = frame.contentDocument
    if (!doc?.body || doc.URL === "about:blank") return
    const previous = this.documents.get(frame)
    if (previous) previous.resize.disconnect()
    const signal = this.listeners.signal

    const style = doc.createElement("style")
    style.textContent = `
      html.still-dark-page { color-scheme: dark; color: #111; }
      html.still-dark-page, html.still-dark-page body { background-color: transparent !important; }
      html.still-dark-page :is(img, svg, image) { filter: invert(1) hue-rotate(180deg); }
      html.still-cover img { max-height: var(--still-cover-height); max-width: 100%; width: auto; height: auto !important; object-fit: contain; }
      ::highlight(still-passages) { background: #ffe3a1; color: #24201c; }
    `
    doc.documentElement.classList.toggle("still-dark-page", this.el.dataset.paper !== "light")
    doc.head.append(style)

    const hasText = textNodes(doc).some(node => node.data.trim())
    const hasImages = Array.from(doc.images).some(img => img.naturalWidth > 0)
    const hasBackground = [doc.documentElement, doc.body].some(node =>
      doc.defaultView.getComputedStyle(node).backgroundImage !== "none")
    const blank = !hasText && !hasImages && !hasBackground

    const fit = () => {
      doc.documentElement.classList.toggle("still-cover", this.paged && !hasText && hasImages)
      doc.documentElement.style.setProperty("--still-cover-height", Math.max(64, this.pageWindow.clientHeight - 24) + "px")
      doc.body.style.zoom = hasText ? this.textSize + "%" : ""
      const height = Math.ceil(doc.body.getBoundingClientRect().bottom + (parseFloat(doc.defaultView.getComputedStyle(doc.body).marginBottom) || 0))
      frame.style.height = Math.max(64, height) + "px"
      if (this.paged && this.pageFrame === frame && !this.pending) this.showPage(this.pageOffset)
    }

    const resize = new ResizeObserver(fit)
    resize.observe(doc.body)
    fit()
    doc.fonts?.ready.then(() => {
      if (signal.aborted) return
      fit()
      if (this.pending?.file === frame.dataset.file) this.finishJump(frame, doc)
    })

    doc.addEventListener("keydown", this.pageKeys, {signal})
    for (const type of ["wheel", "touchstart", "pointerdown", "keydown"]) {
      doc.addEventListener(type, this.releaseScrollPlace, {signal, passive: true})
    }

    doc.addEventListener("selectionchange", () => {
      const selection = selectionIn(doc)
      if (selection) {
        this.selected = {file: frame.dataset.file, offset: Math.max(0, Math.round(selection.top)),
          quote: selection.quote, start: selection.start}
      } else if (doc.hasFocus() && this.selected?.file === frame.dataset.file) {
        this.selected = null
      }
    }, {signal})

    doc.addEventListener("pointerdown", () => { this.selected = null }, {signal})

    doc.addEventListener("click", event => {
      const link = event.target.closest("a")
      if (!link) return
      event.preventDefault()
      if (link.dataset.bookFile) this.jump(link.dataset.bookFile, link.dataset.bookFragment, 0)
    }, {signal})

    this.documents.set(frame, {doc, resize, fit, blank})
    this.paint(frame, doc)
    if (this.pending?.file === frame.dataset.file && !doc.fonts) this.finishJump(frame, doc)
  },

  paint(frame, doc) {
    const marks = Array.from(this.el.querySelectorAll("[data-reading-mark]"), node => JSON.parse(node.dataset.readingMark))
    highlight(doc, marks.filter(mark => mark.file === frame.dataset.file && mark.kind !== "bookmark"))
  },

  jump(file, fragment, offset, direction = 1) {
    const frame = this.frameByFile.get(file)
    if (!frame) return
    this.pending = {file, fragment, offset, direction}
    this.pageWindow.toggleAttribute("data-waiting", this.paged)
    this.pageMessage("Opening section…")
    if (this.paged) {
      this.pageFrame?.removeAttribute("data-current-page")
      this.pageFrame = frame
      frame.setAttribute("data-current-page", "")
      this.pageWindow.style.setProperty("--read-page-offset", "0px")
    }
    const ready = this.documents.get(frame)
    if (ready) this.finishJump(frame, ready.doc)
    else this.load(frame)
  },

  finishJump(frame, doc) {
    const {fragment, offset, direction} = this.pending
    const section = this.documents.get(frame)
    if (this.paged && section?.blank) {
      const index = this.frames.indexOf(frame)
      const next = this.frames[index + direction]
      if (next) return this.jump(next.dataset.file, null, direction < 0 ? Infinity : 0, direction)
      this.pageMessage("This section has no visible content.")
    } else {
      this.pageWindow.removeAttribute("data-waiting")
    }
    const anchor = fragment && (doc.getElementById(fragment) || doc.getElementsByName(fragment)[0])
    this.documents.get(frame)?.fit()
    const top = anchor ? anchor.getBoundingClientRect().top : offset
    if (this.paged) {
      this.showPage(top)
    } else {
      this.scrollPlace = {file: frame.dataset.file, offset: Math.max(0, Math.round(top))}
      window.scrollTo(0, window.scrollY + frame.getBoundingClientRect().top + top - this.readingEdge())
    }
    this.pending = null
    this.markContents(frame.dataset.file, fragment)
    this.save()
  },

  visiblePosition() {
    if (this.paged) {
      return this.pageFrame && !this.pending
        ? {file: this.pageFrame.dataset.file, offset: Math.round(this.pageOffset)}
        : null
    }
    if (this.scrollPlace) return this.scrollPlace
    const edge = this.readingEdge()
    const target = this.frames.find(frame => frame.getBoundingClientRect().bottom > edge + 2)
    if (!target || !this.documents.has(target)) return null
    return {file: target.dataset.file, offset: Math.max(0, Math.round(edge - target.getBoundingClientRect().top))}
  },

  pageMessage(text) {
    this.pageWindow.querySelector(".read-page-message").textContent = text
  },

  setContents(open) {
    this.drawer.hidden = !open
    this.el.toggleAttribute("data-contents-open", open)
    this.contentsButton.setAttribute("aria-expanded", String(open))
    try { localStorage.setItem("still-read-contents", open ? "open" : "closed") } catch {}
  },

  markContents(file, fragment) {
    if (this.contentsFile === file && !fragment) return
    const inSection = this.contentsEntries.filter(entry => entry.dataset.jumpFile === file)
    const current = inSection.find(entry => entry.dataset.jumpFragment === fragment) || inSection[0]
    this.currentContents?.removeAttribute("aria-current")
    current?.setAttribute("aria-current", "location")
    this.currentContents = current
    this.contentsFile = file
  },

  changeTextSize(delta) {
    const previous = this.textSize
    const place = this.visiblePosition()
    this.textSize = Math.max(80, Math.min(160, this.textSize + delta))
    this.typeOutput.textContent = this.textSize + "%"
    try { localStorage.setItem("still-read-text-size", String(this.textSize)) } catch {}
    for (const {fit} of this.documents.values()) fit()
    if (place) this.jump(place.file, null, place.offset * this.textSize / previous)
  },

  setPageMode(pages) {
    this.paged = pages
    this.el.dataset.readingMode = pages ? "pages" : "scroll"
    this.modeButton.setAttribute("aria-pressed", String(pages))
  },

  togglePageMode() {
    const place = this.visiblePosition() || this.pending || {file: this.frames[0]?.dataset.file, offset: 0}
    this.setPageMode(!this.paged)
    try { localStorage.setItem("still-read-mode", this.paged ? "pages" : "scroll") } catch {}
    if (place.file) this.jump(place.file, place.fragment, place.offset)
  },

  lastPageOffset() {
    return Math.max(0, this.pageFrame.offsetHeight - this.pageWindow.clientHeight)
  },

  showPage(offset = 0) {
    if (!this.pageFrame) return
    this.pageOffset = Math.round(Math.max(0, Math.min(offset, this.lastPageOffset())))
    this.pageWindow.style.setProperty("--read-page-offset", this.pageOffset + "px")
    const index = this.frames.indexOf(this.pageFrame)
    this.pageStatus.textContent = `Section ${index + 1} of ${this.frames.length}`
    this.turnButtons[0].disabled = index === 0 && this.pageOffset === 0
    this.turnButtons[1].disabled = index === this.frames.length - 1 && this.pageOffset >= this.lastPageOffset()
  },

  turnPage(direction) {
    if (!this.pageFrame || this.pending) return
    const last = this.lastPageOffset()
    const atEdge = direction < 0 ? this.pageOffset === 0 : this.pageOffset >= last
    if (atEdge) {
      const next = this.frames[this.frames.indexOf(this.pageFrame) + direction]
      if (next) this.jump(next.dataset.file, null, direction < 0 ? Infinity : 0, direction)
    } else {
      // Keep a little overlap so a line at the bottom remains readable on the next page.
      const step = Math.max(1, this.pageWindow.clientHeight - 32)
      this.showPage(this.pageOffset + direction * step)
      this.save()
    }
  },

  setPaper(light) {
    this.el.dataset.paper = light ? "light" : "dark"
    this.paperButton.setAttribute("aria-pressed", String(light))
    for (const {doc} of this.documents.values()) {
      doc.documentElement.classList.toggle("still-dark-page", !light)
    }
  },

  readingEdge() {
    return this.toolbar.offsetHeight + 12
  },

  save() {
    if (this.pending) return
    const position = this.visiblePosition()
    if (position) this.markContents(position.file)
    const key = JSON.stringify(position)
    if (position && key !== this.lastPosition) {
      this.lastPosition = key
      this.pushEvent("position", position)
    }
  }
}
