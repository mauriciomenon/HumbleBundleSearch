# HumbleBundleSearch

- Sempre rodar um red team (sub-agente security-red-team) sobre o codigo alterado na conversa antes de dar o trabalho por concluido ou fazer push; conferir cada achado no arquivo:linha, corrigir os reais e explicar os rejeitados.
- Dados existentes so sao substituidos depois de validar a substituta (capas, restauracao, importacoes); testar mudancas de dados numa copia do banco (`HBS_DB`), nunca no banco real.
- Instalar com `Scripts/package_app.sh`, `Scripts/smoke.sh` e `Scripts/install_app.sh`.
