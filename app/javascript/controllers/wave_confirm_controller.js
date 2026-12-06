import { Controller } from "@hotwired/stimulus"

// Onda "Todos" da central do integrador (issues#141): liberar uma versão que nenhuma instalação do Piloto usa
// pede confirmação (data-turbo-confirm, aberto pela caixa da suíte no layout); a versão do Piloto sai direto.
export default class extends Controller {
  static targets = ["version"]
  static values = { pilot: Array, message: String }

  connect() { this.check() }

  check() {
    const v = this.versionTarget.value.trim()
    if (v && !this.pilotValue.includes(v)) this.element.dataset.turboConfirm = this.messageValue
    else delete this.element.dataset.turboConfirm
  }
}
