# Aparelhos homologados

Diz ao integrador o que pode vender com segurança. Para cada driver ou integração, e para cada modelo, mostra se o
MA foi testado de verdade na casa piloto, se só passou em simulador ou se nunca foi testado. O MA tem cerca de 40
drivers e mais de cem integrações, mas boa parte só rodou contra fakes nos specs. Antes de oferecer um aparelho
ao cliente, consulte esta lista.

- **Onde ver:** central do integrador (`INTEGRATOR_HUB=1`), só o dono: `/integrador` → "Aparelhos homologados"
  (`/integrador/aparelhos`). A tela é só de leitura: filtra por status, busca por nome, chave ou modelo, e tem
  "Limpar filtro" quando nada aparece.
- **Fonte única:** `config/homologacao.yml`. A tela não guarda nada e este documento não copia a tabela.
- **Código:** `Homologacao` (`app/services/homologacao.rb`) lê e valida o arquivo e completa a lista.

## Os três status

| Status | Quer dizer | Critério para usar |
|---|---|---|
| `testado_em_casa` (Testado em casa) | Funciona num aparelho real, em uso | Uso real **por alguns dias** na casa piloto (servidor `hdx-ma`, antes o Dell), com **comando e leitura conferidos**, e registrado no `CLAUDE.md` ou num doc do repo. Exige `data` e `onde`. |
| `so_simulador` (Só simulador) | O código existe e passa nos specs, mas nunca rodou com o aparelho de verdade | Só spec com fake/WebMock, resposta gravada ou aparelho virtual. Exige `data` (a do último rspec verde que cobre o driver). |
| `nao_testado` (Não testado) | Sem teste de que se tenha registro | Padrão. Toda chave sem linha no arquivo entra assim, com modelo "qualquer". |

**Na dúvida, vale o status mais baixo.** É melhor o integrador testar antes de vender do que prometer um aparelho
que não funciona. A observação diz o que funciona e o que não (ex.: "só leitura; limpar não testado"). Uma linha
`testado_em_casa` vale só para aquele modelo e para o que a observação cobre. O resto do driver tem a sua própria
linha.

## Que chaves entram

O universo é formado pelas chaves de `Drivers::REGISTRY`, sem `virtual` (driver interno, não é aparelho que se
vende), mais o `key` de cada plugin de `Integrations.plugins`. O nome exibido é o título do plugin. Driver sem
plugin mostra a própria chave (ex.: `tuya_local`, `go2rtc`). Driver ou plugin novo aparece sozinho como "Não
testado" e não precisa de linha.

O carregamento quebra, no spec e na tela, quando:

- a chave está fora do universo;
- o status não é um dos três;
- a data não está no formato AAAA-MM-DD ou está no futuro;
- falta a data (`testado_em_casa`, `so_simulador`), o `onde` (`testado_em_casa`) ou o modelo;
- aparece um campo desconhecido.

## Como homologar (atualizar por PR)

1. **Nunca comande um aparelho real só para homologar.** Use o que já roda na casa piloto e o que ficou registrado.
   Fechadura, sirene, portão, ar-condicionado e robô seguem as regras do `CLAUDE.md`.
2. Para subir para `testado_em_casa`, registre o uso real primeiro: o que foi feito, com que modelo e o que deu
   certo e errado, no doc do driver (`docs/integracoes.md`, `docs/cameras.md`...) ou no `CLAUDE.md`.
3. Edite `config/homologacao.yml`. Use uma linha por chave e modelo, com `chave`, `modelo`, `status`, `data`
   (AAAA-MM-DD), `onde` e `obs`. Um modelo com partes em status diferentes vira duas linhas (ex.: a Echo: lista
   testada em casa; anúncio e fala só em simulador).
4. Rode `bundle exec rspec spec/services/homologacao_spec.rb`. O spec carrega o arquivo real e acusa qualquer
   linha errada.
5. Abra o PR e cite na descrição a evidência (arquivo:linha) de cada linha que subiu para `testado_em_casa`.
   Quando o PR for mesclado, a central passa a mostrar a mudança na próxima atualização.

Para descer um status (o aparelho parou de funcionar ou a evidência era fraca), siga o mesmo caminho: é só um PR.
