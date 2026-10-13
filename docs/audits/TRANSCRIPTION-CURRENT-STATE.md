# Auditoria — Estado atual da transcrição

> Atualização de 8 de outubro de 2026: esta auditoria registra o spike antigo
> com `SpeechAnalyzer`; ele não é o caminho ativo após um encerramento do app
> no aparelho durante a análise. O provider atual usa `SFSpeechRecognizer` com
> `requiresOnDeviceRecognition = true`. Para os assets do `SpeechTranscriber`,
> o app agora resolve o locale suportado e usa `AssetInventory.reserve` e
> `assetInstallationRequest(...).downloadAndInstall()` automaticamente. Esta
> seção histórica permanece apenas para explicar por que o caminho avançado não
> foi reativado sem nova validação física.

> PR #1 — Current-State Audit · 2026-10-05
> Escopo: somente leitura de `AppleSpeechTranscriptionProvider.swift`, `ProcessingCoordinator.swift`,
> `ProcessingContracts.swift` e dos pontos de uso em `Views.swift`.
> **Status: FROZEN** até Gate A + Gate B (ADR-008). Nada aqui deve ser implementado antes dos gates;
> o plano entra a partir do PR #8.

## 1. Componentes

### 1.1 `AppleSpeechTranscriptionProvider` — `Presenca/AppleSpeechTranscriptionProvider.swift`

**O que faz** (`actor`, L25): verifica `SpeechTranscriber.isAvailable` (L27); resolve o locale com
`SpeechTranscriber.supportedLocale(equivalentTo:)` (L28–L31); abre `AVAudioFile` (L32–L34); cria
`SpeechTranscriber(locale:preset: .timeIndexedTranscriptionWithAlternatives)` (L36) e
`SpeechAnalyzer(inputAudioFile:modules:)` (L37); consome `transcriber.results` só com `isFinal` (L39–L57);
chama `analyzer.analyzeSequence(from: audioFile)` (L60) e `finalizeAndFinishThroughEndOfInput()` (L61);
monta `TranscriptDraft` (L63–L69).

**Problemas**

| # | Problema | Onde | Confiança |
|---|---|---|---|
| T1 | **Análise dupla do mesmo arquivo.** No SDK 27.0 (`Speech.swiftinterface` L340) o `convenience init(inputAudioFile:modules:options:analysisContext:finishAfterFile:volatileRangeChangedHandler:)` já inicia a análise do arquivo (equivale a criar o analyzer e chamar `start(inputAudioFile:finishAfterFile:)`, L341). Depois o código chama `analyzeSequence(from:)` (L342) com o **mesmo** `AVAudioFile`. Resultado provável: o áudio é processado duas vezes, os resultados saem duplicados ou a segunda chamada falha porque o arquivo já foi lido até o fim. | L37, L60 | **Hipótese forte.** A assinatura foi confirmada no SDK; o comportamento exato precisa de um teste em device com áudio conhecido. Correção: usar só um caminho (`SpeechAnalyzer(modules:)` + `analyzeSequence(from:)`, ou o init com arquivo + `finishAfterFile: true`). |
| T2 | **Sem gestão de assets de idioma.** Não usa `AssetInventory.assetInstallationRequest(supporting:)` (swiftinterface L57) nem `AssetInventory.reserve(locale:)` (L41). `supportedLocale(equivalentTo:)` devolve um locale *suportado*, que não necessariamente está *instalado*; nesse caso a transcrição falha ou fica esperando. | L28–L31 | Alta |
| T3 | **"Automático" não detecta idioma.** `locale ?? Locale.autoupdatingCurrent` (L28) usa o idioma do aparelho. O `SpeechTranscriber` não detecta idioma. A UI chama isso de "Detectar / Automático" (Views.swift L371). Uma reunião em inglês num iPhone em português vira texto errado sem aviso. Renomear para "Idioma do aparelho" e, se um dia houver detecção, que seja um passo explícito. | L28; Views.swift L371 | Alta |
| T4 | `engineVersion: "iOS 26+"` fixo (L66), embora o deployment target seja iOS 27.0. Para resultados versionados (ADR-007) a versão precisa vir do runtime (versão do SO + identificador/versão do asset do locale). | L65–L66 | Média |
| T5 | Preset `.timeIndexedTranscriptionWithAlternatives`, mas as alternativas e a confiança são descartadas (`confidence: nil`, L52). Pede trabalho extra sem aproveitar. | L36, L46–L54 | Baixa |
| T6 | Timestamps relativos a um arquivo único (L44–L49). Com segmentos, precisam ser convertidos para tempo global da timeline (offset em amostras do segmento). | L44–L49 | Estrutural |
| T7 | `text` é a junção dos segmentos com espaço (L67): duplica o conteúdo e perde a estrutura (ver G7/G11 na auditoria SwiftData). | L67 | Baixa |

