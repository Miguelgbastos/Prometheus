# Roadmap de tarefas pendentes — Prometheus

Última atualização: 12/11/2026.

Estado atual: 78 tarefas detalhadas, 7 concluídas (GOV-01/02/03, REL-02, AI-03/05 e SYNC-07) e 71 abertas.

Levantamento inicial conferido no código e nas entregas até 04/11/2026;
avanços posteriores são datados nas respectivas tarefas. Este documento é o
índice operacional das pendências; o ROADMAP.md e a sequência de 03/11 mantêm
registros históricos que não devem ser interpretados como o estado atual.

## Objetivo do produto

Entregar o Prometheus para iPhone, iPad e Mac como um gravador de reuniões
Apple-native, local-first e focado em privacidade: preservar o áudio original,
transcrever e separar falantes no aparelho, gerar resumos e sugestões apoiados
na transcrição e permitir criar Lembretes/eventos após revisão da pessoa.
Sincronizar a biblioteca pelo iCloud privado e aproveitar o Mac para
processamento/refinamento, sem backend ou conta próprios obrigatórios.

## Objetivo do próximo ciclo

Consolidar a beta entregue: confirmar a integridade da biblioteca entre
aparelhos, tornar a fonte rastreável e melhorar a qualidade de falantes e
ações sugeridas com avaliação reproduzível.

## Checklist dos próximos cinco passos

Este resumo aponta para as tarefas detalhadas abaixo; não acrescenta cinco
novas tarefas ao total de 78. Cada item permanece aberto até cumprir os
critérios das tarefas correspondentes.

- [ ] **1. Confirmar sincronização real — SYNC-01.** Atualizar o Mac para
  1.0 (9) pelo TestFlight e conferir recebimento dos áudios no iPhone.
  Objetivo: comprovar que a mesma reunião chega íntegra, reproduz corretamente
  e não é duplicada ao atualizar/reabrir a biblioteca.
- [ ] **2. Validar exclusões — SYNC-02.** Usar gravações de teste nos dois
  sentidos, incluindo aparelho offline e posterior reconexão.
  Objetivo: garantir que a exclusão se propague sem ressuscitar a reunião ou
  afetar outras gravações. Os testes sintéticos já aprovados não encerram
  esta confirmação em aparelhos reais.
- [ ] **3. Atualizar GitHub e documentação — GOV-01/02 e REL-01.** Publicar
  as correções entregues e reconciliar documentos antigos com a captura atual.
  Objetivo: permitir rastrear cada versão distribuída até sua fonte e suas
  decisões técnicas, preservando os arquivos originais e o capturador aceito.
- [ ] **4. Melhorar identificação de falantes — ML-01 a ML-05.** Preparar
  referência humana independente, medir os erros e ajustar agrupamento,
  continuidade entre trechos e alinhamento com o texto.
  Objetivo: reduzir a mistura de interlocutores com ganho demonstrável,
  mantendo os nomes manuais e a quantidade de vozes estimada automaticamente.
- [ ] **5. Refinar resumos e sugestões — AI-01/02/04.** Revisar cobertura,
  responsáveis, datas, compromissos alterados/cancelados e evidências.
  Objetivo: produzir sugestões sustentadas pela reunião e prontas para
  revisão antes da criação no Calendário/Lembretes.

## Escopo e decisões vigentes

- Plataformas ativas: iPhone, iPad e Mac, no mesmo repositório/projeto, com
  executáveis e integrações específicos de plataforma.
- **Apple Watch: suspenso por tempo indeterminado por decisão do produto.**
  Sem implementação, prazo ou dependência nos marcos ativos. Retomada somente
  por nova decisão explícita do produto.
- Gates A e B aceitos pelo produto. Os testes longos anteriormente dispensados
  não voltam como bloqueios. Ensaios abaixo verificam funcionalidades novas,
  incidentes ou qualidade ainda não medida; não inventam evidência histórica.
- Já existem captura, transcrição, vozes, análise, políticas, fallback de 30
  minutos, refinamento no Mac, Live Activities, busca, importação, exportação,
  backup/restauração, CloudKit e integração Calendário/Lembretes.
- Últimas entregas confirmadas: iPhone/iPad 1.0 (6) e Mac 1.0 (9) no TestFlight
  interno. Disponibilidade não comprova instalação nem validação dos áudios reais.
