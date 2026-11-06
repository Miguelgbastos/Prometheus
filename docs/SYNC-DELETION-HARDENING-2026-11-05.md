# Exclusões duráveis no Mac — 05/11/2026

Continuação de SYNC-02 do [backlog operacional](ROADMAP-TASKS-2026-11-04.md).
As mudanças são no coordenador Mac; não alteram o schema CloudKit, os IDs das
reuniões ou o formato do diário local de exclusões.

## Falhas encontradas

1. O Mac enviava uma exclusão apenas enquanto o diário tinha
   `cloudAcknowledged == false`. Se um escritor terminasse de enviar um
   derivado após a limpeza e perdesse a conexão antes da verificação posterior,
   a reabertura não voltava a removê-lo. O iPhone já tinha uma varredura limitada.
2. A verificação direta de publicação podia encontrar um tombstone, mas o
   coordenador tratava `RecordingDeletionError.deleted` como erro transitório
   de envio. Com catálogo ausente/atrasado, a captura local permanecia como
   envio pendente, apesar da confirmação remota de exclusão.

## Comportamento corrigido

- Exclusões confirmadas também são verificadas ao reabrir e nas atualizações
  seguintes, com intervalo mínimo de cinco minutos por reunião após sucesso.
  Não há um novo timer nem uma operação de nuvem a cada atualização da tela.
- Falha de rede não avança o horário da última limpeza bem-sucedida. A próxima
  atualização pode tentar novamente sem esperar cinco minutos adicionais.
- Relógio do sistema regressivo não bloqueia a próxima tentativa.
- Sincronização pausada continua bloqueando novas operações remotas.
- Tombstone encontrado ao publicar primeiro vira intenção durável no diário.
  Só depois a reunião é ocultada e suas cópias próprias podem ser removidas.
  Não depende da presença do tombstone no catálogo da biblioteca.
- Os conjuntos de capturas locais, publicações confirmadas e envios pendentes
  são conciliados pela mesma identidade excluída, evitando estado visual obsoleto.
- Erro de rede que retorna depois de uma exclusão local não recoloca o UUID
  ou sua mensagem na fila; uma nova checagem precede upload após um await.
- Biblioteca vazia, erro de rede ou simples ausência de registro continuam sem
  autorizar exclusão. A limpeza exige intenção local ou marcador remoto terminal.

## Evidência automática

- Antes da correção, a regressão de reabertura falhou com
  `Reabertura deve recolher upload tardio de reunião já excluída`.
  Evidência local: `build/sync-hardening-baseline.log`.
- `MacChecks/run-deletion-checks.sh`: aprovado após a correção, incluindo
  reabertura, upload tardio, limite de cinco minutos, retry após offline,
  relógio regressivo e sincronização pausada. Usa relógio controlado, sem sleeps.
- `MacChecks/run-capture-checks.sh`: aprovado, incluindo tombstone fora do
  catálogo, nenhuma republicação do áudio excluído e preservação byte a byte
  da outra captura e falha de rede atrasada após excluir durante uma publicação.
  Inclui as regressões existentes de captura/recuperação,
  publicação, importação e renders de revisão.
- `MacChecks/run-metadata-sync-checks.sh`: aprovado; edição/conflito entre
  aparelhos, cache concorrente, sincronização pausada e exclusão simulados.
- Compilação completa Release do Mac arm64: aprovada, sem assinatura de
  distribuição. Log: `build/sync-hardening-mac-build-final.log`.
- iPhone 18 Pro Simulator 27.2: 39 testes aprovados, zero falhas, nenhum
  ignorado e nenhum aviso de execução no resultado final. Os casos
  parametrizados somam 66 execuções; não são contados como 66 testes distintos.
  Abrange exclusão na List real/último item/detalhe aberto, layout adaptativo,
  publicação, restauração e consistência/importação/seleção de versões.
  Resultado: `build/sync-hardening-phone-tests-final.xcresult`.
- `git diff --check` e links locais da documentação: aprovados.

## Isolamento dos testes do iPhone

A primeira execução complementar teve 12 testes de lógica aprovados e duas
quedas nos testes de tela da exclusão. Os dois crash reports apontaram para
`CloudRecordingTransport.init()` → `CKContainer.init`, no argumento padrão do
coordenador criado pelos testes, antes de exercitar a tela de produção.

Foi acrescentado `OfflinePhoneCloudTransport` no target de testes e injetado
explicitamente nos testes locais de biblioteca, layout de iPad, seleção de
versões e importação/consistência dos resultados. Os testes que exercitam
sync conservam seus bancos simulados próprios. O transporte CloudKit do app
distribuído não foi substituído. O resultado inicial com crash foi preservado
em `build/sync-hardening-phone-tests.xcresult`; não é contado como aprovação.
Após a injeção explícita, os dois testes que caíam passaram, junto com as
demais suítes locais que usavam o argumento padrão. O pacote final registra
`Passed`, 39 testes e nenhuma falha; não se usou exclusão de testes para obter
aprovação.

## Limites e entrega

Somente arquivos sintéticos e transportes simulados nos testes acima. Não
houve exclusão de gravações pessoais, consulta ao CloudKit real, captura de
microfone/reunião ou instalação de aplicativo por esta etapa.

SYNC-02 continua aberta para confirmação real entre iPhone e Mac, inclusive
offline/reconexão. Aprovação desses testes não comprova que os dois áudios do
incidente de SYNC-01 já chegaram ao iPhone.

Distribuição posterior autorizada em 05/11: Mac 1.0 (9) enviado e confirmado
**Em testes** no grupo interno Teste pessoal; iPhone/iPad permanece na 1.0 (6).
[Registro e comprovação](../Release/STATUS-2026-11-05.md). Nenhuma instalação
automática ou publicação na App Store.
