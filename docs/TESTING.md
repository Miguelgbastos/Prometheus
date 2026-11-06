# Testes

## Conformidade do medidor DER — 06/11/2026

- 214 controles sintéticos concordaram com md-eval 22 fixado por revisão e
  SHA-256, incluindo fronteiras decimais e sobreposição. Dois casos sem fala
  de referência são explicitamente não comparáveis e não entram nessa contagem.
- Seis testes Python do runner e regressões Swift do medidor/checkpoint
  passaram, incluindo os 120 controles exaustivos de atribuição.
- Somente ferramenta de avaliação: sem mudanças em modelos ou app distribuído,
  sem áudio privado ou medição de acurácia real. Detalhes em
  [DIARIZATION-CONFORMANCE](DIARIZATION-CONFORMANCE-2026-11-06.md).

## Exclusão durável e isolamento de CloudKit — 05/11/2026

- Mac: regressão reproduzida antes do ajuste e aprovada depois para limpeza
  de upload tardio após reabertura. Limite de cinco minutos, offline/retry,
  relógio regressivo e sync pausado conferidos com relógio controlado.
- Captura: tombstone fora do catálogo aplicado de forma durável; consulta
  atrasada não recoloca reunião excluída na fila. Demais arquivos preservados.
  Captura, recuperação e metadados simulados aprovados.
- iOS Simulator 27.2: 39 testes aprovados (66 execuções com parametrização),
  zero falhas/ignorados/avisos de execução no resultado final. Inclui os dois
  testes da tela de exclusão que inicialmente caíam ao criar CKContainer sem
  assinatura. Transporte offline agora é explícito nos testes locais; o
  transporte de produção permanece inalterado.
- Build completo Release Mac arm64 aprovado. Não houve instalação, upload,
  acesso ao iCloud real ou alteração de gravações pessoais. A confirmação
  real entre dispositivos continua pendente. Evidências em
  [SYNC-DELETION-HARDENING-2026-11-05.md](SYNC-DELETION-HARDENING-2026-11-05.md).

## Backup com fontes e preparação de beta — 03/11/2026

- 44 testes iOS em quatro suítes passaram no simulador iOS 27.2: backup,
  inspeção, restauração e transferência. Incluem ImportedAudio, recepção de
  fontes de uma restauração e reexportação byte a byte. Schema 2 agora é válido;
  o caso negativo de versão desconhecida passou a usar schema 3.
- A primeira execução sem assinatura falhou antes de conectar XCTest em
  `CKContainer.init`. O host injeta transporte offline quando XCTest está
  ativo; o app normal conserva seu transporte CloudKit. Não houve acesso a
  gravações pessoais nem testes reais de exclusão no iCloud.
- Mac: backup/inspeção/restauração, fontes, transferência simulada, exclusão,
  metadados, paridade/EventKit simulado, captura/recuperação e processamento
  automático passaram. Renders nativos fazem parte dos respectivos runners.
- Sete cenários com Foundation Models local passaram em
  `run-prompt-quality-checks.sh`. Nenhuma criação de lembrete/evento real.
- Adaptador de checkpoint nativo e DER passaram; referência draft é recusada
  para pontuação. Nenhuma referência auditiva de reunião real foi fabricada.
- Archive iOS 1.0 (2) e exportação App Store foram concluídos. O IPA exportado
  passou na verificação de assinatura/perfil/equipe/Production/privacidade e
  extensão. Archive de desenvolvimento não é pacote de distribuição; metadados
  Finder no archive intermediário não foram confundidos com falha no IPA
  reempacotado e assinado pela exportação do Xcode.
- O verificador também recusou archive ausente, travessia de caminhos e link
  simbólico em IPAs sintéticos. Upload/processamento TestFlight, schema real
  Production e ensaios físicos continuam como verificações separadas.

## Resumo repetido sem conclusão no Mac — 28/10/2026

- Reprodução isolada, somente leitura da transcrição local de 6min19s:
  `/private/tmp/prometheus-summary-probe.log`. O modelo repetia `hasMore`
  em folhas com uma única nota, criando novas subdivisões e inferências.
  A sonda foi interrompida depois de reproduzir o comportamento.
- Após a correção, `/private/tmp/prometheus-summary-probe-fixed.log` concluiu
  com `RESULT valid=true summaryEmpty=false items=4`. O resultado da sonda
  não foi gravado no app e os logs não incluem texto da reunião.
- Subdivisão agora depende de saturação estrutural (seis itens), não de um
  booleano contraditório do modelo. Isso não certifica exaustividade semântica
  da extração. A divisão nunca corta uma lista produzida para fazê-la caber.
- Tokenização por lotes, divisão recursiva apenas quando excede o contexto e
  reutilização dos custos dos schemas/instruções. Fixture com 1.000 runs
  verifica menos de 100 consultas, preservando todas as palavras e âncoras.
- Limites de tentativa: 128 gerações; tempo total de 10 a 30 minutos conforme
  a duração da fonte; cada chamada recebe no máximo o tempo restante. Mantido
  o fence de resposta tardia para modelo que ignora cancelamento.
- Resumo inválido tem erro próprio, sem acusar incompatibilidade da
  transcrição. Erros de análise/orçamento pausam a etapa até nova tentativa
  explícita na instância atual; não reiniciam a cada cinco minutos. Reiniciar
  o app reavalia a fila. Falhas transitórias de rede mantêm a recuperação.
- Aprovados: `run-analysis-policy-checks.sh`, `run-automatic-processing-checks.sh`
  e `run-diarization-checks.sh`. Logs `/private/tmp/prometheus-summary-policy-checks.log`,
  `/private/tmp/prometheus-summary-queue-checks.log` e
  `/private/tmp/prometheus-summary-speaker-checks.log`. Fixtures provam que
  resumo rejeitado preserva transcrição/vozes, não repete STT, não é publicado
  e pode ser tentado novamente sem repetir a inferência concluída.
- Build Mac aprovado e assinatura estrita validada:
  `/private/tmp/prometheus-summary-fix-mac-build.log`. App reaberto com a correção;
  a gravação real de 1h29min retomou o enriquecimento, ainda sem conclusão
  certificada neste registro. A versão do iPhone ainda não foi atualizada.
- Suíte compartilhada `MeetingAnalysisPromptTests`: 25 testes aprovados no
  iPhone simulado; `build/summary-fix-2026-10-28.xcresult` e
  `/private/tmp/prometheus-summary-fix-ios-tests.log`. O Xcode emitiu aviso de
  parsing do número do SDK, mas encerrou com `TEST SUCCEEDED`.
- Após reabrir, os checksums dos dois M4A continuaram iguais aos recibos e os
  checkpoints mantiveram 7/90 trechos completos. O estado da reunião longa
  avançou para novas chamadas de notas; isso não certifica seu resumo final.

## Fila automática após gravação no Mac — 28/10/2026

- Diagnóstico da sessão real encerrada às 11:13: o áudio final estava íntegro,
  com duas fontes não silenciosas. Consultas do coordenador retornaram
  `unknownItem` para o registro pai enquanto a publicação ainda estava pendente.
  Após a publicação, a tentativa manual concluiu e persistiu a transcrição.
- A fila agora exclui capturas presentes em `pendingCaptureIDs` de ambas as
  fases de coordenação. A tela informa espera de envio, sem apresentar uma
  falha genérica de conexão. Só a confirmação do envio libera o processamento.
- Registro pai temporariamente ausente usa `sourceNotPublished`, com nova
  tentativa em 15 segundos (avaliada no tick periódico, de 30 segundos).
  Outros erros CloudKit continuam sendo propagados; lápides não são ignoradas.
- `MacChecks/run-automatic-processing-checks.sh` aprovado em
  `/private/tmp/prometheus-publication-race-checks.log`: envio malsucedido
  mantém zero consultas de claim e zero STT; envio confirmado libera uma única
  transcrição e análise; pai ausente não cria claim, recebe aviso específico
  e retoma pelo tick sem clique após ficar disponível. Regressões de fallback,
  exclusão, leases, recursos e retomada também passaram.
- Testes usam áudio sintético e CloudKit simulado; não reprocessam a reunião
  pessoal. A validação do retorno de uma nova gravação real continua pendente.
- Build Mac e assinatura estrita aprovados, log
  `/private/tmp/prometheus-publication-race-build.log`. A instância pessoal
  permaneceu aberta gerando resumo; não foi reiniciada durante essa etapa.

## Importação de áudio externo — 28/10/2026

- iPhone: `build/external-audio-import-final-2026-10-28.xcresult`, aprovado:
  8 testes Swift Testing (conversão parametrizada WAV/AIFF/CAF) e 3 XCTest,
  incluindo revisão visual e regressão do fluxo de exclusão.
- iPad: `build/external-audio-import-ipad-2026-10-28.xcresult`, aprovado:
  a mesma suíte de 8 testes e 3 XCTest de revisão e biblioteca adaptativa.
  São execuções por plataforma; não representam testes exclusivos adicionais.
- Cobertura: AAC M4A preservado byte a byte, conversão PCM real com energia
  audível, checksum, duplicatas, cancelamento, arquivo inválido/symlink,
  limite de tamanho, conflito com captura, persistência SwiftData e exclusão
  das cópias privadas sem alterar o documento escolhido.
- Mac: `MacChecks/run-capture-checks.sh`, aprovado; importação real WAV → AAC,
  origem preservada, deduplicação/reabertura, recuperação de recibo completo,
  prazo operacional independente da data histórica e uma publicação simulada.
  Log final: `/private/tmp/prometheus-external-audio-last-checks.log`.
- Revisões nativas claras/escuras e acessibilidade em
  `build/external-audio-import-review-2026-10-28/`. Render Mac usa janela
  oculta; nenhum app pessoal foi reiniciado para gerar as imagens.
  O snapshot escuro não reproduz corretamente o contraste dos botões glass
  na janela oculta; a conferência desses controles em janela Mac visível
  permanece pendente. A geração de PNG não certifica essa aparência.
- Builds iOS físico e Mac aprovados; assinaturas verificadas com
  `codesign --verify --deep --strict`. Logs em
  `/private/tmp/prometheus-external-audio-device-build.log` e
  `/private/tmp/prometheus-external-audio-mac-final-build.log`.
- Somente áudio sintético e transporte iCloud simulado nos testes.
  Não houve instalação nesta entrega. FileProvider real, codecs MP3/AAC
  de terceiros, arquivos longos no aparelho e encerramento forçado em cada
  fronteira de persistência continuam pendentes de validação física.
- A cópia no formato recebido permanece no importador; sincronização e backup
  usam o M4A da reunião. Compartilhar diretamente para uma extensão do app
  ainda não está implementado: salvar em Arquivos e importar pela Biblioteca.

## Fluxo de um toque para gravação no Mac — 27/10/2026

- Ajuste solicitado ao citar Record Mode como referência: captura padrão do
  microfone + áudio do sistema, sem carregar ou selecionar aplicativos. Toggle
  permite só microfone. A referência é de experiência; não certifica paridade
  com todas as funções ou a arquitetura interna do ChatGPT.
- Harness de captura aprovado em `/private/tmp/prometheus-record-flow-checks.log`:
  início direto com fábrica online simulada, modo padrão, mesma sessão após
  pausa, finalização e retry. Negar a captura não chama o gravador só de microfone.
- Writer/exportador reais aprovados também sem buffers de sistema: gravação
  com única trilha identificada como microfone é exportada. Uma trilha só de
  sistema é rejeitada. Dois tons continuam presentes na cópia combinada, sem
  o tom injetado durante a pausa. Fontes originais preservadas.
- Build e assinatura Mac aprovados, log `/private/tmp/prometheus-record-flow-build.log`.
  Teste real de SCStream/Meet e permissões continua pendente; não foi instalado.

## Captura de reunião online no Mac — 27/10/2026

- `MacChecks/run-capture-checks.sh` aprovado. Regressões existentes de captura,
  retomada, permissões negadas, fonte obsoleta, recuperação e fila offline;
  novos checks em `MacOnlineCaptureChecks.swift` usam buffers PCM sintéticos.
- Writer real gera MOV com duas trilhas AAC; exportador real gera M4A audível
  com ambas. Duração de dois segundos após remover pausa de dois segundos;
  projeção espectral confirma 440/880 Hz e ausência do tom injetado na pausa.
  Exportar/repetir não modifica bytes das fontes. Na versão inicial, fonte
  ausente impedia publicar; a seção acima substitui essa regra para sistema
  silencioso. Finalização repetida, retry após falha e recuperação de MOV
  fechado mantêm identidade e não duplicam reunião.
- Renders da tela de produção em claro/escuro, 600/800 pt, em
  `build/online-capture-review-2026-10-27/`. Estado sintético, sem SCStream,
  microfone, biblioteca ou iCloud reais. Claro/escuro de 600 pt inspecionados.
- `run-library-restore-checks.sh` e `run-automatic-processing-checks.sh`
  aprovados após a mudança da recuperação para assíncrona. Incluem restauração,
  rollback, histórico, prioridade de captura, leases e retomadas de pipeline.
- Logs: `/private/tmp/prometheus-online-checks.log`,
  `/private/tmp/prometheus-online-restore-checks.log` e
  `/private/tmp/prometheus-online-automatic-checks.log`.