- Sem backend/conta próprios, aprendizado remoto com reuniões ou ativação de
  integrações externas por este planejamento.

## Como executar e encerrar tarefas

Por orientação do produto em 05/11/2026, ao finalizar cada entrega:

- Atualizar este checklist, preservando abertas as validações não executadas.
- Informar o que foi concluído, a evidência e a versão efetivamente entregue.
- Enviar na resposta as tarefas abertas atualizadas, com as prioridades
  imediatas e o link para a lista completa. Não depender apenas da mensagem
  de upload concluído para declarar disponibilidade no TestFlight.

P0 = estabilizar a beta e medir os problemas principais; P1 = fechar a V1;
P2 = expansão posterior. Uma caixa aberta não significa que a funcionalidade
inteira esteja ausente: o verbo distingue implementar, revisar e validar.

Cada tarefa exige evidência adequada: código e teste para implementação;
resultado reproduzível para validação; decisão registrada para produto.
Percentuais de conclusão e metas de acurácia não são inventados. Não acessar
ou usar gravações privadas em avaliação/treinamento sem escopo autorizado.

## A. Governança e arquitetura — P0

- [x] **GOV-01 — Consolidar a documentação atual.** Revisar ROADMAP, ARCHITECTURE, DATA-FLOW, PRIVACY, MAC-PARITY e TESTING, separando estado atual de histórico. Aceite: não afirmar que IA/claims/refinamento estão ausentes quando já existem; links para a implementação e evidência mais recente. Concluída documentalmente em 05/11: ARCHITECTURE, DATA-FLOW, PRIVACY e MAC-PARITY consolidados; ROADMAP e TESTING ligados às evidências atuais. Textos superados preservados em arquivos HISTORY identificados.
- [x] **GOV-02 — Formalizar o desvio do Capture Core em ADR.** Registrar a decisão vigente de AAC/M4A com AVAudioRecorder no iPhone, suas partes de retomada e limites; reconciliar o ADR-008 que previa tap contínuo/CAF. Aceite: nenhuma migração automática do capturador já aceito; documentos deixam claro o que é produto e o que é experimental. Concluída documentalmente em 05/11: [ADR-009](adr/ADR-009-captura-vigente-aac.md), com referência no ADR-008; nenhum teste físico novo alegado.
- [x] **GOV-03 — Atualizar a matriz de paridade.** Mapear iPhone/iPad/Mac por função, armazenamento, processamento e permissões. Aceite: lacunas reais identificadas, recursos exclusivos de plataforma explicados e Watch marcado como suspenso. Concluída documentalmente em 05/11: [matriz vigente](MAC-PARITY.md) cobre iPhone/iPad/Mac, armazenamento, processamento, permissões e lacunas; sem certificar ensaios físicos.
- [ ] **GOV-04 — Revisar modularização e contratos duplicados.** Identificar contratos compartilhados que podem divergir e separar captura, processamento, nuvem e apresentação onde houver benefício concreto. Aceite: mudanças graduais com compatibilidade e testes, sem reescrever o projeto por estética arquitetural.

## B. Captura, recuperação e execução — P0

- [ ] **CAP-01 — Validar o arquivamento de sessão vazia no build Mac (8).** Arquivar o registro, reabrir, consultar arquivados e restaurar o aviso. Aceite: aviso dispensado de forma durável, arquivos preservados e nenhuma sessão com áudio ocultada.
- [ ] **CAP-02 — Conferir interrupção/retomada na versão atual do iPhone.** Usar amostra descartável com chamada recebida/recusada, retorno ao app e mudança de rota. Aceite: mesma reunião, duração e partes coerentes; nenhum início duplicado ou áudio anterior sobrescrito.
- [ ] **CAP-03 — Validar captura online real no Mac.** Conferir microfone e áudio remoto em Meet, com fones e mudança de entrada. Aceite: ambas as fontes audíveis/alinhadas; pausa/retomada e encerramento corretos. Não identificar pessoas apenas pelo canal.
- [ ] **CAP-04 — Revisar falhas de finalização e recuperação.** Cobrir processo encerrado, diário/metadados incompletos e falha de persistência. Aceite: recuperação possível demonstrada por cenário e perdas/limites declarados; não prometer recuperar bytes nunca gravados.

  Avanço em 12/11: rascunho pendente até salvar, retry explícito, consulta
  idempotente sem ocultar erros, resolução de caminhos legados e diagnóstico
  técnico local limitado. Oito regressões sintéticas aprovadas e app/testes
  iOS arm64 compilados. A reprodução física e encerramento em captura ativa
  continuam pendentes; tarefa não encerrada.
  [Entrega e limites](CAPTURE-SAVE-RECOVERY-2026-11-12.md).
