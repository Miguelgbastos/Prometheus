# Capture Core Migration

## Objetivo

Migrar a captura de produção para `AVAudioEngine` com um único tap contínuo,
segmentos CAF gapless e recuperação que prioriza arquivos existentes. O caminho
M4A atual permanece como fallback até o teste físico demonstrar áudio válido.

## Arquivos afetados

| Arquivo | Responsabilidade |
|---|---|
| `RecordingEngine.swift` | Orquestração de permissões, sessão, interrupções e escolha temporária de backend. |
| `AudioEngineSegmentedCapture.swift` | Ciclo de vida do motor, tap único, fechamento e manifesto final. |
| `SegmentWriter.swift` | Rollover por contagem de amostras; nunca para motor ou tap. |
| `RecordingFileManager.swift` | Diretório estável da sessão segmentada. |
| `RecordingRecoveryManager.swift` | Reconstrói a timeline a partir dos arquivos após uma interrupção. |

## Protocolos e persistência

Nenhum modelo SwiftData muda nesta primeira fatia. O novo core produz somente
uma timeline e um manifesto recuperáveis; a adaptação para `RecordingDraft`,
player e biblioteca ocorrerá depois do benchmark de áudio não silencioso.

## Concorrência e privacidade

O callback do tap escreve apenas PCM no `SegmentWriter`. Escritas de manifesto
são serializadas fora do callback. Não há rede, transcrição, diarização, IA ou
conteúdo de reunião nos diagnósticos.

## Testes necessários antes de promover o backend

1. Áudio falado não silencioso em iPhone físico.
2. Rollover sem gap entre segmentos.
3. Pausa, retomada, bloqueio de tela e background.
4. Interrupção de ligação, mudança de rota e encerramento inesperado.
5. Recovery a partir de arquivos sem manifesto atualizado.

## Riscos

O tap experimental anterior entregou amostras zeradas neste aparelho. Por isso
o novo core é opt-in até ser validado no hardware e não substitui o gravador
M4A atual por suposição.

## Evidência física inicial

- 16 de outubro de 2026 — piloto do modo `-audioEngineCapture` no iPhone:
  sessão de 32,7 segundos, um CAF mono Float32 de 48 kHz e 6.282.496 bytes.
  O manifesto finalizado declarou 1.569.600 amostras contínuas, do índice 0 ao
  1.569.599, sem interrupções. Amostras em dois pontos internos continham
  valores não nulos, descartando silêncio digital. Esta é apenas a validação
  inicial de captura; rollover, background, bloqueio, interrupções e recovery
  longo continuam requisitos para promover esse backend.
