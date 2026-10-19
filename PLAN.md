# HumbleBundleSearch — Plano

App macOS (SwiftUI) para catalogar e pesquisar livros comprados em bundles
(Humble Bundle primeiro, outras lojas depois). SQLite local, future-proof.

## Decisões

- **Stack**: SwiftPM puro, sem `.xcodeproj` (`swift build` / scripts de package).
  App SwiftUI macOS, `@Observable` view models, `NavigationSplitView`
  (sidebar → lista → detalhe).
- **Persistência**: SQLite via [GRDB.swift] — migrações declarativas, FTS5
  embutido, observação de queries. Única dependência; vale pelo FTS5 +
  migrations que o schema future-proof exige. (Alternativa descartada:
  sqlite3 C API à mão — ~300 linhas de wrapper para chegar no mesmo lugar.)
- **Concorrência**: `actor LibraryDatabase` isola o DB; `@concurrent` só se
  profiling pedir. MainActor por padrão (Swift 6.2 approachable concurrency).
- **Opções do app**: tabela `app_prefs` do próprio banco (`AppPrefs.swift`),
  nunca UserDefaults nem JSON solto; o que havia em UserDefaults é adotado
  uma vez. Fora do banco só a sessão do Humble, o `enrich.lock` e `backups/`.
- **Forward-compat**: colunas `extras TEXT` (JSON) em entidades-chave —
  absorve campos novos sem migração. Migrações GRDB versionadas para mudanças
  estruturais.

## Atualização do DB (sync) — feature central

O app tem um **processo de atualização** permanente: o mesmo pipeline roda
toda vez para trazer compras novas/atualizadas para o SQLite local.
Requisitos:

- **Idempotente**: upsert por `remote_key` (compra) + `machine_name` (item).
  Rodar N vezes dá o mesmo resultado; reimportar não duplica.
- **Estratégia plugável** — um protocolo `OrderSource` com implementações:
  1. **M1 (agora)**: snippet JS no console do Safari (sessão já logada)
     baixa `humble-export.json`; app importa o arquivo.
  2. **M2/M3 (feito no C9 + launchd)**: `HumbleSync.fetchOrders` faz os
     mesmos fetchs da API com o cookie `_simpleauth_sess` (sessão capturada
     do Safari/Keychain, persistida no app). Botão Sincronizar, flag
     `--sync`, e **agendamento real**: launchd `com.menon.humblebundlesearch.sync`
     roda sync+enrich diário às 09:00 — instalável pelo toggle em Ajustes.
  3. **Outras lojas**: `importCSV` — CSV com `title` obrigatório + colunas
     bibliográficas opcionais (isbn10/13, publisher, pubdate, pages,
     author…) que já criam work/edition e deduplicam por ISBN.
- **Payload bruto preservado**: `purchases.remote_payload` guarda o JSON
  original da order — campos que ainda não mapeamos podem ser re-parseados
  depois sem re-fetch.
- **Auditoria**: `sync_runs` registra cada atualização (origem, timestamp,
  nº de compras vistas) para a UI mostrar "atualizado em …".

Endpoints (API não-oficial que a própria `home/library` usa):

- `GET https://www.humblebundle.com/api/v1/user/order?all_tpkds=true&ajax=true`
  → lista de `gamekey`s.
- `GET https://www.humblebundle.com/api/v1/order/{gamekey}?all_tpkds=true`
  → detalhe: `product.human_name` (nome do bundle), `created` (data compra),
  `amount_spent`, `subproducts[]` (cada livro: `human_name`, `machine_name`,
  `payee`≈editora, `downloads[]` → `download_struct[]` com formato, tamanho,
  URL, md5).

ISBN/autor/edição não vêm do Humble → enriquecimento best-effort via
OpenLibrary e Google Books (ciclo C6), com cache no próprio DB — também é um
processo re-rodável, não one-off.

## Modelo de dados

