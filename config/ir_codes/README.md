# Códigos IR (biblioteca aberta)

Conjuntos de códigos infravermelhos por marca e modelo, usados pelo ar IR local
(`IrClimate`, minhasuite/issues#414): o MA escolhe o código do estado pedido e
manda pelo transporte do local (hub IR da Tuya pela rede local, Broadlink).

## Origem

- `climate/<id>.json`: arquivos de climate do [SmartIR](https://github.com/smartHomeHub/SmartIR)
  (pasta `codes/climate`), copiados sem mudança do commit
  `cab2eae59134f5248d26e1043d5cacd5196ecdd1` (25/12/2026). Hoje: todos os da **Midea** que o conversor
  lê (Broadlink Base64 e Raw em µs do ESPHome); os da Midea em Raw do Xiaomi (4380, 4381) ficaram de fora
  porque são comprimidos num formato próprio.
- `climate/index.yml`: índice para a busca (id, marca, modelos, codificação, escala da temperatura). A tela
  e a API leem só o índice; o JSON é lido ao usar o conjunto.
- `climate/mapping.yml`: nomes do SmartIR → valores do MA (modo e ventilação).

## Licença

Os JSON são do SmartIR, sob a licença MIT:

```
MIT License

Copyright (c) 2019 Vassilis Panos

Permission is hereby granted, free of charge, to any person obtaining a copy
of this software and associated documentation files (the "Software"), to deal
in the Software without restriction, including without limitation the rights
to use, copy, modify, merge, publish, distribute, sublicense, and/or sell
copies of the Software, and to permit persons to whom the Software is
furnished to do so, subject to the following conditions:

The above copyright notice and this permission notice shall be included in all
copies or substantial portions of the Software.

THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR
IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY,
FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL THE
AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER
LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING FROM,
OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN THE
SOFTWARE.
```

## Somar outra marca (por PR)

1. Copie o JSON de `codes/climate/<id>.json` do SmartIR para `climate/<id>.json`, sem mudar nada.
   Só entram `commandsEncoding` `Base64` (Broadlink) ou `Raw` com a lista de pulsos em µs (ESPHome).
2. Some a linha no `climate/index.yml` (id, `manufacturer`, `models`, `encoding: broadlink|raw`, `unit: C|F`)
   e o commit do SmartIR de onde veio, se for outro, na seção Origem acima.
3. Nome de modo ou ventilação que ainda não está no `climate/mapping.yml` fica fora do conjunto; se for o
   mesmo de um valor do MA, some a linha lá.
4. `spec/services/ir_codes_spec.rb` confere que todo arquivo do índice existe, carrega e tem `off`.
