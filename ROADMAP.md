# Roadmap do MVP local-first

## Plano operacional consolidado — 04/11/2026

Objetivo do produto, objetivo do próximo ciclo, checklist dos próximos cinco
passos e tarefas ainda abertas com prioridades e critérios de conclusão em
[ROADMAP-TASKS-2026-11-04.md](docs/ROADMAP-TASKS-2026-11-04.md).
Estado do aprendizado de máquina em
[MACHINE-LEARNING-2026-11-04.md](docs/MACHINE-LEARNING-2026-11-04.md).

Consolidação de 05/11: arquitetura, fluxo de dados, privacidade e matriz
iPhone/iPad/Mac foram reconciliados com a implementação. Textos anteriores
superados ficam em documentos HISTORY identificados. GOV-01/02/03 concluídos
documentalmente; ensaios físicos continuam com seus próprios critérios abertos.

**Apple Watch: desenvolvimento suspenso por tempo indeterminado, por decisão
do produto em 04/11/2026.** Não integra os marcos ativos nem bloqueia a V1.
Referências anteriores a Watch em planos históricos não autorizam retomada.

Gates A e B permanecem aceitos pelo produto; cenários dispensados não foram
transformados em testes executados ou em novos bloqueios. As entradas abaixo
são históricas: o plano consolidado distingue implementação de validação e
registra divergências documentais a revisar, inclusive Capture Core/ADR-008.


## Exclusões duráveis no Mac — 05/11/2026

Retomada limitada de exclusões já confirmadas para recolher uploads tardios,
inclusive após reabertura; tombstones encontrados na verificação de publicação
agora são aplicados sem depender do catálogo. Erro de envio atrasado não
recoloca gravação excluída na fila. Regressões sintéticas e 39 testes iOS
aprovados; build completo Mac Release aprovado. A validação real entre aparelhos continua
aberta em SYNC-01/02; detalhes e limites em
[SYNC-DELETION-HARDENING-2026-11-05.md](docs/SYNC-DELETION-HARDENING-2026-11-05.md).

Mac 1.0 (9) confirmado **Em testes** no TestFlight interno, grupo Teste pessoal;
iPhone/iPad permanece na 1.0 (6). [Registro da entrega](Release/STATUS-2026-11-05.md).
Ao finalizar cada entrega, atualizar e enviar as tarefas abertas do checklist
operacional, conforme orientação do produto em 05/11/2026.

## Sequência de dez passos — 03/11/2026

Estado por passo, evidências e dependências em
`docs/IMPLEMENTATION-SEQUENCE-2026-11.md`. Destaques: avaliação de checkpoint
nativo, referência humana sem viés da previsão, backup/restauração de fontes
originais, transporte de fontes em restaurações, host XCTest sem CloudKit real
e preparação de distribuição. Itens físicos e avaliação auditiva não foram
marcados como executados. TestFlight depende da publicação efetivamente
processada pela Apple, não apenas de um archive ou IPA local.

## Medição de mistura de falantes — 02/11/2026

- Harness local de DER com correspondência global ótima entre vozes, fala
  perdida, falsa detecção, confusão e precisão/recall de sobreposição.
- Sem collar e com vozes simultâneas incluídas; relatório somente agregado.
  Merge, split e troca de identidade não ficam ocultos pela contagem correta.
- Ferramenta Swift independente dos apps: entrada JSON rotulada, sem áudio,
  modelos ou rede. Não reprocessa nem modifica reuniões existentes.
- Controles conhecidos e comparação do otimizador com busca exaustiva em 120
  matrizes aprovados. Referência humana e conformidade com avaliador externo
  continuam necessárias antes de alegar acurácia real. Instruções em
  `docs/DIARIZATION-EVALUATION.md`.

## Pendências da revisão de código — 30/10/2026

Captura online migrada para receivers atuais do AVAssetWriter; recuperação de
sessões no Mac com inspeção, tentativa e exportação de cópia; bootstrap iOS sem
container temporário nem trap em erro de schema. Regressões e limites físicos
em `docs/audits/CODE-AUDIT-2026-10-30.md`. Publicação do conjunto de fontes no
GitHub integra esta entrega; artefatos de build/modelos não entram no Git.


## Reuniões longas e reparação de resumo — 29/10/2026

- A validação dos resultados usados na leitura do Mac agora acontece fora da
  thread principal; versões verificadas ficam em estado da tela e resultados
  de tarefas canceladas não são aplicados a outra reunião.
- Janela que devolve especificamente `OfflineDiarizationError.noSpeechDetected`
  conclui sem atribuição de voz. Falhas de modelo, leitura e cancelamento não
  são convertidas em janelas vazias. Uma gravação inteira sem turnos continua
  sem resultado válido de falantes.
- Resumos como `[]`, `{}` e `null` deixam de ser aceitos no Mac e iPhone.
  Análise antiga com itens válidos permite reparar apenas o resumo a partir
  desses itens; a nova análise é validada antes de salvar e publicar.
- Reunião real 1h29: retomada isolada confirmou 9/9 janelas e manteve os 3 perfis
  e 792 turnos das primeiras 8; janela final sem perfil, sem pessoa inventada.
  Isso não certifica erro de transcrição ou de atribuição auditivamente.


## Correção de identificação de vozes — 28/10/2026

- FluidAudio atualizado de 0.14.7 para 0.15.6, com correções oficiais de
  clustering e atribuição restrita. Nenhuma quantidade de pessoas é imposta.
- Checkpoint acústico v7: resultados anteriores permanecem legíveis, mas não
  são usados para retomar o algoritmo novo. Reuniões concluídas não reprocessam
  automaticamente ao abrir.
- No Mac, “Refazer identificação de vozes” substitui os grupos e revisões
  anteriores; o áudio original permanece intacto.
- Reunião real de 35:50: fluxo anterior retornava 1 grupo; fluxo completo
  corrigido retornou 3, sem informar a quantidade. Isso não certifica a acurácia
  de todas as falas ou o número real de participantes; revisão auditiva pendente.
- Controles sintéticos: uma voz → 1 grupo; duas vozes alternadas → 2 grupos.
  Testes de retomada, persistência, restauração e vínculos passaram.


## Importação de áudio externo — 28/10/2026

- Importar áudio na biblioteca do iPhone, iPad e Mac, com seletor nativo,
  preparação cancelável, revisão de nome/data e confirmação antes de salvar.
- M4A AAC preservado byte a byte; MP3/WAV/AIFF/CAF/AAC compatíveis ganham cópia
  M4A para o pipeline existente. Fonte recebida fica preservada localmente e
  disponível para compartilhar. Limite de um arquivo, 2 GB e 12 horas.
- Integrado a SwiftData/armazenamento do Mac, processamento e sync atuais.
  Duplicados exatos não recriam reunião; captura ativa bloqueia importação;
  exclusão limpa cópias próprias sem tocar no documento externo escolhido.
- CloudKit/backup levam o M4A; fonte no formato recebido permanece local,
  com esse limite informado na revisão. Sem extensão de compartilhamento nesta
  entrega; usar Arquivos/Finder. Detalhes em `docs/EXTERNAL-AUDIO-IMPORT.md`.
- Testes sintéticos e renders em três plataformas; provedores reais, arquivos
  longos e force-quit ainda exigem validação física. Não reinstalado nesta rodada.

## Reunião online no Mac — 27/10/2026

- Ajustado por solicitação da pessoa para fluxo de um toque: botão vermelho
  capta microfone e áudio do Mac por padrão, sem escolher navegador/app.
  Toggle permite só microfone. Escopo inclui outras abas/apps/notificações;
  áudio próprio do Prometheus é excluído. Sem vídeo.
- Duas trilhas locais e timeline comum para pausas/retomadas; cópia AAC combinada
  integra reprodução, transcrição e transporte existentes. Fontes separadas
  permanecem locais, fora do sync/backup atual; diarização usa a cópia combinada.
  Detalhes em `docs/ONLINE-RECORDING.md`.
- Finalização aguardada antes de salvar; retry, recuperação de MOV fechado,
  proteção contra exclusões. Ausência de microfone não publica áudio remoto
  como completo; sem buffers do sistema, a fonte de microfone pode ser salva.
  Negação da permissão de captura não inicia fallback silencioso.
