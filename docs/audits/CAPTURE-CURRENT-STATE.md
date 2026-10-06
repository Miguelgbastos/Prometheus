# Auditoria — Estado atual da captura (Capture Core)

> PR #1 — Current-State Audit · 2026-10-05
> Escopo: somente leitura. Nenhum arquivo Swift, projeto ou doc existente foi alterado.
> Referências de linha valem para o working tree de 2026-10-05 (arquivos ainda não commitados; o único commit é `12e8671 Initial Commit`).
> Documento de decisão relacionado: [`docs/adr/ADR-008-roadmap-gates-capture-core-diarizacao.md`](../adr/ADR-008-roadmap-gates-capture-core-diarizacao.md).

## 0. Ambiente verificado

| Item | Valor |
|---|---|
| Xcode | 27.0 (27A266a) |
| iOS SDK | 27.0 |
| Deployment target | iOS 27.0 (`project.pbxproj` L239, L303) |
| Swift | 6.0, `SWIFT_DEFAULT_ACTOR_ISOLATION = MainActor`, `SWIFT_APPROACHABLE_CONCURRENCY = YES` (`project.pbxproj` L349–L353) |
| Família | iPhone + iPad (`TARGETED_DEVICE_FAMILY = "1,2"`) |
| `UIBackgroundModes` | `audio` (`Info.plist` e `INFOPLIST_KEY_UIBackgroundModes`) |
| `UIApplicationSupportsMultipleScenes` | `true` (`Info.plist`) |
| Scheme | `Presenca` (targets `Presenca`, `PresencaTests`) |

Consequência importante do `SWIFT_DEFAULT_ACTOR_ISOLATION = MainActor`: todo tipo sem anotação explícita
(ex.: `enum RecordingFileManager`, `enum RecordingRecoveryManager`) é isolado no MainActor. Ou seja, I/O de
arquivo, checksum e varredura de diretório rodam na main thread, a menos que sejam marcados `nonisolated`.

## 1. Build atual

Comando (somente leitura, DerivedData separado em `/tmp`, sem assinatura):

```sh
xcodebuild -project Presenca.xcodeproj -scheme Presenca \
  -destination 'generic/platform=iOS Simulator' \
  -derivedDataPath /tmp/presenca-pr1-dd build CODE_SIGNING_ALLOWED=NO
```

Resultado: **BUILD SUCCEEDED** (~11 s, build incremental de módulos do SDK já em cache).

| Tipo | Qtd | Detalhe |
|---|---|---|
| Erros | 0 | — |
| Warnings do compilador | 1 | `RecordingEngine.swift:168:41`: `'InterruptionType' was deprecated in iOS 27.0: Use AVAudioSessionDidBecomeInactiveNotification and AVAudioSessionResumptionRecommendationNotification instead` |
| Warnings de tooling | 1 | `appintentsmetadataprocessor`: `Metadata extraction skipped, no AppIntents.framework dependency found` (irrelevante) |

Observação: o SDK 27.0 também marca como deprecated `AVAudioSessionInterruptionNotification`,
`AVAudioSessionInterruptionTypeKey`, `AVAudioSessionInterruptionOptionKey` e
`AVAudioSessionInterruptionOptionShouldResume` (`AVAudioSessionTypes.h` L229, L331, L334, L649–L650),
embora o compilador só tenha emitido warning para `InterruptionType`. O código usa todos eles
(`RecordingEngine.swift` L27, L167–L168).

## 2. Visão geral do stack atual

```text
RecordView (@State RecordingEngine)            Views.swift L5–L114
      │
      ▼
RecordingEngine (@MainActor @Observable)       RecordingEngine.swift L5–L205
 ├── AudioSessionManager                       AudioSessionManager.swift
 ├── AVAudioRecorder  ──► OriginalAudio/recording-<UUID>.m4a (AAC, 44.1 kHz, mono)
 ├── RecordingRecoveryManager (journal único)  RecordingRecoveryManager.swift
 ├── RecordingFileManager (URL, espaço, checksum)
 └── Timer 0,25 s (elapsed + metering)
      │ stop()
      ▼
RecordingDraft ──► saveDraft() em RecordView ──► SwiftData Recording + AudioAsset

AudioPlaybackEngine (AVAudioPlayer)            RecordingEngine.swift L207–L286
ResourceMonitor                                ResourceMonitor.swift (não referenciado por nenhuma view)
DeviceCapabilityService                        DeviceCapabilityService.swift
AudioErrors (RecordingError, RecordingStoragePolicy)
```

