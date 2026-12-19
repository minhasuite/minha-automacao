import { Controller } from "@hotwired/stimulus"

// Editor leve de painel (issues#311): o frame preguiçoso do formulário de um widget (ou do "adicionar widget").
// Enquanto carrega, o esqueleto; se a carga falhar (rede, ou a resposta sem o frame), a mensagem com "Tentar de
// novo", que busca o frame outra vez. Só olha o próprio frame (os de dentro têm o controller deles).
export default class extends Controller {
  static targets = ["loading", "error"]

  loading(event) {
    if (event.target === this.element) this.show(false)
  }

  failed(event) {
    if (event.target !== this.element) return
    if (event.type === "turbo:frame-missing") event.preventDefault()
    this.show(true)
  }

  retry() {
    this.show(false)
    this.element.reload()
  }

  show(failed) {
    if (this.hasErrorTarget) this.errorTarget.hidden = !failed
    if (this.hasLoadingTarget) this.loadingTarget.hidden = failed
  }
}
