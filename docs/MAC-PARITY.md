# Paridade funcional — iPhone, iPad e Mac

Estado conferido no código em 05/11/2026. O iPad usa o target iOS, com biblioteca
adaptativa; o Mac tem executável nativo e contratos compartilhados no mesmo
repositório. O [mapeamento anterior](MAC-PARITY-HISTORY-2026-11-05.md) é histórico.

## Matriz vigente

| Função | iPhone/iPad | Mac | Limite ou pendência |
|---|---|---|---|
| Gravar/pausar/retomar/parar e salvar | RecordingEngine e partes AAC | MacRecordingController e store de captura | CAP-02/04: interrupções e recuperação reais |
| Captura de áudio de outros apps | Não há captura geral de chamadas/Meet por este app | Modo online ScreenCaptureKit, áudio Mac e microfone | CAP-03: conferir fontes/rotas em reunião real |
| Timer/medidor | Implementados | Implementados | Presença de medidor não certifica áudio válido |
| Áudio e dados locais | SwiftData + arquivos privados | Cache/arquivos/checkpoints no sandbox | Nenhuma biblioteca exige backend próprio |
| Recuperação de captura | Diário/partes e recuperação local | Inspeção, retry, cópia de diagnóstico e arquivamento reversível de vazias | CAP-01/04: confirmação física pendente |
| Reprodução/posição/saltos | Implementados | Implementados | Original não é substituído pela reprodução |
| Biblioteca/busca/detalhe | Interface adaptativa do target iOS | Biblioteca/sidebar e painéis nativos | UX-01/02: acessibilidade/escala; busca semântica futura |
| Importar áudio externo | Seletor de arquivos e revisão | Importação local e revisão | PORT-03: formatos/provedores reais |
| Transcrição local | Apple Speech; reconhecimento no aparelho exigido | SpeechAnalyzer/SpeechTranscriber | Assets/idioma/modelo podem estar indisponíveis |
| Separação de vozes | FluidAudio compartilhado | Mesmo provedor com bridge Mac | ML-01 a 05: medir mistura/identidade; nomes manuais |
| Correções de falantes | Revisão por versão | Mesclar/separar/atribuir/desfazer por versão | Não treina reconhecimento entre reuniões |
| Resumo/decisões/sugestões | Foundation Models local | Mesmo modelo do sistema, também no refinamento | AI-01 a 07: cobertura/qualidade/recursos |
| Processamento preferir Mac | Pedido, recepção e fallback inicial | STT + enriquecimento automático com claims | Agenda/recursos/captura têm prioridade; DEV-03 físico |
| Versões e leitura | Política automática de versão Mac válida quando preferida | Mesma política e contratos locais de leitura | Não obrigar escolha manual a cada abertura |
| Títulos/notas | Edição local e merge CloudKit por campo | Edição/cache e mesmo protocolo | SYNC-03: conflito físico pendente |
| Sync de biblioteca/áudio/resultados | Envio/recepção CloudKit privado | Envio/recepção e confirmação remota da publicação | SYNC-01/04: aparelho real, conta/ambiente/retry |
| Exclusões | Diário durável, tombstone e retry | Mesmo princípio e limpeza limitada de envios tardios | SYNC-02 físico; não inferir exclusão de catálogo vazio |
| Backup/exportação/restauração | Fluxos portáteis locais | Fluxos portáteis e transferência ao telefone | PORT/SYNC-09: ida e volta real |
| Fontes extras e histórico restaurado | Recepção do snapshot suportado | Backup/restauração suportam fontes no contrato atual | SYNC-05/06: fontes em captura normal e atualizações contínuas |
| Lembretes e Calendário | Revisar e confirmar; fluxo nativo/EventKit | Revisar e confirmar; EventKit | INT-01/02: criação real/commit incerto |
| Prevenção de duplicação em apps Apple | Recibos locais + coordenação CloudKit por item | Mesmo contrato de coordenação + recibos locais | Sem transação atômica CloudKit–EventKit |
| Atalhos/App Intents | Controles da sessão | Iniciar/pausar/retomar/parar e salvar | INT-03: Siri/estado/autorização reais |
| Live Activity/Dynamic Island | Superfície do iPhone | Não se aplica | INT-04: validação física após mudanças |
| Ajustes/permissões/privacidade | Central e controles existentes | Janela Ajustes e controles parciais | PRIV-01 a 06: completar paridade e armazenamento |
| Widgets/StoreKit/webhooks/BYOAI | Pendentes conforme escopo | Pendentes conforme escopo | PAY/HOOK/ADV; não implementados nesta revisão |
| Apple Watch | Suspenso | Suspenso | Fora dos marcos ativos por prazo indeterminado |

## Permissões e criação nos apps Apple

O Mac usa acesso de escrita para eventos e autorização de Lembretes. O
telefone tem seu fluxo nativo/editor e autorização própria. A sugestão é
revisada antes da criação; o app não envia áudio/transcrição para o item.
Reservas por chave de item e recibos protegem retentativas, mas não provam
uma transação única entre iCloud e EventKit. Resultado incerto exige
conferência humana. Excluir a reunião não apaga o compromisso já criado.

## Fontes e evidência

[Captura iOS](../Presenca/RecordingEngine.swift),
[captura Mac](../PrometheusMac/MacRecordingController.swift),
[áudio online](../PrometheusMac/MacOnlineRecording.swift),
[worker Mac](../PrometheusMac/MacAutomaticProcessing.swift),
[coordenação de criação](../Presenca/CloudOrganizerCreation.swift),
[serviço EventKit Mac](../PrometheusMac/MacOrganizerIntegration.swift).

[TESTING](TESTING.md) registra verificações por entrega. Mac 1.0 (9) está
confirmado no grupo interno, iPhone/iPad na 1.0 (6), conforme
[registro](../Release/STATUS-2026-11-05.md). Código, testes sintéticos e renders
não comprovam sincronização, EventKit ou microfone reais. Este mapeamento não
executou esses ensaios nem acessou gravações pessoais.
