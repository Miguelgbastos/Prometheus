# Capture Current-State Audit

Data: 06 de outubro de 2026

## Escopo e decisão

O projeto existente permanece como ponto de partida. As camadas acima da
captura ficam congeladas até o Gate A: SwiftData, UI de produto, transcrição,
diarização, Foundation Models, CloudKit, webhooks e StoreKit não receberão
expansões nesta fase.

## Inventário atual

| Arquivo | Responsabilidade atual | Decisão |
|---|---|---|
| `RecordingEngine.swift` | Permissão, `AVAudioEngine`, tap único, pausa, retomada, timer e estados da captura | Migração concluída; continuar somente com hardening e benchmarks do Gate A. |
| `AudioSessionManager.swift` | Categoria/ativação da sessão | Reutilizar e separar o futuro controlador de interrupções. |
| `RecordingFileManager.swift` | Diretório de sessão, nomes de segmentos, checksum e uso de disco | Reutilizado pelo core segmentado. |
| `SegmentWriter.swift` | Um writer CAF por sessão, rollover entre buffers e contadores em amostras | Fecha em `.tmp`, faz fsync e promove para o nome final atomicamente. |
| `RecordingRecoveryManager.swift` | Diário JSON de recuperação + reparo de manifesto | Reutilizado com `RecoveryScanner`; ainda não reconstrói o índice SwiftData. |
| `RecoveryScanner.swift` | Valida CAFs, reconstitui timeline e promove temporários legíveis | Mantém temporários ilegíveis como evidência marcada de corrompida; não os apaga nem sobrescreve o original. |
| `AudioErrors.swift` | Espaço e erros de captura | Reutilizar e adicionar erros de timeline/segmento. |
| `ResourceMonitor.swift` | Bateria, térmica, disco, memória residente e CPU do processo | Amostrado pelo benchmark, nunca pelo callback de áudio. |
| `Views.swift` | Controles de gravar/pausar/parar e UI de produto | Congelar exceto status/debug de captura. |

## Dependências

- AVFAudio / AVFoundation: captura e sessão.
- SwiftData: índice da biblioteca, não autoridade de recuperação.
- FileManager + CryptoKit: persistência e integridade local.
- Speech: já existe provider, mas fica congelado até Gate A e Gate B.

## Reutilizável

- Configuração de `AVAudioSession` e verificação de espaço.
- Diretório de Application Support e checksum de conteúdo fechado.
- Ação explícita do usuário para salvar/descartar.
- UI de status, timer e recuperação.

## Deve ser substituído

1. O playback legado ainda não reproduz uma timeline de múltiplos CAFs; fica
   propositalmente fora deste gate.
2. A reconstrução de um registro SwiftData ausente ainda está congelada até a
   validação de captura; o filesystem já é a autoridade de recovery.
3. O checksum criptográfico por segmento precisa ser agendado fora do callback
   de áudio para não introduzir I/O pesado no rollover.
4. Os testes de duração longa, lock screen, chamada, rota e temperatura ainda
   exigem device físico e um relatório de benchmark do Gate A.

## Testes existentes

Os testes cobrem políticas puras, continuidade de timeline, rejeição de gaps,
manifest atômico, rollover entre buffers, recovery sem manifest e promoção de
CAF temporário legível. A validação manual no simulador confirmou
start/pause/resume/stop e recuperação após encerramento abrupto. Ainda não há
benchmark de 2 h, lock screen, rota ou ligação em device físico.

## Gaps do Gate A

- `CaptureBenchmarkRecorder` já persiste baseline local quando o app é lançado
  com `-captureBenchmark`, inclusive memória residente e CPU do processo; faltam as execuções reproduzíveis de 2/5/10 minutos
  e 2 horas em hardware físico.
- Relatório reproduzível de benchmark, incluindo lock screen, interrupções,
  rota, bateria e temperatura em device físico.
- Reconstrução do índice local depois de recovery, somente quando o Gate A
  permitir retomar trabalho de persistência.

## Invariante a partir desta migração

**Filesystem is the recovery authority for captured audio.** O manifest e o
SwiftData são índices reconstruíveis; segmentos válidos em disco prevalecem.