```
stores(id, name, url, country)
purchases(id, store_id→stores, remote_key UNIQUE, title,
          purchased_at, total_cents, currency,
          remote_payload JSON, synced_at, extras JSON)
sync_runs(id, source, started_at, finished_at, purchases_seen, notes)
works(id, title, subtitle, language, description, extras JSON)
authors(id, name)
work_authors(work_id, author_id, role, position)
series(id, name)
work_series(work_id, series_id, volume)
editions(id, work_id→works, publisher, pub_date, edition_label,
         isbn10, isbn13, pages, place, kind,        -- 'digital'|'print'
         language, extras JSON)
items(id, purchase_id→purchases, edition_id→editions NULL,
      remote_name, machine_name, extras JSON)      -- livro dentro da compra
files(id, item_id→items, format,                   -- pdf|epub|mobi|azw3|cbz
      size_bytes, url, local_path, md5, extras JSON)
books_fts                                         -- FTS5: title+author+pub+isbn+series
```

- **Dedup**: `work` = obra (título); `edition` = manifestação (ISBN/editora/
  data/páginas). Mesmo livro em 2 bundles ou 2 lojas → 1 `work` + 1 `edition`,
  N `items` em N `purchases`. Páginas diferentes entre edições BR/US ficam
  como `editions` distintas do mesmo `work`.
- `items.edition_id` NULL até o enriquecimento casar o item com uma edição —
  o app funciona só com dados do Humble e melhora depois.
- Compras duplicadas do mesmo bundle (ex.: encore) são `purchases` distintas
  (gamekeys diferentes) — correto, cada uma é uma compra real.

## Ciclos XP (um "continue" = próximo ciclo)

- [x] **S0** — plano + git init (`master`)
- [x] **C1** — scaffold SwiftPM app que compila e abre janela vazia
- [x] **C2** — schema + `LibraryDatabase` actor + migrações + teste de seed
- [x] **C3** — sync M1: snippet de export Safari + importer idempotente +
  `sync_runs` (botão "Atualizar" já funciona reimportando)
- [x] **C4** — GUI: bundles, livros por bundle, lista geral, detalhe do livro
- [x] **C5** — busca FTS5 + filtros (editora, formato, ano, loja) + ordenação
- [x] **C6** — enriquecimento OpenLibrary/Google Books (ISBN 10/13, autor,
  edição, data, páginas, local, coleção/série best-effort, sumário)
  + edições esqueléticas p/ itens sem match (upgrade automático)
- [x] **C7** — dedup UI + merge manual de works/editions
- [x] **C8** — estatísticas, gráficos por tipo de dado, busca fuzzy
- [x] **C9** — sync via API c/ cookie no Keychain, import CSV de outras
  lojas, tema claro/escuro, contagem de itens por bundle
- [x] **C10** — publicar: GitHub `mauriciomenon` + GitLab, branch `master`
- [x] **C11** — relatório "devo comprar?" por link ou lista colada:
  já tenho (+ edições), título parecido (fuzzy), assunto próximo (tokens)
- [x] **C12** — hardening pós-review multi-agente (28 achados): proveniência
  real por fonte, merge/poda de órfãos, ISBN 10↔13 normalizado, exit codes
  no CLI, stats por moeda, pendência inclui sem-sinopse, flags só com dado
- [x] **C13** — metadados multi-backend: Google Books com API key (quota
  anônima = 0, projeto compartilhado), OpenLibrary edição→obra, página da
  editora (`og:image`/`og:description`, `pub_try` só com resposta)
- [x] **C14** — UX biblioteca: bundle abre ficha no meio + 1º livro na
  direita; ordenação persistente (autor/ano/etc.); separador marcante;
  lista monocromática no accent; fonte ±2 passos via `dynamicTypeSize`;
  colunas persistidas + reset; `…` nos cards (editar/capa/vincular);
  pastas com livros (sem limite); log circular (flock); stats
  com contagem nos rótulos e hover isolado por gráfico
- [x] **C15** — Baixar livros (janela própria, md5, organizar/desfazer),
  pesquisa direta e avançada (AND/OR/NAND/NOR/NOT, uma operação por ligação)
- [x] **C16** — refinamento entre fontes (`field_candidates`, consenso por
  peso), corroboração por ISBN (Google, OpenLibrary edição, Amazon, CBL),
  guarda que desfaz só o dano do enriquecimento, auditorias 1–3 e revisão
  dos demais arquivos (migrações v17 e v18)