- Writer, exportação, espectro das duas fontes, recuperação e UI renderizada
  verificados com sinais sintéticos. Meet/fones/permissões reais e sessão longa
  continuam pendentes; não são certificados por esses testes.

## Horários das sugestões de agenda — 27/10/2026

- Conversor compartilhado iPhone/Mac reconhece formas numéricas com período,
  como “9h da noite”, “3h15 da tarde” e “9 da manhã”, usando a data/fuso da
  captura. Mantém horários de 24 horas e formas explícitas meio-dia/meia-noite.
- “12 da noite/manhã”, combinações contraditórias e minutos incompletos após
  dois-pontos exigem revisão; não são tratados como um horário confirmado.
- Não altera análises salvas nem cria compromissos automaticamente. A seleção,
  revisão e confirmação de Calendário/Lembretes continuam obrigatórias.

## Qualidade de falantes e ações — 27/10/2026

- Ligação entre janelas agora exige correspondência recíproca: cada voz deve
  preferir claramente o perfil antigo, e esse perfil deve preferir claramente
  aquela voz entre todas as candidatas com fala limpa suficiente. Uma candidata
  ambígua no sentido direto continua contando na disputa inversa. Reutiliza a
  margem conservadora já existente, sem alegar calibração de probabilidade.
- Checkpoint acústico 6 para novas execuções/retomadas compatíveis. Resultados
  concluídos 4 e 5 continuam legíveis; nenhuma gravação antiga é reprocessada
  automaticamente e os nomes/correções não são transferidos por índice.
- `meeting-v5-directed-negation`: ordens como “Ana, não envie o contrato” e
  dispensas com responsável explícito não podem virar sugestões futuras só
  porque a frase começa com um nome. Fatos/decisões continuam preservados.
- Regras compartilhadas por iPhone/Mac. Sem novo modelo, serviço externo,
  leitura de reuniões privadas ou criação automática de tarefas/eventos.
- Mais abstenção pode gerar grupos extras para revisão. Precisão acústica em
  reuniões reais ainda exige comparação rotulada; os testes sintéticos não
  certificam DER nem a separação correta de todas as pessoas.

## Exclusão estável na Biblioteca — 27/10/2026

- Corrigida a atualização da List após o fechamento real registrado no iPhone.
  O gesto abre confirmação sem anunciar remoção antecipada; a List permanece
  montada inclusive quando o último item é excluído.
- Células usam snapshots e caminhos de navegação usam UUIDs. A remoção local
  retira o destino antes de invalidar o modelo; exclusões externas também
  limpam destinos indisponíveis. O iPad usa o mesmo gesto de confirmação seguro.
- Diário de exclusões, proteção dos arquivos e propagação CloudKit preservados.
  Evidência e regressão: `docs/INCIDENT-DELETE-2026-10-27.md`.

## Captura e navegação adaptativa — 27/10/2026

- Botão de captura vermelho circular compartilhado no Mac/iPhone/iPad, seguindo
  a referência do Gravador Apple. No Mac, fica no rodapé da biblioteca; um
  toque inicia a gravação e, havendo sessão, apenas volta a ela.
- iPad com biblioteca lateral e detalhe, busca em títulos/notas/transcrições,
  exclusão sincronizada, Ajustes e seções Visão geral/Transcrição/Falantes/
  Resultados. Reutiliza serviços do iOS e mantém a sessão durante navegação.
- Janelas compactas usam o colapso nativo da navegação e menu de seções; iPhone
  mantém navegação por abas. Áudio original e processamento não são migrados
  para outra implementação por causa do layout.
- Player fixo no detalhe do iPad, com play/pause, saltos de 15 segundos e tempo
  decorrido/restante em todas as seções. O fechamento do player só libera a
  sessão de áudio que ele ativou, preservando a prioridade de capturas ativas.

## Apps Apple — permissões no iPhone — 26/10/2026

- Ajustes → Calendário e Lembretes abre “Apps Apple”, inspirado na referência
  enviada: ícone, finalidade e ação/status por app. Somente os dois recursos
  efetivamente integrados, sem busca, categorias ou contador fictício de conexões.
- Estado real do EventKit: Permitir, Permitido, Abrir Ajustes, Restrito ou
  Indisponível. Atualiza ao voltar ao app. Abrir a tela não solicita acesso;
  cada botão solicita somente a própria permissão, com pedidos serializados.
- Calendário solicita escrita; Lembretes solicita o acesso completo exigido
  pelo iOS. Não consulta eventos/lembretes existentes; escolher lista e criar
  continuam no fluxo de revisão, sem criar nada automaticamente nesta tela.
- Referências Figma/SwiftUI orientam controles/fontes nativas. Esta entrega
  é do iPhone; a tela de permissões existente do Mac não foi redesenhada.

## CloudKit conectado às restaurações — 26/10/2026

- Upload Mac e polling iPhone ligados ao protocolo integral. Áudio, documento
  histórico e partes AAC usam os assets existentes no iCloud privado; o pai e
  o catálogo só são publicados após os arquivos. Respeita o toggle de sync.
- Envelope 4 exclusivo de restaurações, ignorado pelo iPhone antigo; capturas
  normais continuam no envelope 3. IDs/revisão estáveis, ACK em disco após
  publicação completa e retry sem repetir upload já confirmado.
- Recepção completa antes do save, origem Mac persistida para evitar eco,
  captura/lápides conferidas novamente e inventário auxiliar na exclusão,
  inclusive se a exclusão ocorrer durante o upload antes do pai existir.
- Snapshot do histórico originalmente restaurado. Novas análises/edições de
  versões posteriores ainda não substituem automaticamente esse snapshot.
- Testes integrados com transporte simulado e builds assinados aprovados.
  Atualização dos aparelhos não equivale a certificar uma restauração real
  atravessando o CloudKit. Gate físico desse fluxo continua pendente.

## Base da transferência integral de restaurações — 23/10/2026

- Implementados contrato versionado, manifesto com hashes/tamanhos e revisão
  determinística, preparação somente leitura no Mac e recepção em staging
  privado. Áudio separado do documento/histórico e das partes AAC; não cria
  um segundo ZIP com horas de áudio nem carrega o áudio inteiro na memória.
- Importação transacional no iPhone reutiliza o diário/rollback da restauração,
  conservando os IDs já remapeados no Mac. Retry da mesma revisão não substitui
  edições locais; identidade/revisão conflitante falha sem sobrescrever dados.
- Esta é uma camada de domínio/arquivos, sem nova interface ou autorização de
  nuvem. O polling e o upload CloudKit atuais NÃO a chamam. O bloqueio de envio
  das restaurações locais continua ativo; não declarar sincronização integral
  pronta ou testada entre aparelhos por causa dessas fixtures.
- Próxima integração: transporte compatível com clientes antigos, autorização
  explícita para cópias antes prometidas como locais, fila persistente, verificação
  de lápides/captura depois dos downloads e ensaio físico Mac → iPhone.
- Especificação/limites: `docs/LIBRARY-TRANSFER.md`.

## Restauração local no Mac — 23/10/2026

- Ajustes → Portabilidade → Restaurar backup completo: preparação, revisão e
  confirmação nativas para até 20 reuniões completas. IDs novos, deduplicação
  pelos IDs/origens e hashes já conhecidos, sem sobrescrever reuniões atuais.
- Publicação do lote com recibo prévio e índice de commit atômico; pastas de
  lote ainda não confirmado permanecem invisíveis. Recuperação na próxima
  preparação, limpeza somente das cópias próprias e preservação em ambiguidade.
- Versão principal disponível na biblioteca; histórico completo remapeado em
  `restored-backup.json` e preservado nas próximas exportações. Não cria IA,
  eventos/lembretes nem perfis acústicos; bloqueia iniciar captura no commit.
- Limite explícito: restaurações do Mac ficam LOCAIS. O contrato atual de envio
  de captura aceita áudio sem resultados, portanto não é reutilizado para
  publicar uma restauração incompleta. Transferência integral desses históricos
  ao iPhone é um próximo incremento, não uma função certificada nesta entrega.
- Pendentes: somente textos, subconjuntos e ensaio físico de restauração com
  biblioteca real/encerramento forçado. Não confundir fixtures com esses gates.

## Restauração manual no iPhone — 23/10/2026

