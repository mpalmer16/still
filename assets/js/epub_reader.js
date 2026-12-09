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

    this.el.addEventListener("click", event => {
      const button = event.target.closest("[data-jump-file]")
      if (button) this.jump(button.dataset.jumpFile, button.dataset.jumpFragment, Number(button.dataset.jumpOffset || 0))
    }, {signal})

    this.el.addEventListener("mousedown", event => {
      if (this.selected && event.target.closest("[data-annotation-form] button")) event.preventDefault()
    }, {signal})

    this.el.addEventListener("submit", event => {
      if (!event.target.matches("[data-annotation-form]")) return
      event.preventDefault()
      const kind = event.submitter?.value
      const selected = this.selected
      const position = selected || this.visiblePosition()
      const note = kind === "note" ? event.target.elements.note.value : ""
      if (!kind || !position) return

      this.pushEvent("annotate", {...position, kind, note}, ({saved}) => {
        if (saved && kind === "note" && note.trim() && event.target.elements.note.value === note) {
          event.target.elements.note.value = ""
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
    else if (this.frames[0]) this.load(this.frames[0])
  },

  updated() {
    for (const [frame, {doc}] of this.documents) this.paint(frame, doc)
  },

  destroyed() {
    clearTimeout(this.timer)
    this.listeners.abort()
    this.observer.disconnect()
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
    style.textContent = "::highlight(still-passages) { background: #ffe3a1; color: #24201c; }"
    doc.head.append(style)

    const fit = () => {
      const height = Math.ceil(doc.body.getBoundingClientRect().bottom + (parseFloat(doc.defaultView.getComputedStyle(doc.body).marginBottom) || 0))
      frame.style.height = Math.max(64, height) + "px"
    }

    const resize = new ResizeObserver(fit)
    resize.observe(doc.body)
    fit()
    doc.fonts?.ready.then(() => {
      if (signal.aborted) return
      fit()
      if (this.pending?.file === frame.dataset.file) this.finishJump(frame, doc)
    })

    doc.addEventListener("selectionchange", () => {
      const selection = selectionIn(doc)
      if (selection) {
        this.selected = {file: frame.dataset.file, offset: Math.max(0, Math.round(selection.top)),
          quote: selection.quote, start: selection.start}
      } else if (this.selected?.file === frame.dataset.file) {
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

    this.documents.set(frame, {doc, resize})
    this.paint(frame, doc)
    if (this.pending?.file === frame.dataset.file && !doc.fonts) this.finishJump(frame, doc)
  },

  paint(frame, doc) {
    const marks = Array.from(this.el.querySelectorAll("[data-reading-mark]"), node => JSON.parse(node.dataset.readingMark))
    highlight(doc, marks.filter(mark => mark.file === frame.dataset.file && mark.kind !== "bookmark"))
  },

  jump(file, fragment, offset) {
    const frame = this.frameByFile.get(file)
    if (!frame) return
    this.pending = {file, fragment, offset}
    const ready = this.documents.get(frame)
    if (ready) this.finishJump(frame, ready.doc)
    else this.load(frame)
  },

  finishJump(frame, doc) {
    const {fragment, offset} = this.pending
    const anchor = fragment && (doc.getElementById(fragment) || doc.getElementsByName(fragment)[0])
    const top = anchor ? anchor.getBoundingClientRect().top : offset
    window.scrollTo(0, window.scrollY + frame.getBoundingClientRect().top + top - 24)
    this.pending = null
    this.save()
  },

  visiblePosition() {
    const target = this.frames.find(frame => frame.getBoundingClientRect().bottom > 32)
    if (!target || !this.documents.has(target)) return null
    return {file: target.dataset.file, offset: Math.max(0, Math.round(24 - target.getBoundingClientRect().top))}
  },

  save() {
    if (this.pending) return
    const position = this.visiblePosition()
    const key = JSON.stringify(position)
    if (position && key !== this.lastPosition) {
      this.lastPosition = key
      this.pushEvent("position", position)
    }
  }
}