- [ ] **CAP-05 — Conferir limites operacionais de captura/importação.** Exercitar pouco espaço, entrada indisponível, permissão revogada e fonte remota ausente. Aceite: erro útil, originais preservados e nenhum falso sucesso ou fallback silencioso.
- [ ] **CAP-06 — Validar retomada das etapas de IA.** Interromper e reabrir transcrição/diarização/análise depois dos checkpoints. Aceite: somente trabalho pendente é retomado; cancelamento, silêncio e falha de modelo permanecem estados distintos, sem indicador parado indefinidamente.

## C. CloudKit e integridade entre aparelhos — P0/P1

- [ ] **SYNC-01 — Fechar a validação do incidente atual em produção — P0.** Confirmar os dois áudios locais do Mac no iPhone após atualizar ambos. Aceite: mesmos IDs, duração/bytes coerentes, reprodução válida e ausência de duplicação após atualizar/reabrir.
- [ ] **SYNC-02 — Validar exclusões em ambos os sentidos — P0.** Apagar amostras identificadas como descartáveis, inclusive com um aparelho offline. Aceite: desaparecem ao reconectar; envio/IA tardios não ressuscitam a reunião; arquivos externos não pertencentes ao app permanecem intactos.

  Avanço em 05/11: corrigidas limpeza de uploads tardios no Mac e aplicação de
  tombstone fora do catálogo, com regressões sintéticas. Ver
  [evidência e limites](SYNC-DELETION-HARDENING-2026-11-05.md).
  Distribuídas no Mac 1.0 (9), confirmado “Em testes” no grupo Teste pessoal;
  [registro da entrega](../Release/STATUS-2026-11-05.md).
  A confirmação física entre aparelhos permanece pendente.

- [ ] **SYNC-03 — Validar conflitos de título/notas — P0.** Editar campos iguais e diferentes em dois aparelhos. Aceite: combinação independente e revisão explícita de conflito, sem perda silenciosa de edição.
- [ ] **SYNC-04 — Validar envio/download interrompidos — P0.** Incluir troca Development/Production, troca de conta, catálogo ausente e recibo legado. Aceite: confirmação vinculada ao destino atual, progresso retomável e estado de envio distinto de recebimento no outro aparelho.
- [ ] **SYNC-05 — Levar fontes adicionais nas capturas normais — P1.** Evoluir o protocolo para trilhas online separadas e fontes de importação preservadas, além do M4A de processamento. Aceite: hashes, limites, clientes antigos, cancelamento e exclusão cobertos; originais não recodificados.
- [ ] **SYNC-06 — Evoluir histórico após restauração — P1.** Sincronizar novas análises/versões/correções surgidas depois do snapshot restaurado. Aceite: revisões idempotentes, proveniência e conflitos preservados, sem substituir silenciosamente dados locais mais novos.
- [x] **SYNC-07 — Separar e sincronizar preferências globais — P1.** Implementar UserSettings para idioma de saída/templates/preferências globais. Aceite: microfone, cache, energia e demais DeviceSettings continuam locais; nenhum segredo vai ao CloudKit.

  Conclusão da implementação e limites de validação em 12/11:
  [preferências, templates e datas](ANALYSIS-PREFERENCES-2026-11-12.md).
- [ ] **SYNC-08 — Completar política de cache/download — P1.** Revisar download automático/sob demanda, limites de disco e remoção de cópias substituíveis. Aceite: biblioteca navegável sem baixar tudo; nenhuma limpeza de cache elimina a única cópia original; preferência de sincronizar todo o conteúdo é respeitada.
- [ ] **SYNC-09 — Validar restauração integral real — P1.** Ensaiar Mac → iPhone/iPad com offline/reabertura e exclusão durante a transferência. Aceite: somente reuniões completas entram na biblioteca, sem eco de upload ou repetição de IA.

## D. Aprendizado de máquina e identificação de falantes — P0/P1

