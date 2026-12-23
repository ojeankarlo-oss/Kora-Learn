# Backup lógico de homologação no R2

## Limites

O pg_dump 17 exporta o schema public inteiro em SQL, inclusive dados de todos os tenants visíveis ao papel autorizado. Exige ao menos uma linha COPY no conjunto. Não comprova completude por tenant. O padrão do pg_dump desativa row_security e deve falhar se houver filtragem RLS. Nunca habilitar exportação parcial para contornar erros. Tratar cada cópia como dado sensível multitenant.

Exclui ownership, grants, papéis globais, outros schemas (inclusive auth e storage), objetos do Storage, configuração Supabase e sistemas externos. Dependências de extensões, funções, roles de políticas e FKs externas podem impedir o restore em PostgreSQL puro. Regras RLS exportadas não comprovam isolamento após recuperação. Validar dependências, permissões e totais por tenant antes de considerar recuperação comercial. Sem PITR, retenção automática ou SLA garantido.

## Configuração após aprovação

- GitHub Actions, secrets R2_ACCESS_KEY_ID e R2_SECRET_ACCESS_KEY já existentes. Destino fixo kora-learn-backups/homologation/postgres/<UTC-UUID>/ no endpoint da conta definido em inside.sh, região auto. Sem criação de bucket ou exclusão. Definir Lifecycle e proteção contra exclusão separadamente.
- Proteger o environment backup-homologation com aprovação e restrição à main. Adicionar nele BACKUP_DATABASE_URL para conexão direta de homologação, PostgreSQL até 17, formato postgresql:// com parâmetros codificados e único sufixo ?sslmode=verify-full. Exigir CA confiável pelo sistema da imagem e papel somente leitura com cobertura integral. Não usar produção. Usar runner efêmero dedicado, sem debug ou inspeção de processos, pois a URI chega ao pg_dump.
- Gerar par age X25519 offline. Guardar identidade privada fora do GitHub com recuperação controlada. Cadastrar somente a chave pública na variável BACKUP_AGE_RECIPIENT e conferir sua autenticidade.
- Manter BACKUP_ENABLED ausente ou false no repositório. Somente após revisão, merge autorizado e aprovação operacional separada definir true, escolher main em Run workflow e marcar confirm. Não há cron. Reverter a variável após a janela.
- Cada execução grava backup.age e backup.sha256, relê ambos e compara byte a byte. Considerar apenas pares de execuções bem-sucedidas. O hash detecta corrupção, não substituição maliciosa do par. Preservar evidência externa confiável de origem antes de restaurar.

## Ensaio e recuperação

Linux x86_64 com Docker, Bash, curl, OpenSSL, tar, unzip e coreutils. Para teste e backup, run.sh baixa a CA por HTTPS, verifica SHA-256, validade e autoassinatura antes de montar /tools somente para leitura. Em rota??o, revisar a nova raiz oficial e atualizar o hash por PR. O launcher verifica os binários age e rclone por SHA-256 e fixa PostgreSQL por digest. Ferramentas básicas seguem a imagem do runner. Execute scripts/backup/run.sh test sem secrets. O download requer rede, o contêiner de teste não tem rede externa.

Para validar uma cópia autorizada em máquina descartável isolada, recuperar os dois arquivos de um mesmo prefixo e verificar a procedência. Disponibilizar temporariamente a identidade privada como identity ao lado deles em diretório protegido legível pelo usuário postgres do contêiner. Não incluir outros arquivos. Executar scripts/backup/run.sh restore /caminho/absoluto no ambiente descartável. O diretório entra somente para leitura. O script compara o manifesto, decifra, cria cluster local novo sem TCP, remove o schema public vazio desse cluster e importa em transação única. Qualquer erro exige investigação. O contêiner é destruído ao sair. Descartar a máquina e a cópia temporária da identidade. Esse ensaio valida importação e não promove dados para ambientes persistentes.

## Evidência sintética

[CI em 36cb36e](https://github.com/ojeankarlo-oss/Kora-Learn/actions/runs/51171806037) confirmou hashes dos binários, rejeição de tabela vazia, criptografia e releitura local, rejeição de adulteração e recuperação exata de duas linhas em outro cluster. Sem R2 real, Auth, Storage ou teste de isolamento RLS. A primeira execução falhou na importação antes da preparação do schema vazio.