- Build Mac e assinatura estrita aprovados; log
  `/private/tmp/prometheus-online-final-build.log`. `git diff --check` sem erros.
  O SDK emite avisos de depreciação dos métodos de compatibilidade do writer;
  os testes acima exercitam o caminho real de codificação/exportação.
- NÃO validado: permissões reais, SCStream Chrome/Meet, fones/troca de entrada,
  captura longa ou force-quit. Fontes separadas ficam locais, fora do contrato
  CloudKit/backup atual; a diarização usa o M4A combinado. Não reinstalado nem
  iniciado na instância pessoal nesta rodada. Ver `ONLINE-RECORDING.md`.

## Horários com período nas sugestões — 27/10/2026

- **19 testes em duas suítes aprovados** no simulador, em
  `build/organizer-clock-period-2026-10-27.xcresult`; log
  `/private/tmp/prometheus-organizer-clock-tests.log`.
- Casos numéricos de manhã/tarde/noite, horário de 24 horas e meia-noite
  explícita conferem o instante esperado no fuso da captura. Casos ambíguos,
  contraditórios e minutos incompletos exigem revisão, sem fim confirmado.
- Regressões incluem mudança de horário de verão, datas inválidas, metadados
  inventados, separação tarefa/evento e recibos/reservas de criação.
  Usam dados e escritores simulados; nenhum compromisso pessoal foi criado.
- Compilações Mac/iPhone e verificação estrita das duas assinaturas aprovadas.
  Logs: `/private/tmp/prometheus-organizer-clock-mac-build.log` e
  `/private/tmp/prometheus-organizer-clock-ios-build.log`. `git diff --check`
  sem erros. Apps não reinstalados nesta rodada.

## Qualidade de falantes e ações — 27/10/2026

- Regressão focada: **81 testes aprovados em quatro suítes** no simulador
  iPhone 18 Pro, em `build/speaker-actions-quality-2026-10-27.xcresult`.
  Cobre ligação acústica, checkpoints, histórico de correções e evidências
  das sugestões. Log: `/private/tmp/prometheus-speaker-actions-tests.log`.
- Depois da extração da guarda compartilhada de negação, **25 testes de
  MeetingAnalysisPromptTests aprovados**, incluindo seis casos com destinatário
  explícito e uma frase que confirma uma reunião antes de negar outra ação.
  Resultado: `build/speaker-actions-final-2026-10-27.xcresult`; log
  `/private/tmp/prometheus-speaker-actions-final-tests.log`. É uma repetição
  focada de parte da regressão, não deve ser somada como testes distintos.
- Runner acústico do Mac aprovado com vetores e intervalos sintéticos:
  `/private/tmp/prometheus-speaker-reciprocal-checks.log`. Disputas entre vozes
  muito próximas são rejeitadas; correspondências recíprocas claras mantêm IDs.
  Inclui concorrente ambígua e fala limpa insuficiente. Não mede DER real.
- Modelo Apple local: caso sintético “negação com destinatário” aprovado com
  três proibições. Foram preservadas como decisões, sem tarefas ou eventos
  sugeridos. Log: `/private/tmp/prometheus-directed-negation-model-check.log`.
  Nenhuma reunião pessoal, criação no EventKit ou envio ao iCloud foi usado.
- A guarda lexical é conservadora e não cobre toda paráfrase. Mais abstenção
  acústica pode criar grupos extras; falta medir a precisão em áudio rotulado.
- Builds Debug para Mac e dispositivo iOS aprovados, com ambas as assinaturas
  verificadas por `codesign --verify --deep --strict`. Logs:
  `/private/tmp/prometheus-speaker-actions-mac-build.log` e
  `/private/tmp/prometheus-speaker-actions-device-build.log`.
  `git diff --check` sem erros. Esta entrega não foi instalada nos aparelhos.

## Correção do fechamento ao excluir — 27/10/2026

- **11 testes aprovados**, zero falhas, ignorados ou runtime warnings em
  `build/deletion-fix-check-2026-10-27.xcresult`; log
  `/private/tmp/prometheus-deletion-fix-check.log`.
- A LibraryView de produção foi hospedada com banco sintético em memória e
  iCloud desativado. Cancelar mantém os registros/células; três confirmações
  consecutivas chegam a zero registros/células mantendo o mesmo UICollectionView.
  Uma exclusão fora da tela, com detalhe aberto, também limpa a navegação por UUID.
- Os testes anteriores de diário/CloudKit e aparência do alerta continuam
  aprovados. Os testes simulam os handlers e o ciclo nativo do alerta, não um
  gesto físico no iPhone pessoal. Nenhuma gravação pessoal foi excluída para testar.
- Evidência, detalhes das tentativas e diferença entre simulador iOS 27.0 e
  aparelho iOS 27.2 em `docs/INCIDENT-DELETE-2026-10-27.md`.
- Build para dispositivo iOS e assinatura aprovados; log
  `/private/tmp/prometheus-deletion-fix-build.log`. Não reinstalado nesta entrega.

## Captura circular e navegação do iPad — 27/10/2026

- Validação focada de captura/retomada/layout: **96 testes aprovados**, zero
  falhas ou ignorados (`Test-Prometheus-2026.10.27_08-25-51--0300.xcresult`).
  Runner Mac de captura/recuperação/fila offline também aprovado, sem microfone
  ou iCloud reais (`/private/tmp/prometheus-tablet-mac-capture.log`).
- Player fixo renderizado com áudio CAF sintético, cabeçalho, texto acessível
  e menu compacto. A coleta de diagnósticos demorou 600 segundos depois de os
  testes passarem; `/private/tmp/prometheus-tablet-player-tests.log` terminou
  com `TEST SUCCEEDED`. Capturas em `ipad-player/` na pasta de revisão.
- Cinco testes de layout e proteção da sessão passaram em `verified.xcresult`,
  sem runtime warnings. Foi usada a opção documentada
  `-collect-test-diagnostics never` para dispensar o sysdiagnose extra, mantendo
  os testes e as asserções habilitados. O player só libera sessão que ativou e
  nunca a desativa quando uma captura está ativa.
- Confirmação final depois de preservar também a propriedade da sessão quando
  preparar o player falha: **cinco testes aprovados**, zero falhas, ignorados ou
  runtime warnings em `build/tablet-layout-review-2026-10-27/final.xcresult`.
  Capturas em `ipad-final/`; log `/private/tmp/prometheus-tablet-final-verification.log`.
  A única alteração textual posterior usa “neste aparelho” para áudio preservado,
  de modo que o iPad não seja identificado como iPhone.
- Build final para dispositivo iOS aprovado e assinatura verificada com
  `codesign --verify --deep --strict`; log
  `/private/tmp/prometheus-tablet-device-build.log`. Versão pronta para instalar,
  sem instalação/reabertura dos aplicativos pessoais nesta entrega.
- Builds de Mac e simulador iOS aprovados. Logs
  `/private/tmp/prometheus-tablet-{mac,ios}-build.log`.
- Primeira execução visual no simulador iPad Pro 13 M5 aprovada: dois testes
  renderizam a biblioteca, as quatro seções da reunião, modo escuro, retrato,
  paisagem, janela estreita e controle de captura pronto/ocupado. Banco em memória
  com reunião sintética, sem gravar áudio nem criar tarefas/eventos reais.
- Capturas em `build/tablet-layout-review-2026-10-27/ipad/`; resultado
  `Test-Prometheus-2026.10.27_08-15-25--0300.xcresult`. A inspeção encontrou
  o título oculto pelo seletor de seções; foi adicionado cabeçalho próprio ao
  conteúdo da reunião. Os avisos de arquivo ausente e transcrição indisponível
  pertencem à fixture sem áudio/modelos, não são falhas de reunião pessoal.
- Controle Mac renderizado isoladamente em claro/escuro em
  `build/tablet-layout-review-2026-10-27/mac/`. Esse render verifica o controle
  compartilhado e sua posição no rodapé, não a biblioteca pessoal completa.
- A primeira inicialização do simulador passou por migração de dados do sistema;
  a mensagem Xcode `invalidDigitCount(94232)` não impediu os testes de layout.
  Não houve instalação em dispositivo físico nesta etapa.
- A tentativa de regressão completa no iPhone ficou sem concluir o relatório,
  com o runner encerrado e o processo Xcode preso. Após cancelamentos sem
  resposta, somente esse processo de teste foi finalizado. O log parcial
  `/private/tmp/prometheus-tablet-regression.log` não certifica a suíte completa;
  a validação seguinte usa destino iPad e execução sem paralelismo.

## Apps Apple — permissões no iPhone — 26/10/2026

- Regressão completa aprovada: **308 testes distintos / 362 execuções**, zero
  falhas ou testes ignorados; nenhum runtime warning no relatório estruturado de
  `Test-Prometheus-2026.10.26_10-08-29--0300.xcresult`.
- Novos testes cobrem mapeamento real dos estados EventKit, entrada sem solicitar
  acesso, autorização apenas do app escolhido, recusa, restrição, erro, retorno
  dos Ajustes e serialização de toques rápidos. Usam autorização simulada, sem
  abrir permissões reais nem criar eventos ou lembretes.
- Capturas de modo claro, escuro e texto de acessibilidade exportadas para
  `build/apple-apps-review-2026-10-26/` e inspecionadas visualmente. Em texto
  ampliado a lista permite rolagem e as linhas adotam disposição vertical.
- Build genérico de iPhone e assinatura aprovados (`codesign --verify --deep --strict`;
  `/private/tmp/prometheus-apple-apps-build.log`).
  Não houve instalação física nesta entrega nem validação dos diálogos reais
  de permissão. Há avisos preexistentes de variável fraca não modificada nos
  testes de ciclo de vida da biblioteca.
- As primeiras tentativas apontaram arquivo fora da pasta de fontes e import
  EventKit ausente no teste de layout; ambos corrigidos antes da regressão final.

## CloudKit conectado e atualização instalada — 26/10/2026

- Regressão do simulador: **300 testes / 352 execuções aprovadas**, zero falhas,
  ignorados ou runtime warnings no relatório estruturado de
  `Test-Prometheus-2026.10.23_23-04-58--0300.xcresult` (execução anterior retomada
  nesta entrega). Os três novos testes usam o polling real do coordinator com
  transporte simulado: importação integral sem eco/IA, retry após falha de rede
  sem reunião parcial e exclusão concorrente sem ressurreição.
- Runner Mac conferiu publicação da restauração com manifesto/arquivos íntegros,
  ACK persistente e uma única chamada de upload após nova tentativa. A mensagem
  antiga “zero uploads” na linha final do runner é histórica; a asserção atual
  exige um upload completo no transporte falso e nenhum segundo upload.
- Regressões de captura/offline/retomada e processamento automático também
  aprovadas. Logs `/private/tmp/prometheus-cloud-{capture,auto}-regression.log`
  e `/private/tmp/prometheus-cloud-transfer-{tests,mac-checks}.log`.
- Builds finais iPhone e Mac: `BUILD SUCCEEDED`; ambas as assinaturas passaram
  por `codesign --verify --deep --strict`. Logs
  `/private/tmp/prometheus-cloud-{iphone,mac}-build.log`.
- iPhone atualizado sem desinstalar/resetar dados: bundle
  `05E82CE6-941F-409A-96BC-EAE703630B5C/Prometheus.app`; instalação e abertura
  confirmadas por `devicectl`. Evidências `prometheus-cloud-{install,launch}.json`,
  respectivos logs e `prometheus-cloud-processes.json` em `/private/tmp`.
- Antes da atualização, consulta restrita não encontrou `active-recording.json`;
  Mac sem arquivo de captura aberto. Instância antiga encerrada normalmente;
  Debug canônico atualizado reaberto, processo único 6414. UI mostrou biblioteca
  atualizada e resultados existentes, sem aviso de erro de sincronização.
- **Não foi ensaiada uma restauração pessoal real atravessando o CloudKit.**
  O novo fluxo está conectado e instalado, mas esse gate físico continua
  pendente. Novas versões posteriores ao snapshot restaurado não o sobrescrevem.
- A primeira tentativa foi interrompida pelo limite do serviço de aprovação,
  antes dos builds/instalação; não considerar aquela tentativa instalação bem
  sucedida. A retomada de 26/10 é a evidência de instalação acima.

## Base da transferência integral — 23/10/2026

- Regressão no simulador iPhone 18 Pro/iOS 27: **297 testes distintos / 349
  execuções aprovadas**, zero falhas, ignorados ou runtime warnings no relatório
  estruturado. Resultado `Test-Prometheus-2026.10.23_22-56-10--0300.xcresult`;
  log `/private/tmp/prometheus-transfer-iphone-tests.log`.
- Onze novos testes / dezoito execuções cobrem recepção e adoção efetiva com
  AAC sintético/SwiftData em memória (`cloudKitDatabase: .none`): IDs/vínculos
  preservados, áudio/partes, análises/resultados e versão refinada selecionada
  com grupo de falantes independente da transcrição original.
- Retry idêntico não modifica título/notas editados; mesma identidade com
  revisão/origem diferente é conflito. Captura/edições pendentes bloqueiam
  importação; falha antes de save não deixa reunião visível nem áudio próprio.
  Arquivo alterado após verificação é detectado novamente antes do commit.
- Corrupção de áudio/documento, protocolo desconhecido, caminho inseguro,
  tamanho/hash inválidos, partes sem índice, transcrição parcial e vínculos de
  falante/seleção inválidos são recusados. Cancelamento ocorre com o download
  já iniciado e limpa somente a preparação nova, preservando o arquivo remetente.
