# Ajuda do HumbleBundleSearch

Uma biblioteca local dos livros que você comprou no Humble Bundle (e em outras lojas, via CSV): busca, dados completos de cada livro, leitor e download dos arquivos.

## Home, estrelas e colunas

- **Home** (casinha no topo da barra lateral e na barra de cima): as capas da biblioteca com as estrelas embaixo. Clique na capa abre a leitura; "Voltar" retorna à Home. O botão de setas, antes do −, ordena as capas (título, autor, editora, ano, compra recente, cópias, avaliação; com ordem invertida). Os botões − e + mudam o tamanho das capas e ↺ volta ao padrão (6 colunas e 4 linhas na janela cheia).
- **Ajustes da Home:** botão direito em "Home" ou na área das capas → "Ajustes da Home…". Ordem (e ordem invertida), agrupar por loja, editora, ano de compra ou avaliação, filtrar por avaliação e loja, só livros que abrem no leitor, mostrar cada cópia e tamanho das capas. Tudo muda na hora.
- **Estrelas:** na ficha do livro, embaixo, rente à capa; e na Home. Clique na estrela grava a nota; clique na mesma nota apaga. A nota vale para todas as cópias do mesmo livro. Filtro "Avaliação" em Filtrar e ordem "Avaliação" em Exibição → Ordenar por ou no botão de setas da lista (vale também em Livros (Obras)).
- **Colunas:** os ícones ao lado do ícone da barra lateral (no alto) escondem e mostram a lista e o detalhe.

## Primeiros passos

- **Entrar no Humble:** Ajustes → Contas → Entrar. Abre o site oficial numa janela do app; faça o login normal (senha, Google/Apple, código por e-mail).
- **Sincronizar:** menu Biblioteca → Sincronizar com o Humble (⌘R). Traz as compras novas; repetir nunca duplica.
- **Completar dados:** Biblioteca → Completar dados (⌘E). Busca autor, sinopse, ano e capa nas fontes ligadas em Ajustes → Metadados.
- **Baixar livros:** item da barra lateral, botão na barra de cima ou Arquivo → Baixar livros (⇧⌘D). Abre na própria janela, como Comparar bundle; o download continua se você trocar de seção. Cada arquivo é conferido antes de ser aceito: pelo md5 quando a loja informa, senão pelo tamanho. Um segundo arquivo com o mesmo nome ganha o número colado antes da extensão (livro2.pdf).
- **Bundles e Compras:** no topo da lista de bundles há duas abas. BUNDLES (padrão) mostra cada coleção de livros; COMPRAS junta os bundles que vieram no mesmo pedido (na Fanatical um pedido traz vários) e, ao clicar, lista os livros do pedido inteiro. O ícone à direita ordena por loja, data ou nome, com as lojas de A a Z ou de Z a A.
- **Fanatical:** Ajustes → Contas → Entrar na Fanatical. Depois do login o app importa os pedidos sozinho; para atualizar, Biblioteca → Sincronizar com a Fanatical (⌥⌘R). Livros entram na biblioteca e baixam como os do Humble (conferidos pelo md5); cada pacote e cada produto avulso aparece em Bundles com o próprio nome; jogos e bônus vão para Extras.
- **Arquivos de um livro:** no detalhe do livro (e em cada cópia em Livros (Obras)): Revelar mostra no Finder, Abrir usa o leitor do app, "Abrir no app padrão" usa o aplicativo do macOS; Baixar aparece quando o arquivo falta.
- **Kobo, Kindle e Apple Books:** Arquivo → Importar biblioteca de (ou Ajustes → Contas). Lê a biblioteca do app no Mac ou um arquivo escolhido; livros com DRM entram só na lista. O Apple Books pode pedir Acesso Total ao Disco (Ajustes do Sistema → Privacidade e Segurança).
- **Google Play Livros:** Ajustes → Contas. Crie no Google Cloud um ID do cliente OAuth do tipo “App para computador” (com a Books API ativada), cole o Client ID e o segredo e clique em “Conectar conta Google…”. Sem isso, exporte “Play Livros” em takeout.google.com e use “Importar exportação do Takeout…” (pasta ou .zip). Livros com DRM entram só na lista.
- **Pasta de livros:** Arquivo → Importar pasta de livros… para livros sem DRM comprados fora (Casa do Código, editoras). Escolha a pasta e a loja; o app reconhece cada livro pelo ISBN de dentro do arquivo e não duplica o que você já tem.
- **Outras lojas:** Arquivo → Importar (⌘I) aceita o CSV de Amazon e outras.

## Atalhos úteis