## 3. Componentes

### 3.1 `AudioSessionManager` — `Presenca/AudioSessionManager.swift`

**Responsabilidades atuais**
- `activateForRecording()` (L6–L14): categoria `.playAndRecord`, modo `.default`, opções `[.defaultToSpeaker, .allowBluetoothHFP]` (L11), `setActive(true)` (L13).
- `deactivateAfterRecording()` (L16–L18): `setActive(false, options: .notifyOthersOnDeactivation)` com `try?`.

**Dependências**: `AVAudioSession.sharedInstance()`. Instanciado por `RecordingEngine` (L23).

**Problemas**
1. `.allowBluetoothHFP` (L11): com AirPods conectados, o iOS passa a usar o microfone Bluetooth em perfil HFP (banda estreita, ~16 kHz, qualidade ruim para diarização). Para "iPhone em cima da mesa", o padrão deveria ser o microfone embutido via `setPreferredInput(_:)` com a porta `.builtInMic`, e Bluetooth como escolha explícita do usuário.
2. `.defaultToSpeaker` (L11): só afeta saída; não tem função na captura. Remover.
3. Não configura `preferredSampleRate`, `preferredIOBufferDuration` nem `setPreferredInputNumberOfChannels`; o formato real fica a critério da rota.
4. Não observa nada: interrupção, route change e media services reset ficam espalhados no `RecordingEngine` (e o reset nem existe).
5. Modo `.default`: avaliar `.measurement` (desliga processamento de voz/AGC) vs. `.default` no benchmark de diarização. Hipótese a testar, não decisão.

**Reutilizável**: o ponto único de configuração da sessão e a desativação com `.notifyOthersOnDeactivation`.

