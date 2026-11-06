# ADR-009 — Captura AAC vigente e limites do plano de Capture Core

Data: 05/11/2026. Status: registro da decisão de produto vigente; nenhuma
migração do capturador autorizada por este documento.

## Base da decisão

O objetivo anexado conserva GOV-02: registrar AAC/M4A com AVAudioRecorder e
suas partes de retomada, reconciliar ADR-008 e evitar migração automática do
capturador aceito. O anexo de Capture Core descreve a arquitetura proposta
anteriormente de AVAudioEngine/CAF, continuidade medida em amostras e gates.
O próprio checklist atual mantém os Gates A/B aceitos e os testes dispensados
fora dos bloqueios. Este registro distingue esses estados sem apagar o histórico.

## Implementação observada

- `RecordingEngine` usa `M4AContinuationRecorder` no caminho vigente. O código
  registra a ocorrência histórica de amostras zeradas no caminho AVAudioEngine;
  essa anotação não é um novo diagnóstico nem prova de falha em todo aparelho.
- `M4AContinuationRecorder` usa AVAudioRecorder por trás de `M4ARecordingDevice`.
  Mantém uma sessão lógica e partes AAC com caminhos únicos; um writer fechado
  não é reaberto para continuar a gravação.
- `aac-continuation.json` registra partes e eventos; sua escrita usa `.atomic`.
  Partes confirmadas ausentes ou caminhos inseguros são recusados na leitura.
- `RecordingEngine` finaliza uma sessão de partes por `M4AContinuationAssembly`.
  Áudio fechado não deve ser sobrescrito por processamento ou revisão.
- `AudioEngineSegmentedCapture`, `SegmentWriter`, `AudioTimeline` e recuperação
  segmentada existem como caminho separado; sua existência não significa que
  a captura de produto execute um tap contínuo com rollover sem perda.

## Decisão e consequências

1. Preservar a captura AAC e os arquivos existentes enquanto se estabiliza a
   beta; não alternar backends nem converter a biblioteca silenciosamente.
2. Este caminho não certifica a invariante de zero frames perdidos do tap
   contínuo entre segmentos. Interrupções podem conter períodos sem captura;
   retomada de sessão não equivale a gravação durante uma ligação.
3. A promessa de recuperação limita-se aos arquivos válidos efetivamente
   capturados. Manifest e SwiftData não provam que bytes inexistentes existam.
4. O desenho AVAudioEngine/CAF do ADR-008 permanece referência para uma futura
   revisão com evidência. Não é uma descrição da beta atual nem autorização
   para substituir automaticamente seu capturador.
5. Gates aceitos não são transformados em testes físicos executados. Revisões
   de disponibilidade de APIs devem conferir o SDK instalado antes de mudar
   interrupções; afirmações sobre APIs beta do anexo não são prova suficiente.
6. Uma eventual migração exige comparação de captura audível, interrupções,
   recuperação, recursos e continuidade, preservando compatibilidade e retorno
   ao caminho anterior. Não se altera o app por esta decisão documental.

## Evidência e pendências

Fontes inspecionadas: `Presenca/RecordingEngine.swift`,
`Presenca/M4AContinuationRecorder.swift` e ADR-008. Não foram executados novos
ensaios físicos nem alterados áudios. GOV-01 continua aberto para atualizar o
restante da arquitetura, incluindo as descrições antigas de nuvem e Mac;
CAP-02/04/06 conservam seus critérios de validação de comportamento.