- Implementado: seleção de backup completo, extração privada com revalidação,
  revisão e confirmação antes de importar. Áudio M4A AAC é conferido por
  tamanho/hash, duração e leitura inicial, sem recodificar ou sobrescrever.
- Recuperadas apenas reuniões ausentes segundo IDs/origens e hashes locais
  conhecidos. Novos IDs mantêm vínculos de falas/nomes/resultados, sem apagar
  lápides ou editar as gravações existentes. Não promete deduplicação de
  dados de outro aparelho ainda não sincronizados.
- Recibo antes dos movimentos, um save local por lote, rollback restrito e
  recuperação de estados pendentes na próxima preparação. Preparações com
  mais de 24 h podem ser limpas na próxima preparação, nunca o ZIP externo.
- Importar não reenfileira IA e não cria eventos/lembretes. Novas cópias seguem
  o consentimento/configuração atual de iCloud, informado antes da confirmação.
- MVP: até 20 reuniões por arquivo e 20 mil objetos oficiais derivados no lote;
  somente áudios completos no formato atual, sem checkpoint declarado parcial.
- Pendentes: sincronização integral do histórico restaurado no Mac, somente textos, seleção de subconjuntos
  e ensaio físico com biblioteca real/encerramento forçado/sync pós-restauração.
  Não declarar esses ensaios concluídos pelos testes sintéticos. Detalhes em
  `docs/LIBRARY-RESTORE.md`; esta rodada não reinstala nem importa backup pessoal.

## Leitura e revisão do backup salvo — 23/10/2026

- Primeira etapa de restauração: seleção nativa de ZIP no iPhone e Mac,
  validação somente leitura e lista de reuniões encontradas. Acesso por
  Ajustes → Portabilidade/Central de Privacidade → Verificar backup salvo.
- Leitor restrito ao ZIP64 armazenado do formato 1 emitido pelo app. Confere
  diretório central, headers/descritores, CRC32, SHA-256, tamanhos e manifesto;
  recusa arquivos extras, duplicados, versão desconhecida e limites excessivos.
- Leitura em blocos, cancelamento e bloqueio durante captura. Não extrai dados,
  executa IA, envia ao iCloud, cria reuniões nem altera a biblioteca existente.
- Integridade não é autenticação: não há assinatura digital do criador.
- Ainda pendente: plano de conflitos/deduplicação, importação transacional,
  recuperação após falha e decisão de sincronização de reuniões restauradas.
  Não marcar restauração como concluída com base somente na revisão do ZIP.

## Backup portátil da biblioteca — 23/10/2026

- Implementada exportação local da biblioteca reconhecida no aparelho, em ZIP
  com áudio, transcrições, notas, nomes e resultados disponíveis; opção apenas
  textos é explicitamente identificada como incompleta sem áudio.
- iPhone: acesso pela Central de Privacidade; Mac: Portabilidade em Ajustes.
  Preparar não compartilha. Destino depende de ação explícita e não baixa
  áudios nem amplia o processamento da biblioteca.
- Escrita ZIP64 em blocos, CRC32/SHA-256, publicação após fechamento,
  cancelamento, revalidação da origem e isolamento das cópias temporárias.
- Importação/restauração automática ainda não implementada. Não é cópia bruta
  de banco, Keychain, perfis acústicos ou filas operacionais. Especificação e
  limites em `docs/LIBRARY-BACKUP.md`; validação em `docs/TESTING.md`.
- Esta rodada não reinstala apps nem exporta a biblioteca pessoal.

## Refinamento de falantes e ações — 23/10/2026

- Implementado: preservação de `audioTimeRange` do Speech em ambos os apps;
  alinhamento conservador compartilhado, sem apagar respostas curtas. Blocos
  mistos ficam sem autor em vez de atribuir toda a frase à voz majoritária.
  Conteúdo lexical parcialmente sem tempo faz fallback da passagem inteira,
  sem inventar tempo de palavra, reordenar ou descartar texto ao recortar.
- Implementado: vínculo exclusivo de clusters entre janelas, sem usar perfis
  recém-criados no mesmo lote; centroides normalizados ponderados por duração de
  fala sem sobreposição. Checkpoint 5; resultados 4 concluídos continuam legíveis.
- Reidentificar não transfere nomes por índice. No iPhone, nomes/atribuições
  anteriores são arquivados localmente antes da mudança; exclusão da reunião
  limpa esse histórico. Não há reprocessamento automático de gravações antigas.
- Implementado: motor compartilhado `meeting-v4-reconciled`, extrações separadas,
  reconciliação de compromissos posteriores, evidência e separação tarefa/evento.
  Sem corte global de 12 itens; limite operacional final explícito de 100.
- Implementado: contexto de data/fuso da captura, resolução temporal conservadora,
  tarefas sem prazo, revisão de início/fim/local e confirmação de horários de apoio.
- Implementado: identidade textual estável entre novas execuções, recibo local e
  reserva CAS CloudKit antes de EventKit. Falhas ambíguas não autorizam repetição.
  Não promete exactly-once entre serviços nem dedup universal de paráfrases.
- App Intents abre a revisão em primeiro plano/desbloqueado. Não publica reuniões
  no Spotlight, não fornece áudio/transcrição à Siri e não cria ações sozinho.
- Validação técnica está em `docs/TESTING.md`. Precisão acústica geral ainda não
  está certificada: comparar com trechos reais consentidos e rotulados, medindo
  mistura/abstenção/fragmentação. Contar quatro grupos não basta para aprovar.
  Harness rotulado sintético pronto; seis cenários de ações passaram com o
  modelo Apple real. Isso não certifica toda extração temporal ou reunião longa.
- Entrega autorizada instalada em 23/10 no iPhone sem desinstalação; Mac
  reaberto no build validado com uma única instância e biblioteca preservada.
  Abertura confirmada não substitui a avaliação física de falantes/ações.
- Não incluído: troca de modelo acústico/LLM, adoção de Core AI, PCC, distribuição
  beta ou alteração do schema CloudKit de produção. Modelo novo só após comparação
  controlada; PCC requer outra decisão de consentimento e elegibilidade.

## Qualidade das anotações — meeting-v2 — 23/10/2026

- Template compartilhado entre iPhone/Mac: resumo proporcional, regras por
  categoria, distinção entre discussão, decisão, compromisso e negação.
- Citação literal necessária para aceitar um item; timestamp derivado de
  evidência inequívoca, sem adivinhar correções numéricas. Responsável só é
  aceito se explicitamente nomeado na citação, usando campos já existentes.
- Continuação de trechos longos mantém âncora e orçamento real de tokens.
  Consolidação de resumos não gera tarefas novas; prioriza compromissos no
  limite de 12 itens para não perder uma tarefa no fim de reunião longa.
- Sugestões de agenda/lembrete bloqueiam negações e cancelamentos explícitos.
  Permanecem rascunhos para revisão, não criação automática.
- Nenhum resultado anterior é apagado/regenerado. Não mudou captura, modelo
  local, consentimento, schema SwiftData ou sincronização de áudio.
- Pesquisa pública do Plaud e limites em `docs/ANALYSIS-TEMPLATE.md`.
  Evidências finais em `docs/TESTING.md`; instalado no iPhone em 23/10/2026
  sem desinstalação. Mac real atualizado/reaberto, uma única instância normal.
- Próxima implementação de qualidade: separar tarefa/evento no contrato e
  extrair datas/horários/local com evidência e data/fuso da reunião. Nesta
  entrega, expressões como "amanhã" permanecem literais, para revisão humana.

## Leitura automática com Preferir Mac — 22/10/2026

- Pedido Preferir Mac da reunião passa a determinar a leitura principal:
  resultado válido do Mac assume automaticamente; até chegar, mantém o fallback.
  Prazo de fallback expirado não revoga a preferência de leitura.
- Originais, histórico e escolha manual persistida não são apagados. Sem pedido
  Preferir Mac, permanece a seleção manual. Resultado de outra origem de
  transcrição não entra na leitura atual.
- Mac não repete a transcrição em dois painéis; ações ficam recolhidas.
- Build Mac e testes locais de leitura aprovados; 19 testes em duas suítes
  iPhone aprovados no simulador. Incluída na instalação física de 23/10/2026.
  Mac real reaberto em 23/10 após encerrar prévia isolada.

## Acompanhamento do processamento — 22/10/2026