- [x] **C17** — pendentes não ficam presos por espera falsa (`lookups`
  separado por passo; "não achei" só se nenhuma fonte falhou e o Google não
  está bloqueado), card "Origem dos dados" legível, ficha sempre com todos
  os campos, aviso de chave do Google ausente, Amazon 15 s/página e teto de
  80 por execução, `--clear-lookups`
- [x] **C18** — log em `Application Support/HumbleBundleSearch/atividade.log`
  (4 MB) + janela "Registro de atividade" (Arquivo, ⌥⌘L) com uma linha por
  livro no enriquecimento; Baixar livros vincula as pastas de busca (torrents
  já baixados, por md5) antes de baixar. Sem cliente de torrent: download
  por `.torrent` fora de escopo

- [x] **C19** — v1.5.0 (publicada em 16/10): Fanatical igual ao Humble, leitor com
  busca/marcadores, ⌘F "procurar na página", ISBN dos arquivos
  (`edition_isbns`, v24), Kobo/Kindle/Apple Books/Google Play/Takeout, pasta de
  livros, licença GPL v2, Home com capas, estrelas (v25), colunas ocultáveis,
  Ajustes → Home, capas ruins recusadas. 248 testes.

- [x] **C20** — v2.0.0 (17–19/10): inventário visual; cópias completa a cada X
  dias + diária leve só do catálogo (28 MB, 0,1 s), limite de tamanho (3 GB)
  com mínimo de completas e aviso; levantamento em 7 dimensões (38 achados,
  conferidos um a um, todos corrigidos), revisado por red team, codex (2
  passadas) e Cursor; ensaio numa cópia do banco real. 309 testes.

## Pendências (15/10)

