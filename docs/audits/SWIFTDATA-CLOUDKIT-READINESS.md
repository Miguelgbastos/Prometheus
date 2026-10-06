# Auditoria — Prontidão do schema SwiftData para CloudKit

> PR #1 — Current-State Audit · 2026-10-05
> Escopo: somente leitura de `Presenca/Domain.swift` (L70–L312) e `Presenca/MyApp.swift`.
> **Status: FREEZE.** Nenhuma migração acontece agora. As mudanças abaixo entram no PR #13
> (*SwiftData CloudKit-safe migration*), **depois de Gate A + Gate B** (ver ADR-008).

## 1. Regras de referência (CloudKit + SwiftData)

| Regra | Motivo |
|---|---|
| Sem `@Attribute(.unique)` | CloudKit não garante unicidade; unicidade passa a ser responsabilidade da aplicação. |
| Toda relação opcional, inclusive to-many (`[X]?`) | Registros relacionados chegam em ordens diferentes. |
| Todo atributo não opcional precisa de valor padrão **na declaração** (não só no `init`) | O CloudKit cria registros parciais; o default no `init` não conta para o schema. |
| Inverses explícitos onde a inferência for ambígua | Evita relação duplicada/errada no espelhamento. |
| Sem delete rule `.deny` | Não há como garantir a regra com sync assíncrono. |
| Sem dados derivados duplicados como fonte de verdade | Conflitos de merge entre dispositivos. |
| Nada de caminhos absolutos | O container muda por dispositivo, update e restore. |
| "Soft consistency": objeto A pode existir sem B por um tempo | Relação `nil` não pode causar crash. |

## 2. Achados globais

| # | Achado | Onde |
|---|---|---|
| G1 | Todos os 9 modelos usam `@Attribute(.unique) var id: UUID`. | Domain.swift L72, L120, L144, L166, L186, L200, L218, L240, L283 |
| G2 | Relações to-many declaradas como arrays não opcionais (`[ProcessingJob]`, `[Transcript]`, `[Speaker]`, `[MeetingAnalysis]`, `[TranscriptSegment]`, `[AnalysisItem]`, `[ProcessingResult]`). | L87–L90, L151, L204, L255 |
| G3 | Atributos não opcionais sem default na declaração (o default só existe no `init`). Ex.: `title`, `createdAt`, `duration`, `stateRaw`, `notes`, `relativeFilePath`, `text`… | Todos os modelos |
| G4 | Nenhum `.deny` encontrado. Delete rules: todas `.cascade` a partir de `Recording`, `Transcript`, `MeetingAnalysis` e `ProcessingJob`. | L86–L90, L151, L204, L255 |
| G5 | Inverses: declarados em um lado só (no pai), via `@Relationship(inverse:)`; o filho tem `var recording: Recording?` sem anotação. Funciona, mas vale explicitar nos dois lados onde houver mais de uma relação para o mesmo tipo no futuro. | L86–L90, L128, L150, L172, L189, L203, L224, L254, L294 |
| G6 | Caminhos absolutos persistidos: `Recording.originalAudioPath` recebe `url.path` (Views.swift L86) e `AudioAsset.relativeFilePath` também (`RecordingFileManager.swift` L24). Quebra após update/restore e não faz sentido em outro dispositivo. | L80, L121 |
| G7 | Dados duplicados: `ProcessingResult.transcript`/`summary` (L286–L287) duplicam `Transcript.text` (L149) e `MeetingAnalysis.summary` (L201). Duas fontes de verdade. | L286–L287 |
| G8 | Referências "soltas" por UUID em vez de relação: `Recording.activeResultID` (L84), `TranscriptSegment.speakerID` (L170), `createdByDeviceID`, `claimedByDeviceID`, `processingDeviceID`. Aceitável para CloudKit (sem integridade referencial), mas exige tratar "referência pendente" como estado normal. `activeResultID` nunca é preenchido hoje. | L84, L85, L170, L248, L289 |
| G9 | Sem `VersionedSchema`/`SchemaMigrationPlan`. O comentário em L75 fala em "migração segura", mas não há plano de migração. | Domain.swift |
| G10 | `ModelContainer(for:)` sem `ModelConfiguration`: `cloudKitDatabase` fica em `.automatic`. Se a capability iCloud for ligada antes da migração, o container falha e o app cai no `fatalError` (MyApp.swift L21–L23). Fixar `cloudKitDatabase: .none` até o PR #26. | MyApp.swift L10–L23 |
| G11 | Texto potencialmente grande em atributo comum: `Transcript.text` e `ProcessingResult.transcript` de uma reunião de 2 h (~100–200 KB). Avaliar `@Attribute(.externalStorage)` ou manter o texto só nos segmentos; registros CloudKit têm limite de 1 MB. | L149, L286 |
| G12 | Evidência pobre: `AnalysisItem.sourceTimestamp` é um único `TimeInterval?` (L221). O roadmap exige `startTimestamp`, `endTimestamp` e `sourceSegmentIDs` preservados até a síntese final. | L221 |
| G13 | Modelos do novo Capture Core ainda não existem (`RecordingSession`, `AudioSegment`, `AudioInterruption`). Pelo ADR-008, o manifest no filesystem é a autoridade; no SwiftData eles serão **índices** reconstruíveis. | — |
| G14 | Cascade + CloudKit: apagar um `Recording` em outro dispositivo apaga os registros aqui, mas não o arquivo de áudio local (a remoção do arquivo hoje só acontece em `LibraryView.deletePendingRecording`, Views.swift L173–L180). Precisa de limpeza explícita de arquivos órfãos. | L86 |

