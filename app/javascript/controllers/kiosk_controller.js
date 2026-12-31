import { Controller } from "@hotwired/stimulus"

// Quiosque (tablet de parede): mantém a tela acesa (Wake Lock), esconde o
// cursor parado, liga o protetor de tela depois de `idle` minutos sem toque e
// acorda no toque/tecla ou quando o ponto de movimento escolhido muda
// (evento dw:point-changed do tempo real do painel).
//
// Rodízio (minhasuite/issues#409): com `rotation` (os passos do aparelho, do servidor), cada passo fica o tempo dele e
// o próximo é buscado em `?rodizio=<n>`; só o painel dentro do Ss::SwapComponent (#ma-rotation) é trocado, pelo
// el.ssSwap da gem com o efeito do aparelho (o registro é da gem: nada de efeito aqui). O painel que sai deixa o DOM
// e as câmeras ao vivo dele fecham (o disconnect do camera_controller). Toque, mouse ou tecla pausa (o 1º toque não
// aciona nada); cada toque reinicia a contagem e, depois de `resume_s` parado, volta do mesmo passo com o tempo
// inteiro dele. Com o protetor de tela ativo o rodízio para e volta do mesmo passo quando a tela acorda.
//
// Salto (minhasuite/issues#411): o servidor manda `panel_jump` no stream do aparelho (evento ma:panel-jump do
// application.js) e o painel de destino abre na hora pelo Início (`?salto=<painel>&visao=<visão>`, com o papel de
// quem está logado; 404/403 = salto ignorado, a tela fica como estava), no mesmo swap e efeito do rodízio. Depois dos
// segundos dele volta para onde estava: o passo do rodízio em que parou (com o tempo inteiro) ou o painel fixo. Vale o
// último: outro salto no meio reinicia o tempo e troca o painel se o destino for outro. Toque no salto segue a regra
// do rodízio (pausa sem agir; `resume_s` parado e volta). A URL não muda: recarregar volta ao normal.
export default class extends Controller {
  static targets = ["saver", "slide", "clock", "date", "bar", "bigClock", "bigDate"]
  static values = { idle: Number, saver: String, motion: String, dim: Boolean, slides: Array, rotation: Object, jump: Object }

  connect() {
    this.activity = this.activity.bind(this)
    this.visibility = this.visibility.bind(this)
    this.pointChanged = this.pointChanged.bind(this)
    this.panelJump = this.panelJump.bind(this)
    this.jumpSeq = 0
    this.homeUrl = window.location.pathname + window.location.search
    ;["pointerdown", "pointermove", "wheel"].forEach((e) => addEventListener(e, this.activity, { passive: true }))
    // Tecla na captura e sem passive: a que pausa o rodízio é engolida antes de chegar no painel.
    addEventListener("keydown", this.activity, { capture: true })
    document.addEventListener("visibilitychange", this.visibility)
    document.addEventListener("dw:point-changed", this.pointChanged)
    document.addEventListener("ma:panel-jump", this.panelJump)
    this.tick = setInterval(() => this.clock(), 1000)
    this.clock()
    this.lock()
    this.activity()
    this.rotationStart()
  }

  disconnect() {
    ;["pointerdown", "pointermove", "wheel"].forEach((e) => removeEventListener(e, this.activity))
    removeEventListener("keydown", this.activity, { capture: true })
    document.removeEventListener("visibilitychange", this.visibility)
    document.removeEventListener("dw:point-changed", this.pointChanged)
    document.removeEventListener("ma:panel-jump", this.panelJump)
    clearInterval(this.tick)
    clearTimeout(this.jumpTimer)
    clearInterval(this.slideTimer)
    clearTimeout(this.idleTimer)
    clearTimeout(this.cursorTimer)
    this.rotationStop()
    clearTimeout(this.resumeTimer)
    this.wakeLock?.release().catch(() => {})
  }

  activity(event) {
    if (event && this.saverTarget.hidden) this.rotationTouch(event)
    if (event && !this.saverTarget.hidden) {
      if (event.type === "pointermove") return // só toque, tecla ou roda acordam
      // O toque que acorda não chega no painel (não liga uma luz sem querer).
      addEventListener("click", (e) => { e.preventDefault(); e.stopPropagation() }, { capture: true, once: true })
      setTimeout(() => this.wake(), 0)
    }
    document.body.classList.remove("is-kiosk-idle")
    clearTimeout(this.cursorTimer)
    this.cursorTimer = setTimeout(() => document.body.classList.add("is-kiosk-idle"), 3000)
    clearTimeout(this.idleTimer)
    if (this.saverValue !== "off") this.idleTimer = setTimeout(() => this.sleep(), this.idleValue * 60000)
  }