- [ ] **ML-01 — Preparar referência humana independente — P0.** Selecionar amostra autorizada, rotular quem falou e quando, incluindo silêncio e sobreposição, sem copiar a previsão automática. Aceite: escopo/permissão e revisão registrados; nomes reais dispensáveis; dados privados fora do Git.
- [ ] **ML-02 — Medir a linha de base — P0.** Medir erros de palavras/caracteres e de diarização, confusão entre pessoas, divisões/mesclas e sobreposição. Aceite: avaliação reproduzível e comparação do avaliador com referência externa; contagem correta sozinha não aprova qualidade.

  Avanço em 06/11: conformidade do medidor DER com md-eval 22 aprovada em
  214 controles sintéticos, sem divergências; dois casos sem fala de
  referência declarados não comparáveis. [Evidência e limites](DIARIZATION-CONFORMANCE-2026-11-06.md).
  WER/CER agora têm medidor offline limitado, políticas explícitas e contagens
  agregadas sem texto. 13 testes sintéticos aprovados, incluindo 961 pares
  comparados com busca em grafo. A comparação externa com JiWER 4.0.0 foi
  acrescentada depois: 1.179 casos, 4.716 comparações de totais sem divergência,
  4.568 taxas concordantes e 148 taxas explicitamente não comparáveis por
  referência vazia. Diferenças de alinhamento documentadas; dez testes do
  comparador aprovados localmente e no GitHub. Referência humana e linha de
  base real permanecem pendentes; tarefa ainda aberta.
  CI da comparação externa (`daea07f`, execução `42275991914`) aprovada:
  relatórios local/remoto idênticos, build Mac e 39 testes iOS aprovados,
  sem falhas/skips/avisos de execução. Ver
  [comparação externa](TRANSCRIPTION-CONFORMANCE-2026-11-06.md) e
  [avaliação de transcrição](TRANSCRIPTION-EVALUATION-2026-11-06.md).
  CI do commit `697eb00` aprovada: 13 regressões WER/CER, build Mac e 39 testes
  iOS (66 execuções incluindo parâmetros), sem falhas/skips/avisos de execução.
- [ ] **ML-03 — Ajustar clustering com base na medição — P0.** Avaliar limiares, ligação entre janelas e estabilidade de identidade. Aceite: comparação antes/depois sobre referência separada, sem impor quantidade de pessoas; sem chamar similaridade acústica de probabilidade calibrada.
- [ ] **ML-04 — Avaliar as trilhas separadas do Mac — P0.** Preparar áudio por fonte, tratar eco e sobreposição e comparar com a cópia combinada. Aceite: ganho medido; um canal remoto com várias pessoas não é forçado a um falante, nem microfone é tratado como identidade garantida.
- [ ] **ML-05 — Revisar o alinhamento fala/texto — P0.** Conferir palavras/frases próximas de mudanças de voz e tempos de reprodução. Aceite: não misturar duas pessoas num parágrafo apenas para reduzir o número de blocos; revisão manual e evidência conservadas.
- [ ] **ML-06 — Fechar o ciclo de avaliação das correções — P1, proposta.** Projetar registro local opcional de correções como exemplos revisados, com exclusão/exportação controladas. Aceite: avaliação pode comparar algoritmo e correção; isso não ativa treinamento nem reconhecimento de identidade entre reuniões.
- [ ] **ML-07 — Revisar ciclo de vida dos modelos — P1.** Conferir download inicial, espaço, cancelamento, integridade, disponibilidade offline, licenças e recuperação de assets. Aceite: indisponibilidade não bloqueia captura; mensagens distinguem preparar modelo de processar áudio.
- [ ] **ML-08 — Versionar a avaliação — P1.** Registrar versões do sistema, modelo quando exposta, FluidAudio, algoritmo e prompt, com parâmetros relevantes. Aceite: atualização consegue ser comparada à anterior e possui regressão; não reprocessa a biblioteca silenciosamente.
- [ ] **ML-09 — Medir recursos em hardware representativo — P1.** Comparar tempo, memória, energia e temperatura no iPhone e Mac. Aceite: limites e metas definidos a partir da linha de base, sem reabrir automaticamente os testes longos dispensados dos Gates A/B.

## E. Resumos, decisões e ações sugeridas — P0/P1