**Reutilizável**: checagem de disponibilidade, resolução de locale suportado, consumo de `results` com
timestamps (`CMTimeGetSeconds` com proteção para valores não finitos), mensagens de erro em português,
o fato de ser um `actor` que recebe arquivo já fechado (nunca o microfone ativo, alinhado ao ADR-003).

### 1.2 `ProcessingCoordinator` — `Presenca/ProcessingCoordinator.swift`

**O que faz** (`@MainActor @Observable`, L4–L6): `enqueue` cria `ProcessingJob` (L13–L17);
`refreshFallbacks` move `waitingForMac → queued` após 30 min (L22–L31); `transcribe` cria um job novo,
chama o provider e persiste `Transcript` + `TranscriptSegment` (L35–L90).

**Problemas**

| # | Problema | Onde |
|---|---|---|
| C1 | Vive como `@State` da `MeetingDetailView` (Views.swift L190). Sair da tela perde o estado observável; se o app for suspenso ou morto, o job fica em `.processing` para sempre. Nada retoma jobs no launch. | Views.swift L190 |
| C2 | Sem proteção de background: nenhum `beginBackgroundTask`/`BGContinuedProcessingTask`/`BGProcessingTask`. Bloquear a tela ou trocar de app no meio da transcrição de 2 h suspende o trabalho. | L35–L90 |
| C3 | O job em `.processing` é inserido (L46) mas só é salvo no fim (L82/L87). Um kill no meio pode deixar o job salvo pelo autosave em `.processing` e sem resultado, ou nem salvar o job. | L43–L47 |
| C4 | Cria um job novo em cada transcrição (L43) com perfil `.balanced` fixo, ignorando o job enfileirado por `enqueue` e o perfil escolhido em Ajustes. | L43 |
| C5 | Nunca cria `ProcessingResult` e nunca preenche `Recording.activeResultID`, então a seção "Resultados" da tela fica sempre vazia e o versionamento do ADR-007 não acontece. | L58–L83 |
| C6 | Instancia `AppleSpeechTranscriptionProvider()` direto (L49): sem injeção de dependência e sem como testar com um provider falso. | L49 |
| C7 | Monta o áudio com `URL(fileURLWithPath: recording.originalAudioPath)` (L51), caminho absoluto (ver auditoria de captura §3.4). | L51 |
| C8 | Concorrência protegida só por instância (`guard transcriptionState != .transcribing`, L36). Duas telas/janelas = duas transcrições simultâneas da mesma gravação. | L36 |
| C9 | Erros de `try? modelContext.save()` engolidos em `enqueue`, `refreshFallbacks` e no caminho de falha (L16, L30, L87). | L16, L30, L87 |

**Reutilizável**: regra de fallback de 30 min, montagem de `Transcript`/`TranscriptSegment` a partir do draft,
estados de UI da transcrição.

### 1.3 `ProcessingContracts` — `Presenca/ProcessingContracts.swift`

