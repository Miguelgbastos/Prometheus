# SwiftData / CloudKit Readiness Audit

Status: **captura aprovada; sync integral entra em implementação com CloudKit
manual. A migração automática do SwiftData continua bloqueada.**

## Schema atual

`Recording`, `AudioAsset`, `Transcript`, `TranscriptSegment`, `Speaker`,
`MeetingAnalysis`, `AnalysisItem`, `ProcessingJob` e `ProcessingResult` usam
SwiftData como biblioteca local. Há IDs únicos e relacionamentos em cascata.

## Achados

1. Existem `@Attribute(.unique)` em todos os IDs. A compatibilidade precisa
   ser revisada antes de habilitar CloudKit.
2. Há propriedades adicionadas opcionalmente para compatibilidade de migração;
   defaults e versões precisarão de uma estratégia formal.
3. Relações possuem inverses explícitos, mas ainda não foram testadas em sync
   multi-device, conflito ou exclusão distribuída.
4. `Recording.originalAudioPath` é caminho local absoluto; não é uma referência
   apropriada para eventual sync entre devices.
5. O áudio agora é uma sessão local de segmentos CAF com manifesto reparável.
   O caminho de `Recording.originalAudioPath` continua local e não pode ser
   tratado como contrato de sincronização entre devices.

## Decisão

O usuário autorizou a sincronização integral entre iPhone e Mac, incluindo o
áudio original. O Prometheus usará o banco privado do iCloud com duas camadas:

1. Um envelope codificado e versionado com os metadados portáteis da reunião.
2. Assets imutáveis para o M4A original ou para cada CAF finalizado mais o
   respectivo manifesto.

O índice SwiftData permanece explicitamente local (`cloudKitDatabase: .none`)
enquanto esta migração de schema não for planejada, testada e aplicada. Isso
evita que os constraints locais atuais sejam ativados acidentalmente pelo
container iCloud. O caminho do sandbox nunca é sincronizado: ele só é usado
durante um upload ou download e não faz parte do contrato entre aparelhos.

O container da equipe pessoal é `iCloud.com.miguelbastos.prometheus.sync`. O
container com o sufixo `presenca.mvp` permaneceu associado à equipe anterior e
não será reutilizado nem receberá dados desta versão.

## Progresso da entrega manual

- O app envia automaticamente cada captura concluída para o banco privado,
  quando a opção de iCloud está ligada.
- O envio usa IDs determinísticos e pode ser repetido depois de falha de rede
  sem gerar uma segunda cópia do mesmo áudio.
- O status é salvo somente no metadado local do áudio; um problema de iCloud
  não bloqueia gravação, reprodução ou processamento no iPhone.
- A leitura/reconciliação no Mac ainda é a próxima etapa. Ela consumirá esse
  mesmo envelope, sem habilitar o sync automático do SwiftData.
