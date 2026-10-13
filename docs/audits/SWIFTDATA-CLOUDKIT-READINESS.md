# SwiftData / CloudKit Readiness Audit

Status: **não pronto para CloudKit; migração congelada até Gates A e B.**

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

Nenhuma alteração de schema, CloudKit ou relacionamento será feita enquanto a
captura segmentada e a recuperação não passarem nos Gates A/B. A persistência
atual continua somente como índice local da biblioteca.