- Mac: reunião mostra preparação, recebimento de áudio, transcrição, resumo,
  falantes e publicação a partir das fases reais do trabalhador. Espera por
  sync/automação, captura, recursos, agenda ou outro trabalho continua visível.
  Horário de nova verificação é uma condição mínima, não promessa de início.
- Nova tentativa explícita reutiliza o pedido/progresso, sem apagar resultados
  nem ignorar agenda, prioridade da captura, recursos ou posse do job.
- Enfileiramento manual/local do resultado confirma persistência antes de a
  automação marcar conclusão. Falha de disco mantém a tentativa pendente;
  iCloud pode continuar pendente mesmo quando a fila já está salva.
- iPhone: progresso por etapa, com posição de áudio apenas na transcrição.
  Preparação e falantes não apresentam um percentual de tempo inventado.
  Fases vêm de callbacks explícitos, não do texto traduzido das mensagens.
- Callbacks de texto, progresso e checkpoints do iPhone têm vínculo com
  reunião + geração da tentativa. Retornos atrasados de outra execução são
  ignorados/cancelados antes de tocar o modelo persistente. A tela não usa
  o progresso global de outra reunião como se fosse o da seleção atual.
- Sem alterações no schema SwiftData, consentimento, captura ou original.
  Evidências em `docs/TESTING.md`; atualização instalada no iPhone e reaberta
  no Mac em 22/10/2026, sem desinstalação. Validações físicas seguem pendentes.

## Prioridade de confiabilidade — ligação e Retomar — 21/10/2026

Após novo relato físico, retomada AAC foi alterada para manter a mesma sessão
lógica com partes imutáveis e writers novos. Timer acumulado não depende de
um relógio reiniciado pelo sistema. Finalização cria um M4A de reprodução;
partes originais/manifesto permanecem locais até a exclusão da reunião.
Detalhes, limites e testes em `docs/INCIDENT-CALL-RESUME-2026-10-21.md`.
Esta mudança exige confirmação física de ligação/retomada; certificação do
Gate A anterior e testes sintéticos não certificam esse novo comportamento.

## Cinco sequências — automação e acabamento — 21/10/2026

Retomada após a correção de chamadas: fila do Mac agora recupera checkpoints
de transcrições locais concluídas sem exigir abrir cada reunião. Uma reunião
sem checkpoint não bloqueia a seguinte; texto ausente/parcial não autoriza
uma transcrição nova. As mesmas travas de captura, recursos, automação e sync
continuam válidas. Não foi ampliado o consentimento para processar a biblioteca.

Atividade ao Vivo usa conteúdo compartilhado com os testes: estados curtos
visíveis, nomes completos em acessibilidade, alternativa de parada por símbolo
em espaço estreito e limite tipográfico do cartão compacto para evitar corte
acima de 160 pt. Conferência renderizada não substitui tela bloqueada física.

1. **Resumo automático no Mac:** após STT salvo, Foundation Models gera
   resumo/decisões/sugestões. Checkpoint impede gerar novamente ao reabrir.
   Lembretes/Calendário continuam exigindo revisão e confirmação explícitas.
2. **Falantes automáticos:** FluidAudio entra na fase seguinte sem perguntar
   quantidade. Identidades são grupos acústicos; nomes continuam manuais.
   Resumo indisponível não impede concluir as vozes e vice-versa: cada etapa
   preserva seu progresso. Revisões humanas não são reinferidas.
3. **Refinamento pós-fallback:** a autorização Preferir Mac permanece após o
   primeiro job. O STT inicial conserva o prazo de 30 minutos; enriquecimento
   usa outro claim CAS, renovado, com chave de áudio/pedido/texto de origem.
   Resultado inicial e escolha principal não são substituídos. Mudança de
   origem arquiva o checkpoint anterior antes de reutilizar trechos acústicos.
   Desligar sync/automação, iniciar captura ou perder recursos pausa a fase.
4. **Validação integrada:** regressões de iPhone/Mac e teste assinado no
   CloudKit Development com um único áudio sintético passaram, incluindo
   bytes/hash, conflitos, exclusividade, retorno e exclusão terminal.
   A fixture de nuvem foi excluída; nenhuma reunião real foi lida/apagada.
   Isso NÃO certifica ponta a ponta físico entre dois aparelhos, dois Macs,
   troca real de energia/Wi-Fi, Siri, EventKit ou gravação longa.
5. **Acabamento nativo:** ícone existente aplicado também ao bundle Mac,
   apresentação nativa de Siri/Atalhos em Ajustes, controles de parada de
   44 pt e rótulos de duração na Atividade ao Vivo. Figma/SwiftUI consultado;
   não é um novo ícone multicamada do Icon Composer. Conferência de tela
   bloqueada/Dynamic Island no aparelho e VoiceOver real ainda pendentes.

Corrigido também o recarregamento da revisão de falantes do Mac: antes a
mutação era salva, mas a trava de identificação impedia atualizar a tela.
As seções abaixo são histórico; pendências citadas ali podem ter sido
implementadas nesta seção. Evidências e limites em `docs/TESTING.md`.

## Agendas no Mac e abertura da biblioteca — 21/10/2026

- O primeiro STT delegado por **Preferir Mac** agora reconhece as agendas
  Automática, Carregando e Wi‑Fi + carregando. Manual e valores desconhecidos
  continuam sem autorizar trabalho automático.
- Condições são do Mac executor: alimentação AC atende Carregando, inclusive
  em desktop; bateria/UPS/estado desconhecido não atendem. Wi‑Fi + carregando
  exige também uma rota Wi‑Fi ativa; Ethernet sozinha não é Wi‑Fi.
- A fila não assume posse nem baixa áudio antes das condições. Perda de
  energia/rede requerida, calor/Modo Pouca Energia ou captura ativa interrompem
  o trabalho derivado. Checkpoints concluídos ficam preservados para retomada;
  uma transferência de nuvem já iniciada pode terminar.
- A espera não cria um pedido novo nem estende o deadline de 30 minutos.
  Resumo/vozes automáticos e refinamento pós-fallback continuam pendentes.
- Corrigida a vida útil do container SwiftData no iPhone: a subárvore da
  biblioteca recebe o contexto principal do proprietário observado, e o
  handler de segundo plano retém o container, não apenas seu contexto.
- Evidência: crash físico em 20/10 na abertura/limpeza de exclusões, antes da
  correção; depois, abertura observada sem novo SIGTRAP daquele caminho.
  Um encerramento posterior por SIGKILL não foi certificado como erro de app
  nem como sessão estável longa. Não houve reset do banco ou desinstalação.
- Regressão e cenários sintéticos em `docs/TESTING.md`; agendas reais e
  sincronização física de título/notas ainda precisam de teste entre aparelhos.

## Título e notas entre iPhone e Mac — 20/10/2026

- Implementado documento versionado por campo no pai CloudKit existente,
  sem substituir o envelope de captura, reenviar áudio ou alterar resultados.
- Baseline confirmado e conflitos persistem junto dos valores locais;
  campos independentes combinam, alterações do mesmo campo exigem escolha.
- **Edições a revisar** permite comparar os textos e manter o deste aparelho
  ou usar o sincronizado. Uma nova alteração remota exige nova revisão.
- Editor aberto e digitação durante recepção preservam mudanças mais novas.
  Lápides terminais impedem ressurreição; sync pausado não inicia intercâmbio.
- Testes sintéticos de iPhone e Mac aprovados; a verificação física deste
  novo protocolo no iCloud, incluindo schema Development/Production, permanece
  pendente. Não confundir com a sincronização de áudio já validada antes.
- Lacunas daquela etapa: agendas adicionais (implementadas em 21/10),
  resumo/vozes automáticos e refinamento automático posterior ao fallback.

## Atualização de captura no Mac — 20/10/2026

- Implementada gravação nativa com AVAudioRecorder/AAC, permissão de
  microfone e entitlement de entrada de áudio no sandbox, apenas por ação
  explícita na tela Gravar (⌘N).
- Uma sessão compartilhada entre janelas; pausa/retomada preserva arquivo e
  UUID. Timer e medidor vêm do recorder, não de animação simulada.
- Parar salva automaticamente; quit normal aguarda o fechamento. Diário
  anterior à captura e índice atômico permitem recuperar M4A legível após
  interrupção. Arquivo inválido permanece preservado com aviso.