- Runner Mac `run-library-restore-checks.sh` aprovado com oferta produzida pelo
  `MacLocalRecordingStore`, revisão estável, recepção integral e documento com
  nomes/resultados. Verifica que a oferta referencia o original sem criar ZIP
  ou copiar horas de áudio. Log `/private/tmp/prometheus-transfer-mac-checks.log`.
- Builds Mac e iPhone: `BUILD SUCCEEDED`, sem warnings/erros do app nos logs
  `/private/tmp/prometheus-transfer-{mac,iphone}-build.log`. Testes iniciais foram
  corrigidos para informar a duração obrigatória do modelo de fixture; essa
  tentativa com erro de compilação não conta como validação aprovada.
- **Nenhum upload/polling CloudKit novo está ligado a esses componentes.** Não
  houve envio ao iCloud, microfone/IA reais, instalação/reabertura de apps,
  importação do backup pessoal ou ensaio físico entre aparelhos. Não declarar
  sincronização integral pronta. A próxima integração está em `LIBRARY-TRANSFER.md`.
- Nenhum layout foi modificado nesta etapa; renders executados pelo runner
  existente correspondem à revisão de restauração já entregue, não a uma nova UI.

## Restauração local no Mac — 23/10/2026

- `bash MacChecks/run-library-restore-checks.sh`: fixture AAC de 1 segundo,
  ZIP de produção e leitura independente pelo `unzip` do macOS. Recuperação
  efetiva no store, novos IDs/vínculos/nomes/análise, reexportação com histórico,
  deduplicação por origem/hash, biblioteca alterada e destino já existente.
- Falha injetada antes de publicar limpa somente novas pastas; retirada do
  índice simula lote interrompido, invisível ao scanner e reconciliado antes
  da próxima tentativa. O recibo contém somente IDs, não conteúdo da reunião.
  Isso não substitui teste físico com encerramento forçado/armazenamento cheio.
- Controller: preparar, cancelar, descartar, confirmação obsoleta e confirmação
  efetiva com biblioteca temporária. Captura bloqueada durante commit. Transporte
  falso confirma zero uploads para as cópias locais; envio manual também é
  bloqueado, sem alegar que o iPhone recebeu dados. Sem microfone/IA/nuvem reais.
- Renders da revisão: `build/mac-library-restore-review/`, claro/escuro em
  560 e 800 pt. Conferidos visualmente; não representam interação com o alerta
  de confirmação nem importação de um backup pessoal. Referência Figma nativa.
- Regressões: `run-capture-checks.sh` e `run-automatic-processing-checks.sh`
  aprovadas com armazenamento/transporte sintéticos. Caso adicional da fila
  exige zero STT/enriquecimento automático para `state=restored`.
- Regressão iPhone no simulador: **286 testes distintos / 331 execuções
  aprovadas**, zero falhas/ignorados/runtime warnings no relatório estruturado.
  Resultado `Test-Prometheus-2026.10.23_22-38-30--0300.xcresult`; log
  `/private/tmp/prometheus-mac-restore-iphone-regression.log`.
- Encontrado um defeito compartilhado na limpeza: URLs do mesmo diretório
  com/sem dica de barra final eram comparadas como diferentes. Corrigida a
  comparação do caminho do pai, mantendo UUID/link checks; regressão com ambas
  as formas. O ZIP reexportado já era íntegro, confirmado por CRC/SHA/unzip.
- Tentativas iniciais rejeitadas não contam como sucesso: isolamento Swift 6,
  asserções de teste com leitura lançadora e ordem de parâmetros do fixture.
  O runner de captura precisava incluir a dependência dos Atalhos já existente;
  corrigido sem substituir código de produção por stub.
- Logs finais: `/private/tmp/prometheus-mac-restore-checks.log`,
  `prometheus-mac-restore-{capture,auto}-regression.log`,
  `prometheus-mac-restore-{iphone-,}build.log`, todos sob `/private/tmp`.
- Builds finais Mac e iPhone concluídos com `BUILD SUCCEEDED`, sem warnings ou
  erros do app. A última validação também corrigiu uma mensagem de entrega que
  ignorava a condição de restauração local e sugeria enviar ao iPhone; o
  controller/transporte agora bloqueiam o envio incompleto de forma explícita.
- Sem instalação/reabertura dos apps pessoais e sem restaurar a biblioteca da
  pessoa usuária. Sincronização integral de históricos recuperados no Mac,
  somente textos/subconjuntos e ensaios físicos permanecem pendentes.

## Restauração manual no iPhone — 23/10/2026

- Regressão no iPhone 18 Pro iOS 27 simulado: **285 testes / 329 execuções
  aprovadas**, zero falhas, ignorados ou runtime warnings no relatório
  estruturado. Log `/private/tmp/prometheus-restore-release-tests.log`;
  resultado `Test-Prometheus-2026.10.23_21-13-41--0300.xcresult` no DerivedData.
- Treze testes da restauração usam M4A AAC sintético e SwiftData em memória
  explicitamente local. Cobrem áudio/partes, nomes e remapeamento de vínculos;
  repetição e hash conhecido; biblioteca alterada; edição pendente/captura;
  rollback antes de save; falha simulada depois de save com áudio preservado;
  reconciliação de recibo; arquivo de destino existente; áudio inválido;
  cancelamento, confirmação obsoleta e limpeza restrita de staging expirado.
- Encontrada e corrigida a retomada automática por mudança de versão do
  pipeline: jobs restaurados sem texto agora exigem Processar agora, mesmo
  em uma atualização futura do pipeline normal. Não há novas tentativas
  artificiais contabilizadas nem restauração de claims/filas operacionais.
- Rodadas anteriores falharam: uma asserção com `try` em expressão composta;
  configuração do container de teste habilitando CloudKit automático em vez
  de `.none`; e a política antiga de retomada. A tentativa de teste que ficou
  presa ao finalizar foi encerrada, sem matar o app pessoal. Só rodadas com
  resultado final aprovado contam como validação. Avisos do Xcode sobre a
  representação do SDK não são crashes do app.
- O runner Mac de backup/leitor também passou: ZIP/CRC/SHA conferidos pelo
  `unzip` do sistema e pelo leitor de produção, somente fixtures.
  Log `/private/tmp/prometheus-restore-archive-final.log`.
- Builds finais iPhone e Mac: **BUILD SUCCEEDED**, sem warnings/erros do app,
  assinaturas verificadas. Logs `/private/tmp/prometheus-restore-{iphone,mac}-build.log`.
  O build Mac valida compatibilidade dos componentes compartilhados, não uma
  implementação de restauração direta no Mac. Uma alteração final apenas
  parentetizou `flatMap` para eliminar aviso de sintaxe, sem mudar a condição.
- Renders da revisão nativa em claro/escuro e Dynamic Type accessibility5
  estão em `build/library-restore-review-2026-10-23/iphone/`. Não abrem arquivos
  pessoais nem tocam no botão de confirmar a restauração.
- Não certificados: restauração física de backup pessoal, disco cheio real,
  fechamento forçado/power loss, todos os provedores de Arquivos, VoiceOver
  físico ou sync pós-restauração entre dispositivos. Não houve instalação,
  mudança de consentimento ou schema CloudKit. A restauração direta no Mac e
  somente textos continuam pendentes; limites em `LIBRARY-RESTORE.md`.

## Verificação do backup salvo — 23/10/2026

- Regressão final no iPhone 18 Pro iOS 27 simulado: **271 testes / 315
  execuções aprovadas**, zero falhas, ignorados ou runtime warnings no
  relatório estruturado. Log `/private/tmp/prometheus-inspection-final-tests.log`;
  resultado `Test-Prometheus-2026.10.23_20-53-53--0300.xcresult` no DerivedData.
- Cobertura: backup com áudio/somente textos; leitura sem modificação; arquivo
  truncado; corrupção de payload; schema desconhecido; hash falso; entrada
  extra; UUID duplicado; caminho inválido; symlink; compressão/criptografia
  inesperada; atributos, contagens, tamanhos e offsets inconsistentes; mudança
  da origem durante a verificação; cancelamento e captura ativa. Testes usam
  somente fixtures, nunca biblioteca ou backup pessoal.
- O leitor de produção também foi exercitado pelo runner Mac de backup,
  com áudio sintético de mais de 2 MiB e ZIP conferido pelo `unzip` do sistema.
  Log `/private/tmp/prometheus-inspection-archive.log`.
- Builds finais iPhone e Mac: **BUILD SUCCEEDED**, sem warnings/erros do app,
  assinaturas verificadas. Logs `/private/tmp/prometheus-inspection-{iphone,mac}-build.log`.
  A suíte mantém dois avisos antigos `weakOwner` nos testes de vida útil;
  avisos do Xcode sobre a representação do SDK não são crashes do app.
- Renders nativos da tela de resultado inspecionados em claro/escuro no Mac,
  560/800 pt; iPhone em claro/escuro e texto de acessibilidade, em Form rolável.
  Evidências em `build/backup-inspection-review-2026-10-23/`. O runner Mac usa
  janela offscreen, sem abrir o app pessoal. Não certifica VoiceOver físico.
- Seleção por provedor Arquivos/iCloud Drive físico e arquivos reais acima
  de 4 GiB ainda não foram certificados. O ZIP não possui assinatura digital;
  verificação de integridade não autentica o autor nem autoriza importação.
- Não há escrita de restauração nesta entrega. Nenhum backup pessoal foi
  aberto, alterado ou enviado, e os apps pessoais não foram reinstalados.
  Primeira compilação do leitor revelou chamadas sem `try`, corrigidas antes
  dos testes aprovados. Persistência e sincronização dos dados não mudaram.

## Backup portátil — atualização instalada — 23/10/2026

Atualização solicitada instalada no iPhone sem desinstalação/reset. Consultas
restritas antes da instalação e abertura não encontraram `active-recording.json`.
Instalação e abertura confirmadas, processo 21544 no novo bundle
`BFD865BA-BA6C-4E43-A93B-42B387E7272E/Prometheus.app`.
Evidências: `/private/tmp/prometheus-backup-install.json`,
`/private/tmp/prometheus-backup-launch.json`,
`/private/tmp/prometheus-backup-processes.json` e os dois arquivos
`prometheus-backup-{install,before-launch}-capture-check.json` em `/private/tmp`.

Mac: gravador apresentava “Iniciar gravação”, sem arquivos de captura abertos.
Instância anterior encerrada normalmente; reaberto o Debug canônico já validado,
processo único 63691. Confirmados em interface Ajustes → Portabilidade →
Exportar biblioteca em ZIP e o formulário de backup com duas reuniões locais.
Não foi preparada/exportada uma cópia da biblioteca pessoal. Assinaturas dos
dois apps verificadas. Instalação/abertura não certificam gravação nova,
salvamento físico do ZIP ou precisão de IA. Nenhum dado foi apagado.

## Backup portátil da biblioteca — 23/10/2026

- Regressão final: **261 testes / 288 execuções aprovadas**, zero falhas,
  ignorados ou runtime warnings no relatório estruturado. Simulador iPhone
  18 Pro iOS 27, execução serial. Log
  `/private/tmp/prometheus-backup-acceptance.log`; resultado
  `Test-Prometheus-2026.10.23_19-34-40--0300.xcresult` no DerivedData.
- Nove testes de backup cobrem integridade, preservação do original,
  ausência de áudio, caminhos inseguros, symlinks, alteração durante a cópia,
  cancelamento, limpeza restrita e descarte apenas da cópia temporária.
  A biblioteca SwiftData usada nesses testes é sintética/em memória.
- ZIP64 validado pelo `unzip` do sistema, CRC, SHA-256 de cada entrada e
  comparação byte a byte do áudio sintético de pouco mais de 2 MiB.
  Log `/private/tmp/prometheus-backup-archive-acceptance.log`.
  O suporte estrutural ZIP64 não certifica uma exportação real acima de 4 GiB.
- Builds finais iPhone e Mac: **BUILD SUCCEEDED**, sem warnings/erros do app;
  assinaturas verificadas com sucesso. Logs
  `/private/tmp/prometheus-backup-{iphone,mac}-final-build.log`.
- Inspeção visual dos renders nativos claro/escuro no iPhone e no Mac;
  captura adicional do iPhone com texto de acessibilidade, em formulário
  rolável. Evidências em `build/backup-review-2026-10-23/`.
  Os quatro renders Mac são offscreen, não uma janela pessoal ativa.
- Uma tentativa anterior revelou metadados de arquivo em cache: o teste
  de alteração da origem falhou. A leitura final passou a usar `fstat/lstat`
  e o teste passou nas regressões seguintes. Tentativas concorrentes de
  execução do simulador foram interrompidas e não contam como aprovação.
- Não houve exportação da biblioteca pessoal, instalação, importação ou
  teste físico de gravação nesta rodada. Salvar via Arquivos/iCloud Drive e
  pelo painel do Mac ainda requer validação manual. A restauração automática
  não faz parte desta entrega; detalhes em [LIBRARY-BACKUP.md](LIBRARY-BACKUP.md).

## Atualização instalada — meeting-v4-reconciled — 23/10/2026

