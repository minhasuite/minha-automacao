// Teste ponta a ponta do salto no quiosque da web (minhasuite/issues#411), com o Playwright contra um servidor de
// desenvolvimento (nunca a casa de verdade: só pontos virtuais da casa de demonstração).
//   BASE=http://127.0.0.1:3000 TOKEN=<access do app> PAINEL=<painel com as visões porta e garagem> \
//   LUZ1=<ponto onoff virtual> LUZ2=<outro ponto onoff virtual> [EMAIL=teste@teste.com SENHA=12345678] [OUT=<pasta>] \
//   node script/e2e/salto_quiosque.mjs
// Confere: o navegador vira aparelho, a lista "Pontos que chamam um painel" salva pela tela; no quiosque, acender a
// luz 1 abre o painel/visão dela na hora, acender a luz 2 no meio troca e reinicia o tempo (vale o último) e, depois
// dos segundos, a tela volta ao painel de antes. Sai com erro na primeira conferência que falhar.
import { chromium } from "playwright"

const { BASE, TOKEN, PAINEL, LUZ1, LUZ2, EMAIL = "teste@teste.com", SENHA = "12345678", OUT } = process.env
for (const [k, v] of Object.entries({ BASE, TOKEN, PAINEL, LUZ1, LUZ2 })) if (!v) throw new Error(`falta ${k}`)

const ok = (cond, msg) => { if (!cond) throw new Error(`FALHOU: ${msg}`); console.log(`ok: ${msg}`) }
const api = (path, body) => fetch(`${BASE}/api/v1${path}`, {
  method: "POST", headers: { Authorization: `Bearer ${TOKEN}`, "Content-Type": "application/json" }, body: JSON.stringify(body),
}).then((r) => r.status)
const sleep = (ms) => new Promise((r) => setTimeout(r, ms))
// Clica num botão de formulário do servidor e espera a página nova (redirect ou 422).
// (o Turbo troca a página sem "load": espera o turbo:load).
const submit = async (page, button) => {
  await page.evaluate(() => {
    // Só o turbo:load: o turbo:render sai também na prévia do cache, antes da resposta.
    window.__trocou = new Promise((r) => { document.addEventListener("turbo:load", r, { once: true }); setTimeout(r, 15000) })
  })
  await button.click()
  await page.evaluate(() => window.__trocou)
  await page.waitForLoadState("networkidle")
}

const browser = await chromium.launch()
const page = await (await browser.newContext({ viewport: { width: 1280, height: 800 }, locale: "pt-BR" })).newPage()
const shot = async (name) => OUT && page.screenshot({ path: `${OUT}/web-quiosque-${name}.png` })
try {
  for (const id of [ LUZ1, LUZ2 ]) await api(`/points/${id}/commands`, { command: "off" })
  await page.goto(`${BASE}/entrar`)
  await page.locator("input[type=email], input[name=email]").first().fill(EMAIL)
  await page.locator("input[type=password]").first().fill(SENHA)
  await Promise.all([ page.waitForLoadState("networkidle"), page.locator("input[type=password]").first().press("Enter") ])

  // Este navegador vira o aparelho "Tablet e2e" e ganha duas linhas pela tela.
  await page.goto(`${BASE}/configuracoes/paineis/aparelhos`)
  await page.fill("#pd-new-name", "Tablet e2e")
  // O painel fixo do aparelho: um que não é o do salto.
  const fixo = await page.locator("#pd-new-dash option").evaluateAll((os, p) => os.map((o) => o.value).find((v) => v && v !== p), PAINEL)
  await page.selectOption("#pd-new-dash", fixo)
  await submit(page, page.locator("#pd-new-name").locator("xpath=ancestor::form").locator("[type=submit]"))
  const card = page.locator(".ss-card", { hasText: "Tablet e2e" }).last()
  const jumps = card.locator("[id$='-jumps']")
  await submit(page, jumps.locator("button[value='add']"))
  await submit(page, jumps.locator("button[value='add']"))
  await jumps.locator("select[name='jumps[lines][0][point_id]']").selectOption(LUZ1)
  await jumps.locator("select[name='jumps[lines][0][target]']").selectOption(`${PAINEL}|porta`)
  await jumps.locator("input[name='jumps[lines][0][seconds]']").fill("6")
  await jumps.locator("select[name='jumps[lines][1][point_id]']").selectOption(LUZ2)
  await jumps.locator("select[name='jumps[lines][1][target]']").selectOption(`${PAINEL}|garagem`)
  await jumps.locator("input[name='jumps[lines][1][seconds]']").fill("8")
  await submit(page, jumps.locator("button[value='save']:not(.sr-only)"))
  ok((await page.locator("body").innerText()).includes('Pontos que chamam um painel em "Tablet e2e" salvos.'), "a lista salva pela tela")

  // Quiosque: o stream do aparelho conectado.
  await page.goto(`${BASE}/?quiosque=1`)
  await page.waitForSelector("turbo-cable-stream-source[signed-stream-name][connected]", { state: "attached", timeout: 15000 })
  await page.waitForFunction(() => document.querySelectorAll("turbo-cable-stream-source[connected]").length >= 2, null, { timeout: 15000 })
  const before = await page.locator("#ma-rotation").innerHTML()
  ok(!before.includes(`/paineis/${PAINEL}/w/w1`), "antes do salto, o painel de sempre")
  await shot("antes")

  ok(await api(`/points/${LUZ1}/commands`, { command: "on" }) === 202, "a luz 1 acende (comando virtual)")
  await page.waitForFunction((p) => document.querySelector("#ma-rotation")?.innerHTML.includes(`/paineis/${p}/w/w1`), PAINEL, { timeout: 5000 })
  ok(true, "o salto abriu o painel e a visão da luz 1 na hora")
  ok(new URL(page.url()).search === "?quiosque=1", "a URL não muda no salto (recarregar volta ao normal)")
  await sleep(1000) // o efeito de troca termina
  await shot("salto")

  await sleep(2000)
  await api(`/points/${LUZ2}/commands`, { command: "on" })
  await page.waitForFunction((p) => document.querySelector("#ma-rotation")?.innerHTML.includes(`/paineis/${p}/w/w2`), PAINEL, { timeout: 5000 })
  ok(true, "outro ponto no meio troca o destino (vale o último)")
  await sleep(6000) // passou o tempo da luz 1 (6 s): o da luz 2 reiniciou com 8 s
  ok((await page.locator("#ma-rotation").innerHTML()).includes(`/paineis/${PAINEL}/w/w2`), "o tempo reiniciou com o último salto")
  await page.waitForFunction((p) => !document.querySelector("#ma-rotation")?.innerHTML.includes(`/paineis/${p}/w/`), PAINEL, { timeout: 6000 })
  ok(true, "depois dos segundos, voltou ao painel de antes")
  await sleep(1000)
  await shot("volta")

  // Desligar não salta.
  await api(`/points/${LUZ1}/commands`, { command: "off" })
  await sleep(1500)
  ok(!(await page.locator("#ma-rotation").innerHTML()).includes(`/paineis/${PAINEL}/w/`), "desligar não salta")
  console.log("SALTO OK")
} catch (e) {
  await shot("falha").catch(() => {})
  throw e
} finally {
  for (const id of [ LUZ1, LUZ2 ]) await api(`/points/${id}/commands`, { command: "off" }).catch(() => {})
  await browser.close()
}
