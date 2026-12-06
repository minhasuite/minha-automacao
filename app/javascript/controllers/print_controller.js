import { Controller } from "@hotwired/stimulus"

// Botão "Imprimir / salvar PDF" (relatório mensal): abre a impressão do navegador. A versão impressa vem das
// classes .ss-print* da gem e das variantes print: do Tailwind (sem moldura, seletor nem botões).
export default class extends Controller {
  print(event) {
    event.preventDefault()
    window.print()
  }
}