- Originais próprios ficam separados do cache remoto e não desaparecem após
  refresh vazio/offline. Biblioteca, player e transcrição do Mac os utilizam.
- Compilação assinada do Mac aprovada; verificações sintéticas de captura,
  offline/exclusão e consistência de análises aprovadas. Captura física com
  microfone, troca de entrada, sono explícito e sessão longa ainda pendentes.
- Complemento implementado: envio automático de capturas do Mac, fila durável
  retomável e importação do áudio original no iPhone. Identidade/bytes/hash/
  duração são verificados antes da adoção no SwiftData. Receber não reexecuta IA.
- Implantado nas duas plataformas sem desinstalação; 167 testes/194 execuções
  aprovados, builds assinados concluídos e regressões do Mac aprovadas. Trânsito
  físico de uma nova captura Mac → iPhone ainda aguarda validação do usuário.
- Resultados do Mac usam o envio de versão existente, também para capturas
  próprias. A primeira versão recebida sem texto do iPhone vira leitura
  principal, sem substituir dados/editar o original. Não há eco de upload.
- Coordenação inicial implementada posteriormente: pedidos Preferir Mac com
  agenda Automática acionam STT no Mac aberto, após claim CAS de 90 segundos,
  renovado a cada 20 segundos e limitado pelo fallback de 30 minutos.
- Resultados automáticos têm IDs próprios por token e só são recebidos após
  o claim concluído apontá-los. Posse perdida, pedido alterado e exclusão
  impedem publicação válida; progresso/original continuam locais.
- Validação deste incremento: 173 testes/200 execuções aprovados e fila do
  Mac conferida com reconhecedor/backend simulados. Builds assinados concluídos
  e versões atualizadas sem apagar dados. Teste real Mac + iPhone pendente.
- Ainda pendentes: resumo/diarização automáticos nesse trabalhador, outras
  agendas do Mac, refinamento automático posterior ao fallback e execução
  com apps fechados. Não declarar coordenação completa/exatamente-uma-vez
  offline nem certificação física de dois Macs a partir de testes simulados.


Este arquivo acompanha a execução do roadmap técnico do produto. As fases são
intencionalmente sequenciais: confiabilidade da captura antes de IA e
processamento local antes de sincronização ou integrações.

## Base existente (antes dos gates)

- Gravação presencial local com pausa, retomada, recuperação e modo de áudio
  em segundo plano.
- Arquivo original imutável, SwiftData, biblioteca, pesquisa, edição, exclusão
  confirmada e reprodução local.
- Recuperação de gravação não salva após encerramento inesperado.
- Modelos de `Recording`, `ProcessingJob` e `ProcessingResult`; perfis de
  processamento e política "preferir Mac" com fallback local após 30 minutos.
- Metadados de `AudioAsset`, contratos de transcrição/diarização/inteligência,
  transcrições, speakers, análise com timestamps de evidência e resultados
  versionados. Essas camadas estão congeladas até Gates A e B.
- Telas Gravar, Biblioteca, Buscar, detalhe da reunião, Ajustes e Central de
  Privacidade.
- Documentação de arquitetura, fluxo de dados, privacidade, testes e ADRs.

## Certificado por aceite do produto — Gate A: confiabilidade de áudio

O caminho de captura validado no iPhone usa `AVAudioRecorder` com AAC em um
arquivo `.m4a` contínuo, com o modo de áudio apropriado em segundo plano,
pausa/retomada, diário de recuperação e preservação do original. A tentativa
anterior com tap de `AVAudioEngine` produziu áudio silencioso no aparelho e
permanece fora do caminho de produto até haver evidência contrária.

Os cenários de 2, 5 e 10 minutos já foram verificados. O argumento de lançamento
`-captureBenchmark` produz um relatório JSON local do M4A (configuração,
duração, tamanho final, recursos e eventos), sem alterar a biblioteca ou o
áudio. Nenhum pipeline de IA entra no caminho de gravação.

O relatório agora calcula a duração total e o maior intervalo contínuo em
segundo plano pelos eventos do ciclo de vida. O cenário de duas horas só passa
se houver um intervalo com a tela bloqueada de praticamente toda a duração
planejada (tolerância de dois minutos), evitando aprovar uma ida rápida ao
segundo plano como evidência de captura longa.

Encerrar pela Atividade Ao Vivo enquanto a tela continua bloqueada também fecha
esse intervalo no relatório. Assim, o teste não exige abrir o app apenas para
parar a captura e não perde a evidência da sessão real.

### Exceção de execução autorizada

O desenvolvimento dos componentes locais posteriores foi autorizado antes de
concluir os benchmarks físicos do Gate A. Isso não encerra nem substitui o Gate
A: a confiabilidade de uma captura de duas horas ainda depende da evidência no
iPhone real.

Já implementado e validado por testes automatizados no aparelho:

- preparação automática dos recursos de idioma Apple ao abrir ou retomar o app;
- relatório de benchmark de transcrição estritamente local, limitado às últimas
  100 tentativas e sem áudio, caminho do arquivo, título, transcrição ou nomes;
  registra somente idioma, duração, tempo de processamento, cobertura de
  trechos, engine, diarização e categoria estável de eventual falha;
- início direto da coordenação local logo após salvar o áudio original; ela não
  depende da atualização visual da biblioteca para entrar na fila e ainda
  respeita agenda, recursos e preferência pelo Mac;
- transcrição local em trechos de 60 segundos com sobreposição, progresso e
  checkpoint persistido;
- preservação dos trechos concluídos após uma falha; uma reunião não pode ser
  marcada como transcrita se qualquer trecho não silencioso ficou pendente;
- nova tentativa manual que reinicia somente os trechos pendentes;
- categoria local e estável da falha guardada por trecho, sem descrição crua
  do sistema ou conteúdo de áudio, para tornar a recuperação diagnosticável;
- watchdog sensível a atividade, com prazo de inatividade proporcional entre
  cinco e vinte minutos; progresso e checkpoints legítimos renovam o prazo,
  enquanto uma preparação de recursos ou etapa opcional travada preserva o
  checkpoint e volta como recuperável em vez de permanecer ativa;
- recuperação de job interrompido com o mesmo limite de três novas tentativas
  automáticas das demais falhas; isso impede ciclos infinitos depois de o
  sistema encerrar o app, sem apagar o checkpoint;
- a solicitação de processamento em segundo plano agora reflete a agenda
  escolhida: automático não exige carregador, enquanto as opções de
  carregamento e Wi‑Fi mantêm as condições selecionadas;
- diarização opcional, resultados versionados e análise local estruturada em
  chunks, sem descartar a transcrição se a diarização não estiver disponível.
  O perfil Eficiente deixa essa etapa para uma ação manual; Equilibrado e
  Qualidade a executam automaticamente após a transcrição.

Esses itens passaram na suíte automatizada no iPhone. Eles não contam como
evidência dos cenários físicos de áudio do Gate A.

### Evidência física coletada

Os relatórios completos de benchmark permanecem locais no iPhone; o resumo
abaixo registra apenas métricas de verificação, sem áudio ou transcrição.

- 14 de outubro de 2026 — cenário de 2 minutos aprovado: 137,18 s de AAC/M4A,
  1.140.859 bytes, microfone interno, sem interrupções, estado térmico
  nominal. A rota teve uma atualização de categoria de áudio, sem troca de
  entrada.
- 14 de outubro de 2026 — cenário de 5 minutos aprovado: 308,78 s de AAC/M4A,
  2.567.058 bytes, microfone interno, sem interrupções, estado térmico
  nominal. A rota teve uma atualização de categoria de áudio, sem troca de
  entrada.
- 14 de outubro de 2026 — cenário de 10 minutos aprovado: 610,92 s de
  AAC/M4A, 5.092.883 bytes, microfone interno, sem interrupções, estado
  térmico nominal. A rota teve uma atualização de categoria de áudio, sem
  troca de entrada.

O cenário de 2 horas com a tela bloqueada não foi executado. Em 15 de outubro
de 2026, o responsável pelo produto certificou o Gate A com a evidência
disponível para que o desenvolvimento siga para o Gate B. O benchmark de duas
horas continua útil como observabilidade operacional e, se retomado, deve
incluir rota Bluetooth e recuperação.

## Acompanhamento operacional de confiabilidade da captura

- Executar e registrar o benchmark físico de duas horas como evidência
  operacional contínua para reuniões longas.