- [ ] **AI-01 — Avaliar cobertura semântica — P0.** Revisar decisões, tarefas, responsáveis e eventos contra transcrições autorizadas. Aceite: registrar omissões, invenções e sugestões indevidas; testes sintéticos não substituem essa comparação.
- [ ] **AI-02 — Refinar compromissos alterados/negados — P0.** Exercitar cancelamento, tarefa concluída, condição hipotética, troca de prazo e responsáveis distintos. Aceite: gerar somente ações sustentadas por evidência; preservar decisões/fatos sem convertê-los automaticamente em tarefa.
- [x] **AI-03 — Ampliar revisão de datas em português brasileiro — P1.** Conferir fala coloquial, datas relativas, meses, períodos do dia e fusos. Aceite: usar data da reunião; ambiguidades exigem revisão, sem prazo/horário inventado.

  Conclusão da implementação e limites de validação em 12/11:
  [preferências, templates e datas](ANALYSIS-PREFERENCES-2026-11-12.md).
- [ ] **AI-04 — Revisar evidência e proveniência — P0.** Conferir citação, timestamp, transcrição de origem e nomes explícitos. Aceite: item abre a evidência correta e análise obsoleta não acompanha outra transcrição ou versão principal.
- [x] **AI-05 — Completar templates/idioma de saída — P1.** Definir formatos úteis e configuráveis de análise. Aceite: contrato estruturado compartilhado, templates versionados e sem campos preenchidos artificialmente; integração com preferências globais.

  Conclusão da implementação e limites de validação em 12/11:
  [preferências, templates e datas](ANALYSIS-PREFERENCES-2026-11-12.md).
- [ ] **AI-06 — Comprovar diferenças dos perfis — P1.** Revisar efficient/balanced/quality em cada etapa. Aceite: diferenças reais de custo/qualidade documentadas e medidas. Efficient já pode adiar diarização; a mesma chamada ao modelo não pode ser apresentada como outro modelo de maior qualidade.
- [ ] **AI-07 — Validar reuniões longas e degradação segura — P1.** Conferir cobertura de chunks, consolidação, limites de contexto, timeout/cancelamento e modelo/idioma indisponível. Aceite: sem truncamento silencioso, sem resumo falso de sucesso e com áudio/transcrição/resultados válidos preservados.

## F. Calendário, Lembretes e controles de gravação — P1

- [ ] **INT-01 — Validar criação real via EventKit.** Revisar, editar e criar amostras descartáveis no Calendário/Lembretes nos dois apps. Aceite: destinos/datas corretos, negação/revogação tratadas e nenhum item criado ao transcrever ou sincronizar.
- [ ] **INT-02 — Validar duplicação e commit ambíguo.** Exercitar dois aparelhos e falha entre reserva CloudKit e criação EventKit. Aceite: não criar duplicata por retry cego; orientar conferência quando não for possível provar o resultado externo.
- [ ] **INT-03 — Validar Siri/Atalhos no aparelho.** Iniciar/pausar/retomar/parar a mesma sessão e abrir sugestões. Aceite: autenticação e captura ativa respeitadas, sem expor reuniões privadas como entidades do sistema.
- [ ] **INT-04 — Validar Live Activities físicas após as mudanças.** Conferir timer, pausa, retomada e parar/salvar na tela bloqueada/Dynamic Island. Aceite: atividade corresponde à sessão atual e encerra corretamente; não prometer gravação após encerramento forçado do processo.

## G. Central de privacidade e armazenamento — P1

- [ ] **PRIV-01 — Completar a central nas três plataformas.** Evoluir a existente no iPhone/iPad e oferecer equivalente no Mac. Aceite: status real de armazenamento, sincronização, permissões e destinos, com navegação consistente.
- [ ] **PRIV-02 — Detalhar uso de disco.** Separar áudio original/fontes, texto/análises, modelos, cache e temporários. Aceite: números medidos sem varrer arquivos grandes na thread da interface; unidade e escopo claros.
- [ ] **PRIV-03 — Implementar apagar todos os dados com segurança.** Definir revisão/confirmar e escopo local/iCloud; reutilizar exclusões duráveis. Aceite: offline e transferências em curso tratados, sem apagar documentos ou backups externos da pessoa nem ressuscitar reuniões.
- [ ] **PRIV-04 — Tornar o fluxo de dados verificável na UI.** Mostrar o que fica local e o que segue a iCloud, apps Apple e futuros destinos. Aceite: estados ligados à configuração/operação reais, sem afirmar que todos os dados permanecem só no aparelho quando sync estiver ativo.
- [ ] **PRIV-05 — Revisar ameaça e minimização de dados.** Auditar arquivos/ZIPs/paths, CloudKit, prompts, temporários, logs e relatórios de falha. Aceite: sem conteúdo de reunião, segredos ou perfis de voz em diagnósticos comuns; entradas externas não viram instruções de execução.
- [ ] **PRIV-06 — Conferir permissões, proteção e limpeza.** Revisar acesso mínimo, proteção dos arquivos, exclusões de backup e limites de temporários. Aceite: concessão/revogação não gera estados fictícios; limpeza restrita a cópias próprias e substituíveis.