A pedido da pessoa usuária, o build validado foi instalado como atualização
no iPhone, sem desinstalação nem reset de dados. Consulta restrita antes da
instalação e antes da abertura não encontrou `active-recording.json`.
Instalação e abertura confirmadas pelo dispositivo; processo 19753 observado
no novo bundle `D6E9E908-A3AC-414B-9A63-3BB98A18358C/Prometheus.app`.
Evidências em `/private/tmp/prometheus-v4-{install,launch}.log`,
`/private/tmp/prometheus-v4-{install,launch,processes}.json` e
`/private/tmp/prometheus-v4-{install,before-launch}-capture-check.json`.

Mac: assinatura verificada; interface e arquivos abertos não indicavam captura
ativa. Instância anterior encerrada normalmente, sem encerramento forçado;
reaberto apenas o app Debug canônico do DerivedData. Confirmados processo único
28804, ausência de flags de preview e biblioteca real com as duas gravações
existentes. Nenhum áudio foi apagado ou regenerado, e não houve novo build
durante a instalação. Instalação/abertura não certificam uma nova gravação,
precisão acústica ou criação/sincronização física de tarefas e eventos.

## Falantes e ações — meeting-v4-reconciled — 23/10/2026

- Regressão final no simulador: **251 testes / 278 execuções aprovadas**,
  zero falhas, ignorados e runtime warnings no relatório estruturado.
  Log `/private/tmp/prometheus-quality-final-ios-tests.log`; resultado
  `Test-Prometheus-2026.10.23_11-45-45--0300.xcresult` no DerivedData.
  Inclui tempos Speech incompletos, ordem lexical, clipping sem interseção,
  intervenções curtas, nomes/histórico, metadados legados, recibos concorrentes,
  origem alterada, confirmação explícita e descarte de inferência tardia.
- Builds assinados finais iPhone e Mac: **BUILD SUCCEEDED**, sem warnings/erros
  do app em `/private/tmp/prometheus-quality-final-{iphone,mac}-build.log`.
  A compilação da suíte mantém dois avisos antigos `weakOwner` em testes de
  vida útil. O aviso do Xcode ao interpretar o número do SDK não é crash nem
  runtime warning do app. Regressão das etapas Mac aprovada em
  `/private/tmp/prometheus-quality-final-diarization.log`.
- Modelo Apple local real: **seis cenários sintéticos aprovados** na fonte
  final, `/private/tmp/prometheus-actions-six-final.log`. Critérios reforçados:
  negação sem compromisso; uma tarefa Ana/amanhã e nenhum evento duplicado;
  encontro às 15h sem inventar sala/responsável; cancelamento posterior sem
  ação ativa; prazo final sexta; duas tarefas independentes Ana/Bruno.
  Não é certificação geral: o modelo ainda pode omitir prazo na própria citação,
  e seis textos curtos não representam reuniões longas, todo nome/paráfrase ou
  toda expressão temporal. A revisão humana permanece obrigatória.
- Tentativas anteriores **falharam**: delimitadores na citação, resposta
  malformada, recusa nos detalhes agregados, prazo ausente, pessoas fundidas e
  confirmação duplicando tarefa. Os logs negativos foram preservados em
  `/private/tmp/prometheus-actions-six-{cases,cases-2,minimal}.log` e
  `/private/tmp/prometheus-actions-semantic-diagnostic.log`. O primeiro PASS
  tinha critérios fracos e não certifica a versão final. A solução usa esquemas
  menores por etapa/campo, validação literal, bloqueio conservador de evento
  sem evidência e confirmação explícita para coalescer cópias da mesma fala.
  Nenhum guardrail Apple foi desativado, nenhum processo Apple foi encerrado.
- Políticas puras: 13 avaliações de evidência/reconciliação e dois cenários
  de timeout/cancelamento aprovados em
  `/private/tmp/prometheus-quality-final-policy.log`. Uma dependência simulada
  ignora cancelamento: nova chamada fica bloqueada até ela terminar, e sua
  resposta tardia não volta ao resultado. Não prova aborto interno do SDK.
- Mac: paridade de revisão e coordenação aprovadas em
  `/private/tmp/prometheus-quality-final-parity.log`. Usa escritores/CAS
  simulados: duas ações na mesma citação, IDs regenerados, recibos após
  reabertura, rede indisponível, sync/origem alterados durante await e ACK
  ambíguo. Não é transação conjunta CloudKit/EventKit nem dedup universal.
  Consistência e metadados aprovados em
  `/private/tmp/prometheus-quality-{analysis-consistency-final,metadata-final}.log`.

O runner acústico compila com Speech/FluidAudio, mas os intervalos avaliados
são sintéticos. `/private/tmp/prometheus-acoustic-reference-synthetic.json`
contém apenas métricas agregadas de seis fixtures: segundos corretos,
confusão, abstenção e sobreposição prevista. Silêncio/sobreposição de referência
ficam separados do denominador; mapping desconhecido nunca vira acerto. Um
caso com quatro grupos certos e outro com quatro grupos inteiramente trocados
provam que a contagem sozinha não aprova qualidade. **Não é DER nem teste de
precisão das gravações reais.** É necessário rotular trechos consentidos para
medir mistura/fragmentação antes de trocar o modelo acústico.

Renders nativos de revisão: seis capturas iPhone (claro/escuro/acessível), oito
Mac (claro/escuro, 600/800 pt). Primeiro seletor de data acessível cortava texto;
foi corrigido e capturado novamente em
`build/quality-review-2026-10-23/iphone-final/`. Mac em
`build/quality-review-2026-10-23/mac/`. Zero permissões solicitadas e zero
escritas pelos harnesses. VoiceOver físico e janela ativa não certificados.

**A rodada de implementação/testes não instalou nem reabriu os apps pessoais.**
A instalação posterior autorizada está registrada no início deste documento.
Nenhum áudio/reunião pessoal foi lido,
apagado ou regenerado; nenhum lembrete/evento ou registro CloudKit real foi
criado por esses testes. Os dois aparelhos precisam da atualização para a
proteção nova de criação. Permanecem pendentes: fluxo físico de confirmação
EventKit, reserva CloudKit real entre aparelhos e precisão acústica real.

## Template meeting-v2 — 23/10/2026

- Regressão final iPhone aprovada: Swift Testing reportou 201 testes em 13
  suítes e XCTest executou 9 testes, sem falhas. Log
  `/private/tmp/prometheus-meeting-v2-approved-regression.log`; resultado
  `Test-Prometheus-2026.10.23_10-03-05--0300.xcresult` no DerivedData do projeto.
  Inclui testes determinísticos de citação/âncora, marcador numérico, nome
  explícito, negação, cancelamento, divisão longa, contexto excedente,
  síntese sem itens novos e prioridade de tarefa no fim de reunião longa.
- Builds assinados dos dois apps: BUILD SUCCEEDED em
  `/private/tmp/prometheus-meeting-v2-approved-{mac,ios}-build.log`.
- Mac: consistência e paridade aprovadas em
  `/private/tmp/prometheus-meeting-v2-verified-{consistency,parity}.log`;
  leitura/busca/sync aprovadas em
  `/private/tmp/prometheus-meeting-v2-reading-release.log`.
- Motor Apple real executado em três transcrições sintéticas: negação e
  cancelamento sem nova sugestão de agenda; decisão+tarefa com âncora 10s;
  reunião futura disponível na política real de revisão de Calendário.
  Log `/private/tmp/prometheus-meeting-v2-model-quality-final-acceptance.log`.
  Nenhum EventKit, iCloud ou áudio pessoal foi usado nessa sonda.
- Sondas iniciais falharam: tarefa negada foi sugerida, citação trouxe marcador
  e 10.000 virou 10000. Esses casos motivaram a barreira de negação e a
  resolução pela citação no trecho real. Uma reunião combinada foi classificada
  como decisão (válido); a aceitação verifica a política real de sugestão,
  não exige que todo encontro seja followUp.
- Não é certificação de precisão geral, reuniões longas reais, data/hora de
  evento ou responsável sempre identificado. A citação não prova a semântica
  da interpretação. Datas estruturadas/contextuais permanecem pendentes.
- Entrega em 23/10: instalada no iPhone sem desinstalação; abertura e processo
  confirmados no novo bundle. Logs `/private/tmp/prometheus-meeting-v2-{install,launch}.log`.
  Mac anterior encerrado normalmente; build Debug atual reaberto na biblioteca
  real, sem flags de prévia. Uma instância normal e assinatura verificadas.
  Nenhuma anotação existente foi regenerada. Não é novo teste físico de IA,
  gravação ou sincronização. Documentação em `docs/ANALYSIS-TEMPLATE.md`.

## Acompanhamento por etapa — 22/10/2026

- Entrega: atualização assinada instalada no iPhone sem desinstalação;
  abertura confirmada pelo `devicectl` e processo no novo bundle instalado.
  Logs: `/private/tmp/prometheus-processing-status-{install,launch}.log`.
  Mac anterior encerrado normalmente e build Debug atual reaberto; uma única
  instância confirmada e novo painel visível na biblioteca. Isso não certifica
  ligação/retomada, gravação longa ou fluxo automático físico ponta a ponta.
- iPhone: **199 testes / 226 execuções aprovadas**, sem falhas, ignorados ou
  runtime warnings em `/private/tmp/prometheus-processing-status-release-check.xcresult`.
  Inclui progresso por etapa, valores não finitos, regressão de progresso,
  callbacks de outra reunião/tentativa e render em texto padrão/acessível.
- Mac: `run-automatic-processing-checks.sh` aprovado com espera por sync,
  automação desligada e captura; fases concluídas; source/request alterado;
  edição de título/notas sem invalidar resultado; nova tentativa idempotente;
  falta de energia bloqueando retry; e falha ao persistir fila sem falso sucesso.
  `/private/tmp/prometheus-processing-status-delivery-checks.log`.
- `run-diarization-checks.sh`: callbacks de resumo → falantes observados nas
  fases reais do motor simulado. Após falha de voz, retomada anuncia só falantes
  e preserva o resumo. `/private/tmp/prometheus-processing-status-diarization.log`.
- Repetidos e aprovados: seleção/busca/sync de versões e consistência de análise,
  `/private/tmp/prometheus-processing-status-{reading,analysis}.log`.
- Builds assinados: `/private/tmp/prometheus-processing-status-ios-build.log`
  e `/private/tmp/prometheus-processing-status-mac-delivery-build.log`.
- Renders: 16 combinações Mac (quatro estados × claro/escuro × 360/600 pt),
  sem executar ações; seis capturas iPhone (três fases × padrão/acessível).
  Imagens conferidas em `build/processing-status-2026-10-22/`.

Um harness inicial trocava o hosting controller antes de terminar a transição
de aparência. Foi substituído por um único controller com estado observado,
e a regressão completa repetida. Há dois avisos de compilação em testes de
vida útil já existentes (`weakOwner` nunca reatribuído); os builds do app não
apresentaram warning/erro. Mensagens do Xcode sobre o build do SDK não foram
tratadas como diagnóstico de crash do app.

Callbacks antigos são cercados por UUID de reunião + geração efêmera antes
de atualizar interface, atividade ou checkpoints SwiftData. Testes da política
não equivalem a uma nova sessão real de Speech/FluidAudio ou a interrupção
física. A fila continua usando os checkpoints duráveis existentes; feedback
de tela e backoff local não são uma nova garantia de execução com o app fechado.

Nenhuma gravação pessoal foi lida, nenhum calendário/lembrete foi criado e
nenhuma instalação/reabertura do app físico foi feita nesta rodada. O teste
CloudKit real anterior não foi repetido. Os novos builds aguardam atualização;
ligação/retomada, tela bloqueada e execução entre aparelhos continuam pendentes.

## Atualização instalada — 22/10/2026

Build final da retomada das cinco sequências instalado no iPhone sem
desinstalação. Antes da instalação e antes da abertura, consulta restrita não
encontrou `active-recording.json`. Instalação confirmada pelo dispositivo;
abertura posterior confirmou processo do app e extensão (PID 15927/15929).
Logs: `/private/tmp/prometheus-five-update-install.log` e
`/private/tmp/prometheus-five-update-launch.log`.

Mac anterior encerrado normalmente e build Debug assinado atual reaberto no
caminho canônico de DerivedData. Processo único observado (PID 84714), assinatura
verificada e janela real confirmou biblioteca disponível/atualizada. Não houve
reset de banco, exclusão de gravação nem reinstalação limpa. Abertura não
certifica processamento completo, gravação longa ou ligação/tela bloqueada.

## Retomada das cinco sequências — 21/10/2026 à noite

- Regressão final: **194 testes / 221 execuções aprovadas**, sem falhas,
  ignorados ou runtime warnings, em
  `/private/tmp/prometheus-five-resume-verified.xcresult`.
- Builds assinados Mac e iOS: **BUILD SUCCEEDED**, sem warnings/erros do app,
  em `/private/tmp/prometheus-five-resume-mac-final-build.log` e
  `/private/tmp/prometheus-five-resume-ios-final-build.log`.
- `run-automatic-processing-checks.sh`: checkpoint frio só em disco retoma
  enriquecimento sem abrir reunião; ausente/parcial não chama STT e não
  bloqueia a reunião seguinte; ticks repetidos não repetem a geração/envio.
  Também repetidos fallback, recursos/energia, lease e preservação original.
  Log: `/private/tmp/prometheus-five-reopen-auto-verified.log`.
