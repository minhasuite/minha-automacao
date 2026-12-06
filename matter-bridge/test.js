// Prova da ponte sem rede nem pareamento: cada tipo do Rails vira endpoint
// do matter.js, o estado do MA não volta como comando (eco) e a mudança
// vinda do ecossistema volta. `node --test` (ver package.json).
import assert from "node:assert/strict";
import { mkdtempSync, readFileSync, statSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import test from "node:test";

process.env.MATTER_STORAGE_PATH = mkdtempSync(join(tmpdir(), "ma-bridge-"));
const { Bridge, TYPES, createServer, newPairing, pairing, status, validPasscode } = await import("./index.js");

const fixture = JSON.parse(await (await import("node:fs/promises")).readFile(new URL("./fixture.json", import.meta.url)));

test("todos os tipos sobem, eco não volta e mudança de fora vira comando", async (t) => {
  const { server, aggregator } = await createServer();
  t.after(() => server.close());
  const sent = [];
  const bridge = new Bridge(server, aggregator, async (...a) => sent.push(a));
  await bridge.sync(fixture.devices);
  assert.deepEqual([...new Set(fixture.devices.map((d) => d.type))].sort(), Object.keys(TYPES).sort());
  assert.equal(bridge.endpoints.size, fixture.devices.length);

  const light = fixture.devices.find((d) => d.type === "on_off_light");
  const cur = bridge.endpoints.get(light.id);
  await bridge.sync(fixture.devices.map((d) => (d.id === light.id ? { ...d, state: { onOff: { onOff: true } } } : d)));
  assert.equal(cur.ep.state.onOff.onOff, true);
  assert.deepEqual(sent, []);

  await cur.ep.set({ onOff: { onOff: false } }); // como se o Apple Casa desligasse
  assert.deepEqual(sent, [[light.id, "onOff.onOff", false]]);

  await bridge.sync(fixture.devices.filter((d) => d.id !== light.id));
  assert.equal(bridge.endpoints.has(light.id), false);

  const s = status(server);
  assert.match(s.qr, /^MT:/);
  assert.match(s.manual, /^\d{11}$/);
  assert.equal(s.commissioned, false);
});

test("passcode da instalação: recusa os proibidos pela especificação e nunca sorteia o de teste", () => {
  for (const bad of [0, 11111111, 22222222, 33333333, 44444444, 55555555, 66666666, 77777777, 88888888, 99999999, 12345678, 87654321, 99999999 + 1, -1, 1.5]) {
    assert.equal(validPasscode(bad), false, String(bad));
  }
  assert.equal(validPasscode(1), true);
  assert.equal(validPasscode(99999998), true);
  // Sorteio "viciado": cai primeiro nos proibidos e no 20202021, e o gerador sorteia de novo.
  const seq = [12345678, 20202021, 87654321, 34567812, 1234];
  const p = newPairing(() => seq.shift());
  assert.deepEqual(p, { passcode: 34567812, discriminator: 1234 });
  for (let i = 0; i < 200; i++) {
    const r = newPairing();
    assert.ok(validPasscode(r.passcode) && r.passcode !== 20202021);
    assert.ok(r.discriminator >= 0 && r.discriminator <= 4095);
  }
});

test("passcode e discriminator: sorteados uma vez, guardados no volume e o ambiente vale por cima", () => {
  const dir = mkdtempSync(join(tmpdir(), "ma-pairing-"));
  const first = pairing(dir, {});
  assert.deepEqual(pairing(dir, {}), first); // reinício: o mesmo
  assert.deepEqual(JSON.parse(readFileSync(join(dir, "pairing.json"), "utf8")), first);
  assert.equal(statSync(join(dir, "pairing.json")).mode & 0o777, 0o600);
  assert.deepEqual(pairing(dir, { PASSCODE: "20202021", DISCRIMINATOR: "3840" }), { passcode: 20202021, discriminator: 3840 });
  assert.deepEqual(pairing(dir, {}), first); // o ambiente não grava por cima
  assert.throws(() => pairing(dir, { PASSCODE: "12345678" }), /PASSCODE/);
  assert.throws(() => pairing(dir, { DISCRIMINATOR: "4096" }), /DISCRIMINATOR/);
  writeFileSync(join(dir, "pairing.json"), JSON.stringify({ passcode: 11111111, discriminator: 5 }));
  const fixed = pairing(dir, {}); // arquivo estragado: sorteia de novo, válido
  assert.ok(validPasscode(fixed.passcode));
});

test("a ponte sobe com o código da instalação (não o 20202021) e reiniciar mantém o mesmo", async () => {
  const { server } = await createServer();
  const code = status(server).manual;
  await server.close();
  const again = await createServer();
  assert.equal(status(again.server).manual, code);
  await again.server.close();
  const { passcode } = JSON.parse(readFileSync(join(process.env.MATTER_STORAGE_PATH, "pairing.json"), "utf8"));
  assert.notEqual(passcode, 20202021);
});