## H. Exportação, backup e importação — P1

- [ ] **PORT-01 — Validar ida e volta real do backup.** Exportar, verificar, restaurar e reexportar em iPhone/iPad/Mac. Aceite: originais/fontes/versões/nomes/citações preservados e duplicatas reconhecidas sem sobrescrever a biblioteca atual.
- [ ] **PORT-02 — Revisar os limites de restauração.** Definir tratamento de backup apenas de textos, biblioteca parcial, formatos antigos e limites de volume. Aceite: o app explica o que é restaurável e não apresenta exportação parcial como backup integral.
- [ ] **PORT-03 — Validar provedores e áudios externos reais.** Exercitar Arquivos/iCloud Drive/Finder, formatos suportados, arquivos grandes e cancelamento. Aceite: permissões restritas ao escolhido, fonte original intacta e progresso/limites comunicados.
- [ ] **PORT-04 — Revisar exportações da versão efetiva.** Conferir TXT/Markdown/JSON/M4A conforme a política de versão principal. Aceite: sem mistura de derivados de versões diferentes, caminhos privados, embeddings acústicos, recibos ou credenciais.

## I. Dispositivos e processamento delegado — P1/P2

- [ ] **DEV-01 — Completar DeviceIdentity/registro de capacidades — P1.** Representar nós elegíveis da conta, capacidades e última atividade. Aceite: identidade estável, sem declarar dispositivo disponível apenas por estar cadastrado; Watch não entra na descoberta ativa.
- [ ] **DEV-02 — Evoluir seleção de destino — P1.** Acrescentar Mac específico e avaliar iPad como candidato, mantendo os defaults acordados. Aceite: escolha afeta o pedido, fallback é explícito e não depende de nomes de aparelho para supor capacidade.
- [ ] **DEV-03 — Validar múltiplos workers — P1.** Exercitar dois Macs, lease vencido, posse perdida, offline e retorno do fallback. Aceite: somente resultado autorizado é publicado; preferir Mac continua seguindo a política automática de leitura, sem exigir escolha desnecessária de versão.
- [ ] **DEV-04 — Reprocessamento em lote — P2.** Planejar fila por versão/compatibilidade para melhorar reuniões antigas quando autorizado. Aceite: pausa/cancelamento, agenda de recursos, preservação das revisões e comparação/retorno ao resultado anterior; sem reprocessar ao abrir uma reunião.

## J. Interface, idiomas e acessibilidade — P1

- [ ] **UX-01 — Auditar acessibilidade nas três plataformas.** Conferir VoiceOver, teclado, foco, contraste, tamanho de texto e áreas de toque. Aceite: gravar/parar/reproduzir/revisar/excluir/arquivar permanecem utilizáveis sem depender de cor.
- [ ] **UX-02 — Rever escalabilidade da biblioteca e transcrição.** Exercitar janelas pequenas/grandes, iPad em diferentes orientações, reuniões extensas e muitos resultados. Aceite: paginação/busca/player não bloqueiam a interface nem exigem uma linha por palavra.
- [ ] **UX-03 — Completar localização.** Extrair strings, consolidar pt-BR e decidir os idiomas adicionais da V1. Aceite: datas/unidades/plurais consistentes e idiomas de transcrição distintos dos idiomas de interface/análise; só anunciar combinações verificadas.
- [ ] **UX-04 — Revisar assets e acabamento Apple.** Conferir ícone, Atalhos, Activities, estados vazios/erros e consistência Mac/iPad/iPhone. Aceite: usar MCP do Figma nas novas elaborações de design e verificar o resultado no app; documentação de referência sozinha não encerra layout.
- [ ] **UX-05 — Revisar mensagens de capacidade e qualidade.** Distinguir detectar grupo de voz de reconhecer identidade, modelo indisponível de falha de áudio e envio de recebimento. Aceite: nenhuma promessa de aprendizado pessoal, precisão ou qualidade máxima sem implementação/evidência.

