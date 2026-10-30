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
- `CloudRecordingTransport` no iPhone: envia envelope versionado e artefatos
  imutáveis ao banco privado do CloudKit, sem substituir a biblioteca local.
- `CloudRecordingImporter` no Mac: lista envelopes privados e baixa uma cópia
  local somente quando a pessoa solicita. Ele também pode publicar, por ação
  explícita, um resultado refinado pelo Foundation Models local. Esse resultado
  referencia a versão exata da transcrição de origem; o iPhone só o aplica se
  ela ainda for a versão atual. A edição de falantes no Mac é limitada a nomes
  de grupos existentes e usa a mesma proteção de versão; ela não pode alterar
  trechos, grupos ou o áudio.
- `DeviceCapabilityService` e `ResourceMonitor`: fontes de capacidade e estado do aparelho; não assumem suporte pelo nome do modelo.
- `AppleOrganizerService`: integração EventKit iniciada por gesto explícito;
  grava um lote já revisado de Lembretes com título/data escolhidos e entrega
  cada compromisso selecionado ao editor nativo do Calendário. Não lê eventos
  nem recebe áudio ou transcrição.

## Autoridade de recuperação

**Filesystem is the recovery authority for captured audio.** Arquivos
existentes e válidos vencem o manifest e o SwiftData. O manifest é escrito em
arquivo temporário e substituído atomicamente.

## Processamento futuro

`ProcessingJob` representa `initial`, `refinement` e `reprocess`. O estado
`waitingForMac` passa a `queued` depois da política de 30 minutos. O transporte
pelo CloudKit privado já entrega iPhone → Mac e aceita de volta um refinamento
explícito de análise, protegido pelo identificador da transcrição. Ainda não há
claim distribuído de jobs, transcrição ou diarização no Mac; esses passos, além
de BGProcessingTask e SpeechTranscriber no Mac, continuam em entregas próprias.
