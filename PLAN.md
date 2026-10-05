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
- **Temas/UI prefs**: `UserDefaults`, não o banco. DB guarda só dados.
- **Forward-compat**: colunas `extras TEXT` (JSON) em entidades-chave —
  absorve campos novos sem migração. Migrações GRDB versionadas para mudanças
  estruturais.

## Obtenção de dados (Humble)

API não-oficial usada pela própria página `home/library`:

- `GET https://www.humblebundle.com/api/v1/user/order?all_tpkds=true&ajax=true`
  → lista de `gamekey`s.
- `GET https://www.humblebundle.com/api/v1/order/{gamekey}?all_tpkds=true`
  → detalhe: `product.human_name` (nome do bundle), `created` (data compra),
  `amount_spent`, `subproducts[]` (cada livro: `human_name`, `machine_name`,
  `payee`≈editora, `downloads[]` → `download_struct[]` com formato, tamanho,
  URL, md5).

Requer cookie `_simpleauth_sess`. Caminho preguiçoso primeiro: **snippet JS no
console do Safari** (usuário já logado) que faz fetch das duas URLs e baixa um
`humble-export.json`; o app importa o arquivo. Automação via agent-browser ou
cookie colado fica para ciclo posterior se o export manual irritar.

ISBN/autor/edição não vêm do Humble → enriquecimento best-effort via
OpenLibrary e Google Books (ciclo C6), com cache no próprio DB.

## Modelo de dados

```
stores(id, name, url, country)
purchases(id, store_id→stores, remote_key UNIQUE, title,
          purchased_at, total_cents, currency, extras JSON)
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
- [ ] **C1** — scaffold SwiftPM app que compila e abre janela vazia
- [ ] **C2** — schema + `LibraryDatabase` actor + migrações + teste de seed
- [ ] **C3** — snippet de export Safari + importer `humble-export.json`
- [ ] **C4** — GUI: bundles, livros por bundle, lista geral, detalhe do livro
- [ ] **C5** — busca FTS5 + filtros (editora, formato, ano, loja)
- [ ] **C6** — enriquecimento OpenLibrary/Google Books (ISBN 10/13, autor,
  edição, data, páginas, local, coleção/série best-effort, sumário)
- [ ] **C7** — dedup UI + merge manual de works/editions
- [ ] **C8** — estatísticas, gráficos por tipo de dado, busca fuzzy
- [ ] **C9** — import de outras lojas (schema já prevê), temas, polish
- [ ] **C10** — publicar: GitHub `mauriciomenon` + GitLab, branch `master`

## Publicação (C10)

- Remotes: `origin` → github.com/mauriciomenon/HumbleBundleSearch,
  `gitlab` → gitlab.com/mauriciomenon/HumbleBundleSearch.
- Branch principal: `master` (não `main`).
- Nada de dados reais no repo: `humble-export.json` e `*.sqlite` no
  `.gitignore`; exportar sample anonimizado se precisar de fixture.