  // Movimento no ponto escolhido: acorda o protetor e, aceso, adia o próximo (tem gente olhando).
  pointChanged(event) {
    if (!this.motionValue || event.detail !== this.motionValue) return
    if (!this.saverTarget.hidden) this.wake()
    this.activity()
  }

  sleep() {
    if (this.saverValue === "off") return
    this.saverTarget.hidden = false
    this.slideIndex = 0
    this.slide()
    if (this.slidesValue.length) this.slideTimer = setInterval(() => this.slide(), 8000)
    this.rotationStop()
    clearTimeout(this.jumpTimer)
  }

  wake() {
    const asleep = !this.saverTarget.hidden
    this.saverTarget.hidden = true
    clearInterval(this.slideTimer)
    if (!asleep) return
    this.paused = false
    clearTimeout(this.resumeTimer)
    if (this.jump) this.jumpCount()
    else this.rotationPlay()
  }

  // ── Rodízio ──────────────────────────────────────────────────────────────────────────────────────────────
  get steps() { return this.rotationValue?.steps || [] }
  get swapper() { return document.getElementById("ma-rotation") }

  rotationStart() {
    if (!this.steps.length || !this.swapper) return
    this.index = this.rotationValue.index || 0
    this.paused = false
    this.rotationPlay()
  }

  // O passo atual com o tempo inteiro dele.
  rotationPlay() {
    clearTimeout(this.stepTimer)
    if (!this.steps.length || this.jump || this.paused || !this.saverTarget.hidden) return
    const step = this.steps[this.index % this.steps.length]
    this.stepTimer = setTimeout(() => this.rotationNext(), step.seconds * 1000)
  }

  rotationStop() { clearTimeout(this.stepTimer) }

  // Toque, mouse (mexer ou clicar) ou tecla com o rodízio rodando: pausa sem acionar o painel; cada um reinicia a
  // contagem da volta (resume_s).
  rotationTouch(event) {
    if ((!this.steps.length && !this.jump) || !this.swapper) return
    if (event.type === "pointermove" && event.pointerType !== "mouse") return
    if (!this.paused) {
      this.paused = true
      this.rotationStop()
      clearTimeout(this.jumpTimer)
      if (event.type === "pointerdown") {
        const swallow = (e) => { e.preventDefault(); e.stopPropagation() }
        addEventListener("click", swallow, { capture: true, once: true })
        setTimeout(() => removeEventListener("click", swallow, { capture: true }), 1000)
      } else if (event.type === "keydown") {
        event.preventDefault()
        event.stopPropagation()
      }
    }
    clearTimeout(this.resumeTimer)
    const resume = this.rotationValue.resume_s || this.jumpValue.resume_s || 60
    this.resumeTimer = setTimeout(() => {
      this.paused = false
      if (this.jump) this.jumpBack()
      else this.rotationPlay()
    }, resume * 1000)
  }

  // Busca o próximo passo e troca o painel; passo que não abre (erro, painel que sumiu) é pulado.
  async rotationNext(tries = 0) {
    if (this.paused || this.jump || !this.saverTarget.hidden || !this.swapper) return
    const seq = this.jumpSeq
    const total = this.steps.length
    const next = (this.index + 1) % total
    const url = this.steps[next].url
    let doc
    try {
      const res = await fetch(url, { headers: { Accept: "text/html" }, credentials: "same-origin" })
      if (res.ok) doc = new DOMParser().parseFromString(await res.text(), "text/html")
    } catch (_) { doc = null }
    // Um salto chegou no meio da busca: ele vence.
    if (this.paused || this.jump || seq !== this.jumpSeq || !this.saverTarget.hidden || !this.element.isConnected) return
    const pane = doc?.querySelector("#ma-rotation > .ss-swap-pane")
    if (!pane) {
      this.index = next
      // Sem o rodízio na resposta (aparelho mudou, sem passos válidos): volta à página de sempre.
      if (doc && !doc.getElementById("ma-rotation")) return window.location.assign(window.location.pathname)
      return tries + 1 < total ? this.rotationNext(tries + 1) : this.rotationPlay()
    }
    const fresh = doc.querySelector("[data-controller~='kiosk']")?.getAttribute("data-kiosk-rotation-value")
    if (fresh) { try { this.rotationValue = JSON.parse(fresh) } catch (_) {} }
    const idle = document.body.classList.contains("is-kiosk-idle")
    document.body.className = doc.body.className
    document.body.classList.toggle("is-kiosk-idle", idle)
    document.body.setAttribute("style", doc.body.getAttribute("style") || "")
    if (doc.title) document.title = doc.title
    history.replaceState(history.state, "", url)
    this.index = this.rotationValue.index ?? next
    await this.swapper.ssSwap(pane.innerHTML, this.rotationValue.effect)
    this.rotationPlay()
  }