## 3. Tabela por modelo

### `Recording` — L70–L114

| Campo | Atual | Problema | Mudança necessária |
|---|---|---|---|
| `id` | `@Attribute(.unique) UUID` | G1 | `var id: UUID = UUID()`; unicidade na aplicação |
| `title`, `createdAt`, `duration`, `stateRaw`, `notes` | não opcionais, default só no `init` | G3 | Default na declaração (`= ""`, `= .now`, `= 0`, `= RecordingState.ready.rawValue`) |
| `originalAudioPath` | `String` absoluto | G6 | Substituir por caminho relativo/identificador de sessão (`sessionID`/`relativeDirectory`); com segmentos, o áudio passa a ser uma sessão, não um arquivo |
| `startedAt`, `endedAt`, `detectedLanguageIdentifier`, `activeResultID`, `createdByDeviceID` | opcionais | OK | `activeResultID`: decidir entre relação opcional com `ProcessingResult` ou manter UUID tratado como referência pendente |
| `audioAsset` | `AudioAsset?`, `.cascade`, inverse | OK | Com segmentos vira to-many (`[AudioAsset]?` ou `[AudioSegmentRecord]?`) |
| `processingJobs`, `transcripts`, `speakers`, `analyses` | `[X]` não opcional, `.cascade` | G2, G14 | `[X]?` com default `nil`/`[]`; código tolera `nil` |
| `hasOriginalAudio` (computada) | `fileExists(atPath: originalAudioPath)` | G6 | Resolver caminho relativo em runtime; em outro dispositivo, "áudio em outro aparelho" é estado válido |

### `AudioAsset` — L118–L140

| Campo | Atual | Problema | Mudança necessária |
|---|---|---|---|
| `id` | `.unique` | G1 | Remover `.unique`, default `UUID()` |
| `relativeFilePath` | recebe caminho absoluto | G6 | Caminho de fato relativo ao diretório-base |
| `format`, `fileSize`, `duration`, `cloudStatusRaw`, `createdAt` | sem default na declaração | G3 | Defaults na declaração |
| `checksum` | `String?` | OK | Por segmento |
| `recording` | `Recording?` | OK | — |
| Novo | — | G13 | Avaliar `sequence`, `firstSample`, `lastSample`, `sampleRate`, `state` (`writing/finalized/recovered/corrupt`) se virar o índice de `AudioSegment` |

### `Transcript` — L142–L162

| Campo | Atual | Problema | Mudança necessária |
|---|---|---|---|
| `id` | `.unique` | G1 | Remover |
| `languageIdentifier`, `createdAt`, `engine`, `engineVersion`, `text` | sem default na declaração | G3, G11 | Defaults; avaliar `.externalStorage` para `text` |
| `recording` | `Recording?` | OK | — |
| `segments` | `[TranscriptSegment]` não opcional, `.cascade` | G2 | `[TranscriptSegment]?` |

### `TranscriptSegment` — L164–L182

| Campo | Atual | Problema | Mudança necessária |
|---|---|---|---|
| `id` | `.unique` | G1 | Remover |
| `startTime`, `endTime`, `text` | sem default na declaração | G3 | Defaults. Tempos em **timeline global** (não por arquivo) |
| `speakerID` | `UUID?` solto | G8 | Relação opcional com `Speaker` ou UUID tolerante a referência pendente |
| `confidence` | `Double?` | OK | — |
| `transcript` | `Transcript?` | OK | — |