## K. Engenharia e distribuição — P0/P1

- [ ] **REL-01 — Salvar e rastrear o conjunto atual no GitHub — P0.** Revisar as alterações locais pendentes e publicar commits identificáveis. Aceite: fonte/testes/docs das versões entregues rastreáveis; áudios, modelos, backups, perfis e segredos fora do Git.

  Avanço em 05/11: fonte/testes/docs publicados em `e49b854` na branch
  `pr1-current-state-audit`, tag `testflight/mac-1.0-9`, ambos conferidos no
  remoto privado. Fonte do Mac (9) corresponde ao manifesto. O rastreio
  retrospectivo completo do iOS (6) não foi comprovado pelo archive/símbolos;
  permanece aberto, sem inventar checksum histórico. Ver
  [registro da entrega](../Release/STATUS-2026-11-05.md).

  Avanço em 06/11: próximas preparações passam a registrar/verificar fontes e
  recursos antes/depois da compilação; 14 testes sintéticos aprovados. Os
  schemes iOS/Mac agora são compartilhados e reconhecidos pelo Xcode. Isso
  previne novas lacunas, sem encerrar a lacuna histórica do iOS (6).
- [x] **REL-02 — Consolidar CI — P1.** Auditar eventual configuração externa e versionar checks no repositório. Aceite: builds iOS/Mac e testes relevantes executados automaticamente, falhas visíveis e envio para a Apple separado das verificações; nenhum dado pessoal em fixtures.

  Avanço em 06/11: workflow ARM64 publicado, com jobs iOS/Mac, ações fixadas
  por SHA, permissões somente leitura e resultados retidos por sete dias.
  Xcode Cloud consultado após login: tela inicial, sem produtos/workflows
  listados nessa equipe. Primeira execução detectou runtime iOS ausente;
  instalação explícita e seleção de modelo compatível adicionadas. Build Mac
  limitado a arm64 também nos pacotes. Execução remota `42271368962`, commit
  `861e55b`, aprovada: Mac Release e regressões sintéticas; iOS com 39 testes
  (66 execuções parametrizadas), zero falhas, skips e avisos de execução.
  Encerrada a automação, sem certificar áudio/iCloud reais ou distribuir app.
  Ver [registro de CI](CI-2026-11-06.md).
- [ ] **REL-03 — Validar atualização e migrações — P1.** Conferir upgrade de betas anteriores, compatibilidade de envelopes/checkpoints e recuperação em falha de schema. Aceite: preservar biblioteca/originais; não exigir desinstalação para tratar erro comum de atualização.
- [ ] **REL-04 — Revisar distribuição de modelos/dependências — P1.** Conferir licenças, versões, assets baixados, manifestos de privacidade e entitlements. Aceite: documentação e pacote refletem o que realmente é incluído/baixado e enviado.
- [ ] **REL-05 — Preparar piloto externo — P1, condicionado à decisão do produto.** Definir público, cenários e feedback sem conteúdo sensível. Aceite: builds aprovados para esse canal e apenas participantes autorizados convidados; o grupo atual continua interno até nova autorização.
- [ ] **REL-06 — Completar a ficha da App Store — P1.** Preparar screenshots, descrição, classificação, suporte, privacidade e informações de revisão. Aceite: respostas correspondem ao fluxo final e às dependências reais, sem promessas incorretas de uso offline/local.
- [ ] **REL-07 — Fechar o checklist e submeter a V1 — P1, condicionado à liberação do produto.** Reunir evidências, corrigir bloqueios e enviar à revisão. Aceite: aprovação e disponibilidade efetivamente verificadas; upload/“Em processamento” não são publicação. Contratos exigem ação do titular quando aplicável.

## L. Monetização StoreKit — P1, precedida de decisão comercial

- [ ] **PAY-01 — Definir o produto comercial.** Escolher gratuito/pago/assinatura, limites e benefícios com base nos benchmarks e custos. Aceite: escopo aprovado antes de criar bloqueios; nenhuma conta própria obrigatória.
- [ ] **PAY-02 — Implementar StoreKit 2.** Verificar direitos de acesso e restaurar compras, mantendo um estado offline coerente. Aceite: não bloquear reprodução/exportação dos dados da pessoa por uma falha temporária de compra.
- [ ] **PAY-03 — Testar o ciclo de compra.** Cobrir cancelamento, pendência, restauração, renovação e revogação em ambiente de teste. Aceite: acesso idempotente e UI compatível com o estado verificado, sem backend próprio para conteúdo.
- [ ] **PAY-04 — Preparar telas e cadastro comercial.** Revisar preços/condições apresentados e vincular produtos à distribuição. Aceite: preço vem do StoreKit e condições são claras; nenhuma transação real ou aceite legal é executado como efeito deste planejamento.

