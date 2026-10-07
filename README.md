# HumbleBundleSearch

App macOS nativo (SwiftUI + SQLite) para pesquisar e gerenciar sua biblioteca
de ebooks comprados no Humble Bundle — e outras lojas.

**Versão atual: v1.2.0** — [releases](https://github.com/mauriciomenon/HumbleBundleSearch/releases)

## O que faz

- **Importa suas compras do Humble** (export JSON via Safari, ou sync direto
  pela API com seu cookie) — idempotente, reimportar nunca duplica
- **Outras lojas via CSV** (Amazon, Fanatical, Casa do Código…) — linhas com
  ISBN criam edição de verdade e já deduplicam
- **Obras ≠ edições ≠ cópias**: o mesmo livro em 2 bundles ou 2 lojas aparece
  como 1 obra com N cópias; edições BR/US diferentes ficam separadas
- **Enriquecimento multi-backend**: Google Books (API key opcional em
  Ajustes ou `GOOGLE_BOOKS_API_KEY`; a quota anônima é zero) → OpenLibrary
  (sinopse, lugar, sumário, edição→obra) → página da própria editora
  (`og:image`/`og:description` — capa oficial e descrição)
- **Busca FTS5** + filtros (formato, editora, ano, autor, loja) +
  **fuzzy** (fzf-lite) + ordenação persistente (título, autor, editora,
  ano de publicação, compra recente, cópias)
- **Dedup visual**: merge manual, desvincular, coleções/séries
- **Estatísticas**: gráficos Swift Charts (compras/ano, gasto por moeda,
  editoras canônicas, autores, formatos) — contagem no rótulo de cada
  barra, tooltip no hover, clique filtra a biblioteca
- **"Devo comprar?"**: cole o link de um bundle (ou os títulos) e veja o que
  você já tem, edições que possui, títulos parecidos e assuntos próximos
- **Arquivos locais**: até 3 pastas globais de busca + vinculação por
  livro (menu `…` do card Arquivos) — casamento por md5 dos downloads
- **UI**: navegação de bundle abre a ficha no meio e o 1º livro na direita;
  lista monocromática no accent do tema; fonte +/- nos menus `…`;
  proporção das 3 colunas persistida (reset no menu Filtros); status
  "Metadados pendentes" com retry; log circular em
  `~/Library/Logs/HumbleBundleSearch.log` (~1 MB)
- **Tema** claro/escuro/sistema em Ajustes (⌘,)

## Requisitos

- macOS 14+ (arm64)
- Swift 6.2+ toolchain (Xcode ou `xcode-select` CLT)
- Sem Xcode project — 100% SwiftPM; única dependência: GRDB.swift

## Rodar

```bash
./Scripts/compile_and_run.sh     # build + empacota .app + abre
swift test                        # suíte de testes (in-memory)
swift run HumbleBundleSearch --import ~/Downloads/humble-export.json
swift run HumbleBundleSearch --enrich
swift run HumbleBundleSearch --sync
swift run HumbleBundleSearch --compare "https://www.humblebundle.com/books/…"
swift run HumbleBundleSearch --shot    # PNGs da UI em /tmp/hbs-shots
```

## Importar do Humble

**Opção A — export manual (M1):**
1. Safari logado em humblebundle.com → menu Develop → Show JavaScript Console
2. Cole o conteúdo de `export-humble.js` → baixa `humble-export.json`
3. No app: **Importar…** → escolha o arquivo

**Opção B — sync direto (M2/M3):**
1. Faça login em humblebundle.com **no Safari** — pronto. O app lê o
   `_simpleauth_sess` direto do `Cookies.binarycookies`, sem colar nada
   (fallback: cole o cookie em Ajustes ⌘, se usa outro browser)
2. Botão **Sincronizar** na toolbar (ou `--sync` no CLI)

**Sync agendado** (M3 completo — diário às 09:00 via launchd, roda
`--sync` + `--enrich`):

```bash
./Scripts/install_sync_agent.sh    # log em ~/Library/Logs/HumbleBundleSearch-sync.log
```

## CSV de outras lojas

Header obrigatório: `title`. Opcionais: `store, bundle, date, total,
currency, format, url, size, isbn10, isbn13, publisher, pubdate, pages,
author, language`.

```csv
title,store,bundle,date,format,isbn13,author
Dom Casmurro,amazon,Promo,2022-01-10,epub,9788500608698,Machado de Assis
```

Linhas com mesmo `store|bundle|date` viram uma compra só. Com ISBN, o item
ganha edição real e deduplica contra o resto da biblioteca.

## Arquitetura

```
Sources/
  LibraryCore/          # lógica testável (sem SwiftUI)
    Schema.swift        #   migrações GRDB, FTS5
    LibraryDatabase.swift  # actor + records + upserts idempotentes
    HumbleImporter.swift   # export JSON + sync via API (HumbleSync)
    CSVImporter.swift      # outras lojas
    Enrichment.swift       # Google Books + OpenLibrary + publisher page
    Dedup.swift            # works/copies/merge/séries
    Stats.swift            # agregações p/ charts + canonicalPublisher
    Fuzzy.swift            # matching por subsequência
    BundleReport.swift     # scraper + relatório "devo comprar?"
    SafariCookies.swift    # lê _simpleauth_sess do Cookies.binarycookies
    Keychain.swift         # cookie/chave GB no Keychain
    Log.swift              # log circular ~1 MB (flock, corte por linha)
    CoverStore.swift       # capas persistentes + versoes por edicao
    BookCoverExtractor.swift # capa embutida de EPUB/CBZ/PDF
    LocalFiles.swift       # pastas de busca (máx 3) + link por md5
  HumbleBundleSearch/   # SwiftUI (views, model, tema)
Tests/LibraryCoreTests/ # 44 testes, DBs in-memory
```

Banco: `~/Library/Application Support/HumbleBundleSearch/library.sqlite`.
Raw JSON de cada order fica em `purchases.remote_payload` — campos novos
podem ser re-parseados sem re-fetch. Cada sync é auditado em `sync_runs`.

**Durabilidade** — tudo que importa vive em Application Support e sobrevive
a update e a remoção do .app: banco, capas baixadas (antes em Caches,
que o macOS purga — migradas na primeira execução) e sessão. Backup
automático `library.sqlite.bak-<ts>` antes de cada migração de schema.

**Versões de capa** — cada fonte (Google, OpenLibrary, editora, Humble,
extraída do arquivo, escolha manual) fica registrada em `edition_covers`
como alternativa. O sheet de edição mostra todas e troca com um clique,
sem perder a anterior. "Do arquivo…" extrai a capa embutida de EPUB/CBZ
(via unzip+OPF) ou a primeira página de PDF (PDFKit).

## Privacidade

Tudo local. O cookie de sessão é lido do arquivo de cookies do Safari
(ou guardado no Keychain se colado à mão) — nunca no repo.
`humble-export.json` e `*.sqlite` estão no `.gitignore` — nenhum dado
real é versionado.