- [x] Livros sem capa com arquivo presente: era a capa aberta da gráfica (PDF em paisagem) recusada pela tela; EPUB/MOBI/CBZ agora vêm antes do PDF e o PDF em paisagem fica só com a capa (16/10). Limpeza de capas não remove mais a escolhida à mão
- [x] v1.5.0 publicada (16/10, aprovada pelo usuário) — tag, GitHub e GitLab
- [ ] Google Play: criar cliente OAuth "App para computador", conectar e ajustar o mapeamento com a resposta real
- [ ] Takeout: testar com exportação real
- [x] Revisão externa de 97d7f58..HEAD (16/10, `.build/lwcr/run-review5.sh`: codex, codewhale, hermes, omp, CodeRabbit, Bito; cursor/gemini/pi sem cota). Corrigidos: crash "ISBN X (Y)", apagar fora da tela, filtro de estrelas das Obras, dedup Google Play, Takeout (RAM, reimport destrutivo, zumbi), capas na RAM, Home (formato no disco, homônimos), desfazer edition_isbns, v22 UNIQUE, reimport de pasta duplicando, OAuth (Keychain, cliente antes do login, desconectar durante login), teto de páginas sem log
- [ ] Da revisão, em aberto (baixo): capa larga escolhida à mão aparece como selo na lista; ~~filtros sem efeito em Extras~~ (v2.0.0); Kindle sem ZBOOK dá erro técnico; `defaultFile()` na main; capa de arquivo recusada é re-extraída a cada "Completar dados"
- Rejeitados: `availableData` truncar (em pipe ele bloqueia até EOF); `NSImage(size: .zero)` (zero = tamanho em pixels); ".." no ContentID do Kobo (bloqueio proposital); ISBN do nome do arquivo (só preenche edição sem ISBN, origem "arquivo"); SQLite fora do actor (GRDB serializa); achados do Bito só em testes
- [x] Capas ruins no banco real: o app refaz sozinho ao abrir (uma vez por versão da regra, cópia `pre-capas-*` antes). Rodou em 16/10: 6 de 6 trocadas pela capa do próprio arquivo
- [x] Interface (16/10): Baixar livros embutido; abas BUNDLES/COMPRAS; lojas A→Z/Z→A; barra superior na ordem pedida; Livros por loja em meia largura acima da Saúde; "pdf 2" exibido como PDF e arquivo repetido como nome2.pdf; Filtrar sem a cor do tema na setinha
- [ ] Sessão do Humble em arquivo 0600 (para o agente das 09:00): decisão do usuário — Keychain trava o agente com o chaveiro bloqueado; Keychain de proteção de dados exige certificado de desenvolvedor Apple. Cookie do Safari desligado por padrão e desencorajado em Ajustes
- [x] Auditoria de segurança (16/10): semgrep/gitleaks/trivy + enumerador (316 candidatos, 0 confirmados, ledger em `.clawness/security/`) e red team de lógica (6 achados, todos corrigidos em cfb29ac: CSV trocando link + ETag de qualquer host, compra reimportada apagando dados, MOBI forjado, schema de banco alheio, login Google derrubado por favicon, rede local/redirecionamento). Não revisados pelo red team: SessionStore, SafariCookies, plist do SyncAgent; CVEs do mês de GRDB/SQLite/WebKit
- [x] Auditoria de dados e recursos (16/10): só substituir após validar (capas, restauração com quick_check, capa manual decodificável), rede com teto de 32 MB, capa gravada só se for imagem, download sem extensão executável, abrir no app padrão só livro, SyncAgent sem deadlock de stderr
- [ ] Seleção pulou para a Home ao ocultar a lista (1 vez, aviso "reentrant NSTableView"); não reproduziu. 16/10: em cópia do banco, 6 alternâncias de "Ocultar lista" sem pular; o aviso reentrante sai ao abrir o app e a cada clique na barra lateral, não ao ocultar. Adiar a limpeza de items/seleções do setter da barra para fora do callback NÃO tirou o aviso (revertido)
- [ ] Kindle novo (ZBOOK) e prévia do Kobo validados só com dados sintéticos (capa do Kobo pelo ImageId feita em 16/10, formato do CDN visto no calibre-web)
- [x] Livro do Takeout + API aparecia duas vezes: junta por ISBN com título igual ou pela chave título+autor (16/10)
- [x] ISBN do corpo do EPUB: descartado (16/10). Nos 4 EPUBs sem ISBN, o corpo só traz ISBN de OUTROS livros ("Other books you may enjoy" da Packt) ou nenhum; ler o corpo gravaria ISBN errado
- [ ] Inventário visual: Estatísticas, Extras, Ajustes e Baixar livros revistos em c4e949f; falta Pesquisa e os temas escuro/texto grande
- [ ] Da revisão da 2.0 (baixo, aceito): ATTACH das fontes de capa em leitura-escrita (outro processo apagando a fonte no instante do ATTACH cria arquivo vazio); agente `--sync` faz cópia diária sem o lock da restauração (corrida antiga, só entre processos)
- [ ] Da validação multi-modelo de 16/10 (rev6), em aberto (médio/baixo): Takeout (metadados + arquivos do mesmo livro) vira duas compras; dedup Google Play com Takeout sem ISBN e dois volumes de mesmo título; importar pasta reaproveita item quando o EPUB novo tem ISBN conflitante; ~~COMPRAS ignora os filtros da lista~~ (v2.0.0, Extras/pedido filtram); Fanatical confiável pelo prefixo do gamekey e não pelo host; `load()` do reparo de capas concorrente com o `load()` inicial; leitura da rede byte a byte (CPU em corpo grande) e sem prazo total

## Futuro: pesquisa dentro dos arquivos (a analisar)

Ideia: achar um termo DENTRO dos livros baixados (não só título/autor) e abrir
na página. Proposta em camadas, cada uma útil sozinha:

1. **Sumário** (barato, estruturado): EPUB `nav`/`toc.ncx` e PDF outline
   (PDFKit). Capítulos com título e página; responde "qual livro tem um
   capítulo sobre X" e já abre no lugar certo.
2. **Texto por página** (o que de fato acha o termo): EPUB por capítulo do
   spine, PDF por página (PDFKit `page.string`), indexado em FTS5 com
   `(item, arquivo, página)` e trecho no resultado. Só arquivos locais, em
   segundo plano, retomável, por md5 (arquivo igual não reindexa).
3. **Índice remissivo do fim do livro**: só como bônus. O formato varia muito
   entre editoras (colunas, "ver também", páginas impressas ≠ páginas do PDF)
   e o texto por página já cobre o caso de uso.