- Repetidos e aprovados: diarização/etapas independentes, escolha/busca/sync
  de versões, exclusão, edição concorrente de metadados e paridade de
  sugestões para Lembretes/Calendário. Logs
  `/private/tmp/prometheus-five-resume-{diarization,reading,deletion,metadata,parity}.log`.
  Esses cenários usam dependências simuladas, não chamadas reais de EventKit,
  CloudKit, microfone ou modelos. Não recertificam a qualidade acústica.
- Layout da Atividade ao Vivo: 18 combinações de 320/371/408 pt × texto
  padrão/acessível × gravando/pausado/interrompido, com duração de 99:59:59.
  Todas medem até 160 pt, sem margens de tela inteira do hosting controller.
  Duas horas cabem em uma linha em claro/escuro. Formatação testa duração
  negativa/infinita e estados completos de acessibilidade. Capturas reais do
  componente SwiftUI renderizado: `build/live-activity-2026-10-21/`.

Uma primeira montagem faltava importar AppIntents; corrigido. Medição inicial
incluía indevidamente as safe areas da tela do app; removidas no harness.
Um teste adicional de uma linha evidenciou espaçamento duplicado no botão;
o mínimo de toque foi movido para fora do conteúdo do controle nativo e a
regressão completa repetida. Nenhuma tentativa anterior com falha foi contada
como aprovada. Aviso do Xcode ao interpretar o build do SDK não consta como
runtime warning do app no resultado estruturado.

Esta rodada não reinstalou apps, não encerrou processos de gravação e não leu
nem alterou reuniões pessoais. Os builds estão prontos para atualização;
os apps em execução podem continuar na versão anterior. Permanecem pendentes
ligação/retomada e Atividade ao Vivo físicas, VoiceOver/Siri reais e o fluxo
automático completo entre iPhone e Mac. O teste CloudKit assinado anterior
está descrito abaixo e não foi repetido nem ampliado para dados pessoais.

## Interrupção por ligação e continuidade AAC — 21/10/2026 à noite

- Build iOS assinado: `/private/tmp/prometheus-call-delivery-build.log`,
  **BUILD SUCCEEDED**, sem warnings/erros do app.
- Testes específicos: **4/4 aprovados**, sem falhas, ignorados ou runtime
  warnings, em `/private/tmp/prometheus-call-targeted-final.xcresult`.
- Regressão completa: **191 testes / 218 execuções aprovadas**, zero falhas,
  ignorados ou runtime warnings, `/private/tmp/prometheus-call-regression.xcresult`.
  Exclusão offline também confere remoção da pasta de partes da reunião.
- `run-m4a-continuation-checks.sh`: montagem real de AAC sintético, mesmo
  sessionID, reset do relógio, writer recusado, retry e bytes originais
  preservados. Fallback de montagem Apple M4A exercitado, não passthrough.
- Mac `run-automatic-processing-checks.sh` e `run-deletion-checks.sh` repetidos
  e aprovados após organizar arquivos de checkpoints arquivados por gravação.

Uma tentativa inicial ficou aguardando o simulador/clonagem e foi encerrada;
não foi contada como aprovada. Após boot explícito do aparelho virtual existente
e execução sem paralelismo, os resultados acima foram lidos do xcresult, não
apenas da mensagem de sucesso. Não houve reset do simulador ou banco.

Ainda não há certificação de uma ligação física com a nova continuidade.
Atualização instalada no iPhone sem desinstalação, após consulta sem diário
de captura ativa. Abertura confirmada e processo observado (PID 14136).
O M4A anterior manteve nome, tamanho aproximado e data de modificação; não
foi copiado/escutado nem validado por hash neste diagnóstico. Consulta
pós-abertura não retornou relatório de crash do Prometheus. Isso não prova
estabilidade longa nem recuperação de um trecho perdido antes da atualização.
Detalhes, preservação das partes e limites do diagnóstico anterior em
`INCIDENT-CALL-RESUME-2026-10-21.md`. Não confundir teste de arquivos sintéticos
com captura de microfone, chamada real ou uma reunião de horas.

## Cinco sequências automáticas — 21/10/2026

Regressão final iPhone: **187 testes / 214 execuções, zero falhas, ignorados ou
runtime warnings**, em `/private/tmp/prometheus-five-final-tests.xcresult`.
Inclui lease separado de enriquecimento, persistência após fallback, fonte
alterada com mesmo ID, ausência de repetição e limpeza por exclusão terminal.

Verificações Mac desta entrega, com dependências/voz/backend simulados:

- `run-automatic-processing-checks.sh`: STT → resumo/vozes, reabertura sem
  repetir, fallback, perda de energia nas três fases e retomada dos trechos.
- `run-diarization-checks.sh`: resumo/vozes independentes; falha posterior não
  descarta resumo; indisponibilidade do resumo ainda permite concluir vozes;
  correção humana/revisão atualiza a tela e preserva evidência/original.
- `run-metadata-sync-checks.sh`, `run-deletion-checks.sh`: conflitos, edição
  durante awaits, cache offline, lápides e ausência de ressurreição.

**Transporte real assinado no Mac, CloudKit Development:** diagnóstico Debug
`-validateCloudRoundTrip` passou às 13:12:17 UTC. Fixture AAC sintética de cerca
de 0,5 s, sem microfone. Upload/download com hash igual, combinação e conflito
de título/notas, claim exclusivo, asset de resultado retornado após reabertura
e limpeza do claim/áudio/resultado com lápide terminal. Só o UUID da fixture
foi excluído; nenhuma reunião real foi inspecionada ou apagada. Relatório:
`~/Library/Containers/com.miguelbastos.prometheus.mac/Data/Library/Application Support/Prometheus/Validation/cloud-roundtrip-result.json`.

**iPhone físico:** atualização sem desinstalação; databaseUUID permaneceu
`6EC06858-9B18-4F18-9C6B-5708C87A592D`. Build abriu e processo foi observado
às 10:16 (PID 12558). Listagem de crash do Prometheus continha apenas os dois
relatórios históricos de 20/10, sem novo relatório nesta verificação.
Ausência de crash no startup não certifica sessão longa.

**Limites:** o diagnóstico real de nuvem usa o Mac assinado e dois clientes
lógicos do protocolo, não dois aparelhos físicos. Pendentes: ponta a ponta
iPhone ↔ Mac em uso real, dois Macs, mudanças reais de energia/Wi‑Fi, captura
longa, precisão de múltiplas vozes, Siri/VoiceOver e criação real no EventKit.
Não foram alterados permissões, conta, Wi‑Fi ou energia do usuário. Nenhum
compromisso/lembrete real foi criado. Conferência visual de Ajustes Mac em
claro concluída; Atividade ao Vivo bloqueada/Dynamic Island físicos pendentes.

## Agendas do Mac e vida útil da biblioteca — fechamento em 21/10/2026

Regressão de iPhone concluída em 20/10 às 18:50: **185 testes / 212 execuções,
zero falhas, ignorados e runtime warnings**, em
`Test-Prometheus-2026.10.20_18-50-15--0300.xcresult`. Resultado reconsultado
em 21/10. Inclui a matriz pura de condições das agendas e dois testes de
vida útil: handler retém o container e a subárvore substitui um contexto
temporário pelo contexto principal do proprietário correto.

Em 21/10, builds Debug assinados de iPhone e Mac: BUILD SUCCEEDED, sem
warnings de compilação nos logs `prometheus-schedules-ios-delivery-2026-10-21.log`
e `prometheus-schedules-mac-delivery-2026-10-21.log` em /private/tmp.
Instalação final no iPhone concluída como atualização, sem desinstalar,
limpar o banco ou remover originais. Mac reaberto no caminho canônico Debug;
Ajustes exibem as três agendas, pt-BR pronto e sincronização ativada.
Nenhuma permissão ou preferência foi alterada durante essa conferência.

`run-automatic-processing-checks.sh`: PASS com energia/rede e reconhecedor
sintéticos. Sem condição, nem a lease é assumida. Cobre energia sem Wi‑Fi,
Wi‑Fi + energia, perda de energia no download e no STT, liberação de posse,
checkpoint preservado, retomada por outro trabalhador com o mesmo transcriptID,
envelope/deadline inalterados e ausência de novo processamento de conclusão.
`run-metadata-sync-checks.sh`, `run-reading-search-sync-checks.sh`, captura,
exclusão/offline, paridade e consistência de análise também passaram em 21/10.
Os testes não desconectam a rede, não mudam a alimentação física, não abrem
microfone nem enviam fixtures para iCloud/EventKit.

### Diagnóstico físico da abertura

Na primeira instalação de 20/10 houve SIGTRAP em SwiftData durante
`applyPendingLocalDeletions`, na consulta da biblioteca. O endereço foi
conferido contra o binário e os símbolos correspondentes do iOS 27.0.1;
o caminho dependia de um container não retido. A correção vincula o contexto
ao proprietário da biblioteca e retém o container no handler de background.
Não houve tentativa de corrigir isso apagando dados. Nenhum banco completo,
áudio ou transcrição do usuário foi copiado para investigar.

Após a correção, o processo principal foi observado ativo; um encerramento
posterior por sinal 9 ficou sem causa certificada e não deve ser descrito
como estabilidade longa aprovada. Na consulta de 21/10, os únicos relatórios
de crash Prometheus continuavam sendo os dois SIGTRAP anteriores à correção.
Isso é evidência limitada de abertura, não certificação de gravação longa,
interrupções, primeiro desbloqueio após reboot ou migração de qualquer schema.

Agendas reais em MacBook com energia/rota alteradas e sincronização física
de títulos/notas ainda pendentes. Resumo/diarização automáticos e refinamento
pós-fallback não foram implementados por esse incremento.

## Títulos, notas e conflitos iPhone↔Mac — 20/10/2026

Regressão final: **182 testes / 209 execuções, zero falhas, ignorados e
runtime warnings**, em `Test-Prometheus-2026.10.20_18-37-04--0300.xcresult`.
Oito novos testes de domínio/transporte/SwiftData e uma captura de layout.
Builds Debug assinados Mac/iPhone: `prometheus-metadata-mac-delivery-build.log`
e `prometheus-metadata-ios-delivery-build.log`, ambos BUILD SUCCEEDED.
As verificações de paridade, captura, fila automática, exclusão/offline,
consistência e leitura/busca/sync do Mac também passaram.

`bash MacChecks/run-metadata-sync-checks.sh`: PASS com CAS simulado e /tmp.
Testa edições em campos diferentes, conflito durável, escolha com token,
reabertura de cache, proteção de editor aberto, escrita local durante cache,
sync pausado e remoção do estado junto da reunião. iPhone testa bootstrap sem
alterar envelope/áudio, disputa CAS, perda de ack após commit, parent ausente,
lápide concorrente, schema futuro, preservação de digitação durante await,
persistência em novo ModelContext e ausência de reinserção após exclusão.

Capturas dos controles reais em claro/escuro e Accessibility XXXL:
`build/metadata-review-2026-10-20/`. Texto ampliado permite rolagem; botões
usam retângulo arredondado para não cortar rótulos multilinha. Comparação
de título/notas longas e adoção da versão remota foram conferidas também na
janela nativa Mac `-previewMetadataConflict -previewLight`, com transporte
pausado e diretório temporário isolado. Não representa CloudKit físico.

Não foi feita instalação no iPhone nesta etapa. Falta testar o novo campo
`meetingMetadata` no iCloud real entre duas instalações atualizadas; não
certificar schema Production, propagação com apps fechados ou migração física
de SwiftData a partir de testes em memória/simulador.

## Leitura principal, busca e pausa de nuvem no Mac — 20/10/2026

Build Debug macOS assinado: `prometheus-reading-sync-delivery-build.log`,
BUILD SUCCEEDED. Regressão iPhone: **173 testes / 200 execuções, zero falhas,
ignorados e runtime warnings**, em
`Test-Prometheus-2026.10.20_18-18-47--0300.xcresult`.

`run-reading-search-sync-checks.sh`: PASS com transporte falso e /tmp;
escolha/reabertura/restauração, fontes obsoletas, exportação da versão
escolhida, busca de checkpoints fechados, acentos/timestamp, preservação de
arquivo inválido, bloqueio de todas as rotas remotas durante pausa, retomada
de envio sem nova transcrição e exclusão local enquanto offline.
Captura, fila automática, paridade e consistência de análise também passam.
Exclusão/offline/reabertura também passam (`run-deletion-checks.sh`).
O worker respeita tanto a preferência de atendimento quanto a pausa de sync.

Janela nativa de Ajustes conferida com idioma pt-BR pronto e Apple Intelligence
disponível (estado, não inferência certificada). Em `-previewReading`,
escolha/restauração e achado exclusivo do Mac foram conferidos com dados
isolados. A navegação por Enter foi acrescentada após a revisão do botão na
sidebar. Não houve criação EventKit, áudio, IA ou upload de fixture reais.
Não certifica todas as janelas, temas, tamanhos ou fluxos físicos.

Após a demonstração, reaberta a compilação normal (sem `-previewReading`),
com biblioteca real vazia e atualização concluída. A janela real de Ajustes
mostrou “Sincronizar neste Mac” ativado. Nenhuma alteração da preferência foi
necessária para essa conferência; os testes usam `persist: false`.


## Paridade funcional Mac — 20/10/2026

Build Debug macOS assinado concluído (`prometheus-mac-parity-delivery-build.log`).
Regressão iPhone: **173 testes / 200 execuções, zero falhas, ignorados e runtime
warnings**; `Test-Prometheus-2026.10.20_18-03-58--0300.xcresult`.

