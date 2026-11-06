# Arquitetura vigente — Prometheus

Consolidada em 05/11/2026 a partir do código. Estado distribuído e limites em
[STATUS-2026-11-05](../Release/STATUS-2026-11-05.md); pendências no
[checklist operacional](ROADMAP-TASKS-2026-11-04.md).

## Invariantes

1. Captura tem prioridade e é isolada dos workloads de processamento.
2. Áudios/fontes fechados são imutáveis. Análises, revisões e cópias de
   processamento não sobrescrevem os originais.
3. O filesystem validado é autoridade de recuperação; manifest e SwiftData
   são índices. Metadados não provam a existência de áudio nunca capturado.
4. Sem conta ou backend próprios. A sincronização autorizada pode enviar
   automaticamente conteúdo e áudio ao CloudKit privado da conta Apple.
5. Resultados identificam sua origem e versão. Refinamento não elimina o
   inicial; referências obsoletas não autorizam adoção silenciosa.
6. Sugestões são dados. Criar Lembretes/eventos exige revisão e confirmação.
7. Exclusão é uma intenção durável, nunca inferida de catálogo vazio ou erro
   de rede. Tombstones vencem uploads e resultados tardios.

## Captura

No iPhone/iPad, `RecordingEngine` usa `M4AContinuationRecorder` com
AVAudioRecorder, uma sessão lógica e partes AAC de retomada. Não é um único
arquivo que se reabre depois de interrupção. O manifesto precede a criação
cada parte e a finalização reúne o material preservado. Limites e decisão em
[ADR-009](adr/ADR-009-captura-vigente-aac.md). O caminho separado de
AVAudioEngine/CAF existe, mas não é certificado como backend vigente nem
como continuidade de zero frames por sua mera presença no projeto.

No Mac, `MacRecordingController` e `MacLocalRecordingStore` coordenam a
captura local. O modo online usa `MacOnlineRecording`/ScreenCaptureKit para
microfone e áudio do Mac, preserva fontes em MOV e produz AAC para o pipeline.
A opção de microfone isolado permanece. Isso não comprova captura física de
Meet/Zoom em todas as rotas; CAP-03 continua pendente.

Recuperação no Mac permite inspecionar, tentar recuperar, exportar e arquivar
reversivelmente avisos de sessões vazias. Não há promessa de gravação com o
processo encerrado nem de recuperar bytes que nunca foram capturados.

## Persistência e processamento

| Camada | iPhone/iPad | Mac |
|---|---|---|
| Biblioteca | SwiftData local, aberto por `LocalLibraryBootstrap` | Cache local e stores/checkpoints no sandbox |
| Áudio | Arquivos privados e partes de captura | Captures/Imported e fontes locais |
| Jobs/resultados | `ProcessingJob`/`ProcessingResult`, initial/refined/reprocess | Checkpoints locais e contratos de resultado CloudKit |
| Transcrição | Apple Speech; padrão exige reconhecimento no aparelho | SpeechAnalyzer/SpeechTranscriber |
| Vozes | Provedor FluidAudio compartilhado | Mesmo provedor, adaptado por `MacDiarizationBridge` |
| Análise | Foundation Models local | Foundation Models local, incluindo refinamento |
| Revisão | Metadados por versão | Camada reversível vinculada à inferência |

Perfis efficient/balanced/quality são políticas, não três LLMs. A identidade
acústica precisa continuar entre janelas da mesma reunião; não há aprendizado
nominal entre reuniões ou treinamento automático com correções. Implementação
e limites em [MACHINE-LEARNING](MACHINE-LEARNING-2026-11-04.md).

## CloudKit e coordenação

O app usa contratos próprios no banco privado CloudKit; não depende de
replicação automática do banco SwiftData. `CloudRecordingSyncCoordinator`
coordena o telefone e `CloudLibraryViewModel`/`CloudRecordingImporter`, o Mac.

Publicação exige pai, metadados de artefatos e catálogo. Recibo local antigo
não prova presença na conta/ambiente atuais. O Mac verifica o destino e salva
recibo vinculado a conta/container/ambiente; exclusão terminal interrompe envio.

`CloudAutomaticProcessingStore` oferece claims CAS com owner/token e lease;
`MacAutomaticProcessingCoordinator` executa STT e enriquecimento separados.
A espera inicial respeita fallback de 30 minutos; refinamento posterior tem
claim próprio. Captura, agenda, recursos, perda de posse e exclusão limitam o
trabalho. Não há garantia de execução exatamente uma vez, de push instantâneo
ou de inferência com o app Mac encerrado.

Preferir Mac orienta a leitura principal automaticamente quando há versão
válida do Mac; manter versões separadas não obriga a escolher manualmente em
cada abertura. Fora dessa política, escolhas locais e sua validade são
tratadas por `MeetingVersionSelection` e pelos contratos de leitura do Mac.

Título/notas usam merge por campo e revisão explícita de conflito. Exclusão
usa diário local e tombstone no pai, com limpeza/retry de derivados tardios.
Fontes adicionais de capturas normais e atualização contínua de históricos
restaurados ainda são lacunas: SYNC-05/06.

## Integrações e limites

EventKit é separado da análise. Reservas/recibos locais e coordenação CloudKit
por item reduzem duplicação; não existe transação atômica CloudKit–EventKit.
Resultado externo incerto exige conferência, não retry cego.

Live Activities pertencem ao iPhone. App Intents/Atalhos usam a sessão atual,
com autenticação/estado apropriados. Importação, exportação e backup são
operações explícitas; restauração pode seguir a sincronização autorizada.

Apple Watch suspenso. Webhooks, StoreKit, RAG e providers alternativos não
estão implementados por esta consolidação. O restante das lacunas está no
checklist; testes sintéticos não encerram os itens de validação física.

## Fontes principais

[Captura iPhone](../Presenca/RecordingEngine.swift),
[partes AAC](../Presenca/M4AContinuationRecorder.swift),
[captura Mac](../PrometheusMac/MacRecordingController.swift),
[fontes online](../PrometheusMac/MacOnlineRecording.swift),
[coordenação iPhone](../Presenca/CloudRecordingSync.swift),
[coordenação Mac](../PrometheusMac/CloudRecordingImport.swift),
[claims](../Presenca/CloudAutomaticProcessing.swift),
[worker Mac](../PrometheusMac/MacAutomaticProcessing.swift),
[recibos de criação](../Presenca/CloudOrganizerCreation.swift).