| Contrato | Atual | Gap em relação ao roadmap |
|---|---|---|
| `TranscriptionProvider` (L5–L7) | `transcribe(audio: AudioAssetDescriptor, locale: Locale?)`, um arquivo | Deve receber `AudioTimeline` e devolver timestamps globais |
| `DiarizationProvider` (L9–L11) | `diarize(audio: AudioAssetDescriptor)` | O ADR-008 exige `diarize(timeline: AudioTimeline)` sobre a gravação inteira, com identidade global de speakers |
| `IntelligenceProvider` (L13–L15) | `analyze(transcript:profile:)` de uma vez | O roadmap exige pipeline hierárquico com `TokenBudgetManager`/`TranscriptChunker` (contexto de 4.096 tokens) |
| `AudioAssetDescriptor` (L17–L21) | `url`, `duration`, `format` | Substituir por `AudioTimeline` (segmentos, `firstSample`/`lastSample`, `sampleRate`, interrupções) |
| `TranscriptSegmentDraft` (L31–L37) | tempos em segundos por arquivo | Tempo global; `sourceSegmentIDs` para evidência |
| `DiarizationSegmentDraft` (L43–L48) | `speakerID: UUID` | Rótulo global estável (`Speaker A`) + confiança |
| `MeetingAnalysisItemDraft` (L55–L59) | `sourceTimestamp` único | Intervalo + IDs de origem |

O princípio (providers locais atrás de protocolo, sem rede) está certo e continua.

### 1.4 Pontos de uso na UI

- `MeetingDetailView` (Views.swift L183–L347): cria `ProcessingCoordinator`, `DeviceCapabilityService` e `AudioPlaybackEngine` como `@State` (L189–L191); dispara a transcrição num `Task` solto (L226).
- `SettingsView` (Views.swift L368–L384): lista `installedSpeechLocales` (L372) mais a opção "Detectar / Automático" (L371).

## 2. Testes existentes

- `PresencaTests` L45–L49: tautológico (verifica que o struct guarda o que recebeu).
- `PresencaTests` L51–L59: só roda quando o Speech **não** está disponível; no aparelho real retorna cedo sem testar nada.
- Nenhum teste de `ProcessingCoordinator`, de persistência do transcript ou de conversão de timestamps.

## 3. Plano (descongela só depois dos gates)

```text
AppleSpeechTranscriptionProvider (atual)
        ↓ adapter, sem reescrever internals além do necessário
TranscriptionProvider.transcribe(timeline: AudioTimeline, locale: Locale) → TranscriptDraft (tempo global)
```

| PR | Entrega |
|---|---|
| **#8 TranscriptionProvider adapter** | Novo contrato sobre `AudioTimeline`; adapter que itera os segmentos, soma o offset em amostras de cada um e devolve tempos globais. Injeção de dependência no coordinator. Provider falso para testes. |
| **#9 SpeechTranscriber hardening** | Resolver T1 (um único caminho de análise); `AssetInventory` (verificar, pedir instalação com progresso, `reserve`); renomear "Automático" para "Idioma do aparelho"; `engineVersion` do runtime; decidir se usa alternativas/confiança ou troca o preset. |
| **#10 AudioTimeline integration** | Transcrição e (depois) diarização consomem só a timeline, nunca arquivos soltos. |
| **#14 ProcessingJob / ProcessingResult** | Job persistido antes de começar, estados por etapa, `ProcessingResult` criado e `activeResultID` preenchido (ADR-007). |
| **#15 ProcessingCoordinator** | Coordinator no nível do app (não `@State` de view), fila única, retomada de jobs no launch, proteção de background, sequência STT → libera recursos → diarização (`ComputeSchedulingProfile.sequential` por padrão no iPhone). |

Até lá: **FROZEN**. A UI atual pode continuar compilando e funcionando como está; correções aqui só se
bloquearem os benchmarks dos gates.