- Manter a transcrição fora do caminho de gravação. Ela prepara os assets de
  idioma gerenciados pelo sistema com `AssetInventory` e só inicia depois que o
  arquivo original foi fechado e salvo.
- Proteção de reconstrução de tela (20/10/2026): a recuperação de lançamento
  não varre arquivos nem redefine o estado enquanto há gravação, pausa,
  interrupção, solicitação de microfone ou finalização em memória. O retorno
  da tela preserva a captura existente; a recuperação de um processo novo
  continua disponível. Teste de política incluído, com 123 regressões passando.
  Isso não substitui repetir fisicamente ligação/retomada no iPhone.
- Não introduzir webhooks, StoreKit ou BYOAI sem uma entrega e consentimento
  explícitos. O CloudKit privado foi autorizado para a cópia automática entre
  dispositivos e permanece limitado a essa finalidade.

## Após os dois gates

1. Benchmarks e validação de idiomas do `AppleSpeechTranscriptionProvider`.
2. POC de diarização e alinhamento com a transcrição.
3. Fila de processamento recuperável e monitor de recursos.
4. Inteligência local estruturada e análise em chunks.
5. iCloud opcional, exportação, webhooks e StoreKit, cada um em entrega isolada.

### Entrega em andamento — integração de sistema local

- Três App Shortcuts para iniciar, pausar e retomar uma gravação pela Siri ou
  Atalhos. Exigem primeiro plano e desbloqueio local do iPhone. Pausar/retomar
  só roteiam comandos ao gravador existente, sem criar sessões; comandos
  repetidos são idempotentes e a finalização bloqueia novas ações. Erros de
  permissão, interrupção, sessão ausente e retomada falha são informados.
  As frases têm recursos explícitos pt-BR e en, sem parâmetros privados.
  Os atalhos não publicam reuniões, títulos, áudio ou transcrições
  no sistema. Abrir reuniões pelo Spotlight e expor entidades do app continuam
  bloqueados até uma configuração explícita de privacidade.
  Regressões do controlador e recursos empacotados passaram no simulador;
  ativação real pela Siri/Atalhos no iPhone ainda não foi certificada.
- Avaliação determinística local da saída de resumos: remove duplicatas e só
  preserva decisões, tarefas e acompanhamentos quando têm um timestamp
  verificável na transcrição. Não usa a reunião para treinar ou consultar um
  serviço externo.
- Exportação manual endurecida: cópias não sobrescrevem uma exportação anterior,
  não alteram o áudio original e ficam elegíveis para limpeza local após 24
  horas, na próxima abertura ou exportação. O consentimento para iCloud foi
  registrado e a primeira camada CloudKit privada já envia automaticamente o
  envelope e o áudio original fechado. O refinamento local no Mac e o retorno
  versionado ao iPhone estão implementados e foram validados ponta a ponta.
- Busca local com contexto: resultados indicam se o termo foi encontrado no
  título, nota, resumo ou transcrição; quando possível, mostram o timestamp do
  trecho. Ao abrir um resultado da transcrição, o reprodutor fica pausado nesse
  ponto. Não há indexação fora do SwiftData nem transferência do conteúdo.

### Entrega em validação — integração Apple de Lembretes e Calendário

Incremento posterior no Mac: leitura principal persistida/reversível,
exportação vinculada à escolha, índice em memória de transcrições concluídas
e controle local de novas operações CloudKit. Transferências já iniciadas
podem concluir. Não confundir com sincronização de edições de título/notas,
agendas adicionais ou refinamento automático pós-fallback, ainda pendentes.

Atualização 20/10: integração também implementada no Mac. O [mapeamento de
paridade](docs/MAC-PARITY.md) separa funções concluídas, diferenças de sistema
e lacunas reais. Eventos usam escrita no calendário padrão; Lembretes permite
escolher a lista. Incluídos recibos locais anti-repetição, Ajustes, edição
local de título/notas, exportação JSON/áudio e App Intents de gravação.
Criação real em EventKit e execução física por Siri continuam em validação.

- EventKit local, posterior ao processamento e independente de CloudKit.
- Depois de uma análise local válida, as tarefas e os compromissos aparecem em
  duas listas de sugestões selecionáveis. A pessoa pode revisar e desmarcar
  cada item antes de iniciar qualquer ação fora do Prometheus.
- Tarefas e follow-ups selecionados podem ser revisados, editados e criados em
  lote como Lembretes; a pessoa ainda escolhe a lista no próprio iPhone e
  confirma a criação.
- Decisões, tarefas e follow-ups selecionados abrem o editor nativo do
  Calendário um por vez, para que a pessoa escolha calendário, horário e
  confirme cada salvamento.
- A transferência é minimizada a título e data: áudio, transcrição, notas,
  nomes de falantes e arquivos nunca são enviados a esses apps.
- Não há criação automática, execução em segundo plano, leitura de agenda para
  eventos nem persistência de IDs do EventKit no SwiftData nesta fase. Se os
  apps Apple sincronizarem dados por iCloud, isso obedece apenas à configuração
  da conta do próprio usuário fora do Prometheus.

### Entrega em validação — companion macOS e iCloud privado

- O alvo **Prometheus Mac** usa o mesmo container privado `iCloud.com.miguelbastos.prometheus.sync`.
- Ele lista e pesquisa os envelopes enviados automaticamente pelo iPhone,
  incluindo transcrição, falantes e resultados já concluídos. O áudio original
  só é baixado pelo botão explícito da pessoa, para uma cópia isolada em
  Application Support do Mac; depois disso, o Mac oferece reprodução local com
  linha do tempo, pausa e saltos de 15 segundos.
- A validação física iPhone → Mac → iPhone foi concluída: cópia, refinamento
  local no Mac e retorno idempotente do resultado funcionaram em uma reunião
  sincronizada.
- O Mac já pode refinar explicitamente uma transcrição com Foundation Models
  local e devolver um resultado versionado para o iPhone. Ele não processa o
  áudio nessa etapa, e o iPhone recusa resultado de uma versão antiga da
  transcrição.
- O companion permite renomear no Mac apenas os grupos de
  falantes já existentes; o iPhone confere a versão da transcrição e nunca
  aceita criação, mesclagem ou reatribuição de falas por esse canal.
- Depois de a pessoa baixar explicitamente uma cópia de áudio no Mac, cada
  trecho da transcrição permite iniciar a reprodução pelo seu timestamp. Isso
  apoia a conferência de evidências sem baixar nem modificar áudio implicitamente.
- Exportação manual no Mac cria uma cópia em texto ou Markdown no destino
  escolhido; inclui transcrição, resultados e notas disponíveis, mas nunca o
  áudio original e nunca uma alteração no registro sincronizado.
- Interface macOS revisada com o kit macOS 26 do Figma e Liquid Glass nativo:
  barra lateral adaptável, navegação na toolbar, player flutuante persistente,
  controles de reprodução acessíveis e cartões de conteúdo com aparência clara
  e escura. As quatro abas e a exportação foram conferidas na janela real;
  o layout também foi conferido no tamanho compacto.
- A transcrição no Mac agrupa fragmentos consecutivos da mesma voz para leitura
  e navega por janelas de cinco minutos. Uma verificação sintética de quatro
  horas confirmou conteúdo integral em 48 janelas e separação dos falantes.
- Downloads agora conciliam a reunião por ID após operações assíncronas e
  reconhecem cópias completas no disco ao reabrir o companion. A exportação
  tem a permissão sandbox restrita aos arquivos escolhidos no seletor nativo.
- Integridade da cópia de áudio no Mac: cada artefato é validado por tamanho e
  SHA-256 quando fornecido pelo iPhone, em blocos de 1 MiB fora do MainActor.
  O download usa staging no mesmo volume e só promove a cópia verificada;
  arquivos anteriores substituídos ficam preservados como `.previous-*`.
  Falhas não removem antecipadamente a cópia existente. A próxima tentativa
  reutiliza os arquivos completos válidos, sem prometer retomada por byte.
  Caminhos inseguros, links simbólicos e descritores inconsistentes são
  recusados. A biblioteca respeita uma validação local negativa e não aplica
  conclusão de download a uma origem alterada. Testes sintéticos de arquivos
  e biblioteca passaram em 20/10/2026; cópias legadas sem checksum mantêm só
  verificação de tamanho. Nenhum áudio real foi usado nessa regressão.
