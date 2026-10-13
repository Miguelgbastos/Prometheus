# Arquitetura

## Invariantes

1. A captura de áudio é isolada do processamento.
2. O áudio capturado é um arquivo AAC/M4A imutável; nenhum processador
   reencoda ou sobrescreve o original fechado.
3. Não há conta, servidor, telemetria de conteúdo ou storage da empresa.
4. Saída de dados será sempre uma ação explícita do usuário.
5. Resultados de processamento são versionados; um refinamento não elimina o resultado inicial.

## Capture Core atual

```text
AVAudioSession → AVAudioRecorder
                     ↓
            AAC em arquivo .m4a contínuo
                     ↓
        Recovery journal + arquivo original imutável
```

## Limites de responsabilidade

- `RecordingEngine`: caminho de produto atual; configura uma única captura
  AAC/M4A, protege a sessão em segundo plano e preserva o diário até o save.
- `CaptureBenchmarkRecorder`: ativado apenas com `-captureBenchmark`; mede a
  mesma captura M4A usada pelo produto e não toca no conteúdo da biblioteca.
- `SegmentWriter` e `RecoveryScanner`: infraestrutura experimental de uma
  futura captura segmentada; não recebem o áudio das gravações do produto.
- `ProcessingCoordinator`: criação persistente de jobs e fallback de política.
- `ProcessingContracts`: contratos para implementações Apple e futuras implementações locais no Mac.
- `DeviceCapabilityService` e `ResourceMonitor`: fontes de capacidade e estado do aparelho; não assumem suporte pelo nome do modelo.

## Autoridade de recuperação

**Filesystem is the recovery authority for captured audio.** Arquivos
existentes e válidos vencem o manifest e o SwiftData. O manifest é escrito em
arquivo temporário e substituído atomicamente.

## Processamento futuro

`ProcessingJob` representa `initial`, `refinement` e `reprocess`. O estado
`waitingForMac` passa a `queued` depois da política de 30 minutos, mas nenhum
dispositivo remoto é coordenado neste MVP. CloudKit, BGProcessingTask e
SpeechTranscriber só serão habilitados em entregas próprias, depois de testes
de confiabilidade da captura.