`run-parity-checks.sh`, `run-capture-checks.sh` e
`run-automatic-processing-checks.sh`: PASS com dados temporários, escritor
EventKit falso, dispositivo sintético e cloud simulado. Cobrem sugestões,
validação de datas, análise obsoleta, repetição entre janelas/reabertura,
reserva após commit ambíguo, recibo inválido, edição local preservada após
refresh/reabertura, cache legado, exclusão de metadados, JSON e cópia imutável
do original. Captura inclui comandos App Intents e idioma persistido; a fila
automática respeita a preferência desativada.

Não foram criados itens reais no Lembretes/Calendário nem executados Siri,
microfone ou inferência reais. A conferência das novas janelas ficou pendente:
o Mac estava bloqueado. A instância antiga não foi encerrada. O
[mapeamento de paridade](MAC-PARITY.md) registra as lacunas sem certificá-las.


## Coordenação inicial do Mac — 20/10/2026

Resultado final: **173 testes / 200 execuções, zero falhas/ignorados/runtime
warnings**, em `Test-Prometheus-2026.10.20_17-50-49--0300.xcresult`.
Essa última rodada inclui o timer de fallback independente de sync ativo.
Builds assinados de iPhone e Mac concluídos em sequência, após evitar disputa
do banco de build do Xcode. As versões foram atualizadas sem desinstalação;
abertura/processos conferidos. Isso não certifica tráfego/IA entre aparelhos reais.

`bash MacChecks/run-automatic-processing-checks.sh`: PASS do trabalhador
completo com AAC sintético, reconhecedor falso e backend temporário: captura
prioritária impede início, fila cria checkpoint, resultado fica acessível
apenas pelo claim concluído e outra instância não repete inferência. A cópia
original mantém SHA-256. Captura, exclusão e consistência do Mac também passam.

`AutomaticMacProcessingTests` usa backend CloudKit falso com CAS/versionamento
e cópia persistente de assets em pasta temporária. Não consulta iCloud real,
não liga microfone e não executa IA. Cobre pedido explícito/agenda/idioma,
fingerprint estável após encode/decode, exclusividade, takeover por expiração,
rejeição de proprietário antigo, retry de conflito, conclusão durável sem
reprocessar, exclusão dos assets/claim e corrida de perda de posse no upload.
O caso com dois serviços concorrentes exige só um vencedor; a lease próxima
do deadline não pode estender fallback. A recepção no iPhone preserva o
original e os modelos oficiais, escolhe o texto e conclui a espera sem duplicar.

O teste físico ainda precisa de iPhone com Preferir Mac + agenda Automática,
Mac aberto e mesma conta, download/STT real, interrupção de rede e fallback.
O cenário de dois Macs físicos não está certificado. Resumo/vozes automáticos,
outras agendas e refinamento automático pós-fallback estão fora deste incremento.


## Captura nativa do Mac — 20/10/2026

`bash MacChecks/run-capture-checks.sh`: PASS com áudio AAC sintético,
dispositivo falso, transporte vazio/offline e pastas temporárias. Não solicita
microfone nem acessa gravações ou iCloud reais. Cobre permissão negada/pendente,
sessão única, pausa idempotente, retomada negada e retomada no mesmo dispositivo,
stop idempotente, checksum/original imutável, reabertura, recuperação de áudio
legível, preservação de container inválido, refresh vazio/offline sem apagar
capturas, callback de sessão antiga e falha/retry de salvamento sem duplicar.

`run-deletion-checks.sh` e `run-analysis-consistency-checks.sh`: PASS após a
integração. Build Debug assinado de `Prometheus Mac`: BUILD SUCCEEDED.
Permissão textual no Info.plist gerado e entitlement `audio-input=true`
conferidos no produto assinado. UI real aberta sem ligar o microfone.

Validação física pendente: permitir microfone, falar por 30 segundos, pausar,
retomar, parar; conferir reprodução, duração sem o intervalo pausado,
reabertura e transcrição. Também testar minimizar/bloquear tela, troca de
microfone, quit normal e sessão longa. Sono explícito/force-quit não equivalem
a minimizar: o M4A pode ficar incompleto; não declarar esse cenário certificado.
O complemento Mac → iPhone foi implementado posteriormente no mesmo dia.

### Transporte de capturas Mac → iPhone

Resultado final: **167 testes, 194 execuções incluindo parâmetros, zero
falhas/ignorados/runtime warnings** em `Test-Prometheus-2026.10.20_17-16-02--0300.xcresult`.
Builds Debug assinados de Mac e iPhone concluídos e instalados sem remover o
app. A abertura e os processos foram conferidos; o original do iPhone
manteve tamanho/data. Isso valida instalação/migração e não substitui a
gravação física e o trânsito real de uma captura do Mac no iCloud.

`PhoneMacRecordingImportTests`: áudio AAC sintético, banco em memória e
transporte falso. Cobre sync desativado, recebimento integral, identidade
estável após reabertura, ausência de eco de upload, preservação de título/notas
locais, publicação da versão do Mac sem inferência no iPhone, primeira escolha
principal, exclusão durante download, corrupção/retry e rejeição de caminho,
schema, origem e conflito de bytes locais. Os testes existentes da versão
principal e da exclusão continuam como regressão.

`run-capture-checks.sh`: também cobre envio pendente offline, retomada online,
ack durável, reabertura e ausência de reenvio dos mesmos bytes. Usa somente
transporte falso; não cria reuniões no iCloud da pessoa.

Validação física: gravar no Mac, parar, aguardar status de envio ao iCloud,
abrir o iPhone na mesma conta com sync ativo e conferir Biblioteca/reprodução.
Transcrever no Mac e enviar uma versão; conferir texto e resumo no iPhone.
Esse roteiro físico não deve ser marcado como concluído apenas pelo build ou
pelas simulações. Mac tenta novamente no polling de 30 s; iPhone consulta em
primeiro plano a cada 60 s. Não há push/background delivery certificado.


Os testes unitários validam políticas puras: perfil de processamento, fallback
de trinta minutos, duração extensa, resultados versionados, margem de espaço e
o caminho seguro quando Apple Speech não está disponível. A compilação do
target de testes é feita para o simulador.

O simulador iOS desta máquina não possui os assets de Apple Speech instalados;
por isso ele serve para validar indisponibilidade e UI de degradação, não a
qualidade de reconhecimento. Uma validação de transcrição exige um iPhone ou
outro ambiente com `SpeechTranscriber.isAvailable == true` e um M4A de fala
conhecida.

Antes de beta, o `RecorderLab` deve executar sessões de 5 minutos a 8 horas,
com rota Bluetooth, tela bloqueada, interrupções, pouco espaço e recuperação
após encerramento inesperado. Esse é um gate de confiabilidade, não uma tarefa
de interface.

## Escolha de versão principal local — 20/10/2026

`MeetingVersionSelectionTests` cobre somente dados sintéticos, com SwiftData
isolado. Valida escolha explícita/idempotente, restauração, persistência em
disco/reabertura, bytes do original preservados e igualdade do envelope CloudKit
antes/depois da escolha. Leitura, busca, resumo, sugestões e exportação usam a
mesma versão e os nomes correspondentes. Ausência de resumo/vozes do Mac não
empresta derivados do iPhone.

Onze variações de origem, áudio, captura, payload e escolha inválida/futura
confirmam fallback com aviso e preservação dos dados. Confirmações obsoletas,
processamento em curso e tentativa de limpar uma escolha nova são rejeitados.
Uma versão válida sem transcrição no iPhone não reabre inferência automática;
a limpeza de uma transcrição incompleta não apaga a alternativa recebida nem
sua origem. Uma análise legada inválida pode ser reparada pela mesma versão
de texto/vozes com análise válida, sem mudar a escolha.

`MeetingVersionLayoutTests` renderiza o botão, cabeçalho e alerta de produção
em tela sintética, sem banco, CloudKit ou EventKit. Confere claro/escuro,
Accessibility XXXL, enquadramento, ações e cancelamento sem execução. A mensagem
ampliada tem rolagem nativa; o teste rola a lista para capturar o botão ampliado.
Nesse tamanho, o botão usa o retângulo arredondado nativo para não recortar
texto em várias linhas com uma cápsula. Não certifica a reunião inteira,
VoiceOver físico, migração de um banco de produção ou escolha global no Mac.
Os dois testes nativos de alertas aguardam por até cinco segundos a conexão
da `UIWindowScene` em uma partida fria do simulador; falham se ela não surgir.
Não há criação artificial de cena, teste ignorado ou remoção de asserções.

A preferência é local no iPhone, não um novo campo de sincronização. Nenhuma
gravação real foi usada, excluída ou reprocessada nestes testes. A instalação e
a escolha física de uma versão recebida continuam pendentes.

Validação final: **162 testes aprovados, 189 execuções com parâmetros**, zero
falhas/ignorados no relatório
`Test-Prometheus-2026.10.20_16-49-58--0300.xcresult`. Capturas dos controles e
alertas em `build/version-selection-final-2026-10-20/`, incluindo o botão
ampliado integral após correção. Regressões de exclusão/offline e de contratos/
exportação do Mac concluíram com `PASS`. Builds Debug assinados de iPhone e
Mac concluídos; nenhum app real foi instalado ou reaberto nesta etapa.

## Consistência de análises e versões — 20/10/2026

`AnalysisVersionConsistencyTests` usa SwiftData isolado e um provedor de IA
controlado, sem inferência real ou rede. Sete testes (23 execuções com parâmetros)
cobrem:

- Envelope principal v3 com resumo vinculado à transcrição, mesmo quando há
  resumo obsoleto mais recente; análise legada sem vínculo e JSON antigo.
- Exportação do iPhone sem tarefas/resumo com evidências inválidas.
- Conclusão após nova transcrição, edição do texto/voz, mudança de duração,
  cancelamento e exclusão; nenhum resumo aplicado à versão errada.
- Atualização apenas do resultado ativo da mesma transcrição, sem tocar em
  nota manual ou em resultado de outra origem.
- Rejeição de schema, reunião, perfil, motor, resumo, tipo, IDs duplicados ou
  timestamps inválidos; persistência/reabertura e idempotência da versão válida.
- Colisões de IDs de análise e itens não alteram outra reunião no SwiftData;
  refinamento mais antigo não substitui análise atual mais recente.

`bash MacChecks/run-analysis-consistency-checks.sh` compila os contratos e o
gerador de exportação reais do Mac. Confere v3, cache legado v1/v2, vínculo
errado, tarefas sem âncora e cópia Markdown sem resumo/refinamento obsoleto.
O payload legado continua preservado, embora não seja apresentado como atual.

`bash MacChecks/run-deletion-checks.sh` também verifica que análise inválida
não substitui o cache nem entra na fila e que uma resposta remota antiga não
regride o resultado local. A conferência reabre o arquivo de cache do disco.
Os cenários anteriores de exclusão, download, offline e retomada são mantidos.

Validação final em 20/10/2026: **150 testes aprovados**, com **166 execuções**
contando os parâmetros, zero falhas e zero testes ignorados. Relatório Xcode:
`Test-Prometheus-2026.10.20_16-28-04--0300.xcresult`. Os dois executáveis de
regressão do Mac acima concluíram com `PASS`. Builds Debug assinados de
`Prometheus` para iPhone e `Prometheus Mac` concluídos; não houve instalação
nem reabertura dos apps reais nesta etapa. O aviso de extração App Intents
sem dependência no target Mac não impediu a compilação.

Os testes usam somente reuniões sintéticas. Não certificam uma nova geração
de resumo com IA real, troca física de payload v3 entre aparelhos, precisão de
diarização ou promoção da transcrição do Mac. A promoção explícita e o claim
distribuído continuam pendentes. Nenhuma gravação real foi alterada nesta etapa.

## Reconstrução da tela durante captura

Em 20/10/2026, corrigido `RecordingEngine.recoverAfterLaunch`: antes de
consultar o diário ou reconciliar atividades antigas, exige estado ocioso ou
de falha e ausência de finalização em andamento. Não transforma uma captura
interrompida em ociosa quando o SwiftUI recria a tela. O teste
`viewRecreationMustNotRecoverAnInMemoryRecording` cobre os estados de gravação,
pausa, interrupção e solicitação de permissão como bloqueantes, e ocioso/falha
como elegíveis. Os 123 casos de `PresencaTests`, `ChunkedTranscriptionTests` e
`MacTranscriptionImportTests` passaram no simulador em 20/10/2026.

Essa é evidência de política e regressão, não uma nova certificação física
de interrupção por ligação, áudio de duas horas ou tela bloqueada.

## Controles de Siri e Atalhos

`RecordingIntentControlTests` usa um gravador simulado em memória, sem
microfone, banco, iCloud ou alteração do roteador global do app. Cobre
pausa/retomada do mesmo proprietário, comandos repetidos, interrupção,
sessão ausente, permissão pendente, falha, finalização em andamento e
verificação do estado após cada ação. Uma falha de retomada não vira sucesso.
O teste de recursos lê os arquivos `AppShortcuts.strings` pt-BR/en do bundle
compilado, conferindo as quatro frases e o token `${applicationName}`.

