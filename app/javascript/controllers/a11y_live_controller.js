import { Controller } from "@hotwired/stimulus"

// Acessibilidade (issues#127): anuncia ao leitor de tela, sem mexer no foco, o andamento de um comando
// (form que posta em /comando: enviando, feito, erro) e o aviso novo (o "ss-bell:change" do sino da gem com a
// contagem maior). Fica nas regiões vivas do web/shared/_live (polite; assertive só para erro).
// O nome da ação é lido no submit (antes da chave da gem virar e trocar o title): title, aria-label ou o texto
// do botão e o nome do tile, sem repetir ("Desligar" + "Luz da sala"; "Aplicar" → "Aplicar Brilho").
// Foco: o Turbo troca o tile inteiro (frame da resposta ou o stream do tempo real) e o foco caía no <body>; antes
// de trocar, guarda qual controle tinha o foco (form + papel) e, depois, devolve ao equivalente novo.
export default class extends Controller {
  static targets = ["polite", "assertive"]
  static values = { sending: String, done: String, failed: String, noticesOne: String, noticesOther: String }

  connect() {
    this.names = new WeakMap()
    this.timers = new Set()
    this.onSubmit = (e) => { const f = e.target; if (this.command(f)) this.names.set(f, this.what(f, e.submitter)) }
    this.onBeforeRender = (e) => {
      const key = this.keyOf(document.activeElement)
      if (!key || !e.detail?.render) return
      const render = e.detail.render
      e.detail.render = async (...args) => { await render(...args); this.refocus(key) }
    }
    this.onStart = (e) => { const w = this.names.get(e.target); if (w) this.say(this.sendingValue, w) }
    this.onEnd = (e) => {
      const w = this.names.get(e.target)
      if (!w) return
      const key = this.keyOf(e.detail?.formSubmission?.submitter || e.target.querySelector("button"))
      // Comando novo descarta as tentativas do anterior: senão o foco perdido pelo tile novo iria para o antigo.
      if (key) { this.timers.forEach((t) => clearTimeout(t)); this.timers.clear() }
      if (key) [ 0, 150, 600 ].forEach((ms) => {
        const t = setTimeout(() => { this.timers.delete(t); this.refocus(key) }, ms)
        this.timers.add(t)
      })
      // Erro do aparelho/driver volta 200 (quadro do tile ou do widget): o servidor manda X-Command-Error.
      const err = this.commandError(e.detail?.fetchResponse)
      if (e.detail?.success === false || err !== null) this.sayRaw([ this.failedValue.replace("%{what}", w), err ].filter(Boolean).join(". "), true)
      else this.say(this.doneValue, w)
    }
    this.onBell = (e) => {
      const n = Number(e.detail?.count ?? 0)
      if (this.count !== undefined && n > this.count) this.sayRaw((n === 1 ? this.noticesOneValue : this.noticesOtherValue).replace("%{count}", n))
      this.count = n
    }
    document.addEventListener("submit", this.onSubmit, true)
    document.addEventListener("turbo:submit-start", this.onStart)
    document.addEventListener("turbo:submit-end", this.onEnd)
    document.addEventListener("ss-bell:change", this.onBell)
    document.addEventListener("turbo:before-stream-render", this.onBeforeRender)
    document.addEventListener("turbo:before-frame-render", this.onBeforeRender)
  }

  disconnect() {
    this.timers.forEach((t) => clearTimeout(t))
    this.timers.clear()
    document.removeEventListener("submit", this.onSubmit, true)
    document.removeEventListener("turbo:submit-start", this.onStart)
    document.removeEventListener("turbo:submit-end", this.onEnd)
    document.removeEventListener("ss-bell:change", this.onBell)
    document.removeEventListener("turbo:before-stream-render", this.onBeforeRender)
    document.removeEventListener("turbo:before-frame-render", this.onBeforeRender)
  }

  // Como achar de novo o controle com foco: o form (pelo action) e o papel do botão dentro dele.
  keyOf(el) {
    const form = el?.closest?.("form[action]")
    if (!form || el === document.body) return null
    return { action: form.getAttribute("action"), label: el.getAttribute("aria-label"),
             sel: el.getAttribute("role") === "switch" ? "button[role=switch]" : "button, input:not([type=hidden]), select" }
  }

  // Só quando o foco se perdeu (no <body>, ou num elemento que saiu da página): nunca rouba o foco de outro lugar.
  refocus(key) {
    const a = document.activeElement
    if (a && a !== document.body && a.isConnected) return
    const forms = [ ...document.querySelectorAll("form[action]") ].filter((f) => f.getAttribute("action") === key.action)
    const all = forms.flatMap((f) => [ ...f.querySelectorAll(key.sel) ])
    const el = all.find((b) => key.label && b.getAttribute("aria-label") === key.label) || all[0]
    el?.focus({ preventScroll: true })
  }

  command(form) { return form instanceof HTMLFormElement && /\/comando(\?|$)/.test(form.getAttribute("action") || "") }

  what(form, submitter) {
    const b = submitter || form.querySelector("button[type=submit], button:not([type])")
    const parts = [ b?.getAttribute("title"), b?.getAttribute("aria-label") || b?.textContent,
                    form.closest(".ss-device")?.querySelector(".ss-device-name")?.textContent ]
    // Junta ação e nome sem repetir: "Desligar" + "Luz da sala"; "Desligar Luz da sala" + "Luz da sala" = uma vez.
    return parts.map((t) => (t || "").replace(/\s+/g, " ").trim()).filter(Boolean)
      .reduce((acc, t) => (acc.includes(t) ? acc : (t.includes(acc) ? t : [ acc, t ].filter(Boolean).join(" "))), "")
  }

  // A mensagem do X-Command-Error (codificada como URL), "" se veio sem texto, ou null se não houve erro.
  commandError(fetchResponse) {
    const raw = fetchResponse?.header?.("X-Command-Error") ?? fetchResponse?.response?.headers?.get?.("X-Command-Error")
    if (raw == null) return null
    try { return decodeURIComponent(raw).trim() } catch { return "" }
  }

  say(template, what, error = false) { this.sayRaw(template.replace("%{what}", what), error) }

  // Limpa e escreve no quadro seguinte: o mesmo texto duas vezes seguidas também é anunciado.
  sayRaw(text, error = false) {
    const region = error ? this.assertiveTarget : this.politeTarget
    region.textContent = ""
    requestAnimationFrame(() => { region.textContent = text })
  }
}