**Substituir/refatorar**: opções de categoria; adicionar seleção de entrada (built-in mic por padrão) e validação do formato efetivo da rota; extrair observação de eventos para o novo `AudioSessionInterruptionController` (PR #2/#4).

**Testes existentes**: nenhum.

### 3.2 `RecordingEngine` — `Presenca/RecordingEngine.swift` L1–L205

**Responsabilidades atuais**: permissão (L35–L40), início (L42–L80), pausa (L82–L89), retomada (L91–L107), parada (L109–L124), recuperação após launch (L126–L129), confirmação de salvamento (L131–L134), descarte (L136–L140), timer de UI e metering (L142–L156), interrupções (L166–L181), route change (L183–L190), delegate do `AVAudioRecorder` (L193–L205).

**Dependências**: `AVAudioRecorder`, `AudioSessionManager`, `RecordingFileManager`, `RecordingRecoveryManager`, `RecordingStoragePolicy`, `NotificationCenter`, `Timer`.

**Problemas (verificados no código)**

| # | Problema | Onde | Gravidade |
|---|---|---|---|
| R1 | Um único `AVAudioRecorder` gravando AAC em `.m4a` por toda a sessão. O MPEG-4 só recebe o índice (`moov` atom) no `stop()`. Crash, jetsam ou kill no meio = arquivo com bytes mas não abre (perda da reunião inteira). | L57–L67 | Crítica |
| R2 | Interrupção `.ended` nunca retoma: só mostra aviso pedindo toque em "Retomar". Com tela bloqueada, uma ligação no meio da reunião pausa a gravação até alguém abrir o app. | L175–L177 | Crítica |
| R3 | APIs de interrupção deprecated no iOS 27 (`interruptionNotification`, `InterruptionTypeKey`, `InterruptionType`). Substitutas: `AVAudioSession.didBecomeInactiveNotification` + `AVAudioSession.resumptionRecommendationNotification`, com `AVAudioSession.ResumptionContext.recommendation` (`.shouldResume`/`.shouldNotResume`). No Swift também existem `AVAudioSession.DidBecomeInactiveMessage` e `ResumptionRecommendationMessage` (MainActorMessage). Confirmado nos headers do SDK 27.0 desta máquina. A documentação web marca como beta: revalidar contra o SDK final antes do PR de produção. | L27, L166–L181 | Alta |
| R4 | Não trata `AVAudioSession.mediaServicesWereResetNotification`. Após reset do media server, o recorder e a sessão ficam inválidos e a gravação morre silenciosamente. | L25–L29 | Alta |
| R5 | Route change: só avisa em `.oldDeviceUnavailable`. Conectar AirPods no meio da reunião troca a entrada para HFP sem aviso (combinado com `.allowBluetoothHFP`). | L183–L190 | Média |
| R6 | Duração medida por relógio de parede (`Date()`), não por amostras. Pausa/retomada/interrupção acumulam erro; a duração salva não é a duração real do áudio. | L118, L152, L158–L162 | Média |
| R7 | Timer de 0,25 s com `updateMeters()` continua rodando em background/tela bloqueada (o app fica vivo pelo background mode `audio`), gastando CPU e bateria para atualizar uma UI invisível. | L142–L156 | Média |
| R8 | `recoverAfterLaunch()` é chamado pelo `.task` do `RecordView` (Views.swift L54–L57), que roda toda vez que a aba Gravar aparece, não só no launch. Durante uma gravação ativa, o journal aponta para o arquivo em gravação (tamanho > 0), então o diálogo "Gravação recuperada" pode surgir no meio da gravação, e "Descartar áudio recuperado" apagaria o arquivo ativo. Além disso, L128 força `state = .idle` se estava `.interrupted`, com o recorder ainda vivo. **Hipótese forte, a confirmar em device** (trocar de aba durante gravação e durante interrupção). | L126–L129 | Crítica (se confirmada) |
| R9 | `RecordingEngine` vive como `@State` do `RecordView` (Views.swift L7), com `UIApplicationSupportsMultipleScenes = true` e iPad suportado. Duas janelas = dois engines disputando a mesma `AVAudioSession` e o mesmo journal único (`active-recording.json`); a segunda gravação sobrescreve o journal da primeira. | Views.swift L7; Info.plist | Alta |
| R10 | Retomar após interrupção estando em background: `recorder.record()` pode falhar se a sessão não puder ser reativada em background. Não há teste nem caminho alternativo. Hipótese, entra no A4. | L91–L107 | Média |
| R11 | `stop()` não confere o resultado do `AVAudioRecorder` antes de devolver o draft; o sucesso real só chega no delegate (L198–L204), depois que o draft já foi entregue para salvar. | L109–L124 | Baixa |

**Reutilizável**
- Máquina de estados de UI (`EngineState`, L8) e textos para o usuário.
- Fluxo de permissão com `AVAudioApplication.requestRecordPermission()` (L35–L40).
- Checagem de espaço antes de iniciar (L51–L53) e criação do journal **antes** de começar a gravar (L56): a ordem está certa.

**Substituir**
- `AVAudioRecorder` → `AVAudioEngine` com um único tap contínuo no `inputNode` (`installAudioTap(onBus:bufferSize:format:tapProvider:)`, closure `@Sendable` recebendo `AVReadOnlyAudioPCMBuffer`; a variante antiga `installTapOnBus:...block:` está deprecated no iOS 27, `AVAudioNode.h` L117).
- Contagem de tempo por amostras, fora do MainActor.
- Interrupções/reset/route → `AudioSessionInterruptionController`.
- Ciclo de vida: engine no nível do app (um por processo), não por view.

**Testes existentes**: nenhum.

### 3.3 `AudioPlaybackEngine` — `Presenca/RecordingEngine.swift` L207–L286

**Responsabilidades**: tocar o original com `AVAudioPlayer`, seek (`play(url:from:)`, L225–L240), toggle, timer de progresso (L272–L279).

**Problemas**
- Está no arquivo do motor de gravação, mas não tem relação com a captura (viola a separação do `ARCHITECTURE.md`).
- Não configura a sessão para reprodução; depende da categoria que sobrou da gravação.
- Assume um arquivo único (`URL`); com segmentos, o player precisa tocar a timeline (ex.: `AVQueuePlayer`/`AVMutableComposition` ou concatenação na exportação).
- Seek por `TimeInterval` sobre um arquivo; a evidência futura vem em tempo global da timeline.

**Reutilizável**: API de seek, que é a base do "tocar na evidência". **FROZEN** até P2 (PR #24).

### 3.4 `RecordingFileManager` — `Presenca/RecordingFileManager.swift`

**Responsabilidades**
- `makeImmutableAudioURL()` (L7–L12): `Application Support/OriginalAudio/recording-<UUID>.m4a`.
- `availableSpace()` (L14–L18): `volumeAvailableCapacityForImportantUsage`.
- `makeAsset(for:)` (L20–L29): cria `AudioAsset` com tamanho e checksum.
- `checksum(of:)` (L31–L34): `Data(contentsOf:options:.mappedIfSafe)` + `SHA256.hash(data:)` do arquivo inteiro.
- `storageUsage()` (L36–L46): soma do diretório, chamada no `body` da `PrivacyCenterView` (Views.swift L447).

**Problemas**
1. **Caminho absoluto salvo como "relativo"**: `relativeFilePath: draft.url.path` (L24). O mesmo vale para `Recording.originalAudioPath` (Views.swift L86) e para a URL do journal (RecordingRecoveryManager L8). O iOS troca o UUID do container em updates e restores; depois disso `hasOriginalAudio` (Domain.swift L113) dá `false` e todas as gravações aparecem como "Arquivo local indisponível". Corrigir: persistir só o caminho relativo a um diretório-base conhecido e resolver em runtime.
2. **Checksum no MainActor**: por causa do `SWIFT_DEFAULT_ACTOR_ISOLATION = MainActor`, `checksum(of:)` roda na main thread, chamado em `saveDraft()`. Com 2 h de áudio a UI trava. Fazer em background e em streaming (`SHA256()` incremental lendo blocos com `FileHandle`), por segmento.
3. `storageUsage()` enumera o diretório dentro do `body` de uma view (Views.swift L447): I/O síncrono a cada render.
4. Nenhuma política explícita de `FileProtectionType`. Hoje vale o padrão (`completeUntilFirstUserAuthentication`), que é o correto para gravar com tela bloqueada. Fixar isso explicitamente para ninguém trocar por `.complete`, o que quebraria a gravação com o aparelho bloqueado.
5. Nomeia arquivos como `.m4a` fixo; não há conceito de sessão/diretório por gravação.

**Reutilizável**: diretório-base em Application Support, checagem de espaço, a ideia de checksum por arquivo fechado, `storageUsage`.

**Substituir/estender (PR #3)**: diretório por sessão (`Recordings/<sessionID>/`), nomes `segment-00001.caf`, temp → finalize → rename atômico, checksum streaming por segmento em background, caminhos relativos.

**Testes existentes**: nenhum.

### 3.5 `RecordingRecoveryManager` — `Presenca/RecordingRecoveryManager.swift`

**Responsabilidades**: journal JSON único `Application Support/active-recording.json` (L39–L42) com `url` e `createdAt` (L7–L10); gravação atômica (`.atomic`, L14); recuperação (L17–L28); limpeza (L30–L37).

**Problemas**
1. Journal guarda **URL absoluta** (L8): após update/restore com troca de container, `fileExists` falha (L21), o journal é apagado (L23) e o arquivo vira órfão invisível.
2. Aceita como recuperável qualquer arquivo com tamanho > 0 (L22). Um `.m4a` sem `moov` passa nesse teste; `AVAudioPlayer(contentsOf:)` falha e a duração vira `0` (L26). O usuário "salva" uma gravação que não toca.
3. Journal único: só uma gravação ativa por instalação (conflita com R9).
4. Não varre o diretório `OriginalAudio`: arquivos que não estão nem no journal nem no SwiftData nunca são encontrados (só aparecem no total de `storageUsage`).
5. `saveDraft()` (Views.swift L84–L96) faz `try? modelContext.save()` (L92) e chama `engine.markSaved` (L93) incondicionalmente, que apaga o journal. Se o save falhar, o journal some e o áudio fica órfão.
6. "Descartar" na sheet de salvamento (Views.swift L69 → L98–L102 → `RecordingEngine.discard` L136–L140) apaga o áudio **sem confirmação**. Um toque errado depois de uma reunião de 2 h perde tudo. Já a exclusão na biblioteca tem confirmação (Views.swift L160–L164).
7. Recuperação ligada à UI (`RecordView.task`), não ao launch do app (ver R8).

**Reutilizável**: princípio "diário separado do banco" (comentário L4–L5), escrita atômica, fluxo de diálogo de recuperação.

**Substituir/estender (PR #4)**: `RecoveryScanner` com o filesystem como autoridade (ver §5), manifest atômico por sessão, recuperação no launch do app, diferenciação `finalized`/`recovered`/`corrupt`.

**Testes existentes**: nenhum.

### 3.6 `ResourceMonitor` — `Presenca/ResourceMonitor.swift`

**Responsabilidades**: bateria, estado de bateria, `thermalState`, Low Power Mode e espaço livre por polling (`refresh()`, L19–L25); `shouldDeferProcessing` (L27–L29).

**Problemas**
- Não é referenciado por nenhuma view nem serviço (código morto hoje).
- Só polling; não observa `ProcessInfo.thermalStateDidChangeNotification`, `NSProcessInfoPowerStateDidChange` nem `UIDevice.batteryLevelDidChangeNotification`.
- `shouldDeferProcessing` ignora o ajuste "Adiar abaixo de 20% de bateria" (Views.swift L353).
- Liga `isBatteryMonitoringEnabled` no `init` (L15) e nunca desliga.

**Reutilizável**: é a base direta do coletor do **Recording Benchmark Report** (A3): amostrar bateria/thermal/memória numa timeline durante 2 h. Estender no PR #5.

### 3.7 `DeviceCapabilityService` — `Presenca/DeviceCapabilityService.swift`

**Responsabilidades**: `isInputAvailable`, `SpeechTranscriber.isAvailable`, locales suportados/instalados (L36–L42).

**Problemas**: `performanceTier` por `processorCount` (L29–L31), justamente o tipo de heurística que o `ARCHITECTURE.md` diz evitar; `backgroundProcessingAvailable` fixo em `true` (L17, L41); `iCloudAvailable`/`supportsAppleIntelligence` nunca são calculados; uma instância por view (Views.swift L191, L355).

**Reutilizável**: consulta de locales em runtime. Para a captura, só `isInputAvailable` interessa. Fora do caminho crítico.

### 3.8 `AudioErrors` — `Presenca/AudioErrors.swift`

**Responsabilidades**: `RecordingError` (3 casos, L3–L15); `RecordingStoragePolicy.minimumAvailableBytes = 250 MiB` (L17–L23).

**Problemas**
- O mínimo de 250 MiB foi pensado para AAC (~60–115 MB/h). Com segmentos `.caf` em PCM, 2 h custam bem mais: Int16 mono 48 kHz ≈ 345 MB/h; Float32 ≈ 690 MB/h. A política precisa depender do formato e da duração esperada, além de monitorar espaço durante a gravação (hoje só checa no início).
- Faltam erros de domínio para o novo core: `TimelineGapError`, falha de rollover, falha de finalização de segmento, rota inválida, media services reset.

**Reutilizável**: padrão de `LocalizedError` com textos em português; teste existente da política (PresencaTests L40–L43).

### 3.9 Outros pontos que afetam a captura

| # | Problema | Onde |
|---|---|---|
| O1 | `fatalError` se o `ModelContainer` não abrir (migration falhou, schema inválido). O app crasha no launch e **nem a gravação funciona**. A captura não pode depender do banco. | `MyApp.swift` L21–L23 |
| O2 | `ModelContainer(for:)` sem `ModelConfiguration` explícito. O padrão de `cloudKitDatabase` é `.automatic`: no dia em que a capability iCloud/CloudKit for ligada, o SwiftData tenta sincronizar com um schema que tem `.unique` e relações não opcionais, o container falha e cai no `fatalError` (O1). Fixar `cloudKitDatabase: .none` até o PR #26. | `MyApp.swift` L10–L20 |
| O3 | Sheet de salvamento pode ser fechada com swipe: o draft fica pendente até o próximo launch (sem perda, mas confuso). | Views.swift L64–L73 |

## 4. Testes existentes

`PresencaTests/PresencaTests.swift` tem 8 testes (Swift Testing):

| Linha | Teste | Cobre captura? |
|---|---|---|
| L15 | `macFallbackStartsThirtyMinutesLater` | Não |
| L20 | `processingProfilesKeepTheirStoredValues` | Não |
| L26 | `durationFormattingSupportsLongMeetings` | Não (formatação) |
| L31 | `resultKindsPreserveInitialAndRefinedHistory` | Não |
| L36 | `processingScheduleKeepsManualAsAnExplicitChoice` | Não |
| L40 | `recordingStoragePolicyKeepsSafetyMargin` | Parcial (só a constante) |
| L45 | `transcriptSegmentsPreserveEvidenceTiming` | Não (tautológico: lê de volta o que passou no init) |
| L51 | `unavailableSpeechCapabilityFailsWithoutReadingOrSendingAudio` | Não (e retorna cedo quando o Speech está disponível) |

**Gaps**: zero testes de `RecordingEngine`, `RecordingRecoveryManager`, `RecordingFileManager`, `AudioSessionManager`. Nenhum teste de I/O de arquivo, recuperação, troca de container (caminho relativo), atomicidade ou continuidade.

Testes que o Capture Core precisa (PR #2–#5):
- `SegmentWriter` com fonte de buffers sintética (sem microfone): invariante `segment[n].lastSample + 1 == segment[n+1].firstSample`, contagem total de frames igual à soma dos segmentos, `TimelineGapError` quando violado.
- Rollover no limite exato e com buffers que atravessam o limite.
- `RecoveryScanner` com fixtures: casos A (normal), B (segmento fechado, manifest antigo), C (temp incompleto: recupera ou marca `corrupt`), D (sem registro no SwiftData).
- Manifest: escrita atômica, manifest corrompido/ausente, manifest com mais ou menos arquivos que o disco.
- Resolução de caminhos relativos com container-base diferente.
- `AudioSessionInterruptionController` com notificações simuladas (`didBecomeInactive`, `resumptionRecommendation` com `.shouldResume`/`.shouldNotResume`, `mediaServicesWereReset`, route change).

## 5. Estado-alvo e mapeamento para os PRs #2–#5

### Arquitetura-alvo

```text
AVAudioSession (built-in mic por padrão)
      ↓
AVAudioEngine
      ↓
inputNode ── installAudioTap (UM tap contínuo, nunca removido no rollover)
      ↓
AVReadOnlyAudioPCMBuffer (closure @Sendable, fora do MainActor)
      ↓
SegmentWriter (sample counters)
      ├── segment-00001.caf  ── finalize → checksum → rename atômico
      ├── segment-00002.caf
      └── ...
      ↓
Atomic Manifest Writer (manifest.tmp → FileManager.replaceItemAt → manifest.json)
      ↓
AudioTimeline (globalSampleCount, sampleRate, segments[], interruptions[])

AudioSessionInterruptionController ── informa ──► RecordingEngine (não toca em arquivos)
RecoveryScanner (launch do app) ── filesystem > headers > sample metadata > manifest > SwiftData
```

### Formato do segmento

- Gravar segmentos em **`.caf`** (Core Audio Format). O CAF tolera truncamento: com o tamanho do chunk de dados desconhecido/indefinido, o que já foi escrito continua legível depois de um crash. Isso atende o "objetivo posterior" do A2 (recuperar parte do segmento ativo) sem custo extra.
- Conteúdo: PCM Int16 (simples e robusto, mais espaço) ou AAC dentro do CAF (menos espaço). Com PCM, a recuperação do trecho truncado é direta (frames de tamanho fixo). Com AAC no CAF, a tabela de pacotes (`pakt`) também é escrita no fechamento, então a recuperação parcial é **hipótese a validar** com teste de kill no PR #3. Decidir no benchmark (espaço × CPU × recuperabilidade). Ver impacto em `RecordingStoragePolicy` (§3.8).
- **M4A só depois**: na finalização da sessão ou na exportação, nunca como formato do segmento ativo.
- Nota: o `docs/ARCHITECTURE.md` atual (invariante 2) fala em "M4A original criado uma vez". Essa invariante precisa ser revista quando o PR #3 entrar. O ADR-008 registra a mudança; este PR não altera o documento existente.

### Mapeamento

| PR | Parte de | Entrega | Resolve |
|---|---|---|---|
| **#2 AudioEngine Migration** | `AudioSessionManager` | Sessão: remover `.defaultToSpeaker`/`.allowBluetoothHFP` do padrão; `setPreferredInput(builtInMic)`; validar formato efetivo. `AVAudioEngine` com ciclo de vida próprio, um tap contínuo via `installAudioTap`, pipeline de buffers fora do MainActor. Engine único no nível do app (sai do `@State` da view). Metering com taxa reduzida e suspenso em background. | §3.1 1–4, R1 (parcial), R7, R9 |
| **#3 Gapless SegmentWriter** | `RecordingFileManager` | `SegmentWriter` com `currentFile`, `currentSequence`, `currentFrameCount`, `currentStartSample`, `totalSampleCount`, `rollover()`. `RecordingConfiguration.segmentDuration` (benchmark 2/5/10 min, começar com 5). Segmentos `.caf`, temp → flush → close → checksum streaming → rename atômico → `FINALIZED`. Caminhos relativos. Tempo por amostras. `RecordingStoragePolicy` por formato. | R1, R6, §3.4 1–2, 4–5, §3.8 |
| **#4 Atomic Manifest + Recovery** | `RecordingRecoveryManager` | Manifest atômico por sessão; `RecoveryScanner` no launch do app (não na view); reconstrução da `AudioTimeline` a partir do disco; casos A–D; estados `writing/finalized/recovered/corrupt`; registro de `AudioInterruption`. `AudioSessionInterruptionController` separado: `didBecomeInactive`, `resumptionRecommendation`, route change, `mediaServicesWereReset`; na interrupção fecha o segmento e, com `.shouldResume`, abre segmento novo automaticamente. `saveDraft` só limpa o journal depois de save bem-sucedido; "Descartar" com confirmação; captura independente do `ModelContainer` (sem `fatalError`). | R2, R3, R4, R5, R8, R10, §3.5 1–7, O1 |
| **#5 Capture Benchmark Suite** | `ResourceMonitor` | Coletor de timeline (bateria, thermal, CPU, memória, tamanho de arquivo, interrupções) e geração do Recording Benchmark Report por build. Testes: gaps no rollover, 2 h com tela bloqueada, crash provocado, ligação aceita/rejeitada, FaceTime/VoIP, alarme, Siri, troca de rota. | Gate A (A1–A4) |

Antes do PR #4 (interrupções), registrar no plano do PR:

```text
Current SDK:              iOS 27.0 (Xcode 27.0, 27A266a)
Current deployment target: iOS 27.0
API availability:          didBecomeInactiveNotification / resumptionRecommendationNotification: iOS 27.0+
Deprecated APIs:           interruptionNotification, InterruptionType(Key), InterruptionOptions.shouldResume
Replacement APIs:          AVAudioSession.ResumptionContext.recommendation (.shouldResume / .shouldNotResume),
                           AVAudioSession.DeactivationContext (deactivationContextKey)
Status:                    beta na documentação web; revalidar contra o SDK final e em device real
```

## 6. Gaps em relação ao roadmap revisado (resumo)

| Requisito do roadmap | Estado atual |
|---|---|
| AVAudioEngine com um tap contínuo | Ausente (AVAudioRecorder) |
| Gravação segmentada gapless | Ausente (arquivo monolítico) |
| Tempo em amostras / invariante de continuidade | Ausente (relógio de parede) |
| Segmento tolerante a crash | Ausente (M4A sem `moov` até o stop) |
| Manifest atômico | Ausente (journal único com URL absoluta; escrita `.atomic` já existe e é reaproveitável) |
| Filesystem como autoridade de recuperação | Ausente (journal é a única fonte; não varre diretório) |
| Retomada automática por recomendação do sistema | Ausente |
| Media services reset | Ausente |
| Microfone embutido como padrão | Ausente (`.allowBluetoothHFP`) |
| Captura independente do banco | Ausente (`fatalError`) |
| Engine único por processo | Ausente (`@State` por view, multi-scene ligado) |
| `RecordingSession`, `AudioSegment`, `AudioInterruption`, `AudioTimeline` | Ausentes |
| Benchmark de 2 h com relatório | Ausente (`ResourceMonitor` existe, não usado) |
| Testes de captura e recuperação | Ausentes |