Em 20/10/2026, 134 testes passaram no simulador: `RecordingIntentControlTests`,
`PresencaTests`, `MacTranscriptionImportTests` e `ChunkedTranscriptionTests`.
O metadado extraído contém os três App Shortcuts e o corpus SSU gerado pelo
Xcode contém as frases corretas em pt-BR/en. Isso não prova reconhecimento
da fala pela Siri ou execução real dos controles no iPhone.

Compilação com os três atalhos instalada no iPhone em 20/10/2026, sem
desinstalação e sem diário de captura ativa. A abertura e o processo da nova
versão foram confirmados; banco e WAL locais continuaram presentes com os
mesmos tamanhos. A instalação não encerra a validação física descrita abaixo.

Validação física pendente, sem usar reunião importante:

1. Com o iPhone desbloqueado e uma captura curta ativa, execute **Pausar
   gravação** em Atalhos e confira que timer/estado ficam pausados.
2. Execute **Retomar gravação** e confira continuidade da mesma sessão.
3. Repita os comandos: não devem criar arquivo, reunião ou sessão adicional.
4. Finalize pelo app; o áudio deve ser salvo automaticamente e conter ambos
   os trechos. Ao executar Retomar sem captura, deve ser exibido um erro.
5. Repita pela Siri em português do Brasil; se bloqueado, o iPhone deve
   exigir autenticação local antes da execução.

Não marcar esse roteiro como concluído somente porque o build ou os testes
simulados passaram.

## Mac / Biblioteca offline e fila de refinamentos

### Exclusão sincronizada — 20/10/2026

`RecordingDeletionTests` cobre intenção atômica e reabertura, confirmação
persistente sem esquecer o ID, fila inválida preservada, exclusão offline e
retomada, encerramento entre intenção e remoção local, sync desativado,
bloqueio durante processamento, conflito CloudKit, falha parcial na remoção,
envio derivado tardio e escopo de arquivos (incluindo links simbólicos).
A suíte completa passou com **141 testes** no iPhone 18 Pro / iOS 27 Simulator.
O transporte é falso e não escreve no iCloud da pessoa.

`bash MacChecks/run-deletion-checks.sh` executa as regressões do Mac com dados
sintéticos em diretório temporário exclusivo. Confere que catálogo vazio não
apaga áudio, lápide remove apenas o UUID confirmado (cache, áudio, checkpoint
e fila), download tardio é descartado, envelope obsoleto não ressuscita item e
reabrir offline conserva a exclusão. Não usa a biblioteca real nem publica
fixtures no iCloud. Compilações Debug do Mac e iPhone também passaram.

Pendente após atualizar os dois apps: gravar uma amostra descartável no iPhone,
aguardar sincronizar e baixar no Mac, excluir com a nova confirmação, verificar
que desaparece e não reaparece ao reabrir ambos; repetir com Mac offline.
Exclusões históricas não são inferidas automaticamente. Nenhuma reunião real
foi apagada pelos testes desta implementação.

Manutenção autorizada em 20/10/2026: as duas reuniões históricas de 19/10 às
20:18 e 20/10 às 09:28 foram excluídas usando UUIDs exatos e conferência prévia
de data/tamanho no servidor. Leituras posteriores confirmaram as lápides sem
envelope e a ausência dos registros de áudio, refinamento, nomes e transcrição
alternativa. Cache, áudios baixados, checkpoints e filas correspondentes foram
removidos do Mac. A nova reunião das 15:58 foi preservada. O relatório local
`Prometheus/Validation/confirmed-deletion-20261020.json` confirmou duas exclusões
e uma gravação remanescente. O ponto de entrada temporário foi removido após
concluir a operação; não existe exclusão retroativa automática por ausência.

Correção de interface/acionamento no mesmo dia: o popover de confirmação foi
substituído pelo alerta nativo compartilhado. A ação usa o UUID capturado do
snapshot do alerta, sem consultar o @State depois do fechamento. A regressão
`confirmedUUIDSurvivesDismissalAndSelectionChangeBeforeTaskRuns` confirma que
limpar o diálogo e mudar a seleção não cancela nem troca o item excluído.
`RecordingDeletionAlertLayoutTests` renderiza o alerta em uma janela de teste,
confere o enquadramento e ações, cancela sem exclusão e anexa capturas em claro,
escuro e Accessibility XXXL. São **143 testes** passando na suíte completa;
o teste visual foi repetido com aparência aplicada à janela e também passou.
As capturas finais foram inspecionadas em
`build/delete-alert-review-final-2026-10-20/`. Nenhum dado pessoal é usado.

As regressões isoladas do Mac passaram também para exclusão iniciada no Mac,
fila offline, reabertura, envio posterior e impossibilidade de persistir a
intenção (dados permanecem intactos). As versões Debug de Mac/iPhone compilaram
e foram abertas nos aparelhos; a atualização no iPhone preservou tamanho/data
do áudio das 15:58. No Mac, abrir e cancelar o alerta real manteve a gravação.
A exclusão efetiva pelos novos controles em dois aparelhos ainda depende de
uma amostra descartável ou confirmação específica da pessoa; não apagar a
gravação atual apenas para testar o botão.

`MacChecks/MacOfflineChecks.swift` executa regressões com reuniões sintéticas,
um diretório temporário exclusivo e transporte simulado. Não acessa a conta
iCloud nem executa Foundation Models. Confere reabertura offline, preservação
de resultados após falha de rede, retomada idempotente, confirmação atrasada,
mudança da transcrição, proteção de schemas futuros e recuperação de cache
truncado sem perder o arquivo anterior.

Execute a partir da raiz do projeto no Mac com Xcode 27:

```sh
xcrun swiftc -swift-version 6 -default-isolation MainActor \
  -target arm64-apple-macos27.0 -parse-as-library \
  PrometheusMac/CloudRecordingContracts.swift \
  PrometheusMac/CloudMacTranscription.swift \
  PrometheusMac/MacTranscription.swift \
  PrometheusMac/MacTranscriptionDelivery.swift \
  Presenca/CloudRecordingDeletion.swift PrometheusMac/MacRecordingDeletion.swift \
  PrometheusMac/MacAudioArtifactStore.swift \
  PrometheusMac/MacLibraryCache.swift \
  PrometheusMac/CloudRecordingImport.swift \
  PrometheusMac/MacRefinementCoordinator.swift \
  MacChecks/MacOfflineChecks.swift -o /private/tmp/prometheus-mac-offline-checks
/private/tmp/prometheus-mac-offline-checks
```

No build Debug, `-validateOffline` bloqueia somente o transporte de rede do
Prometheus nessa instância. Permite conferir a janela real com biblioteca,
transcrição, resultados e áudio já baixado, sem desligar a conexão do Mac.
O argumento não existe no build Release.

## Mac / Integridade e retomada da cópia de áudio

```sh
bash MacChecks/run-audio-import-checks.sh
```

Esse executável usa somente arquivos sintéticos em um diretório temporário
exclusivo. Confere SHA-256 em mais de dois blocos de leitura, corrupção de
mesmo tamanho, cópia truncada, falha de cópia/commit, limpeza da tentativa,
preservação da versão anterior, reutilização de artefatos válidos e retomada
de um conjunto com vários arquivos. Também cobre checksum ausente legado,
checksum hexadecimal em maiúsculas, caminhos inválidos, colisões de nomes,
links simbólicos, soma de tamanhos inválida/overflow e cancelamento antes
da cópia. A falha de commit é injetada; não equivale a encher fisicamente o disco.

`MacOfflineChecks` também confere que uma cópia invalidada pelo verificador
não conserva o estado antigo de áudio disponível, e que um download antigo
não valida metadados de áudio alterados durante a espera. Nenhum desses
testes acessa iCloud, microfone ou a biblioteca real.

Os arquivos sem checksum permanecem compatíveis, com verificação somente de
tamanho; não lhes atribuir garantia criptográfica. A retomada é por arquivo
completo, não por byte. Verificações passaram em 20/10/2026; transferência
real de uma reunião longa pelo iCloud ainda é validação complementar.

## Retorno da transcrição Mac → iPhone

O mesmo executável offline confere a fila de transcrições: persistência antes
do envio, reabertura, retomada sem IA, clique repetido, confirmação atrasada e
bloqueio de origem obsoleta. Todos os dados e a fila do teste ficam em um
diretório temporário exclusivo, sem consultar a biblioteca ou o iCloud reais.
`MacTranscriptionImportTests` usa SwiftData para verificar importação sem
duplicação, persistência do payload, preservação de transcrição/falantes e
resultado ativo, reabertura do banco em disco, origem ausente (`nil`) e rejeição de timestamps inválidos ou
atribuições indevidas de voz. Executado no simulador iPhone 18 Pro em
19/10/2026: os quatro casos de importação e 77 regressões de `PresencaTests`
passaram (81 testes, contagem oficial do xcresult). Incluem atualização do
resumo na mesma versão, bloqueio de downgrade e tarefas sem evidência válida.
A fila do Mac também preserva um arquivo truncado
sem bloquear as outras reuniões. Isso não substitui a validação física do
novo canal CloudKit.

Validação física em 19/10/2026: a gravação curta de teste já sincronizada foi
transcrita e analisada com os motores reais no Mac, e enviada pelo iCloud.
O diagnóstico mínimo do iPhone confirmou `status: received`, primeiro sem
análise e depois com `hasAnalysis: true`; nos dois casos,
`originalsPreserved: true`. Nenhum banco, áudio, nome ou transcrição foi
exportado para obter essa evidência. A conferência visual humana completa no
iPhone e a qualidade em reuniões longas continuam como validação complementar.
Não publicar fixtures sintéticas na biblioteca pessoal.

## Mac / Transcrição local

`MacChecks/MacTranscriptionChecks.swift` cria um áudio sintético de 130 segundos
e usa um reconhecedor simulado. Verifica retomada a partir do segundo trecho,
IDs estáveis, timestamps globais, cancelamento, reutilização do resultado
concluído, nova tentativa após ausência de fala e SHA-256 do original intacto.

```sh
xcrun swiftc -swift-version 6 -default-isolation MainActor \
  -target arm64-apple-macos27.0 -parse-as-library \
  PrometheusMac/CloudRecordingContracts.swift PrometheusMac/CloudMacTranscription.swift PrometheusMac/MacTranscription.swift \
  Presenca/CloudRecordingDeletion.swift \
  PrometheusMac/MacRefinementCoordinator.swift \
  MacChecks/MacTranscriptionChecks.swift -o /private/tmp/prometheus-mac-transcription-checks
/private/tmp/prometheus-mac-transcription-checks
```

`MacChecks/MacAnalysisChecks.swift` usa um analisador simulado e apenas fixtures
locais para conferir análise da transcrição do próprio Mac, persistência,
reutilização sem nova IA, falha e cancelamento sem perda da transcrição.

```sh
xcrun swiftc -swift-version 6 -default-isolation MainActor \
  -target arm64-apple-macos27.0 -parse-as-library \
  PrometheusMac/CloudRecordingContracts.swift PrometheusMac/CloudMacTranscription.swift \
  PrometheusMac/MacTranscription.swift PrometheusMac/MacRefinementCoordinator.swift \
  Presenca/CloudRecordingDeletion.swift \
  MacChecks/MacAnalysisChecks.swift -o /private/tmp/prometheus-mac-analysis-checks
/private/tmp/prometheus-mac-analysis-checks
```

`MacChecks/MacSpeechLiveCheck.swift` usa o SpeechAnalyzer real, somente sobre
um arquivo sintético explicitamente passado como argumento, e verifica palavras
conhecidas e os timestamps. O teste no app assinado usa `-validateMacSpeech`
(somente Debug), lendo `Prometheus/Validation/synthetic.aiff` dentro do sandbox
e gerando `speech-result.json` com status, engine, duração e contagem de
segmentos. Esse relatório não inclui a transcrição nem dados de reuniões.

O teste pt-BR de 19 de outubro de 2026 passou no executável de verificação e
no app assinado: 13,09 segundos, seis segmentos e palavras esperadas. Isso
valida o caminho local neste Mac; reuniões longas e qualidade de diarização
não são certificados por esse teste curto.

## Gate B / Diarização local

### Companion Mac

Compile primeiro o alvo Prometheus Mac em Debug e execute:

```sh
bash MacChecks/run-diarization-checks.sh /caminho/para/DerivedData/Presenca
```

O script usa os objetos e módulos já compilados pelo Xcode, sem baixar
modelos nem acessar reuniões. O teste sintético verifica extração limitada
de CAF, hash do original, falha e cancelamento na segunda janela, retomada
somente de janelas pendentes, quatro identidades globais simuladas,
preservação da análise, nomes persistidos, frases cruzando vozes sem autoria
automática e exclusão de perfis do payload CloudKit.

A mesma suíte cobre mesclagem de grupos (inclusive A → B → C), manutenção
da numeração original, confirmação obsoleta rejeitada, dois níveis de
desfazer, persistência após reabrir o store, atualização do cache de leitura,
ciclos/vozes desconhecidas/revisão corrompida rejeitados e exclusão da revisão
do payload CloudKit. Confere que os chunks, timestamps, análise, nomes e
dados acústicos não são reescritos pela revisão humana.

A revisão individual usa IDs de todos os fragmentos de um parágrafo, não
apenas seu primeiro ID. A suíte verifica nova voz renomeável, mudança de autor,
ausência explícita de autor, restauração automática e desfazer após reabrir o
store. Também verifica migração de revisões v1 para v2, rejeição de schemas
futuros e seleções vazias/duplicadas/desconhecidas, histórico limitado a vinte
correções e cobertura única de 7.200 fragmentos sintéticos em 48 janelas de
leitura (quatro horas). Nenhum desses testes mede qualidade acústica real.