- A biblioteca do Mac mantém uma cópia local de metadados, transcrições,
  falantes e resultados para reabertura offline. Refinamentos são persistidos
  antes do envio ao iCloud, com uma fila durável que retoma a publicação dos
  mesmos IDs, sem repetir inferência. Versões antigas da transcrição não são
  reenviadas; confirmações atrasadas não removem uma publicação nova da fila.
- Atualizações automáticas com falha preservam o conteúdo disponível e exibem
  o estado offline sem alertas repetidos. Cache truncado é preservado em um
  arquivo de recuperação; uma versão de cache futura não é sobrescrita.
- Primeira entrega de transcrição no Mac: SpeechAnalyzer/SpeechTranscriber
  local, estado dos recursos de idioma, trechos de 60 segundos, checkpoints
  atômicos, pausa/cancelamento e retomada. A versão gerada permanece local para
  comparação com a versão do iPhone e pode ser exportada em texto. Reabrir a
  reunião consulta o resultado salvo, sem nova inferência.
- Validação real de pt-BR no Mac: áudio sintético de 13,09 segundos transcrito
  com seis segmentos dentro do app assinado e sandbox. Regressões simuladas
  cobrem falha no segundo trecho, retomada sem repetição, cancelamento,
  timestamps globais, nova tentativa após silêncio e integridade do original.
- Retorno da transcrição do Mac implementado como versão alternativa: envio
  explícito por asset CloudKit, fila durável, IDs estáveis e retomada sem nova
  inferência. O iPhone guarda a versão em um resultado separado com timestamps,
  navegação em janelas de cinco minutos e reprodução por evidência. A origem
  inclui o áudio e o ID da transcrição do iPhone; mudanças invalidam o envio.
  Nenhuma transcrição oficial, nome, atribuição de voz ou resultado ativo é
  substituído. Em 19/10/2026, o canal Mac → iCloud → iPhone foi validado com a
  gravação curta de teste já sincronizada: o diagnóstico mínimo do iPhone
  confirmou recebimento e preservação dos originais, sem copiar o banco.
- A transcrição feita no Mac já pode gerar seu próprio resumo, decisões e
  tarefas com Foundation Models local. A análise é persistida no checkpoint,
  reutilizada ao reabrir e incluída explicitamente no envio ao iPhone e na
  exportação Markdown. Ela não substitui a análise oficial da versão iPhone.
  Revisões distinguem a transcrição simples da mesma transcrição com análise;
  confirmações antigas não limpam o envio novo, e resultados antigos não
  removem um resumo já recebido. Testes de evidência, falha e cancelamento
  preservam a transcrição e os falantes. Em 19/10/2026, a geração real no Mac
  e o retorno físico da análise foram confirmados na gravação curta de teste.
  O diagnóstico do iPhone registrou recebimento com análise e preservação dos
  originais. Isso valida o canal, não a qualidade de reuniões longas.
- Primeira entrega de diarização no Mac: o mesmo `OnDeviceDiarization.swift`
  usado no iPhone é compilado no companion com FluidAudio 0.14.7/Core ML.
  O adaptador lê somente janelas de até dez minutos com contexto de vinte
  segundos, preserva o original, salva perfis e janelas concluídas no
  checkpoint local e permite pausa/retomada. A quantidade de vozes é
  automática, sem pedir um número ao usuário.
- A aba Falantes mantém grupos e nomes locais do Mac separados dos grupos do
  iPhone. É possível ouvir a voz e salvar um nome. A leitura do texto no Mac
  usa alinhamento temporal conservador: frases com evidência de múltiplos
  grupos ficam sem autoria automática quando não há cobertura dominante
  suficiente. Isso não promete ausência de erros de clustering.
- O cache de leitura é calculado fora da interface e reutilizado; renomear
  não repete inferência. O envio simples e a exportação atual não incluem
  as vozes locais. Perfis acústicos nunca entram na publicação. A opção
  separada de enviar nomes e atribuições está descrita abaixo.
- Em 19/10/2026, o motor real concluiu a gravação curta de teste no sandbox
  assinado e detectou uma voz. As regressões do Mac cobrem quatro identidades
  simuladas em múltiplas janelas, falha, cancelamento, retomada, nomes e
  integridade do arquivo. 121 testes do iPhone passaram. Isso não certifica
  contagem, DER ou separação correta em reuniões reais de várias pessoas.
- Claim de `ProcessingJob`, escolha principal propagada entre aparelhos e
  validação multivoz da diarização no Mac continuam em entregas futuras.
- Escolha explícita e reversível no iPhone (20/10): em Resultados, a pessoa
  pode confirmar **Usar como principal neste iPhone** para uma versão do Mac.
  Leitura paginada, vozes, resumo, sugestões, busca e exportações usam essa
  mesma versão. **Voltar à versão do iPhone** preserva a alternativa recebida.
  A escolha fica no SwiftData local, não altera o áudio, os modelos originais,
  `activeResultID` ou o envelope oficial de origem enviado ao Mac.
  Mudanças de origem/áudio e dados inválidos exigem revisão; confirmações
  antigas não trocam uma revisão mais nova. Sem resumo ou vozes no Mac, não
  são emprestados os derivados do iPhone. Selecionar não cria lembretes/eventos,
  não repete inferência e impede tentativas automáticas desnecessárias enquanto
  a escolha for válida. A recuperação de uma tentativa incompleta no iPhone
  não apaga versões já recebidas do Mac. Não é promoção global nem claim.
  Validação final: 162 testes aprovados (189 execuções com parâmetros),
  controles/alertas conferidos em claro, escuro e texto acessível e builds
  assinados de iPhone/Mac concluídos. Ainda não instalado nem validado
  fisicamente nesta entrega; nenhuma gravação real foi alterada.
- Consistência de resultados entre versões (20/10): o envelope principal v3
  vincula explicitamente o resumo à transcrição enviada. Análises antigas ou
  sem vínculo permanecem no banco, mas não acompanham uma transcrição nova.
  O Mac não usa resumos legados sem proveniência na tela, busca ou exportação;
  o próximo envio do iPhone atualizado republica somente o resumo compatível.
  Refinamentos recebidos conferem reunião, versão, perfil, evidências e IDs,
  sem substituir análise mais recente ou registros de outra reunião.
  Uma análise local concluída após mudança/cancelamento/exclusão não é aplicada.
  Exibição de sugestões e exportação do iPhone também recusam análise sem
  evidência da transcrição atual, sem apagar o histórico.
  Esta é uma etapa de confiabilidade anterior à promoção explícita, não a
  implementação de claim distribuído nem uma nova certificação física.
  Validação: 150 testes aprovados no simulador (166 execuções com parâmetros),
  regressões isoladas de contratos/exportação/offline no Mac e builds Debug de
  iPhone e Mac concluídos. Esta atualização ainda não foi instalada.
- Exclusão coordenada (20/10): confirmação no iPhone, fila atômica independente
  do SwiftData, lápide terminal no registro CloudKit e limpeza das cópias no
  Mac. Retentativa offline/parcial e proteção contra envios tardios. Não infere
  exclusões históricas pela ausência no iPhone. Validação sintética descrita
  em `docs/TESTING.md`; o ciclo real em dois aparelhos ainda precisa ser validado.
- Correção da confirmação (20/10): alerta nativo central conforme referências
  Apple no Figma, com UUID capturado antes de dispensar o diálogo. Mac passa a
  iniciar exclusão pela barra, menu de contexto e Delete na sidebar, com fila
  offline persistente. 143 testes do iPhone e regressões isoladas do Mac passaram;
  conferidas capturas claro/escuro/texto acessível e abertura/cancelamento no Mac.
- Revisão local de grupos no Mac: `Mesclar com…` exige confirmação e mantém
  o nome do destino. Até vinte mesclagens podem ser desfeitas, inclusive após
  reabrir o app. A camada de correção é vinculada à transcrição e ao hash da
  identificação acústica; confirmações obsoletas são rejeitadas. Texto,
  timestamps, análise, nomes originais e perfis acústicos são preservados.
  Leitura e amostras usam os grupos corrigidos sem repetir inferência. Essa
  revisão não é enviada automaticamente ao iPhone. Testes sintéticos cobrem encadeamento,
  desfazer persistente, cache, dados inválidos e preservação dos originais;
  não certificam qualidade de separação multivoz em reuniões reais.