## M. Webhooks — P1 do roadmap original, depois do núcleo estabilizado

- [ ] **HOOK-01 — Definir e implementar até dois destinos.** Oferecer nome/URL, transcrição/anotações/ambos e modo manual/automático. Aceite: destino e conteúdo habilitados explicitamente; função desligada por padrão.
- [ ] **HOOK-02 — Implementar segurança do envio.** Credenciais no Keychain, HMAC-SHA256, ID de entrega e timestamp; validar HTTPS e redirecionamentos. Aceite: payload/segredos não aparecem em logs e segredo não é sincronizado por CloudKit.
- [ ] **HOOK-03 — Implementar fila durável.** Cobrir pendente/envio/falha/retry/entregue, retentativas limitadas com espera progressiva e idempotência. Aceite: offline não perde a entrega e nenhuma espera bloqueia captura, transcrição ou UI.
- [ ] **HOOK-04 — Entregar revisão e diagnóstico.** Prévia do conteúdo, estado da entrega, retry manual e desativação/revogação. Aceite: erro sanitizado, contrato documentado e destinos de teste autorizados; nenhum áudio é incluído por padrão.

## N. Expansões posteriores — P2, não bloqueiam a beta interna

- [ ] **ADV-01 — Avaliar modelos locais alternativos no Mac.** Comparar MLX/Core AI/outros providers com a linha de base Apple, em hardware real. Aceite: ganho medido de qualidade/custo/recursos, licença e rollback definidos; nenhuma troca automática só pelo tamanho do modelo.
- [ ] **ADV-02 — Busca semântica e consulta ao histórico.** Projetar embeddings de texto/índice vetorial local e respostas com citações. Aceite: evidência verificável e exclusão/atualização propagadas ao índice; nenhum banco vetorial remoto obrigatório.
- [ ] **ADV-03 — Widgets e Central de Controle.** Complementar App Intents/Atalhos já existentes com superfícies próprias. Aceite: comandos usam a mesma sessão e respeitam autenticação/estado; Live Activity não é tratada como widget de tela inicial já entregue.
- [ ] **ADV-04 — BYOAI opcional.** Projetar providers externos, chaves no Keychain, orçamento/limites e consentimento de conteúdo/destino. Aceite: uso local continua completo e independente; nada é ativado por este backlog.
- [ ] **ADV-05 — Extensão de compartilhamento — proposta, não requisito original.** Avaliar receber áudio diretamente de outros apps, além do seletor já existente. Aceite: necessidade aprovada antes da implementação; mesmos limites de importação, segurança e preservação do arquivo.

## Ordem sugerida de execução

1. GOV-01/02 e REL-01: documentação/decisões/fontes rastreáveis.
2. SYNC-01 a 04 e CAP-01: fechar incidentes da beta entregue.
3. ML-01 a 05 e AI-01/02/04: medir e corrigir qualidade de falantes/ações.
4. CAP restantes, INT e PORT: consolidar os novos fluxos reais.
5. SYNC avançado, PRIV, DEV e UX: completar a experiência da V1.
6. REL/CI e PAY; HOOK após estabilização do núcleo, conforme escopo comercial.
7. Piloto externo e App Store apenas após liberação específica; ADV depois.

A lista registra trabalho, dependências e propostas. Não autoriza por si só
compras, contratos, novos testers, exclusão de dados pessoais, envio externo
ou uso de gravações privadas como dados de treinamento. Apple Watch permanece
fora de toda essa sequência, sem previsão de retomada.

## Referências e limites desta conferência

Fontes: roadmap técnico inicial anexado; ROADMAP.md; docs/IMPLEMENTATION-SEQUENCE-2026-11.md;
docs/DIARIZATION-EVALUATION.md; docs/LIBRARY-TRANSFER.md; Release/STATUS-2026-11-04.md;
código atual de captura, nuvem, políticas, modelos, análise, EventKit e telas.
Não houve execução de novos ensaios físicos, leitura de reuniões privadas,
ativação de serviços ou conferência de CI externa durante este levantamento.