  // ── Salto ────────────────────────────────────────────────────────────────────────────────────────────────
  async panelJump(event) {
    const { dashboard, view, seconds } = event.detail || {}
    if (!dashboard || !this.jumpValue.url || !this.swapper) return
    const key = `${dashboard}|${view || ""}`
    const seq = ++this.jumpSeq
    if (this.jump?.key !== key) {
      const params = new URLSearchParams({ salto: dashboard })
      if (view) params.set("visao", view)
      const ok = await this.swapTo(`${this.jumpValue.url}?${params}`)
      if (seq !== this.jumpSeq || !this.element.isConnected) return
      if (!ok) return // a pessoa não vê o painel (ou falhou): fica como estava
    }
    this.rotationStop()
    clearTimeout(this.resumeTimer)
    this.paused = false
    this.jump = { key, seconds: Math.min(600, Math.max(5, Number(seconds) || 30)) }
    this.jumpCount()
  }

  // Com o protetor na tela o salto fica parado; o wake() conta de novo o tempo inteiro.
  jumpCount() {
    clearTimeout(this.jumpTimer)
    if (!this.saverTarget.hidden) return
    this.jumpTimer = setTimeout(() => this.jumpBack(), this.jump.seconds * 1000)
  }

  // Fim do salto: o passo do rodízio em que parou ou o painel fixo. Falhou a busca: tenta de novo daqui a pouco.
  async jumpBack() {
    clearTimeout(this.jumpTimer)
    clearTimeout(this.resumeTimer)
    const seq = ++this.jumpSeq
    const url = this.steps.length ? this.steps[this.index % this.steps.length].url : this.homeUrl
    const ok = await this.swapTo(url)
    if (seq !== this.jumpSeq || !this.element.isConnected) return
    if (!ok) { this.jumpTimer = setTimeout(() => this.jumpBack(), 10000); return }
    this.jump = null
    this.paused = false
    this.rotationPlay()
  }

  // Busca a página e troca só o painel (o swap da gem com o efeito do aparelho). Falso = não abriu.
  async swapTo(url) {
    let doc
    try {
      const res = await fetch(url, { headers: { Accept: "text/html" }, credentials: "same-origin" })
      if (!res.ok) return false
      doc = new DOMParser().parseFromString(await res.text(), "text/html")
    } catch (_) { return false }
    const pane = doc.querySelector("#ma-rotation > .ss-swap-pane")
    if (!pane || !this.swapper) return false
    const idle = document.body.classList.contains("is-kiosk-idle")
    document.body.className = doc.body.className
    document.body.classList.toggle("is-kiosk-idle", idle)
    document.body.setAttribute("style", doc.body.getAttribute("style") || "")
    if (doc.title) document.title = doc.title
    await this.swapper.ssSwap(pane.innerHTML, this.rotationValue.effect || this.jumpValue.effect)
    return true
  }

  // Câmeras: quadro novo a cada volta; fotos: a próxima da lista.
  // Aba escondida não pede quadro (issues#140: cada quadro abre o RTSP do canal no DVR).
  slide() {
    const list = this.slidesValue
    if (!list.length || (document.hidden && this.saverValue === "cameras")) return
    const url = list[this.slideIndex++ % list.length]
    const src = this.saverValue === "cameras" ? `${url}?t=${Date.now()}` : url
    const img = new Image()
    img.onload = () => { this.slideTarget.style.setProperty("--slide", `url("${src}")`); this.slideTarget.classList.add("is-on") }
    img.src = src
  }

  clock() {
    const now = new Date()
    const lang = document.documentElement.lang || "pt-BR"
    const time = now.toLocaleTimeString(lang, { hour: "2-digit", minute: "2-digit" })
    const date = now.toLocaleDateString(lang, { weekday: "long", day: "numeric", month: "long" })
    this.clockTarget.textContent = time
    this.dateTarget.textContent = date
    if (this.hasBigClockTarget) this.bigClockTarget.textContent = time
    if (this.hasBigDateTarget) this.bigDateTarget.textContent = date
  }

  async lock() {
    try { if ("wakeLock" in navigator && document.visibilityState === "visible") this.wakeLock = await navigator.wakeLock.request("screen") } catch (_) {}
  }

  visibility() {
    if (document.visibilityState === "visible") this.lock()
  }

  fullscreen() {
    if (document.fullscreenElement) document.exitFullscreen()
    else document.documentElement.requestFullscreen?.().catch(() => {})
  }
}