A publicação opcional v3 é coberta pela mesma suíte: identidade estável ao
repetir a preparação, nova fotografia após renomear, revisão distinta ao
adicionar análise, exclusão de perfis/histórico do JSON, fila persistente,
reenvio idempotente e rejeição de confirmação atrasada ou nomes alterados sem
nova identidade. O envio simples v2 continua sem grupos.

No iPhone, MacTranscriptionImportTests confere grupos desconhecidos/duplicados
rejeitados, nomes escopados ao resultado alternativo, preservação do texto,
falantes e resultado ativo, reabertura de disco e manutenção das fotografias
anteriores. O teste de apresentação com duas vozes chamadas Alex verifica que
os IDs impedem a união indevida de seus parágrafos. Esses testes usam fixtures;
o novo envio de vozes por iCloud ainda exige validação nos dispositivos reais.

Em 19/10/2026, o motor real concluiu no app Mac assinado uma gravação curta
de teste e detectou uma voz. A interface foi conferida com os grupos do Mac
separados dos do iPhone. O xcresult do simulador confirmou 121 testes
aprovados nos grupos de domínio, importação e transcrição/diarização.
O teste curto valida o caminho operacional; identificação de várias pessoas,
contagem correta, DER e overlap no Mac continuam dependendo de referência
rotulada e conferência humana.

Cada tentativa de diarização grava um relatório JSON local em
`Application Support/TranscriptionDiagnostics/DiarizationBenchmarks`. Ele não
inclui áudio, transcrição, títulos, caminhos, nomes ou embeddings. Registra
somente duração, janelas previstas e concluídas, tempo de processamento, pico
de memória/CPU, bateria, estado térmico, uma falha categorizada e a contagem
de falantes detectada. Cada tentativa também registra o nome e a versão do
provider local de diarização, para que resultados de implementações distintas
nunca sejam comparados como se viessem do mesmo motor. Quando a reunião foi configurada com uma quantidade
esperada de falantes, o relatório também registra essa referência e a diferença
da contagem; isso não é DER e não substitui uma avaliação com áudio rotulado.
Para execuções com mais de uma janela, ele também inclui apenas contagens
agregadas de fronteiras consecutivas que compartilham algum cluster global;
isso aponta continuidade de identidade sem persistir qualquer ID de falante.

O plano original do Gate B prevê cenários físicos de 5, 30, 60 e 120 minutos.
Cada cenário registra o perfil escolhido, número esperado de falantes quando
houver, resultado de contagem, continuidade de identidade entre janelas,
térmica e ausência de encerramento pelo sistema. DER, sobreposição e
splits/merges só podem ser aprovados contra um conjunto de referência rotulado
e separado das reuniões pessoais do usuário.

Em 16 de outubro de 2026, o responsável pelo produto aceitou este gate com as
validações físicas de 5 e 30 minutos. Os testes de 60 e 120 minutos e a base
rotulada de qualidade ficaram dispensados para essa decisão específica; não
devem ser apresentados como executados ou como uma validação de DER.

Para etiquetar uma execução física no Xcode, acrescente
`-diarizationBenchmarkScenario` seguido de `5m`, `30m`, `60m` ou `120m` aos
argumentos de lançamento. O relatório registra o cenário e indica apenas se a
duração atingiu o mínimo com tolerância de 10% (até dois minutos). Essa marca
não aprova o Gate B por si só: o relatório ainda precisa mostrar conclusão,
recursos adequados e continuidade, e os critérios de qualidade exigem uma base
rotulada independente.

Para um cenário físico conhecido, acrescente
`-diarizationBenchmarkReferenceSpeakers` seguido da quantidade de pessoas que
participam do teste. Esse valor é gravado somente como referência técnica para
comparar a contagem detectada; não altera o agrupamento, não é exposto no app e
não é uma configuração de produto.

O avaliador local de evidências classifica cada cenário como não executado,
incompleto, sem referência de falantes, com divergência de contagem ou pronto
para revisão técnica. O último estado requer uma tentativa concluída com
duração prevista, cobertura total de janelas, sem estado térmico crítico e
contagem compatível com a referência. Não é uma aprovação automática do Gate B
nem uma medição de qualidade da diarização.
## Capture Gate / RecorderLab

Em um build de diagnóstico, iniciar o app com o argumento de lançamento
`-captureBenchmark`. O app grava um relatório JSON local em
`Application Support/CaptureBenchmarks` quando a sessão é encerrada. O
relatório contém a identificação do aparelho, versão do iOS e build do app,
além da configuração efetiva AAC/M4A, duração e tamanho do arquivo original.
Ele registra amostras de bateria, alimentação externa, Wi-Fi, térmica, espaço,
memória residente, CPU e rota de entrada/saída; e calcula automaticamente
consumo de bateria por hora, picos e médias de CPU/memória, maior estado
térmico e eventos de segundo plano, interrupções e mudanças de rota.

Para associar a evidência a um caso do Gate A, acrescente
`-captureBenchmarkScenario` seguido de `2m`, `5m`, `10m` ou `2h`. O relatório
marca automaticamente o cenário como concluído, incompleto ou apenas
registrado (quando não houver cenário). O caso de duas horas também exige os
eventos de entrada e retorno do segundo plano.

Enquanto uma sessão de benchmark está em andamento, um checkpoint local
`capture-in-progress-<id>.json` é atualizado junto das amostras. Em caso de
encerramento inesperado, ele preserva a evidência do Gate A sem alterar ou
copiar o áudio. Ao encerrar normalmente, o checkpoint é removido depois que o
relatório final é gravado.

Ele é somente instrumentação de benchmark: não altera SwiftData, a biblioteca
nem o áudio original. Um relatório curto no simulador valida o formato; Gate A
exige ainda execuções em iPhone físico de 2/5/10 minutos e 2 horas com tela
bloqueada, rotas e interrupções documentadas.

Para cada sessão física, o relatório deve registrar rota inicial/final, entrada
em segundo plano e retorno, e qualquer mudança de rota ou interrupção. A partir
do schema 6, toda troca de rota durante uma gravação aparece como
`routeChanged:` e o contador `routeChangeCount` inclui conexões e desconexões
de Bluetooth/microfones, não apenas a remoção do dispositivo de entrada. Um
caso só é aprovado quando a duração final do M4A e as amostras continuam
coerentes após o evento exercitado.


## Identificação de vozes — 28/10/2026

FluidAudio 0.15.6 fixado no Package.resolved (4dbf4f9). Correção upstream:
https://github.com/FluidInference/FluidAudio/pull/802. Constrained assignment
ativado; num/min/maxSpeakers ausentes no modo automático. Checkpoint v7.

- Mac Debug: compilação aprovada.
- iOS Simulator: ChunkedTranscriptionTests e SpeakerLinkingQualityTests aprovados.
- run-diarization-checks: inclui refazer/restaurar com reabertura em disco,
  troca reversível, proteção de transcriptID, nomes, análise e refresh da tela.
- run-acoustic-alignment-checks: aprovado; fixtures sintéticas, sem nuvem.
- Avaliação local somente leitura da reunião de 35:50: provider v7, quatro
  janelas, 3 perfis, 284 turnos, ~11 s; versão anterior retornava 1 perfil.
- SDK isolado: uma voz sintética → 1 grupo; duas alternadas → 2 grupos.
  Não é benchmark DER, não certifica falantes humanos nem sobreposições.
- Nenhum arquivo pessoal ou embedding foi enviado a serviços externos.
- Mudança compartilhada ainda requer validação no iPhone físico para diarização;
  resultado do simulador não substitui teste acústico no aparelho.

Validação no aplicativo Mac: ação de refazer executada pela tela Falantes;
resultado persistido v7 com 3 perfis e 4 janelas, versão anterior v4 com 1 perfil
armazenada em previousSpeakerIdentification. Cabeçalho e três linhas de voz
conferidos na interface. Os 36 chunks, transcriptID, sourceAudio e análise foram
preservados; SHA-256 do áudio continua igual ao descriptor. Uma única instância
nativa da compilação Debug final permaneceu aberta. 54 testes iOS passaram.

Atualização: a reidentificação substitui os grupos anteriores e preserva o áudio original; a opção de restaurar foi removida. Os resultados antigos já gravados não foram apagados nesta atualização.


## Janela sem voz e resumo `[]` — 29/10/2026

- Reprodução local da última janela de 1h29: o SDK 0.15.6 retorna
  `noSpeechDetected` porque não há máscaras com fala suficiente para embeddings
  (aproximadamente 4,9 segundos candidatos em 566 segundos de entrada).
- Provider corrigido retomou o checkpoint com 8 janelas e produziu 9/9,
  3 perfis e 792 turnos; nenhuma voz foi atribuída ao trecho insuficiente.
  Falha genérica continua não confirmando janela concluída.
- Consistência de análise: placeholders, inclusive `[]`, rejeitados; itens
  podem ser validados independentemente para reparar resumo legado.
- Enriquecimento: fixture `[]` exige o método de reparação, preserva os itens
  e não reexecuta extração nem as janelas completas de falantes.
- Mac Debug compilado. Rotinas `run-analysis-consistency-checks` e
  `run-diarization-checks` aprovadas. Evidência técnica não equivale a escuta
  humana de referência ou benchmark DER/WER.

A etapa de síntese estruturada agora usa instruções próprias para resumo em
prosa e não pede `items vazio` num schema que contém apenas `summary`. O prompt
legado de extração permanece separado. A sonda local de reparação com as 67
anotações reais concluiu em ~38 s, resumo com 3.146 caracteres e itens intactos,
sem escrever no app. Testes iOS: 40 casos em 3 suites passaram (prompt,
vínculo de falantes e consistência de análise). Teste puro adicional verifica
que o prompt de síntese não pede uma lista vazia.

Publicação da reunião longa: 55/67 itens eram invalidados apenas ao aplicar os
IDs acústicos aos mesmos runs. Validação persistida agora usa palavras/tempos
da citação sem depender dos grupos editáveis; a extração mantém a restrição de
voz e não infere responsável por grupo. Fixture de mudança de voz e sonda real
aprovadas: análise válida antes/depois, texto e quantidade de runs idênticos,
0/67 itens inválidos e `MacSpeakerPublication.make` com payload válido.

Confirmação no Mac: UI exibiu “Resultado refinado salvo — Resumo e falantes
salvos no iCloud” para a reunião 1h29. Checkpoint local com 9/9 janelas,
3 perfis, resumo de 3.146 caracteres e 67 itens; checksum do áudio confere.
34 testes iOS de prompt/consistência passaram após o ajuste do contrato.
Busca de evidência prioriza a âncora exata pedida e normaliza apenas runs
visitados; regras de ambiguidade, tempo e extração mantidas, fixtures aprovadas.
Não houve certificação auditiva/WER/DER nem instalação desta versão no iPhone.


## Revisão de código — 30/10/2026

Relatório: `docs/audits/CODE-AUDIT-2026-10-30.md`. Regressões de busca durante
carregamento, cancelamento, resumos JSON e checkpoint acima de 64 MB aprovadas.
Também aprovados: captura, exclusão, automação, políticas e consistência de
análise no Mac, compilação Mac Debug e testes de prompt/consistência iOS no
simulador. Testes reais de áudio e de nuvem não foram refeitos nesta rodada.


## Encerramento das pendências da revisão — 30/10/2026

Receivers AVAssetWriter, recuperação de captura e bootstrap opcional implementados.
`run-capture-checks`, `run-deletion-checks`, `run-automatic-processing-checks` e
compilação Mac Debug aprovados. iOS Simulator: 2 testes novos do bootstrap e
2 de retenção do ModelContext aprovados. Novo painel renderizado/conferido em
claro/escuro; arquivos sintéticos e ZIP temporário, sem microfone ou iCloud real.
Fixture com salto de relógio de 2h valida timestamp/finalização; captura física
contínua de 2h permanece como validação no aparelho.

## Avaliação de atribuição de falantes — 02/11/2026

`bash MacChecks/run-diarization-error-checks.sh` testa DER sem collar, com
overlap e mapeamento global ótimo. Casos: permutação, merge/split, troca de
identidade, silêncio, perda/alarme falso, duplicatas e limites de entrada.
O algoritmo de atribuição foi confrontado com busca exaustiva independente em
120 matrizes. O exemplo em `MacChecks/fixtures/diarization-error-example.json`,
executado por `evaluate-diarization.sh`, produz DER 0,5 para o merge
sintético de duas vozes. Relatório sem rótulos nem intervalos. Detalhes e limites
em `DIARIZATION-EVALUATION.md`; não certifica qualidade em reuniões reais.

CLI conferida com exemplo válido e entrada inválida: falha com código 1,
sem saída de resultado nem caminhos/rótulos privados no erro. Build Mac Debug
sem assinatura aprovado com SDK macOS 27.2 em `build/derived-evaluation`,
isolado do aplicativo instalado. Regressão `run-acoustic-alignment-checks.sh`
aprovada usando essas dependências recompiladas. O cache antigo do SDK 27.0
é incompatível com o compilador atual; não foi necessário alterar fontes do
app ou a versão fixada de FluidAudio. Nenhum aplicativo foi reinstalado.