- Revisão individual no Mac: o menu de cada parágrafo permite atribuir todas
  as suas palavras a uma voz existente, separar como nova voz, deixar sem
  identificação ou restaurar a atribuição automática (respeitando mesclagens
  de grupos). O histórico de até vinte correções inclui essas ações e os
  nomes manuais são preservados ao desfazer. A leitura conserva IDs dos
  fragmentos de origem, sem corrigir só a primeira palavra de um parágrafo.
  Revisões antigas de mesclagem são lidas e migradas; schemas futuros são
  rejeitados sem sobrescrever dados. As correções são persistidas no Mac e
  só são publicadas pela opção explícita de envio com vozes.
  Testes sintéticos cobrem seleções obsoletas/inválidas, novas identidades,
  ausência explícita de autoria e paginação de quatro horas em 48 janelas.
- Publicação opcional de vozes: **Enviar com vozes do Mac** pede confirmação e
  publica uma fotografia separada de texto, atribuições, nomes e análise
  disponível no asset privado já utilizado. O contrato v3 não contém perfis
  acústicos nem histórico de correções. O envio simples continua em v2.
  Identidade baseada no conteúdo evita duplicar envios iguais; mudar nomes ou
  atribuições cria uma versão nova. O iPhone valida os IDs, mantém as versões
  recebidas em Resultados e não altera transcrição oficial, falantes ou
  resultado ativo. O agrupamento de leitura também usa IDs para não unir
  pessoas diferentes com o mesmo nome. Esta entrega exige atualização do app
  no iPhone; validação física do novo envio com vozes permanece pendente.

### Revisão visual Apple 27 — primeira etapa

- Referências oficiais de botões iOS e macOS consultadas pelo MCP do Figma,
  com variantes e imagens registradas em `docs/DESIGN-REFERENCES.md`.
- Gravar com timer escalável, estado explícito, ações grandes e adaptação
  horizontal/vertical; reprodução e amostras usam botões circulares nativos.
- Transporte do Mac com controles Liquid Glass e superfície de leitura sem
  sobreposição de vidro. Play/pause e minutagem conferidos na janela do app.
- Atividade ao Vivo com estados visualmente distintos, alternativa de duas
  linhas e previews de duas horas; a ação de parar/salvar não foi alterada.
- Builds Debug de iOS Simulator/extensão e Mac concluídos; 122 testes de
  regressão passaram em 20/10/2026. Não equivale à certificação visual física
  de Dynamic Type, Always-On e tela bloqueada. Ícone e Atalhos continuam
  pendentes da próxima revisão; nenhum app foi instalado no iPhone nesta etapa.
- Atualização instalada no iPhone em 20/10/2026, junto da proteção de retomada
  descrita acima (123 testes passando). Abertura e processo da nova compilação
  confirmados; áudio original existente, tamanho e data de modificação
  preservados na listagem antes/depois. Atualização sem desinstalar o app.
  A conferência visual humana da tela bloqueada ainda não foi certificada.

## Certificado por aceite do produto — Gate B: diarização local

O foco agora é medir a identificação local de falantes em janelas de dez
minutos, preservando identidade global e retomada por checkpoint. Cada tentativa
gera um relatório técnico local sem conteúdo da reunião: duração, cobertura das
janelas, contagem de falantes, tempo de processamento, pico de memória e CPU,
estado térmico e categoria estável de falha. Os cenários inicialmente previstos
eram 5, 30, 60 e 120 minutos.

Quando uma reunião tiver uma quantidade esperada de falantes, o mesmo relatório
também compara essa referência com a contagem detectada. Essa leitura é um
indicador de clustering, não uma métrica de DER; DER e overlap só serão aceitos
com um conjunto de referência rotulado, separado de reuniões privadas.

Em gravações com mais de uma janela, o relatório registra também quantas
fronteiras consecutivas compartilham algum cluster global. É uma evidência
agregada de continuidade de identidade, não uma afirmação de acerto; nenhum ID
de falante ou embedding é escrito no diagnóstico.

As execuções físicas podem ser etiquetadas como 5m, 30m, 60m ou 120m por
argumento de lançamento do build de diagnóstico. O diagnóstico registra se a
duração planejada foi atingida dentro de uma tolerância de 10% (limitada a dois
minutos), mas essa marca sozinha não certifica o Gate B.

Os relatórios atuais também podem ser lidos e consolidados localmente por
cenário. A consolidação apenas aponta quando existe uma tentativa tecnicamente
completa para revisão (duração planejada, todas as janelas concluídas e sem
térmica crítica); ela não aprova o Gate B nem substitui DER, sobreposição,
splits/merges ou a avaliação humana sobre uma base rotulada.

### Evidência física coletada

- 15 de outubro de 2026 — caso de 6min18s concluído no iPhone: 7 trechos de
  transcrição local em 11,96s, uma janela de diarização concluída em 4,34s,
  térmica nominal, pico de memória residente de 776,8 MB e um falante
  detectado. A quantidade esperada estava em modo automático, portanto este
  caso não avalia o desvio da contagem. O M4A original permaneceu local,
  separado dos relatórios técnicos.
- 16 de outubro de 2026 — sessão operacional de 30min30s concluída no iPhone:
  31/31 trechos de transcrição local em 54,67s e 4/4 janelas de diarização em
  16,00s; térmica nominal, bateria estável, pico de memória residente de
  754,7 MB e três vozes globais detectadas. A sessão não foi etiquetada como
  cenário controlado nem teve referência rotulada de participantes; portanto
  ela comprova cobertura e recursos, mas não aprova contagem, DER, sobreposição
  ou Gate B. O áudio original permaneceu local e não foi copiado para o
  diagnóstico.
- 16 de outubro de 2026 — validação final de 5min10s concluída no iPhone:
  6/6 trechos de transcrição local em 8,70s e 1/1 janela de diarização em
  2,60s; térmica nominal, bateria estável e um falante detectado. O áudio
  original permaneceu local e não foi copiado para o diagnóstico.
- 16 de outubro de 2026 — validação final de 30min08s concluída no iPhone:
  31/31 trechos de transcrição local em 50,79s e 4/4 janelas de diarização em
  13,98s; térmica nominal, bateria estável, pico de memória residente de
  763,4 MB e quatro vozes globais detectadas. As três fronteiras entre janelas
  compartilharam ao menos um cluster global. O áudio original permaneceu local
  e não foi copiado para o diagnóstico.

Em 16 de outubro de 2026, o responsável pelo produto aceitou o Gate B com as
validações físicas de 5 e 30 minutos acima. Os cenários de 60 e 120 minutos e
uma base rotulada para DER, sobreposição e splits/merges foram explicitamente
dispensados para esta decisão de produto; portanto não são tratados como
testados ou aprovados. Permanecem como observabilidade opcional para uma futura
versão de confiabilidade estendida.

### Evolução pós-Gate B — proteção contra mistura de interlocutores

- A diarização em blocos mantém 20 segundos de contexto acústico na fronteira
  de cada janela, mas publica somente a faixa exclusiva de cada uma; isso evita
  texto duplicado ao mesmo tempo que dá mais contexto para ligar os clusters.
- A ligação entre clusters de janelas diferentes agora é conservadora: precisa
  de similaridade alta e diferença suficiente para a segunda melhor hipótese.
  Uma incerteza vira grupos separados, que podem ser mesclados, em vez de
  fundir interlocutores distintos.
- O usuário pode ouvir amostras, revisar blocos atribuídos e separar os que
  foram misturados. Essa correção é local, não altera o áudio original e é
  explicitamente avisada antes de um reprocessamento que a substitua.
- Esta evolução é coberta por testes no iPhone, mas ainda não declara DER nem
  acerto absoluto sem uma amostra rotulada de referência.

## Deliberadamente fora desta entrega

- Inferência de fala/diarização/LLM.
- Claim distribuído de jobs entre Mac e iPhone, backend ou qualquer serviço
  externo. O CloudKit privado permanece limitado à sincronização autorizada
  entre os dispositivos Apple da própria pessoa.
- BYOAI e integrações de terceiros.

Esses itens permanecem fora para preservar o escopo local-first do MVP e não
introduzir egress de dados antes de um controle explícito do usuário.