- ⌘F procurar na página (marca o termo no texto da tela, como no navegador; Esc fecha); com um livro aberto no leitor, procura dentro do livro (⌘G próxima, ⇧⌘G anterior, ⌘D marcador) · ⇧⌘F buscar na biblioteca · ⌘1 a ⌘5 seções · ⌘[ voltar
- ⌘O ler o livro selecionado · ⌥⌘E completar só o selecionado
- ⌥⌘F condições avançadas de busca · ⌥⌘L registro de atividade

## Fontes de metadados

Em Ajustes → Metadados cada fonte pode ser desligada: Google Books (precisa de uma chave gratuita), Open Library, Apple Books, BrasilAPI/CBL, páginas das editoras (capa, sinopse, ISBN, autor, ano e páginas, só onde falta) e Amazon (confirma o que as outras dizem e, por último, busca pelo título os livros Kindle sem ISBN).

**Conferir e completar ISBN dos arquivos** (menu Biblioteca): lê os ISBNs de dentro de cada arquivo baixado, guarda os do ebook e do impresso na edição (aparecem em "Outros ISBN" e na busca; edição sem ISBN ganha o do arquivo) e compara com o da edição. Arquivo com mais de um livro possível não grava nada. "Diferente" quase sempre é ebook × impresso; detalhes no Registro de atividade. Só o ISBN ou o título do livro é enviado a essas fontes. Uma fonte fora do ar ou em pausa nunca faz o livro ser marcado como "não encontrado"; ele é tentado de novo depois.

## Segurança e privacidade

- **Sua senha nunca passa pelo app.** O login é feito no próprio site do Humble, numa janela com armazenamento descartável: nada fica no Safari nem em outro navegador. O app guarda só o cookie de sessão do Humble, e só depois de confirmar que ele dá acesso à sua conta.
- **Onde a sessão fica:** no Keychain do macOS e num arquivo legível apenas pelo seu usuário (permissão 0600) na pasta de dados do app. O arquivo existe para o agente das 09:00 funcionar sem depender do Keychain destravado. "Sair…" em Ajustes → Contas apaga os dois.
- **Sessão do Safari (não recomendado, desligada por padrão):** o app pode ler apenas o cookie do Humble do arquivo de cookies do Safari quando a sessão expirar. Isso tira de dentro do Safari, onde o macOS a protege, uma sessão que passa a ser usada sem você entrar de novo. A sessão do app (do login normal ou do Safari) fica no Keychain e num arquivo do app que só o seu usuário tem permissão de ler, mas que programas rodando na sua conta conseguem ler. Prefira "Entrar no Humble…" em Ajustes → Contas. "Sair…" também desliga essa opção.
- **Chave do Google:** fica no Keychain. Nunca vai para o banco de dados, para o log nem para o arquivo de respostas guardadas.
- **Pedidos de acesso ao Keychain:** na primeira abertura o macOS pergunta se o app pode ler a chave do Google e a sessão do Humble. Clique "Sempre permitir". Atualizações do app não perguntam de novo.
- **Tudo é local.** Biblioteca, cópias de segurança, log e capas ficam em ~/Library/Application Support/HumbleBundleSearch. Não há conta própria do app, servidor do autor nem telemetria.
- **Fanatical:** o login também é feito no site oficial, numa janela descartável. O app guarda só o token de sessão no Keychain; "Sair…" em Ajustes → Contas apaga. O link de cada arquivo é pedido na hora do download e nunca é guardado.
- **Sites que o app acessa:** humblebundle.com (sua conta e os downloads), o CDN de imagens do Humble, fanatical.com e o servidor de arquivos dela (se você conectar a conta), e as fontes de metadados que estiverem ligadas. Nenhum outro.
- **Rodar sozinho:** o agente diário (09:00, com reserva às 09:30) e o "continuar depois de fechar o app" ficam em Ajustes → Automação, com liga/desliga.
- **Primeira abertura:** o app é assinado com um certificado do autor, sem a notarização paga da Apple. O macOS avisa na primeira abertura; vá em Ajustes do Sistema → Privacidade e Segurança → "Abrir Mesmo Assim".

## Quando algo não sai como esperado

- **Registro de atividade** (⌥⌘L) mostra o que cada passo fez, por que um livro não recebeu dado e quais sites estão em pausa. Dá para selecionar e copiar.
- **Site em pausa:** quando um site recusa acesso (limite de uso, captcha), o app espera antes de tentar de novo, em vez de insistir. Isso aparece no registro como "em pausa".
- **Cópias de segurança (backups):** Ajustes → Backups. A cada 7 dias o app faz uma cópia completa (com as capas); nos outros dias, uma diária leve só do catálogo, e só se algo mudou. Restaurar uma diária mantém as capas atuais. Toda alteração em lote também faz uma cópia antes. As cópias têm limite de tamanho (padrão 3 GB): passando dele, o app apaga primeiro as de segurança e as diárias mais antigas e mantém pelo menos uma completa. Se aparecer "Backups acima do limite" (no rodapé ou, no máximo uma vez por dia, num alerta), apague backups em Ajustes → Backups ou aumente o limite.
- **Capa com o selo padrão:** a imagem guardada não tinha forma de capa (por exemplo, o logo da editora tirado do EPUB). "Completar dados" busca a capa de novo, de outro arquivo do livro.
