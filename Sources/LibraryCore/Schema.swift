import GRDB

enum Schema {
    static let migrator: DatabaseMigrator = {
        var m = DatabaseMigrator()
        m.registerMigration("v1-schema") { db in
            try db.create(table: "stores") { t in
                t.autoIncrementedPrimaryKey("id")
                t.column("name", .text).notNull().unique()
                t.column("url", .text)
                t.column("country", .text)
            }
            try db.create(table: "purchases") { t in
                t.autoIncrementedPrimaryKey("id")
                t.column("store_id", .integer).notNull().references("stores", onDelete: .cascade)
                t.column("remote_key", .text).notNull()
                t.column("title", .text).notNull()
                t.column("purchased_at", .text)
                t.column("total_cents", .integer)
                t.column("currency", .text)
                t.column("remote_payload", .text)
                t.column("synced_at", .text)
                t.column("extras", .text)
                t.uniqueKey(["store_id", "remote_key"])
            }
            try db.create(table: "sync_runs") { t in
                t.autoIncrementedPrimaryKey("id")
                t.column("source", .text).notNull()
                t.column("started_at", .text)
                t.column("finished_at", .text)
                t.column("purchases_seen", .integer)
                t.column("notes", .text)
            }
            try db.create(table: "works") { t in
                t.autoIncrementedPrimaryKey("id")
                t.column("title", .text).notNull()
                t.column("subtitle", .text)
                t.column("language", .text)
                t.column("description", .text)
                t.column("extras", .text)
            }
            try db.create(table: "authors") { t in
                t.autoIncrementedPrimaryKey("id")
                t.column("name", .text).notNull().unique()
            }
            try db.create(table: "work_authors") { t in
                t.autoIncrementedPrimaryKey("id")
                t.column("work_id", .integer).notNull().references("works", onDelete: .cascade)
                t.column("author_id", .integer).notNull().references("authors", onDelete: .cascade)
                t.column("role", .text).notNull().defaults(to: "author")
                t.column("position", .integer)
                t.uniqueKey(["work_id", "author_id", "role"])
            }
            try db.create(table: "series") { t in
                t.autoIncrementedPrimaryKey("id")
                t.column("name", .text).notNull().unique()
            }
            try db.create(table: "work_series") { t in
                t.autoIncrementedPrimaryKey("id")
                t.column("work_id", .integer).notNull().references("works", onDelete: .cascade)
                t.column("series_id", .integer).notNull().references("series", onDelete: .cascade)
                t.column("volume", .text)
                t.uniqueKey(["work_id", "series_id"])
            }
            try db.create(table: "editions") { t in
                t.autoIncrementedPrimaryKey("id")
                t.column("work_id", .integer).notNull().references("works", onDelete: .cascade)
                t.column("publisher", .text)
                t.column("pub_date", .text)
                t.column("edition_label", .text)
                t.column("isbn10", .text)
                t.column("isbn13", .text)
                t.column("pages", .integer)
                t.column("place", .text)
                t.column("kind", .text)
                t.column("language", .text)
                t.column("extras", .text)
            }
            try db.create(table: "items") { t in
                t.autoIncrementedPrimaryKey("id")
                t.column("purchase_id", .integer).notNull().references("purchases", onDelete: .cascade)
                t.column("edition_id", .integer).references("editions", onDelete: .setNull)
                t.column("remote_name", .text).notNull()
                t.column("machine_name", .text).notNull().defaults(to: "")
                t.column("extras", .text)
                t.uniqueKey(["purchase_id", "machine_name"])
            }
            try db.create(table: "downloads") { t in
                t.autoIncrementedPrimaryKey("id")
                t.column("item_id", .integer).notNull().references("items", onDelete: .cascade)
                t.column("format", .text).notNull()
                t.column("size_bytes", .integer)
                t.column("url", .text)
                t.column("local_path", .text)
                t.column("md5", .text)
                t.column("extras", .text)
                t.uniqueKey(["item_id", "format"])
            }
            try db.create(index: "idx_items_purchase", on: "items", columns: ["purchase_id"])
            try db.create(index: "idx_items_edition", on: "items", columns: ["edition_id"])
            try db.create(index: "idx_downloads_item", on: "downloads", columns: ["item_id"])
            try db.create(index: "idx_editions_isbn13", on: "editions", columns: ["isbn13"])
            try db.create(virtualTable: "books_fts", using: FTS5()) { t in
                t.column("title")
                t.column("author")
                t.column("publisher")
                t.column("isbn")
                t.column("series")
            }
        }
        // versoes de capa por edicao: toda capa candidata (google, OL,
        // editora, extraida do arquivo, escolha manual) fica registrada
        // — a selecionada e o extras.cover; as demais viram alternativas
        // no seletor em vez de serem sobrescritas e perdidas
        m.registerMigration("v2-edition-covers") { db in
            try db.create(table: "edition_covers") { t in
                t.autoIncrementedPrimaryKey("id")
                t.column("edition_id", .integer).notNull()
                    .references("editions", onDelete: .cascade)
                t.column("source", .text).notNull()
                t.column("url", .text).notNull()
                t.column("selected", .boolean).notNull().defaults(to: false)
                t.uniqueKey(["edition_id", "url"])
            }
            try db.create(index: "idx_edition_covers",
                          on: "edition_covers", columns: ["edition_id"])
            try db.execute(sql: """
                INSERT OR IGNORE INTO edition_covers(edition_id,source,url,selected)
                SELECT id,
                    CASE WHEN json_extract(extras,'$.cover')
                              LIKE '%books.google%' THEN 'google'
                         WHEN json_extract(extras,'$.cover')
                              LIKE '%covers.openlibrary.org%' THEN 'openlibrary'
                         WHEN json_extract(extras,'$.cover')
                              LIKE 'custom://%' THEN 'custom'
                         WHEN json_extract(extras,'$.cover')
                              LIKE 'book://%' THEN 'book'
                         WHEN json_extract(extras,'$.cover')
                              LIKE '%imgix%'
                           OR json_extract(extras,'$.cover')
                              LIKE '%humble%' THEN 'humble'
                         ELSE 'publisher' END,
                    json_extract(extras,'$.cover'), 1
                FROM editions
                WHERE COALESCE(json_extract(extras,'$.cover'),'') != ''
                """)
        }
        // bytes das capas DENTRO do banco: antes eram arquivos soltos em
        // covers/ (nome = md5 da URL) que o backup do banco nao levava.
        // Chave = md5 da URL (o mesmo nome dos arquivos antigos, que nao
        // da pra reverter em URL); url guardada quando conhecida.
        m.registerMigration("v3-cover-blobs") { db in
            try db.create(table: "cover_blobs") { t in
                t.primaryKey("key", .text)
                t.column("url", .text)
                t.column("data", .blob).notNull()
                t.column("stored_at", .text).notNull()
                    .defaults(sql: "CURRENT_TIMESTAMP")
            }
        }
        // capa em extras.cover sem linha em edition_covers (edicoes
        // esqueleticas antigas gravavam so o extras) — registra como a
        // selecionada; mesma classificacao de fonte da v2
        m.registerMigration("v4-cover-registry-repair") { db in
            try db.execute(sql: """
                INSERT OR IGNORE INTO edition_covers(edition_id,source,url,selected)
                SELECT id,
                    CASE WHEN json_extract(extras,'$.cover') LIKE '%books.google%' THEN 'google'
                         WHEN json_extract(extras,'$.cover') LIKE '%covers.openlibrary.org%' THEN 'openlibrary'
                         WHEN json_extract(extras,'$.cover') LIKE 'custom://%' THEN 'custom'
                         WHEN json_extract(extras,'$.cover') LIKE 'book://%' THEN 'book'
                         WHEN json_extract(extras,'$.cover') LIKE '%imgix%'
                           OR json_extract(extras,'$.cover') LIKE '%humble%' THEN 'humble'
                         ELSE 'publisher' END,
                    json_extract(extras,'$.cover'), 1
                FROM editions e
                WHERE COALESCE(json_extract(extras,'$.cover'),'') != ''
                  AND NOT EXISTS (SELECT 1 FROM edition_covers c
                                  WHERE c.edition_id = e.id)
                """)
        }
        // fonte nova na cadeia (Apple Books): esqueletos tentados so com
        // Google sem cota + OpenLibrary ganham nova tentativa ja, em vez de
        // esperar os 30 dias da marca upgrade_tried
        m.registerMigration("v5-retry-skeletons-new-source") { db in
            try db.execute(sql: """
                UPDATE editions SET extras = json_remove(extras,'$.upgrade_tried')
                WHERE json_extract(extras,'$.upgrade_tried') IS NOT NULL
                """)
        }
        // respostas cruas das fontes externas (SourceArchive) — reprocessar
        // com regra nova sem voltar a rede
        m.registerMigration("v6-source-archive") { db in
            try db.create(table: "source_records") { t in
                t.primaryKey("key", .text)
                t.column("host", .text).notNull()
                t.column("status", .integer).notNull()
                t.column("body", .blob).notNull()
                t.column("fetched_at", .datetime).notNull()
            }
        }
        // registro unico de buscas sem resultado (LookupLog) — converte as
        // marcas soltas do extras e as remove
        m.registerMigration("v7-lookup-log") { db in
            try db.create(table: "lookups") { t in
                t.column("subject", .text).notNull()      // edition | work
                t.column("subject_id", .integer).notNull()
                t.column("step", .text).notNull()
                t.column("attempts", .integer).notNull().defaults(to: 1)
                t.column("last_at", .text).notNull()
                t.column("next_at", .text)                // NULL = nunca mais
                t.primaryKey(["subject", "subject_id", "step"])
            }
            // datas antigas eram 'AAAA-MM-DD' com 30 dias fixos
            for (subject, table, key, step) in [
                ("edition", "editions", "upgrade_tried", "skeleton_upgrade"),
                ("work", "works", "fill_tried", "work_fill"),
                ("edition", "editions", "meta_tried", "meta"),
            ] {
                try db.execute(sql: """
                    INSERT OR IGNORE INTO lookups(subject,subject_id,step,attempts,last_at,next_at)
                    SELECT '\(subject)', id, '\(step)', 1,
                           json_extract(extras,'$.\(key)') || ' 00:00:00',
                           datetime(json_extract(extras,'$.\(key)'), '+30 days')
                    FROM \(table) WHERE json_extract(extras,'$.\(key)') IS NOT NULL
                    """)
                try db.execute(sql: """
                    UPDATE \(table) SET extras = json_remove(extras,'$.\(key)')
                    WHERE json_extract(extras,'$.\(key)') IS NOT NULL
                    """)
            }
            // pub_try=1: desistiu (404 ou 3 falhas) → nunca mais;
            // pub_fail<3: falhas contadas, re-tenta em 7 dias
            try db.execute(sql: """
                INSERT OR IGNORE INTO lookups(subject,subject_id,step,attempts,last_at,next_at)
                SELECT 'edition', id, 'publisher',
                       MAX(1, COALESCE(json_extract(extras,'$.pub_fail'),1)),
                       datetime('now'),
                       CASE WHEN COALESCE(json_extract(extras,'$.pub_try'),0) = 1
                            THEN NULL ELSE datetime('now','+7 days') END
                FROM editions
                WHERE json_extract(extras,'$.pub_try') = 1
                   OR COALESCE(json_extract(extras,'$.pub_fail'),0) > 0
                """)
            try db.execute(sql: """
                UPDATE editions SET extras = json_remove(extras,'$.pub_try','$.pub_fail')
                WHERE json_extract(extras,'$.pub_try') IS NOT NULL
                   OR json_extract(extras,'$.pub_fail') IS NOT NULL
                """)
        }
        // estado de execucao no banco, nao em JSON solto: bloqueios de host
        // (era rate-blocks.json) e cada execucao de job com fase/resultado
        // (era enrich-status.json + enrich-result.json, sem historico)
        m.registerMigration("v8-runtime-state") { db in
            try db.create(table: "host_blocks") { t in
                t.primaryKey("host", .text)
                t.column("until", .datetime).notNull()
                t.column("reason", .text)
            }
            try db.create(table: "job_runs") { t in
                t.autoIncrementedPrimaryKey("id")
                t.column("kind", .text).notNull()          // enrich
                t.column("pid", .integer).notNull()
                t.column("phase", .text)
                t.column("started_at", .datetime).notNull()
                t.column("updated_at", .datetime).notNull()
                t.column("finished_at", .datetime)          // NULL = em curso
                t.column("outcome", .text)                  // ok | desfeito | interrompido
                t.column("summary", .text)
            }
        }
        // cada arquivo movido/renomeado pela organizacao da pasta de
        // livros — "desfazer" le daqui e devolve cada um ao lugar
        m.registerMigration("v9-file-moves") { db in
            try db.create(table: "file_moves") { t in
                t.autoIncrementedPrimaryKey("id")
                t.column("batch", .integer).notNull()
                t.column("from_path", .text).notNull()
                t.column("to_path", .text).notNull()
                t.column("moved_at", .datetime).notNull()
                t.column("undone_at", .datetime)
            }
            try db.create(index: "idx_file_moves_batch", on: "file_moves", columns: ["batch"])
        }
        // editora gravada era o DISTRIBUIDOR (94 livros: Packt/O'Reilly como
        // "de Gruyter", "Ingram [Distributor]") — volta pra editora que a
        // Humble informa. Mesma lista do enriquecimento (isDistributor).
        m.registerMigration("v10-distributor-publisher") { db in
            let like = LibraryDatabase.distributors
                .map { _ in "lower(e.publisher) LIKE ?" }.joined(separator: " OR ")
            try db.execute(sql: """
                UPDATE editions AS e SET publisher = (
                    SELECT json_extract(i.extras,'$.payee') FROM items i
                    WHERE i.edition_id = e.id
                      AND COALESCE(json_extract(i.extras,'$.payee'),'') <> ''
                    ORDER BY i.id LIMIT 1)
                WHERE (\(like))
                  AND EXISTS (SELECT 1 FROM items i WHERE i.edition_id = e.id
                              AND COALESCE(json_extract(i.extras,'$.payee'),'') <> '')
                """, arguments: StatementArguments(LibraryDatabase.distributors.map { "%\($0)%" }))
        }
        // payee errado da Humble (livro Manning como "Packt"): aplica o
        // resolvePayee aos itens ja importados; o esqueleto que herdou a
        // editora errada e corrigido e volta pra fila de enriquecimento
        m.registerMigration("v11-resolve-payee") { db in
            let rows = try Row.fetchAll(db, sql: """
                SELECT i.id, i.edition_id, i.extras, p.title,
                       json_extract(i.extras,'$.url') AS url FROM items i
                JOIN purchases p ON p.id = i.purchase_id
                WHERE json_extract(i.extras,'$.url') IS NOT NULL
                """)
            for r in rows {
                let extras: String = r["extras"]
                let old = LibraryDatabase.payeeInExtras(extras)
                guard let new = LibraryDatabase.resolvePayee(old, url: r["url"], bundle: r["title"]),
                      new != old else { continue }
                try db.execute(sql: """
                    UPDATE items SET extras = json_set(extras,'$.payee',?,'$.payee_humble',?)
                    WHERE id = ?
                    """, arguments: [new, old, r["id"] as Int64])
                guard let eid = r["edition_id"] as Int64? else { continue }
                try db.execute(sql: """
                    UPDATE editions SET publisher = ?
                    WHERE id = ? AND publisher = ?
                      AND COALESCE(json_extract(extras,'$.skeleton'),0) = 1
                    """, arguments: [new, eid, old])
                try db.execute(sql: "DELETE FROM lookups WHERE subject='edition' AND subject_id=?",
                               arguments: [eid])
            }
        }
        // nome com que o arquivo chegou (o do Humble, ou o da pasta do
        // usuario no vinculo): "manter nome" e {original} usam este, nao o
        // nome atual — que ja pode ter sido renomeado pela organizacao
        m.registerMigration("v12-original-name") { db in
            try db.alter(table: "downloads") { t in t.add(column: "original_name", .text) }
            let rows = try Row.fetchAll(db, sql: """
                SELECT id, local_path FROM downloads WHERE local_path IS NOT NULL
                """)
            for r in rows {
                let path: String = r["local_path"]
                guard let base = path.split(separator: "/").last else { continue }
                try db.execute(sql: "UPDATE downloads SET original_name=? WHERE id=?",
                               arguments: [String(base), r["id"] as Int64])
            }
        }
        // opcoes do app (pesquisa atual e salvas, download, organizacao) no
        // proprio banco — entram no backup diario e nao ficam espalhadas em
        // ~/Library/Preferences
        m.registerMigration("v13-app-prefs") { db in
            try db.create(table: "app_prefs") { t in
                t.primaryKey("key", .text)
                t.column("value", .text).notNull()
                t.column("updated_at", .datetime).notNull()
            }
        }
        // proveniencia por campo (ver Provenance.swift). Campos ja preenchidos
        // antes do registro ganham "anterior (fonte da edicao)" — a fonte do
        // casamento da edicao, sem garantia campo a campo
        m.registerMigration("v14-field-sources") { db in
            try db.create(table: "field_sources") { t in
                t.column("subject", .text).notNull()      // edition | work
                t.column("subject_id", .integer).notNull()
                t.column("field", .text).notNull()
                t.column("source", .text).notNull()
                t.column("at", .datetime).notNull()
                t.primaryKey(["subject", "subject_id", "field"])
            }
            for f in LibraryDatabase.trackedFields {
                let src: String
                if f.subject == "edition" {
                    src = "'anterior (' || COALESCE(json_extract(extras,'$.source'),'?') || ')'"
                } else {
                    src = """
                        'anterior (' || COALESCE((SELECT json_extract(e.extras,'$.source')
                            FROM editions e WHERE e.work_id = works.id LIMIT 1),'?') || ')'
                        """
                }
                try db.execute(sql: """
                    INSERT OR IGNORE INTO field_sources(subject, subject_id, field, source, at)
                    SELECT '\(f.subject)', id, '\(f.name)', \(src), datetime('now')
                    FROM \(f.table) WHERE COALESCE(\(f.expr),'') <> ''
                    """)
            }
            try db.execute(sql: """
                INSERT OR IGNORE INTO field_sources(subject, subject_id, field, source, at)
                SELECT DISTINCT 'work', wa.work_id, 'autor',
                    'anterior (' || COALESCE((SELECT json_extract(e.extras,'$.source')
                        FROM editions e WHERE e.work_id = wa.work_id LIMIT 1),'?') || ')',
                    datetime('now')
                FROM work_authors wa
                """)
        }
        // ISBN vazio ('') e ausencia: vira NULL, senao COALESCE(isbn13, isbn10)
        // escondia o ISBN-10 atras de um '' (as consultas tambem usam NULLIF)
        m.registerMigration("v15-empty-isbn-null") { db in
            try db.execute(sql: """
                UPDATE editions SET isbn13 = NULL WHERE TRIM(isbn13) = '';
                UPDATE editions SET isbn10 = NULL WHERE TRIM(isbn10) = '';
                """)
        }
        // o que CADA fonte disse de cada campo (Refinement.swift): o visivel
        // e escolhido entre estes, nao copiado da primeira fonte que respondeu
        m.registerMigration("v16-field-candidates") { db in
            try db.create(table: "field_candidates") { t in
                t.column("subject", .text).notNull()      // edition | work
                t.column("subject_id", .integer).notNull()
                t.column("field", .text).notNull()
                t.column("source", .text).notNull()
                t.column("value", .text).notNull()
                t.column("at", .datetime).notNull()
                t.primaryKey(["subject", "subject_id", "field", "source"])
            }
        }
        // a 1a corroboracao gravou como voto da EDICAO o que o OpenLibrary diz
        // da OBRA (ano da 1a publicacao, mediana de paginas, editora de
        // qualquer edicao): descarta esses votos e a marca de "conferido",
        // pra refazer com o registro da edicao (/isbn/<isbn>.json)
        m.registerMigration("v17-drop-work-level-ol-votes") { db in
            try db.execute(sql: """
                DELETE FROM field_candidates
                 WHERE subject = 'edition' AND source = 'openlibrary'
                   AND field IN ('ano', 'páginas', 'editora', 'idioma');
                DELETE FROM lookups WHERE step = 'corroborate';
                """)
        }
        // esperas de 30 dias gravadas por "nao achei" quando o Google nao
        // respondia (sem chave a cota anonima e zero): livros que nunca
        // foram procurados de verdade ficavam fora da fila (0/0, 341 pendentes)
        m.registerMigration("v18-clear-false-miss-waits") { db in
            try db.execute(sql: "DELETE FROM lookups WHERE step IN ('meta', 'skeleton_upgrade', 'work_fill')")
        }
        // todo md5 que um arquivo ja teve: o Humble informa o da versao
        // antiga mesmo depois da editora trocar o arquivo (245 "md5 nao
        // confere" em 2026-10-13); guardando os dois, torrent/pasta com a
        // versao antiga OU a nova vincula. 'humble' = veio no pedido (o
        // trigger cobre todo caminho de import); 'servidor' = md5 do arquivo
        // baixado, provado pelo ETag do CDN.
        m.registerMigration("v19-download-md5-history") { db in
            try db.execute(sql: """
                CREATE TABLE download_md5s(
                    download_id INTEGER NOT NULL REFERENCES downloads(id) ON DELETE CASCADE,
                    md5 TEXT NOT NULL CHECK(length(md5) = 32 AND md5 = lower(md5)),
                    source TEXT NOT NULL CHECK(source IN ('humble', 'servidor')),
                    size_bytes INTEGER,
                    first_seen TEXT NOT NULL DEFAULT (datetime('now')),
                    PRIMARY KEY(download_id, md5)
                ) WITHOUT ROWID;
                CREATE INDEX download_md5s_md5 ON download_md5s(md5);
                INSERT OR IGNORE INTO download_md5s(download_id, md5, source, size_bytes)
                    SELECT id, lower(md5), 'humble', size_bytes FROM downloads
                    WHERE length(md5) = 32;
                CREATE TRIGGER downloads_md5_ins AFTER INSERT ON downloads
                WHEN length(NEW.md5) = 32 BEGIN
                    INSERT OR IGNORE INTO download_md5s(download_id, md5, source, size_bytes)
                    VALUES(NEW.id, lower(NEW.md5), 'humble', NEW.size_bytes);
                END;
                CREATE TRIGGER downloads_md5_upd AFTER UPDATE OF md5 ON downloads
                WHEN length(NEW.md5) = 32 BEGIN
                    INSERT OR IGNORE INTO download_md5s(download_id, md5, source, size_bytes)
                    VALUES(NEW.id, lower(NEW.md5), 'humble', NEW.size_bytes);
                END;
                """)
        }
        // dentro de um gatilho, o OR IGNORE perde para a politica do comando
        // que disparou: o upsert de downloads (ON CONFLICT DO UPDATE) com um
        // md5 que o arquivo ja tinha abortava com UNIQUE (1o sync da
        // Fanatical, 14/10). WHERE NOT EXISTS nao gera conflito nenhum.
        m.registerMigration("v20-download-md5-trigger-no-conflict") { db in
            try db.execute(sql: """
                DROP TRIGGER IF EXISTS downloads_md5_ins;
                DROP TRIGGER IF EXISTS downloads_md5_upd;
                CREATE TRIGGER downloads_md5_ins AFTER INSERT ON downloads
                WHEN length(NEW.md5) = 32 BEGIN
                    INSERT INTO download_md5s(download_id, md5, source, size_bytes)
                    SELECT NEW.id, lower(NEW.md5), 'humble', NEW.size_bytes
                    WHERE NOT EXISTS (SELECT 1 FROM download_md5s
                                      WHERE download_id = NEW.id AND md5 = lower(NEW.md5));
                END;
                CREATE TRIGGER downloads_md5_upd AFTER UPDATE OF md5 ON downloads
                WHEN length(NEW.md5) = 32 BEGIN
                    INSERT INTO download_md5s(download_id, md5, source, size_bytes)
                    SELECT NEW.id, lower(NEW.md5), 'humble', NEW.size_bytes
                    WHERE NOT EXISTS (SELECT 1 FROM download_md5s
                                      WHERE download_id = NEW.id AND md5 = lower(NEW.md5));
                END;
                """)
        }
        // Fanatical igual ao Humble: o "pedido de <data>" que juntava os
        // avulsos vira uma compra por produto (nome do produto, mesma data);
        // capa so com nome de arquivo ganha a URL do CDN. Sem rede.
        m.registerMigration("v21-fanatical-like-humble") { db in
            try db.execute(sql: """
                INSERT OR IGNORE INTO purchases(store_id, remote_key, title, purchased_at)
                SELECT p.store_id, p.remote_key || ':' || substr(i.machine_name, 11), i.remote_name, p.purchased_at
                FROM purchases p JOIN items i ON i.purchase_id = p.id
                WHERE p.remote_key LIKE 'fanatical:%' AND instr(substr(p.remote_key, 11), ':') = 0
                  AND i.machine_name LIKE 'fanatical:%';
                -- OR IGNORE: item ja na compra nova (banco vindo de CSV) fica na
                -- antiga, com seus arquivos; antes a migracao abortava e o banco
                -- nao abria (revisao codex, 15/10)
                UPDATE OR IGNORE items SET purchase_id = (
                    SELECT n.id FROM purchases o JOIN purchases n
                      ON n.store_id = o.store_id
                     AND n.remote_key = o.remote_key || ':' || substr(items.machine_name, 11)
                    WHERE o.id = items.purchase_id)
                WHERE machine_name LIKE 'fanatical:%' AND purchase_id IN (
                    SELECT id FROM purchases
                    WHERE remote_key LIKE 'fanatical:%' AND instr(substr(remote_key, 11), ':') = 0);
                DELETE FROM purchases
                WHERE remote_key LIKE 'fanatical:%' AND instr(substr(remote_key, 11), ':') = 0
                  AND NOT EXISTS (SELECT 1 FROM items WHERE purchase_id = purchases.id);
                UPDATE items SET extras = json_set(extras, '$.icon',
                    '\(Fanatical.coverCDN)' || json_extract(extras, '$.icon'))
                WHERE machine_name LIKE 'fanatical:%' AND json_extract(extras, '$.icon') IS NOT NULL
                  AND instr(json_extract(extras, '$.icon'), '://') = 0;
                """)
        }
        // a capa que a tela mostra e a da EDICAO (copiada do icon na
        // importacao): a v21 so corrigiu o item e o icone seguia vazio
        m.registerMigration("v22-fanatical-edition-cover-url") { db in
            try db.execute(sql: """
                UPDATE editions SET extras = json_set(extras, '$.cover',
                    '\(Fanatical.coverCDN)' || json_extract(extras, '$.cover'))
                WHERE json_extract(extras, '$.cover') IS NOT NULL
                  AND instr(json_extract(extras, '$.cover'), '://') = 0
                  AND id IN (SELECT edition_id FROM items WHERE machine_name LIKE 'fanatical:%');
                UPDATE OR IGNORE edition_covers SET url = '\(Fanatical.coverCDN)' || url
                WHERE instr(url, '://') = 0
                  AND edition_id IN (SELECT edition_id FROM items WHERE machine_name LIKE 'fanatical:%');
                -- a edicao ja tinha a versao com CDN: a crua colidia no
                -- UNIQUE(edition_id,url) e o banco nao abria; sai a crua e a
                -- selecao segue extras.cover
                DELETE FROM edition_covers WHERE instr(url, '://') = 0
                  AND edition_id IN (SELECT edition_id FROM items WHERE machine_name LIKE 'fanatical:%');
                UPDATE edition_covers SET selected = 1
                WHERE url = (SELECT json_extract(e.extras,'$.cover') FROM editions e WHERE e.id = edition_covers.edition_id)
                  AND edition_id IN (SELECT edition_id FROM items WHERE machine_name LIKE 'fanatical:%');
                """)
        }
        // marcadores e trechos marcados do leitor interno; somem junto com o item
        m.registerMigration("v23-reader-bookmarks") { db in
            try db.execute(sql: """
                CREATE TABLE reader_bookmarks(
                    id INTEGER PRIMARY KEY AUTOINCREMENT,
                    item_id INTEGER NOT NULL REFERENCES items(id) ON DELETE CASCADE,
                    format TEXT NOT NULL,
                    kind TEXT NOT NULL DEFAULT 'bookmark' CHECK(kind IN ('bookmark', 'highlight')),
                    locator TEXT NOT NULL,
                    label TEXT NOT NULL DEFAULT '',
                    text TEXT,
                    created_at TEXT NOT NULL DEFAULT CURRENT_TIMESTAMP);
                CREATE INDEX reader_bookmarks_item ON reader_bookmarks(item_id, format);
                """)
        }
        // todos os ISBNs da edicao (ebook e impresso): as fontes online quase
        // so conhecem o impresso. editions.isbn13/isbn10 segue o par principal
        m.registerMigration("v24-edition-isbns") { db in
            try db.execute(sql: """
                CREATE TABLE edition_isbns(
                    id INTEGER PRIMARY KEY AUTOINCREMENT,
                    edition_id INTEGER NOT NULL REFERENCES editions(id) ON DELETE CASCADE,
                    isbn13 TEXT NOT NULL,
                    isbn10 TEXT,
                    kind TEXT NOT NULL DEFAULT 'unknown' CHECK(kind IN ('ebook', 'print', 'unknown')),
                    label TEXT,
                    source TEXT NOT NULL,
                    created_at TEXT NOT NULL DEFAULT CURRENT_TIMESTAMP,
                    UNIQUE(edition_id, isbn13));
                CREATE INDEX edition_isbns_isbn13 ON edition_isbns(isbn13);
                """)
            // par principal de hoje; checksum conferido em Swift (dado antigo
            // pode ter lixo). 10 que nao e par do 13 vira uma linha propria
            let rows = try Row.fetchAll(db, sql: """
                SELECT e.id, e.isbn13, e.isbn10,
                       (SELECT source FROM field_sources WHERE subject = 'edition'
                          AND subject_id = e.id AND field = 'isbn13') AS s13,
                       (SELECT source FROM field_sources WHERE subject = 'edition'
                          AND subject_id = e.id AND field = 'isbn10') AS s10
                FROM editions e WHERE COALESCE(e.isbn13,'') <> '' OR COALESCE(e.isbn10,'') <> ''
                """)
            for r in rows {
                let eid: Int64 = r["id"]
                for (raw, src) in [(r["isbn13"] as String?, r["s13"] as String?),
                                   (r["isbn10"] as String?, r["s10"] as String?)] {
                    guard let i13 = raw.flatMap(LibraryDatabase.isbn13Normalized) else { continue }
                    try db.execute(sql: """
                        INSERT OR IGNORE INTO edition_isbns(edition_id, isbn13, isbn10, kind, source)
                        VALUES(?, ?, ?, 'unknown', ?)
                        """, arguments: [eid, i13, LibraryDatabase.isbn10Of13(i13), src ?? "edicao"])
                }
            }
        }
        // avaliacao 1-5 estrelas do usuario; NULL = sem avaliacao. No item
        // (livro sem edicao tambem avalia); setRating copia para as outras
        // copias da mesma obra
        m.registerMigration("v25-item-rating") { db in
            try db.execute(sql: """
                ALTER TABLE items ADD COLUMN rating INTEGER
                    CHECK(rating IS NULL OR rating BETWEEN 1 AND 5)
                """)
        }
        return m
    }()
}
