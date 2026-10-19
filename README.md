# HumbleBundleSearch

App macOS nativo (SwiftUI + SQLite) para pesquisar e gerenciar sua biblioteca
de ebooks comprados no Humble Bundle — e outras lojas.

**Versão atual: v2.0.0** — [releases](https://github.com/mauriciomenon/HumbleBundleSearch/releases)

## O que faz

- **Home** (casinha na barra lateral e na barra de cima): as capas da
  biblioteca com as estrelas embaixo; clique na capa abre a leitura. Na
  janela cheia cabem 6 colunas e 4 linhas; − e + mudam o tamanho e ↺ volta
  ao padrão. Ajustes → Home (o botão direito na Home abre direto lá; tudo
  muda na hora): ordem e ordem invertida, agrupar por loja, editora, ano de
  compra ou avaliação, filtrar por avaliação e loja, só livros que abrem no
  leitor, mostrar cada cópia, tamanho das capas (o mesmo do − e +) e
  restaurar o padrão
- **Estrelas** (1 a 5) na ficha do livro (embaixo, rente à capa) e na Home:
  clique grava, clique na mesma nota apaga. Vale para todas as cópias da
  mesma obra. Filtro "Avaliação" e ordem "Avaliação" (Exibição → Ordenar por)
- **Colunas**: cada uma tem seu ícone na barra de cima para sumir e voltar
  (barra lateral, lista e detalhe). Padrão: barra lateral 20%, lista e
  detalhe 40% cada
- **Capas**: imagem tirada do arquivo que não tem forma de capa (logo da
  editora, faixa larga) é recusada; "Completar dados" troca as já gravadas
- **Importa suas compras do Humble** (export JSON, ou sync direto pela API
  depois de entrar na conta pela janela de login do app) — idempotente,
  reimportar nunca duplica
- **Fanatical** (Ajustes → Contas): login no site oficial numa janela do
  app; importa pedidos e pacotes e baixa os arquivos conferindo o md5. Igual
  ao Humble: cada pacote e cada produto avulso vira uma compra com o próprio
  nome. Jogos, bônus e vouchers vão para Extras
- **Kobo, Kindle e Apple Books** (Ajustes → Contas ou Arquivo → Importar
  biblioteca de): lê a biblioteca do app no Mac (Kobo Desktop ou o leitor
  Kobo ligado no USB, cache do Kindle para Mac, banco do app Livros) ou um
  arquivo escolhido. Livros com DRM entram só na lista; os sem DRM ficam
  ligados ao arquivo. Reimportar não duplica. O Apple Books pode pedir
  Acesso Total ao Disco
- **Google Play Livros** (Ajustes → Contas): pela API oficial, com um
  cliente OAuth seu ("App para computador" no Google Cloud, Books API
  ativada) — "Conectar conta Google…" abre o navegador e o app guarda só o
  token no Keychain; ou pela exportação "Play Livros" do Google Takeout
  (pasta ou .zip). Livros com DRM entram só na lista; os PDF/EPUB que você
  enviou ao Play Livros e vierem no Takeout ficam ligados ao arquivo. CLI:
  `--sync-googleplay` e `--import-googleplay-takeout <pasta|zip>`
- **Pasta de livros** (Arquivo → Importar pasta de livros…): livros sem DRM
  comprados fora (Casa do Código, Packt, O'Reilly, Manning…) entram na loja
  escolhida; cada livro é identificado pelo ISBN de dentro do arquivo, os
  formatos do mesmo livro se juntam e um livro que você já tem vira cópia
- **Outras lojas via CSV** (Amazon, Skeelo…) — linhas com
  ISBN criam edição de verdade e já deduplicam
- **Extras**: jogos, cupons, assinaturas, prévias "Early
  Access" e revistas ficam numa seção própria, com download, fora de toda
  contagem de livros e de pendentes
- **Download por loja**: a seção Baixar livros filtra por loja e mostra o
  status de cada uma (quantos na pasta, quantos faltam, tamanho)
- **Bundles e Compras**: duas abas na barra lateral. BUNDLES (padrão) lista
  cada coleção de livros; COMPRAS junta os bundles de um mesmo pedido (na
  Fanatical um pedido traz vários) e mostra os livros do pedido inteiro.
  Ordenar por loja, data ou nome, com lojas A → Z ou Z → A
- **Arquivos de cada livro** (no detalhe do livro e em cada cópia da obra):
  Revelar, Abrir (leitor do app), Baixar quando falta e, à direita, "Abrir no
  app padrão" do macOS junto do tamanho
- **Leitor interno (PDF, EPUB, MOBI)**: ⌘F procura dentro do livro (sem
  acento nem caixa), com contagem, lista de resultados por página/capítulo,
  ⌘G / ⇧⌘G e marcação amarela; **marcadores** (⌘D) e **trechos marcados em
  amarelo** ficam salvos na biblioteca e voltam ao reabrir o livro (o arquivo
  do livro nunca é alterado)
- **ISBN de dentro do arquivo** (conferência / último recurso): lê o
  preâmbulo do PDF, o OPF do EPUB e o EXTH do MOBI, junta todos os ISBNs
  (impresso, ebook, 10 e 13; os dígitos trocados da Packt são corrigidos),
  confere o dígito verificador e escolhe o da edição do arquivo, com aviso
  de conflito ou de ISBN inválido. Cada edição guarda todos os seus ISBNs
  (ebook e impresso, do arquivo e das fontes), buscáveis e mostrados em
  "Outros ISBN". Biblioteca → Conferir e completar ISBN dos arquivos guarda
  os do arquivo e compara com o da edição; na linha de comando,
  `--isbn-file <arquivo>`, `--collect-isbn` e `--audit-isbn`
- **⌘F procurar na página**: como no navegador, marca o termo no texto da
  tela (ficha do livro com sinopse e sumário, bundle, obra, Comparar) e conta
  as ocorrências; não filtra nada. A busca da biblioteca fica em ⇧⌘F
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
  escolhida à mão. Depois a cadeia Google Books → OpenLibrary → Apple Books → Amazon pelo título (livro Kindle sem ISBN; desligável em Ajustes).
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
- **Baixar livros** (seção da janela principal, como Comparar bundle: item
  na barra lateral, botão na barra de ferramentas ou Arquivo > Baixar
  livros…, ⌘⇧D; o download continua ao trocar de seção; seções Situação, O
  que baixar e Organizar): baixa os formatos escolhidos para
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
- **Ajustes em abas** (⌘,): Geral, Contas (Humble e Fanatical), Metadados, Downloads,
  Leitor, Automação, Cópias. Tema (cor e claro/escuro) vale em todas as janelas

## Requisitos

- macOS 15+ (arm64)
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
swift run HumbleBundleSearch --download                     # opções da seção Baixar livros
swift run HumbleBundleSearch --covers                       # refaz só as capas tiradas dos arquivos (cópia antes)
swift run HumbleBundleSearch --download --store fanatical   # todos os arquivos de uma loja
swift run HumbleBundleSearch --probe-isbn 9781098145569     # o que cada fonte diz (sem gravar)
swift run HumbleBundleSearch --daily   # o que o agente das 09:00 roda
swift run HumbleBundleSearch --clear-lookups [passo]   # libera esperas "já procurei"
swift run HumbleBundleSearch --shot    # PNGs da UI em /tmp/hbs-shots
```

## Assinatura (quem compila o release)

O app é assinado com um certificado local autoassinado, **"HumbleBundleSearch
Local"**, não com Developer ID. Só quem gera o release precisa dele. Quem
baixa o app não roda nada: o app já chega assinado.

```bash
./Scripts/make_signing_identity.sh   # uma vez por Mac; cria o certificado no Keychain de login
./Scripts/package_app.sh             # usa o certificado sozinho se ele existir
codesign -d -r- HumbleBundleSearch.app   # deve mostrar "certificate leaf = H…"
```

Por que existe: assinatura ad-hoc muda a cada build. O Keychain prende o
"Sempre permitir" à assinatura, então cada versão nova voltava a pedir
acesso à chave do Google e à sessão do Humble. O launchd também prende a
launch constraint do agente das 09:00 à assinatura. Com o certificado fixo,
a identidade do app (`identifier … and certificate leaf = H"…"`) é a mesma
em todas as versões: o usuário permite uma vez e as atualizações não pedem
de novo.

- **`CSSMERR_TP_NOT_TRUSTED`** em `security find-identity` é esperado:
  certificado autoassinado não tem cadeia até a Apple. Isso não impede a
  assinatura nem muda o Keychain. Não marque o certificado como confiável.
- **Gatekeeper** continua tratando o app como de desenvolvedor não
  identificado (igual ao ad-hoc). Na primeira abertura de um app baixado:
  Ajustes do Sistema → Privacidade e Segurança → "Abrir Mesmo Assim". Só
  um Developer ID com notarização tira esse aviso.
- **Guarde o certificado.** Exporte "HumbleBundleSearch Local" com a chave
  privada (Acesso às Chaves → Exportar, `.p12`) e importe no Mac novo. Um
  certificado novo muda a identidade, e todo usuário vê o pedido de acesso
  mais uma vez.
- Sem o certificado, `package_app.sh` cai para ad-hoc. `SIGNING_MODE=adhoc`
  força ad-hoc, e `APP_IDENTITY="Developer ID Application: …"` usa um
  Developer ID com hardened runtime.

## Importar do Humble

**Opção A — export manual (M1):**
1. Safari logado em humblebundle.com → menu Develop → Show JavaScript Console
2. Cole o conteúdo de `export-humble.js` → baixa `humble-export.json`
3. No app: **Importar…** → escolha o arquivo

**Opção B — sync direto (M2/M3):**
1. Ajustes → Contas → **Entrar no Humble…**: abre o login do próprio
   site numa janela do app (armazenamento descartável). O app guarda só a
   sessão `_simpleauth_sess` — e só depois que a API da conta responde 200
   com ela (o Humble dá esse cookie até a visitante anônimo) — no Keychain.
   Opcional e **não recomendado** (Avançado, desligado por padrão):
   reaproveitar o login do Safari quando a sessão expirar — copia a sessão
   que o macOS protege dentro do Safari para um arquivo do app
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
    Safeguards.swift       # guarda do enriquecimento + cópias completa/diária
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
    Backups.swift          # cópias: listar, apagar, rotação, limite de tamanho
    BackupPrefs.swift      # intervalo, quantidades e limite das cópias
    GoogleBooksKey.swift   # teste real da chave do Google
    ReaderPaths.swift      # o que o leitor pode ler (sem sair da pasta)
    SearchHistory.swift    # histórico de buscas
  HumbleBundleSearch/   # SwiftUI (views, model, tema, leitor, login)
    Resources/foliate/  # foliate-js (leitor de EPUB/MOBI) + hbs-reader
Tests/LibraryCoreTests/ # testes (unidade, DBs in-memory/tmp)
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

**Durabilidade** — WAL com `synchronous=FULL` (fsync por commit). Cópias
em `backups/` ao abrir o app e antes de cada enriquecimento: uma **completa**
(`completa-AAAA-MM-DD`, com as capas) a cada 7 dias, guardando as 2 últimas;
nos outros dias uma **diária leve** (`library-AAAA-MM-DD`, só o catálogo, sem
as capas), gravada só se o banco mudou, guardando 14 e a primeira de cada
mês (até 6 meses). Restaurar uma diária mantém as capas atuais (vêm da
cópia de antes de restaurar e da completa mais recente).
As cópias têm limite de tamanho (padrão 3 GB, de 1 a 50): passando dele, saem
primeiro as de segurança mais antigas, depois as diárias antigas e por fim as
completas além do mínimo (padrão 1). A completa mais nova com capas nunca sai
pelo limite. Acima do limite aparece um aviso em Ajustes → Backups, no rodapé
e, no máximo uma vez por dia, num alerta. Intervalo, quantidades e limite
ficam em Ajustes → Backups, que também lista todas (tipo, data, tamanho),
restaura e apaga; as de antes de migração/restauração ficam nas 3 mais
recentes, ou menos acima do limite de tamanho (restaurar espera um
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
crash = falha), depois `bash Scripts/install_app.sh` (fecha o app aberto,
copia e confere a assinatura ao lado, manda o antigo para o Lixo e só então
troca). O agente diário roda o binário que estava aberto quando foi ligado:
a chave em Ajustes → Automação usa o app em execução, e
`Scripts/install_sync_agent.sh` usa o de `/Applications` (ou o do repo, se
não houver). Ligue a chave a partir do app instalado em `/Applications`;
ligada a partir de um build do repo, o agente roda esse build (e não roda
enquanto `package_app.sh` o recria).
Testar a interface numa cópia: `HBS_DB=<copia>.sqlite` (banco e opções ficam
na cópia).

**Versões de capa** — cada fonte (Google, OpenLibrary, editora, Humble,
extraída do arquivo, escolha manual) fica registrada em `edition_covers`
como alternativa. O sheet de edição mostra todas e troca com um clique,
sem perder a anterior. "Do arquivo…" extrai a capa embutida de EPUB/CBZ
(via unzip+OPF) ou a primeira página de PDF (PDFKit); PDF em paisagem (capa
aberta da gráfica) fica só com a capa, à direita. EPUB/MOBI/CBZ vêm antes do
PDF. Capa de arquivo ruim (logo, capa aberta) só é trocada quando há outra
versão válida; ao abrir, o app refaz uma vez as capas gravadas por regras
antigas, com cópia do banco antes (`backups/pre-capas-*`). Toda capa
gravada precisa decodificar como imagem e ter até 20 MB.

## Segurança e privacidade

O mesmo conteúdo, escrito para quem usa o app, está no menu Ajuda (⌘?,
`Sources/HumbleBundleSearch/Resources/Ajuda.md`).

**Login no Humble** (`HumbleLoginView.swift`)
- A senha nunca passa pelo app: o login é feito no site oficial, num
  `WKWebView` com `websiteDataStore = .nonPersistent()`. Nada fica no
  Safari nem em outro navegador.
- O app captura só o cookie `_simpleauth_sess`, de `humblebundle.com`
  ou subdomínio (`SessionStore.isHumbleDomain`; "evilhumblebundle.com" é
  recusado). E só o aceita depois que `/api/v1/user/order` responde 200
  com ele: visitante anônimo também recebe o cookie, mas leva 401.

**Onde a sessão fica**
- No Keychain (serviço `com.menon.humblebundlesearch`, conta
  `humble_session`).
- Em `~/Library/Application Support/HumbleBundleSearch/humble_session`,
  criado já com permissão 0600 (arquivo temporário + rename atômico, sem
  janela em que fique legível por outros). O arquivo existe porque o
  agente launchd não pode depender de um Keychain destravado.
- "Sair…" (Ajustes → Contas) apaga os dois.

**Sessão do Safari (opcional)**
- Desligado por padrão e não recomendado (`auto.readSafariSession`,
  Ajustes → Contas → Avançado). Ligado, quando a sessão expira, o app lê do
  `Cookies.binarycookies` do Safari apenas o cookie do Humble. Desligado,
  vale só o login pela janela do app.

**Chave do Google Books**
- Fica no Keychain (conta `google_books_key`), ou na variável de ambiente
  `GOOGLE_BOOKS_API_KEY` para uso pela CLI.
- O arquivo de respostas (`source_records`) tira `key`, `api_key`, `apikey`
  e `token` da URL antes de gravar: a chave nunca vai para o banco nem para
  o log.
- Cada segredo é lido do Keychain uma vez por execução (`Keychain.swift`).

**Rede**
- Toda chamada a terceiros passa por `RateGate`:
  - espaçamento por host;
  - pausa com espera crescente quando o site recusa (429, 403, 503);
  - 503 isolado é repetido antes de pausar.
- Hosts acessados:
  - `humblebundle.com`: conta e downloads;
  - `fanatical.com` e o servidor de arquivos dela, só se a conta for
    conectada. O login é feito num `WKWebView` descartável; o app lê só
    `localStorage.bsauth.token`, aceito depois que `/api/user/orders` responde
    200, e o guarda no Keychain (`fanatical_token`). O link assinado de cada
    arquivo (`/api/user/download/<pedido>/<arquivo>`) é pedido na hora do
    download e nunca é gravado (`Fanatical.swift`);
  - o CDN de imagens do Humble;
  - as fontes de metadados ligadas em Ajustes → Metadados (Google Books,
    Open Library, Apple Books, BrasilAPI, páginas de editora, Amazon).
    Fonte desligada é recusada no próprio `RateGate`, inclusive pelo agente
    diário.
- Só ISBN ou título vai para as fontes de metadados.
- Página de editora só por `https`.
- Download só é aceito com o md5 do Humble, o md5/ETag do servidor ou o
  tamanho completo com formato válido. Fora disso o arquivo vai para a
  quarentena.

**Dados locais**
- O que fica em `~/Library/Application Support/HumbleBundleSearch`:
  biblioteca (`library.sqlite`), opções (`app_prefs`), capas, cópias
  diárias e o log.
- Não há servidor do autor, conta própria do app nem telemetria.
- `humble-export.json` e `*.sqlite` estão no `.gitignore`: nenhum dado
  real é versionado.

**Automação**
- O que roda sem clique fica em Ajustes → Automação e pode ser desligado:
  - agente launchd às 09:00, com reserva às 09:30 e uma rodada por dia;
  - enriquecimento que continua depois de fechar o app;
  - busca de capa ao exibir.

**Distribuição**
- Assinatura com certificado local fixo, sem notarização. Detalhes na
  seção "Assinatura" acima.

## Licença

GPL v2 — veja [LICENSE](LICENSE). Você pode usar, estudar, modificar e
redistribuir; versões modificadas distribuídas precisam manter a mesma
licença e o código-fonte disponível.

O leitor embutido [foliate-js](https://github.com/johnfactotum/foliate-js)
(`Sources/HumbleBundleSearch/Resources/foliate`) é MIT, compatível com a GPL.