### `Speaker` — L184–L196

| Campo | Atual | Problema | Mudança necessária |
|---|---|---|---|
| `id` | `.unique` | G1 | Remover |
| `displayName`, `localLabel` | sem default na declaração | G3 | Defaults |
| `recording` | `Recording?` | OK | — |
| Novo | — | — | `confidence` (roadmap: "não esconder incerteza") |

### `MeetingAnalysis` — L198–L212

| Campo | Atual | Problema | Mudança necessária |
|---|---|---|---|
| `id` | `.unique` | G1 | Remover |
| `summary`, `createdAt` | sem default na declaração | G3, G7 | Defaults; fonte única do resumo |
| `recording` | `Recording?` | OK | — |
| `items` | `[AnalysisItem]` não opcional, `.cascade` | G2 | `[AnalysisItem]?` |

### `AnalysisItem` — L216–L236

| Campo | Atual | Problema | Mudança necessária |
|---|---|---|---|
| `id` | `.unique` | G1 | Remover |
| `kindRaw`, `text` | sem default na declaração | G3 | Defaults |
| `sourceTimestamp` | `TimeInterval?` único | G12 | `startTimestamp`, `endTimestamp`, `sourceSegmentIDs` (codificado) |
| `assignee`, `dueDate`, `analysis` | opcionais | OK | — |

### `ProcessingJob` — L238–L279

| Campo | Atual | Problema | Mudança necessária |
|---|---|---|---|
| `id` | `.unique` | G1 | Remover |
| `createdAt`, `profileRaw`, `stateRaw`, `shouldPreferMac` | sem default na declaração | G3 | Defaults |
| Demais | opcionais | OK | — |
| `recording` | `Recording?` | OK | — |
| `results` | `[ProcessingResult]` não opcional, `.cascade` | G2 | `[ProcessingResult]?` |
| Estados | `JobState` sem etapas | — | Roadmap: `RECORDED → QUEUED → TRANSCRIBING → DIARIZING → ALIGNING → ANALYZING → READY` (PR #14) |

### `ProcessingResult` — L281–L312

| Campo | Atual | Problema | Mudança necessária |
|---|---|---|---|
| `id` | `.unique` | G1 | Remover |
| `createdAt`, `kindRaw` | sem default na declaração | G3 | Defaults |
| `transcript`, `summary` | `String` | G7, G11 | Remover a duplicação: o resultado referencia `Transcript`/`MeetingAnalysis` (relações opcionais) em vez de copiar o texto |
| `*EngineVersion`, `pipelineVersion`, `profileRaw`, `processingDeviceID` | opcionais | OK | — |
| `job` | `ProcessingJob?` | OK | — |
| Uso | nunca é criado pelo `ProcessingCoordinator` | — | Ver `TRANSCRIPTION-CURRENT-STATE.md` |

## 4. Resumo de mudanças necessárias (PR #13)

1. Remover `@Attribute(.unique)` dos 9 modelos e garantir unicidade na aplicação (dedupe por `id` no merge).
2. Tornar opcionais as 7 relações to-many.
3. Default na declaração de todo atributo não opcional.
4. Explicitar inverses nos dois lados onde houver ambiguidade.
5. Manter `.cascade` só onde é seguro; adicionar limpeza explícita de arquivos órfãos (G14).
6. Trocar caminhos absolutos por caminhos relativos/identificadores de sessão (a correção de caminho do lado da captura entra antes, no PR #3/#4, porque é bug de perda de dados, não de CloudKit).
7. Eliminar a duplicação `ProcessingResult.transcript/summary`.
8. Evidência com intervalo + IDs de segmento em `AnalysisItem`.
9. Introduzir `VersionedSchema` + `SchemaMigrationPlan` antes de qualquer mudança.
10. `ModelConfiguration(cloudKitDatabase: .none)` explícito até o PR #26; trocar o `fatalError` por um modo degradado em que a captura continua funcionando.
11. Código e UI tolerantes a relação `nil` ("soft consistency").

## 5. Exceção ao FREEZE

O FREEZE vale para **evoluir** o schema. Dois itens tocam o schema mas são bugs de perda de dados da captura e
não devem esperar o PR #13:

- Caminho absoluto em `originalAudioPath`/`relativeFilePath`/journal (G6) → corrigido no Capture Core (PR #3/#4), com migração mínima do valor salvo (converter para relativo na leitura).
- `fatalError` no `ModelContainer` (G10) → a captura precisa funcionar mesmo sem banco (PR #4).
