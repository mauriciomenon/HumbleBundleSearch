# HumbleBundleSearch

App macOS nativo (SwiftUI + SQLite) para pesquisar e gerenciar sua biblioteca
de ebooks comprados no Humble Bundle — e outras lojas.

**Versão atual: v1.4.0** — [releases](https://github.com/mauriciomenon/HumbleBundleSearch/releases)

## O que faz

- **Importa suas compras do Humble** (export JSON, ou sync direto pela API
  depois de entrar na conta pela janela de login do app) — idempotente,
  reimportar nunca duplica
- **Outras lojas via CSV** (Amazon, Fanatical, Casa do Código…) — linhas com
  ISBN criam edição de verdade e já deduplicam
- **Todos os livros × Livros (Obras)**: "Todos" lista cada cópia comprada
  (o mesmo livro em 2 bundles = 2 linhas, cada uma com bundle, data e
  arquivos); "Obras" junta as cópias numa linha por livro e é onde se junta,
  separa ou move cópia entre obras
- **Obras ≠ edições ≠ cópias**: o mesmo livro em 2 bundles ou 2 lojas aparece
  como 1 obra com N cópias; edições BR/US diferentes ficam separadas
- **Completar dados** (`MetadataSources`, `LocalMetadata`): primeiro o
  **próprio arquivo** quando está no disco — o OPF do EPUB (título,
  autores só com papel de autor, editora, idioma, sinopse, ISBN) e o ISBN
  impresso nos créditos do PDF, como fonte `arquivo` (peso 1,5 no voto;
  a data do EPUB é ignorada: costuma ser a da produção do ebook) — e a
  **capa do arquivo** (1200 px+) vira a escolhida, menos onde a capa foi
  escolhida à mão. Depois a cadeia Google Books → OpenLibrary → Apple Books.
  **Sinopse da web precisa da chave do Google Books** (Ajustes → Metadados,
  com "Testar e salvar" que faz uma busca real): a Books API v1 recusa
  chamadas sem chave; sem ela esses livros ficam pendentes (sem espera
  falsa: "não achei" só vale se nenhuma fonte falhou e o Google não está
  bloqueado). Fonte fora do ar,
  bloqueada ou sem resultado passa a vez; resultado só vale com título
  batendo e sem conflito com a editora informada pela Humble. Preenche só
  o que falta (autor, sinopse, capa) — nunca sobrescreve. Página da
  editora (`og:image`/`og:description`) como complemento. Por ISBN:
  Google → CBL/BrasilAPI (só ISBN brasileiro) → OpenLibrary
- **Refinamento entre fontes** (`Refinement.swift`): nenhuma fonte decide
  sozinha. A corroboração pergunta a TODAS por ISBN (Google, OpenLibrary,
  Amazon — .com.br para ISBN brasileiro —, CBL via BrasilAPI) e guarda o
  que cada uma disse em `field_candidates` (invisível). O valor exibido de
  título, subtítulo, autores, sinopse, editora, ano, páginas e idioma é o
  grupo de valores equivalentes com mais peso (página da editora, Google,
  Amazon, CBL > Apple > loja Humble > OpenLibrary), com o texto da melhor
  fonte de catálogo do grupo; edição manual sempre vence; diferença só
  cosmética (caixa alta, "5/e") não reescreve. Rodada diária: 40 livros
  conferidos + refino de todos. CLI: `--probe-isbn <isbn>` (o que cada fonte
  diz), `--corroborate N`, `--refine`, `--repair` e `--reenrich` (só listam;
  `--apply` altera). Os que alteram pegam o mesmo lock do enriquecimento e
  fazem a cópia do dia antes. Livro conferido por uma fonte só volta em 7
  dias (não 90); valor digitado à mão nunca é trocado pelo refinamento.
  O voto do OpenLibrary vem do registro da EDIÇÃO (`/isbn/<isbn>.json`),
  nunca da obra (ano da 1ª publicação, páginas medianas). Amazon: 15 s
  entre páginas, no máximo 80 por execução; captcha pausa o host por 6 h
  (não há contorno de captcha). `--clear-lookups [passo]` libera as
  esperas "já procurei" (com lock e cópia do dia)
- **Busca FTS5** + filtros (formato, editora, ano, autor, loja) +
  **fuzzy** (fzf-lite) + ordenação persistente (título, autor, editora,
  ano de publicação, compra recente, cópias)
- **Dedup visual**: merge manual, desvincular, coleções/séries
- **Estatísticas**: gráficos Swift Charts (compras/ano, gasto por moeda,
  editoras canônicas, autores, formatos) — contagem no rótulo de cada
  barra, tooltip no hover, clique filtra a biblioteca. Gráficos por ano
  mantêm o tamanho da barra e rolam (abrem no mais recente); autores e
  editoras de 12 em 12. **Saúde da biblioteca**: livros sem título, autor,
  ano, editora, sinopse, capa — clique lista quais, cada um abre com
  "Voltar" para a mesma altura da tela
- **Pesquisa direta**: linha com `&&` `||` `!` `AND` `OR` `NOT` `NAND`
  `NOR`, parênteses e `campo:valor` (`autor:vazio`, `ano:>2020`,
  `titulo:/regex/`); mostra como foi entendida e vale junto com a avançada
- **Pesquisa avançada** (barra lateral): condições campo/operador/valor —
  contém, não contém, igual, diferente, começa/termina, regex, vazio,
  maior/menor — em blocos aninhados, com uma operação POR LIGAÇÃO entre
  itens (A AND B OR C; clique no conector para trocar AND/OR/NAND/NOR).
  Precedência como na barra direta: AND/NAND antes de OR/NOR; NAND/NOR
  seguidos = nem todas/nenhuma. A linha "Construção" mostra os parênteses
  que valem. Maiúsculas/acentos por condição. A consulta fica salva entre aberturas; menu **Salvas** guarda
  pesquisas com nome. As mesmas condições valem no **Filtrar** da lista de
  livros ("Condições avançadas…", chip removível)
- **Baixar livros** (janela própria: item na barra lateral, botão na barra
  de ferramentas ou Arquivo > Baixar livros…, ⌘⇧D; seções Situação, O que
  baixar e Organizar): baixa os formatos escolhidos para
  `~/Downloads/LivrosComprados` (ou outra pasta). Cada arquivo passa pela
  pasta interna `.baixando/` e só aparece conferido: md5 do Humble, ou —
  quando a editora trocou o arquivo e o Humble ainda informa o md5 antigo —
  o ETag do CDN reproduzido byte a byte (simples ou multipart). Os dois md5
  ficam em `download_md5s` (vincular torrent reconhece a versão antiga e a
  nova). Nunca baixa programas (.exe/.dmg/.pkg…); "Só livros" e limite de
  MB por formato; falhas copiáveis/exportáveis; queda de conexão é
  tentada de novo; link vencido é renovado no Humble; o mesmo arquivo em dois
  bundles baixa uma vez; 3 downloads em paralelo; "Só os escolhidos"
  baixa apenas os livros marcados; rodar de novo baixa só o que falta.
  **Organizar**: nome por padrão (`{titulo} - {autor} ({ano})`, tokens de
  metadados), uma pasta por editora, editoras que mantêm o nome original,
  só renomeia com metadado confiável (edição com ISBN, título batendo com
  o da Humble, todo campo do padrão preenchido) — o resto mantém o nome
  original do download (`downloads.original_name`), com o motivo na
  prévia em árvore (pasta → arquivos; nome editável nos confiáveis)
  e **desfazer** (tabela `file_moves`)
- **"Devo comprar?"**: cole o link de um bundle (ou os títulos) e veja o que
  você já tem, edições que possui, títulos parecidos e assuntos próximos
- **Leitor interno**: clicar no chip PDF/EPUB/MOBI abre o livro no painel
  da direita — PDF no PDFKit; EPUB/MOBI/AZW3/FB2/CBZ no
  [foliate-js](https://github.com/johnfactotum/foliate-js) (MIT, commit
  fixo em `Resources/foliate/VERSION`, sem pdf.js) num WKWebView com CSP
  (script do livro não roda), sem rede e lendo só a pasta do foliate.
  Letra, páginas/rolagem, colunas, entrelinha e tema, salvos
- **Arquivos locais**: pastas onde já há livros (quantas quiser) + vinculação por
  livro (menu `…` do card Arquivos) — casamento por tamanho + md5 dos
  downloads. Serve para torrents já baixados: cadastre a pasta em Ajustes → Geral e
  "Baixar livros" vincula antes de baixar, então não baixa de novo o que já
  está lá (não há download por `.torrent`)
- **Ficha do livro**: Edição, Compra, Arquivos, Sobre, Sumário e, por
  último, "Origem dos dados": os 12 campos com valor atual, fonte legível e
  data real ("antes de 11/10/2026" para valor gravado antes do registro por
  campo; "confirmado em …" quando a mesma fonte repetiu o valor depois) —
  na mesma linha quando cabe — e o que as outras fontes divergentes disseram
- **UI**: navegação de bundle abre a ficha no meio e o 1º livro na direita;
  lista monocromática no accent do tema; fonte +/- nos menus `…`;
  proporção das 3 colunas persistida (reset no menu Filtros); status
  "Metadados pendentes" com retry; **Registro de atividade** (Arquivo,
  ⌥⌘L): janela com o log circular
  `~/Library/Application Support/HumbleBundleSearch/atividade.log` (~4 MB),
  filtro, copiar, aba do agente diário; o enriquecimento grava uma linha
  por livro (o que veio, de qual fonte, por que não veio)
- **Busca** com histórico (↑/↓ no campo, relógio ao lado, até 30)
- **Ajustes em abas** (⌘,): Geral, Conta Humble, Metadados, Downloads,
  Leitor, Automação, Cópias. Tema (cor e claro/escuro) vale em todas as janelas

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
swift run HumbleBundleSearch --daily   # o que o agente das 09:00 roda
swift run HumbleBundleSearch --clear-lookups [passo]   # libera esperas "já procurei"
swift run HumbleBundleSearch --shot    # PNGs da UI em /tmp/hbs-shots
```

## Importar do Humble

**Opção A — export manual (M1):**
1. Safari logado em humblebundle.com → menu Develop → Show JavaScript Console
2. Cole o conteúdo de `export-humble.js` → baixa `humble-export.json`
3. No app: **Importar…** → escolha o arquivo

**Opção B — sync direto (M2/M3):**
1. Ajustes → Conta Humble → **Entrar no Humble…**: abre o login do próprio
   site numa janela do app (armazenamento descartável). O app guarda só a
   sessão `_simpleauth_sess` — e só depois que a API da conta responde 200
   com ela (o Humble dá esse cookie até a visitante anônimo) — no Keychain.
   Opcional (Avançado): reaproveitar o login do Safari quando a sessão expirar
2. Botão **Sincronizar** na toolbar (ou `--sync` no CLI)

**Sync agendado** (M3 completo — diário às 09:00 via launchd, roda
`--sync` + `--enrich`):

```bash
./Scripts/install_sync_agent.sh    # log em ~/Library/Logs/HumbleBundleSearch-sync.log
```

Ou o interruptor em Ajustes → Automação. "Ligado" lá e no rodapé "Ações automáticas" quer dizer
carregado no launchd (`launchctl print`), não só o plist existir: serviço
desativado (Itens de Login do macOS) aparece desligado; ligar de novo o
reativa (`launchctl enable`).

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
    Enrichment.swift       # passos do enriquecimento (esqueleto, sinopse, autor…)
    MetadataSources.swift  # cadeia de fontes com fallback + Apple Books
    SourceArchive.swift    # respostas cruas das fontes guardadas no banco
    Safeguards.swift       # guarda do enriquecimento + cópias diárias
    AutomationPrefs.swift  # chaves de tudo que roda sem clique
    Dedup.swift            # works/copies/merge/séries
    Stats.swift            # agregações p/ charts + canonicalPublisher
    Fuzzy.swift            # matching por subsequência
    BundleReport.swift     # scraper + relatório "devo comprar?"
    SafariCookies.swift    # lê _simpleauth_sess do Cookies.binarycookies
    Keychain.swift         # cookie/chave GB no Keychain
    Log.swift              # log circular ~4 MB (flock, corte por linha)
    CoverStore.swift       # capas persistentes + versoes por edicao
    BookCoverExtractor.swift # capa embutida de EPUB/CBZ/PDF
    LocalFiles.swift       # pastas com livros + link por md5 (as 2 versões)
    LocalMetadata.swift    # metadados do próprio arquivo (OPF, ISBN do PDF)
    Backups.swift          # cópias: listar, apagar, rotação
    GoogleBooksKey.swift   # teste real da chave do Google
    ReaderPaths.swift      # o que o leitor pode ler (sem sair da pasta)
    SearchHistory.swift    # histórico de buscas
  HumbleBundleSearch/   # SwiftUI (views, model, tema, leitor, login)
    Resources/foliate/  # foliate-js (leitor de EPUB/MOBI) + hbs-reader
Tests/LibraryCoreTests/ # 169 testes (unidade, DBs in-memory/tmp)
Scripts/smoke.sh        # smoke da UI na janela real, numa cópia do banco
```

Banco: `~/Library/Application Support/HumbleBundleSearch/library.sqlite` —
**um arquivo contém tudo**: compras, metadados, capas (`cover_blobs`), as
respostas cruas das fontes (`source_records`), buscas sem resultado com
espera crescente (`lookups`), bloqueios de host (`host_blocks`) e cada
execução de enriquecimento com fase e resultado (`job_runs`), as opções do
app — pesquisa atual e salvas, download, organização, tema, aparência,
fonte, larguras de coluna, ordenação, pastas de arquivos e automação
(`app_prefs`; nada em UserDefaults, o que havia lá é adotado uma vez) — e cada
arquivo movido pela organização (`file_moves`, para desfazer) e **de qual
fonte veio cada campo** (`field_sources`: editora, ano, ISBN, autor, sinopse,
capa… — registrado por triggers do próprio banco; quem grava declara a fonte,
sem declarar fica "desconhecida"; card "Origem dos dados" no detalhe do
livro). "Tentar de novo" num livro roda todas as etapas para ele
(`enrichBook`: edição, sinopse/lugar por ISBN, autor, página da editora,
capa) e mostra o que foi preenchido e de qual fonte; a rodada diária
continua em passadas, cada uma com sua espera entre tentativas. Fora do banco
ficam só: a sessão do Humble (Keychain + arquivo 0600 — credencial não vai
pro banco), o `enrich.lock` (flock: o kernel solta se o processo morrer) e
as cópias em `backups/`. Raw JSON de cada order fica
em `purchases.remote_payload`; o sync é incremental (pedido já baixado há
<30 dias não é rebaixado). Respostas das fontes valem 180 dias (404: 30) —
reprocessar com regra nova não volta à rede.

**Durabilidade** — WAL com `synchronous=FULL` (fsync por commit). Cópia
diária em `backups/` (7 + a primeira de cada mês) ao abrir o app e antes de cada
enriquecimento; Ajustes → Cópias lista todas (tipo, data, tamanho), restaura
e apaga; as de antes de migração/restauração ficam nas 3 mais recentes (restaurar espera um
enriquecimento em andamento; cópia de esquema antigo é migrada). Todo
enriquecimento que perder ou trocar dado bom (ISBN-13/10, autor, sinopse,
edição, itens) é **desfeito sozinho** — só o que ELE gravou: triggers TEMP
da conexão dele guardam o valor anterior de cada linha que muda (undo log),
o dano é medido só nesses livros e só essas mudanças voltam. O que o app
gravou no meio (edições, merges, opções, arquivos organizados) fica. Erro ou
Cancelar no meio também passam pela conferência. Cópia
`backups/pre-migracao-<data>-<id>.sqlite` antes de cada migração de schema
(com lock: app e agente abrindo juntos não migram duas vezes).
Leitura do banco que falha aparece como aviso (e no log) — nunca como lista
vazia.

**Instalar**: `swift test`, `bash Scripts/package_app.sh`,
`bash Scripts/smoke.sh` (o app percorre todas as telas sozinho e sai 0;
crash = falha), depois copiar `HumbleBundleSearch.app` para `/Applications`
(`ditto`). O agente diário (`Scripts/install_sync_agent.sh`) roda o binário
de `/Applications` — sem o app lá, o sync/enriquecimento diário não roda.
Testar a interface numa cópia: `HBS_DB=<copia>.sqlite` (banco e opções ficam
na cópia).

**Versões de capa** — cada fonte (Google, OpenLibrary, editora, Humble,
extraída do arquivo, escolha manual) fica registrada em `edition_covers`
como alternativa. O sheet de edição mostra todas e troca com um clique,
sem perder a anterior. "Do arquivo…" extrai a capa embutida de EPUB/CBZ
(via unzip+OPF) ou a primeira página de PDF (PDFKit).

## Privacidade

Tudo local. A sessão do Humble vem do login na janela do app e fica no
Keychain (ler o Safari é opcional, desligável) — nunca no repo.
`humble-export.json` e `*.sqlite` estão no `.gitignore` — nenhum dado
real é versionado.
