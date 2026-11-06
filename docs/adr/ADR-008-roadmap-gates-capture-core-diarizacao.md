# ADR-008 — Roadmap orientado a gates: Capture Core e diarização

**Status:** aceito · 2026-10-05

> Leitura histórica: a captura da beta vigente e os limites desta proposta
> estão reconciliados no [ADR-009](ADR-009-captura-vigente-aac.md).
> Este ADR não comprova migração para AVAudioEngine nem execução dos testes
> físicos dispensados no checklist atual.
**Relaciona-se com:** ADR-001 (local-first), ADR-003 (isolamento da gravação), ADR-007 (resultados versionados).
**Revisa parcialmente:** a invariante "o M4A original é criado uma vez" do `docs/ARCHITECTURE.md` e o trecho "preservação do M4A" do ADR-003. O áudio original passa a ser uma sessão de segmentos `.caf`; M4A só depois da finalização ou na exportação. Os documentos existentes serão atualizados no PR que implementar a mudança (PR #3), não neste.
**Auditorias de base:** `docs/audits/CAPTURE-CURRENT-STATE.md`, `docs/audits/SWIFTDATA-CLOUDKIT-READINESS.md`, `docs/audits/TRANSCRIPTION-CURRENT-STATE.md`.

> Numeração: os ADRs existentes são 001, 003 e 007. Este usa o próximo número após o maior (008) para não colidir com números possivelmente reservados (002, 004–006).

## Contexto

O app já tem gravação, SwiftData, transcrição e UI, mas a captura não é confiável para reuniões longas
(arquivo M4A monolítico irrecuperável após crash, interrupção sem retomada, caminhos absolutos) e a
viabilidade da diarização local no iPhone não foi provada. Construir produto em cima de captura ou
diarização que não funcionam é o maior risco do projeto.

## Decisão

### 1. Dois gates em paralelo antes de qualquer produto

```text
                    START
                      │
          ┌───────────┴────────────┐
          ▼                        ▼
     CAPTURE GATE (A)        DIARIZATION GATE (B)
          │                        │
      PASS/FAIL                 PASS/FAIL
          └───────────┬────────────┘
                BOTH PASSED?
                  ┌───┴───┐
                 NÃO      SIM
                  │        ▼
                 STOP     STT → ALIGNMENT → LONG CONTEXT → AI → PRODUCT
```

P0 (estimativa 2–3 semanas) = Track A (Recording Reliability) + Track B (Diarization Feasibility).

### 2. Capture Core

- **`AVAudioEngine` é obrigatório.** Proibido segmentar com várias instâncias de `AVAudioRecorder` (stop/start perde de dezenas a centenas de ms entre segmentos).
- **Um único tap contínuo** no `inputNode` (`installAudioTap`, closure `@Sendable` com `AVReadOnlyAudioPCMBuffer`). O tap **não é removido** na troca de segmento; só o writer muda. Sem `stop engine`/`stop tap`/`restart engine` entre segmentos.
- **`SegmentWriter`**: `currentFile`, `currentSequence`, `currentFrameCount`, `currentStartSample`, `totalSampleCount`, `rollover()`. O boundary acontece entre buffers recebidos pelo mesmo tap.
- **Duração do segmento configurável**: `RecordingConfiguration.segmentDuration: Duration`. Benchmark 2/5/10 min; começar com 5 min.
- **Tempo em amostras**: posição em amostras + sample rate é a fonte temporal primária, nunca o relógio.
- **Invariante da timeline**: `segment[n].lastSample + 1 == segment[n+1].firstSample`; violação = `TimelineGapError`, coberta por teste automatizado.
- **Formato**: segmentos em `.caf` (tolerante a truncamento); M4A só após finalização ou exportação.
- **Finalização atômica do segmento**: temp file → flush → close → checksum → rename atômico → `FINALIZED`. Segmento não é considerado seguro antes de fechar.
- **Estados de `AudioSegment`**: `writing`, `finalized`, `recovered`, `corrupt`.
- **Modelos do core**: `RecordingSession` (id, state, startedAt, endedAt, activeSegmentIndex, expectedNextSegment, recoveryState), `AudioSegment` (id, recordingID, sequence, firstSample, lastSample, duration, relativeURL, checksum, fileSize, state), `AudioInterruption` (timestamp, reason, previousSegment, recoveryAttempted, recovered), `AudioTimeline` (sessão, segments[], interruptions[], globalSampleCount, sampleRate, totalDuration).
- **Manifest atômico**: novo JSON → `manifest.tmp` → escrita completa/fsync → `FileManager.replaceItemAt` → `manifest.json`.
- **Autoridade de recuperação** (do mais forte para o mais fraco):
  1. arquivos existentes no disco
  2. validade dos headers/conteúdo
  3. metadados de amostras/frames
  4. manifest
  5. SwiftData
- **`RecoveryScanner`**: scan do diretório → valida → ordena por sequência → reconstrói timeline → compara com o manifest → repara o manifest → repara a persistência. Casos obrigatórios: A (normal), B (segmento fechado, crash antes do manifest: o arquivo vence), C (temp incompleto: recupera se possível, senão `corrupt`), D (SwiftData sem registro: reconstrói do filesystem).
- **`AudioSessionInterruptionController`** separado do `AudioSessionManager`: trata `didBecomeInactive`, recomendação de retomada, route change e media services reset; informa o `RecordingEngine` e não manipula arquivos. Na interrupção: fecha o segmento → tenta recuperar a sessão → novo segmento.
- **Background**: `UIBackgroundModes = audio`; chamadas, alarmes e sessões não-mixáveis ainda podem interromper.

### 3. APIs de interrupção (iOS 27)

Não implementar fluxo novo com `AVAudioSession.InterruptionOptions.shouldResume` nem com `InterruptionType`/`interruptionNotification`, que estão deprecated no iOS 27. Usar `AVAudioSessionDidBecomeInactiveNotification` + `AVAudioSessionResumptionRecommendationNotification`, com `AVAudioSession.ResumptionContext.recommendation` (`.shouldResume`/`.shouldNotResume`). Confirmado nos headers do SDK 27.0 instalado (Xcode 27.0, 27A266a). Como a documentação web ainda marca essas APIs como beta, antes do PR de produção:

1. compilar contra o SDK final;
2. conferir a documentação final;
3. verificar as availability annotations;
4. testar em device real.

O plano do PR de interrupções registra: SDK atual, deployment target, availability, APIs deprecated e substitutas.

### 4. Diarização (Track B)

- `protocol DiarizationProvider: Sendable { func diarize(timeline: AudioTimeline) async throws -> DiarizationResult }`. Não `diarize(segment:)` como API de domínio.
- Roda sobre a **timeline inteira**. Internamente pode usar janelas para limitar RAM (janelas → embeddings → clustering global), mas a identidade dos speakers é global.
- **FluidAudio primeiro**, atrás do protocolo (`FluidAudioDiarizationProvider`). Nenhuma View nem o `ProcessingCoordinator` dependem de API específica do FluidAudio. Plano B: pipeline próprio (segmentação pyannote + speaker embedding + clustering, em Core ML).
- **Benchmarks obrigatórios**: 5, 30, 60 e **120 min** (o de 120 min é obrigatório). Dataset interno com 2/3/4/6/8 speakers; cenários: mesa pequena, mesa grande, pessoas distantes, sala reverberante, restaurante, fala simultânea, interrupções frequentes.
- **Métricas**: DER, consistência de identidade, acerto da contagem de speakers, split/merge falsos, overlap, RTFx, RAM pico e média, thermal state, bateria, tempo de processamento, crashes, jetsam.
- Um DER excelente que causa jetsam numa reunião de 2 h **não é solução válida** para iPhone.
- **Decisão pós-POC**: A boa → diarização na V1; B aceitável → V1 + UX de correção; C ruim → sai da V1 ou exige Mac; D impraticável → reconsiderar o produto.

### 5. Sequenciamento no iPhone

Baseline: `AUDIO → STT → libera recursos → DIARIZATION → libera recursos → ALIGNMENT → Foundation Models`.
STT e diarização não rodam juntos por padrão (competem por CPU, GPU, ANE, memória unificada, banda e orçamento térmico).
`enum ComputeSchedulingProfile { case sequential, concurrent }`, padrão `.sequential` no iPhone. O perfil concorrente só entra se o benchmark A×B (tempo, bateria, RAM pico, thermal, throttling, crashes) mostrar vantagem real.

### 6. Gate A — critérios mensuráveis

- **A1 Continuidade**: 0 frames perdidos em rollover controlado (`segment[n].lastSample + 1 == segment[n+1].firstSample`).
- **A2 Crash**: perda máxima = segmento ativo ainda não finalizado; segmentos finalizados: 0 perda. Objetivo posterior: recuperar o máximo possível do segmento ativo.
- **A3 2 h com tela bloqueada**: registrar bateria inicial/final, Δ bateria/hora, timeline de thermal state, CPU, memória, tamanho de arquivo, interrupções. Sem meta comercial de bateria antes do primeiro benchmark; o gate exige baseline reproduzível e nenhum comportamento térmico crítico recorrente.
- **A4 Ligação**: início → 30:00 chamada recebida → aceitar → encerrar → avaliar; repetir rejeitando. Também FaceTime/VoIP, alarme, Siri e app concorrente de áudio, quando aplicável.
- Também exigido: background, lock screen, recuperação reproduzível, rotas/interrupções tratadas.

### 7. Gate B — critérios

Identidade consistente numa timeline longa; memória compatível com iPhone; sem jetsam recorrente; comportamento térmico aceitável; DER aceitável; contagem de speakers aceitável. DER bom em 5 min não basta.

### 8. Brownfield

Não recomeçar. `existing application → freeze upper layers → harden capture foundation`.
`AudioSessionManager`, `RecordingFileManager` e `RecordingRecoveryManager` são o ponto de partida dos PRs #2–#4: auditar → testar → refatorar onde necessário. A transcrição atual vira adapter atrás de `TranscriptionProvider`. A UI atual continua compilando; nesta fase só muda o necessário para start, pause, resume, stop, status, benchmark e debug.

### 9. FREEZE até Gate A + Gate B

| Área | Status |
|---|---|
| Expansão de SwiftData | FREEZE |
| Expansão de UI | FREEZE |
| Expansão de Foundation Models | FREEZE |
| CloudKit | FREEZE |
| Webhooks | FREEZE |
| StoreKit | FREEZE |
| BYOAI | FREEZE |

FREEZE não é apagar código; é não investir mais nessas áreas antes da validação do core.

### 10. Ordem dos PRs

**P0 — Risk validation**

| PR | Conteúdo |
|---|---|
| #1 | Current-State Audit (este PR): inventário, freeze, auditorias de captura, SwiftData e transcrição |
| #2 | AudioEngine Migration (parte do `AudioSessionManager`): ciclo de vida do `AVAudioEngine`, tap único, pipeline de buffers |
| #3 | Gapless SegmentWriter (parte do `RecordingFileManager`): rollover, contadores de amostras, finalização atômica |
| #4 | Atomic Manifest + Recovery (parte do `RecordingRecoveryManager`): manifest atômico, scan do filesystem, reconstrução da timeline, crash recovery |
| #5 | Capture Benchmark Suite: gaps, 2 h bloqueado, bateria, thermal, ligação, crash, rotas → **GATE A** |
| #6 | Diarization Spike (em paralelo com #2–#5): `DiarizationProvider`, adapter FluidAudio |
| #7 | Long-Duration Diarization Benchmark: 5/30/60/120 min, memória e identidade global → **GATE B** |

**Depois dos gates (P1/P2 — Core Product)**

| PR | Conteúdo |
|---|---|
| #8 | TranscriptionProvider adapter |
| #9 | SpeechTranscriber hardening (assets, idiomas) |
| #10 | AudioTimeline integration |
| #11 | Global diarization integration |
| #12 | TranscriptSpeakerAligner |
| #13 | SwiftData CloudKit-safe migration |
| #14 | ProcessingJob / ProcessingResult |
| #15 | ProcessingCoordinator |
| #16 | TokenBudgetManager |
| #17 | TranscriptChunker |
| #18 | Foundation Models |
| #19 | HierarchicalAnalyzer |
| #20 | Evidence propagation |
| #21 | Minimal Recording UI hardening |
| #22 | Library |
| #23 | Meeting |
| #24 | Evidence Player |
| #25 | Processing Policies |
| #26 | iCloud |
| #27 | Export |

**P3 — Productization**: #28 Webhooks · #29 Privacy Center · #30 StoreKit · #31 Product polish.

### 11. Processamento de contexto longo (obrigatório na V1)

- O contexto do Foundation Models (4.096 tokens) é limitação fundamental: instruções, prompts, schemas, tool calls e respostas dividem a mesma janela.
- Pipeline hierárquico: `Transcript → Segmenter → Chunks → análise local → ChunkAnalysis[] → síntese de grupos → IntermediateSummary[] → síntese final → MeetingAnalysis`.
- `TokenBudgetManager`: `modelContextSize`, `reservedOutputTokens`, `instructionTokens`, `schemaTokens`, `availableInputTokens`. Orçamento do chunk = contexto − instruções − schema `Generable` − reserva de saída − margem de segurança (**15–20%**). Medir com `tokenCount(for:)` e `contextSize`; nunca assumir "4.000 caracteres = 4.000 tokens".
- Cortes em fronteiras semânticas (turno de speaker, frase, tópico, silêncio).
- Evidência preservada até a síntese final: cada chunk mantém `startTimestamp`, `endTimestamp`, `sourceSegmentIDs`. `ChunkAnalysis` estruturado (summary, decisions[], actionItems[], facts[], evidence[]); a síntese final trabalha sobre fatos + evidência, não só prosa.

### 12. Regras de schema SwiftData (CloudKit-compatible desde o design)

Sem `@Attribute(.unique)`; relações opcionais; inverses explícitos quando necessário; sem `.deny` (preferir `.nullify`, `.cascade` quando seguro, limpeza explícita); defaults em todos os atributos; "soft consistency" (objeto A chegou, B ainda não, é estado normal). Migração só no PR #13, depois dos gates. Detalhes em `docs/audits/SWIFTDATA-CLOUDKIT-READINESS.md`.

### 13. Kill criteria

- **Capture Kill**: rollover cria gaps, segmentos finalizados são perdidos, background instável ou recuperação imprevisível → **STOP**. Não construir produto sobre captura não confiável.
- **Diarization Kill**: 2 h não completam no iPhone, RAM causa jetsam ou a identidade degrada demais → escolher explicitamente: A. V1 sem diarização automática; B. diarização no Mac; C. diarização manual assistida; D. nova tecnologia. Não fingir que funciona.
- **Foundation Models**: se a síntese hierárquica não tiver qualidade suficiente, manter a arquitetura por providers e testar modelos locais maiores no Mac. Não introduzir nuvem obrigatória para salvar a feature.

### 14. V1 mínima para provar a tese

Gravação gapless, segmentação resiliente, recovery, background, lock screen; STT local; diarização local com identidade global e rename de speakers; análise hierárquica (resumo, decisões, tarefas, tópicos); timestamps de evidência e seek no player; biblioteca; SwiftData CloudKit-ready; iCloud; export.
Fora da tese: Webhooks, StoreKit, BYOAI, RAG, busca semântica, Watch, Mac, iPad.

## Regras do core

> **Recording is sacred.**
> **Diarization is a product gate.**
> **Long-context processing is architecture, not optimization.**
> **CloudKit compatibility starts at schema design, not at the sync feature.**
> **Filesystem is the recovery authority for captured audio.**
> **Capture continuity is measured in samples, not assumptions.**
> **Recovery trusts the audio files before metadata.**
> **Speaker identity belongs to the entire recording timeline.**
> **On iPhone, quality and thermal stability take precedence over maximum concurrency.**
> **Existing code is refactored, not discarded, until evidence shows replacement is necessary.**

## Templates de Definition of Done

### Recording Benchmark Report (Capture Gate)

Salvo por build benchmarkada.

```text
Recording Benchmark Report

Device:
OS:
Build:

Duration:                 02:00:00
Segments:                 24
Segment duration:         5 min

Segment rollover:         0 missing frames
Continuity:               PASS / FAIL

Crash recovery:           PASS / FAIL
Finalized segments lost:  0
Active segment recovered: hh:mm:ss de hh:mm:ss

Battery:
  start                   X%
  end                     Y%
  delta/hour              Z%

Thermal:
  timeline                nominal / fair / serious / critical (com timestamps)

CPU (média / pico):
Memory (média / pico):
File size total:

Incoming call (aceita):   PASS / comportamento documentado
Incoming call (rejeitada):PASS / comportamento documentado
Outras interrupções:      FaceTime/VoIP · alarme · Siri · app concorrente
Route changes:            PASS / comportamento documentado

Screen locked:            PASS / FAIL
Background:               PASS / FAIL

Audio recovered:          hh:mm:ss
```

### Diarization Benchmark (Diarization Gate)

```text
Diarization Benchmark

Provider / versão:
Device:
OS:
Build:
ComputeSchedulingProfile: sequential / concurrent

Audio duration:           120 min   (repetir para 5 / 30 / 60)
Scenario:
Speakers:                 N

DER:
Speaker count error:
False split / merge:
Overlap handling:

Identity continuity:      PASS / FAIL

Peak RAM:
Average RAM:

Processing duration:
RTFx:

Battery delta:
Max thermal state:

Jetsam:                   NO / YES
Completed:                YES / NO
```

## Consequências

- O primeiro trabalho de código é o Capture Core (PRs #2–#5), não Foundation Models, CloudKit nem UI nova.
- Os documentos `ARCHITECTURE.md`, `TESTING.md` e ADR-003 ficam desatualizados em relação ao formato do áudio original até o PR #3, que deve atualizá-los.
- O produto só descongela com evidência registrada nos dois relatórios.