Decisões a tomar: índice num banco SEPARADO (`search.sqlite`, reconstruível,
fora das cópias, para não estourar o limite de 3 GB — estimativa ~0,5 MB de
texto por livro técnico, ~1 GB para 1000 livros); PDF escaneado sem texto
fica de fora (OCR seria outro projeto); MOBI/AZW via foliate ou só EPUB/PDF
na primeira versão. Medir antes: tempo e tamanho numa amostra de 50 livros.

## Releases

- **v2.0.0** — cópias completa a cada X dias + diária leve só do catálogo
  (sem capas), configuráveis; limite de tamanho (padrão 3 GB) com mínimo de
  completas e aviso quando apaga; restauração exclusiva que preserva capas e
  a política de cópias; guarda do "Completar dados" sem copiar as capas;
  ordenar em Obras e na Home; aba Backups; leitor não abre zip/rar; gamekey
  fora do log; filtros em Extras; macOS 15+.
- **v1.5.0** — Home com capas e estrelas; avaliações; Fanatical e Google
  Play (API e Takeout), Kobo/Kindle/Apple Books; Baixar livros embutido na
  janela; abas Bundles/Compras; capas tiradas do arquivo mais confiáveis
  (capa aberta de PDF recortada, conserto automático com cópia antes);
  auditoria de segurança (CodeQL, semgrep, gitleaks, trivy e red team):
  rede só https público com teto de 32 MB, capas validadas, downloads sem
  extensão executável, segredos fora do log, cookie do Safari desligado
  por padrão; dados só substituídos depois de validar.
- **v1.4.1** — a versão aparece com um número só ("Versão 1.4.1"), sem
  número de build (o `version.env` passou a ter só `MARKETING_VERSION`).
- **v1.4.0** — leitor interno (PDFKit + foliate-js) aberto pelos chips de
  formato; download conferido pelo ETag do CDN quando o md5 do Humble está
  desatualizado, com histórico de md5 (schema v19), quarentena do não
  provado, filtros (só livros, programas bloqueados, limite por formato) e
  janela reorganizada (Situação / O que baixar / Organizar), também na barra
  lateral; login do Humble pelo site na janela do app (sessão validada,
  Keychain); Ajustes em abas com cópias apagáveis e chave do Google testada;
  dados e capa do próprio arquivo como 1ª fonte (321 sinopses, 150 ISBNs,
  727 capas na biblioteca real); Origem dos dados com data real; histórico
  de busca; tema em todas as janelas; "Completar dados" no lugar de
  "Enriquecer". 169 testes.

- **v1.3.0** — refinamento entre fontes e corroboração por ISBN, guarda que
  desfaz só o dano, Baixar livros + organizar, pesquisa direta/avançada,
  "Origem dos dados", Registro de atividade (log em Application Support),
  pendentes sem espera falsa, torrents já baixados vinculados. 158 testes.
  Schema v18.
- **v1.2.0** — colunas da janela proporcionais: larguras persistidas como
  fração (migra entre monitores), padrão ⅓ por coluna, divisores sem teto
  fixo, reset de proporção em sessão sem remount. 44 testes.
- v1.1.1 — card Compra sem ID remoto (machine_name fica só na dedup).
- v1.1.0 — temas, conferência de pedidos, versões de capa, relatório de
  bundle, hardening de sync.
- v1.0.0 — pipeline completo (import → dedup → enriquecimento → busca).

Pendente externo: sem chave do Google Books não há sinopse para ~305
livros (Packt em sua maioria): o acesso anônimo está desativado e nenhuma
outra fonte testada traz a sinopse (o arquivo local cobre parte: 321
sinopses vieram do EPUB). Ajustes → Metadados → Testar e salvar, e rodar
`--enrich`. Captcha da Amazon: sem contorno; só ritmo lento, teto por
execução e pausa de 6 h do host.

## Publicação (C10)

- Remotes: `origin` → github.com/mauriciomenon/HumbleBundleSearch,
  `gitlab` → gitlab.com/mauricio.menon/HumbleBundleSearch.
- Ambos privados por padrão; `master` é o default branch nos dois.
- Branch principal: `master` (não `main`).
- Nada de dados reais no repo: `humble-export.json` e `*.sqlite` no
  `.gitignore`; exportar sample anonimizado se precisar de fixture.
