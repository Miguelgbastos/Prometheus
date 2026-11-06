# Histórico — DATA-FLOW

Texto anterior à consolidação de 05/11/2026. Pode conter descrições superadas;
o estado vigente está em [DATA-FLOW.md](DATA-FLOW.md). Preservado como histórico,
não como especificação da versão atual.

# Fluxo de dados

## Fases automáticas no Mac — 21/10/2026

O envelope do iPhone conserva o pedido Preferir Mac também após seu job
inicial concluir no iPhone. Áudio original continua imutável e o envio de
metadados não reenvia seus bytes. Capturas novas do Mac incluem um pedido
para processamento local, controlado por **Processar automaticamente**.

- Claim `processing-UUID`: STT inicial, até o fallback original de 30 min.
- Claim `enrichment-UUID`: STT refinado (se necessário), resumo e vozes,
  separado do deadline inicial. Depende de pedido válido; sem texto iPhone,
  exige captura Mac ou claim inicial correspondente já concluído.
- Ambos usam CAS, owner/token, lease de 90 s e renovação a cada 20 s.
  Nenhuma promessa de execução exatamente uma vez durante partições: apenas
  um claim vigente pode referenciar resultado, e inferência local é retomável.
- `automatic-enrichment-UUID-token`: asset versionado apontado somente pelo
  claim concluído. Chave cobre áudio/pedido/texto. Posse perdida, exclusão,
  troca de origem ou pausa não publicam uma versão válida nova.
- O iPhone recebe como resultado refinado independente. Não apaga o inicial,
  não modifica falantes locais e não troca a escolha de leitura do usuário.
- Cada etapa salva checkpoint; Foundation Models indisponível não bloqueia
  a tentativa de agrupar vozes. Revisão humana permanece uma camada separada.
- STT manual já concluído no Mac também aciona enriquecimento local, com a
  mesma chave de segurança do envio versionado e sua fila durável existente.

Uma nova origem iPhone após fallback pode reutilizar trechos do áudio no Mac;
o checkpoint anterior é arquivado. Havendo revisão humana, essa rebinding
automática é recusada. O refinamento não roda com o app Mac encerrado.
Tarefas/eventos permanecem sugestões, não efeitos automáticos no EventKit.

## Contexto da biblioteca no iPhone — 21/10/2026

`LocalLibraryBootstrap` abre diretamente o container persistente quando os
dados estão acessíveis. `LocalLibraryContextScope` mantém esse proprietário
na subárvore e injeta seu `mainContext`, substituindo um contexto temporário
eventualmente recebido da Scene. A revisão do bootstrap recria essa subárvore
somente quando a biblioteca passa a estar disponível; não cria outra captura.
O handler de tarefas retém o mesmo container pelo tempo de uso do contexto.
Nenhuma falha de abertura autoriza limpar o banco ou substituir originais.

## Sincronização de título e notas — 20/10/2026

`CloudMeetingMetadataStore` lê somente um pai `PrometheusRecording` existente
e seu campo adicional `meetingMetadata` (Data JSON, schema 1). Não cria pais,
não altera envelope, áudio, texto reconhecido ou análises. Salva com
`ifServerRecordUnchanged`; uma disputa relê o registro e refaz a combinação
(até cinco tentativas). A lápide no mesmo pai vence escritores atrasados.

Cada campo tem um token UUID, sem comparação de relógios. O aparelho guarda
o baseline confirmado. Local inalterado adota remoto; remoto ainda no
baseline aceita edição local; conteúdos iguais convergem. Caso contrário,
preserva local e registra a alternativa remota como conflito. A escolha
explícita rebasa apenas no token visto; outra edição posterior volta a exigir
revisão. Primeiro upgrade usa o envelope original como baseline, antes de
republicar metadados legados; overlays do Mac não são tratados como confirmados.

No iPhone, valores/estado são salvos no mesmo commit SwiftData. No Mac,
overlay/estado são salvos no mesmo arquivo atômico. Comparação após awaits
preserva digitação mais nova; o cache também valida o estado esperado e o
editor aberto. Conteúdo inválido/futuro falha sem reset silencioso.

O intercâmbio acompanha as rodadas já existentes de sincronização: no
iPhone ativo, polling de 60 s; no Mac, atualização e salvamento explícito.
Não há promessa de push instantâneo ou de execução com apps fechados.

## Primeiro processamento automático no Mac

O envelope opcional `macWorkRequest` carrega o UUID do job inicial, agenda,
perfil, idioma escolhido e deadline original. Só jobs esperando o Mac com
agenda reconhecida (Automática, Carregando, Wi‑Fi + carregando) autorizam o
trabalhador inicial. Manual/valores desconhecidos são recusados. O fingerprint inclui
pedido e descritor imutável do áudio, não título/notas/paths.

`processing-UUID` guarda uma lease CAS de 90 segundos. O Mac a renova a cada
20 segundos, nunca além do deadline. Captura, calor/Modo Pouca Energia, perda
de posse, alteração de pedido e exclusão interrompem a tentativa. Os
checkpoints persistidos são preservados. A instância de transcrição é única
no app Mac, compartilhada por suas janelas e ações manuais.

O Mac verifica alimentação AC com IOKit e rota Wi‑Fi satisfeita com
`NWPathMonitor`; rede ainda desconhecida não autoriza a agenda Wi‑Fi.
As condições são verificadas antes da lease/download, depois dos awaits,
durante STT e antes da publicação. A checagem da agenda Automática não consulta
energia a cada iteração. A fila é oportunista no Mac aberto (rodadas de 30 s),
não um despertador do sistema. Falta de condição aguarda; perda durante o
trabalho cancela STT e libera a lease, mantendo checkpoints salvos.
Não há cancelamento retroativo de uma chamada CloudKit já encaminhada.

O resultado STT usa `automatic-transcription-UUID-token`, separado do canal
manual. O pai registra o ID antes do upload para permitir limpeza por
exclusão. Só depois do asset salvo o claim é concluído por CAS, apontando
aquele ID. Um antigo proprietário não consegue apontar um claim novo para
seu resultado; seu asset órfão não é lido como conclusão. Excluir remove o
claim e todos os IDs automáticos registrados, além dos canais existentes.

O iPhone revalida fonte/áudio e o job ainda em espera após os awaits. Recebe
um resultado separado, seleciona a leitura e encerra o job em espera, sem
reescrever o áudio, transcript local ou activeResultID. Recepção repetida é
idempotente. Um timer separado verifica o fallback em primeiro plano a cada
30 s, mesmo se a sincronização do iCloud estiver desativada/indisponível.
Relógios/disponibilidade de rede continuam sendo limites: não há garantia de
execução exatamente-uma-vez entre aparelhos desconectados. O fencing impede
adotar o resultado de uma posse antiga, não proíbe computação órfã após kill.

Não há execução automática de LLM/diarização ou refinamento pós-fallback nesta
primeira fila. Agendas futuras/desconhecidas não autorizam download/IA nesse fluxo.


## Capturas originadas no Mac — 20/10/2026

1. O original AAC e `recording.json` são salvos em `Prometheus/Captures/UUID`.
   A ausência de `cloud-upload.json` representa um envio pendente, inclusive
   após reiniciar. O ack é atômico e vinculado ao descritor imutável do áudio.
2. O Mac valida os arquivos e publica assets com IDs determinísticos, depois
   o envelope `originDevice=mac` e a entrada no catálogo existente. CAS e
   lápides terminais são os mesmos usados pela exclusão. Uma falha do catálogo
   deixa a fila pendente; retries não reencodam/substituem o áudio remoto.
3. No iPhone, com sync ativo e sem captura prioritária, o catálogo identifica
   capturas do Mac. Download usa staging e exige M4A contínuo, caminho fixo,
   tamanho, SHA-256 e duração coerentes. Só então promove para um arquivo
   determinístico em OriginalAudio e insere Recording/AudioAsset no SwiftData.
4. Exclusões são verificadas antes e depois do download. UUID/captureSessionID
   impedem duplicação/upsert sobre outra reunião. Um original divergente não
   é substituído. Arquivos íntegros sem commit de banco podem ser reutilizados
   pelo retry; arquivos temporários são descartados.
5. O iPhone mantém o envelope de origem, não publica esses bytes/metadados de
   volta e não cria jobs de IA por receber a gravação. Título/notas editados
   nele usam agora o documento independente descrito acima. A versão de texto/resumo/vozes do Mac usa
   o canal de resultados existente. A primeira versão de uma captura do Mac
   sem texto do iPhone é selecionada para leitura; escolhas posteriores não
   são refeitas automaticamente.

O primeiro fluxo de captura não incluía claim distribuído; o trabalhador
inicial acima o acrescentou. Push em app fechado e resolução bidirecional de
todos os demais metadados continuam fora desta etapa. A política CAS
usa a [API CloudKit da Apple](https://developer.apple.com/documentation/cloudkit/ckdatabase/modifyrecords(saving:deleting:savepolicy:atomically:)).


## Dados que ficam no aparelho nesta entrega

- Áudio M4A original em Application Support.
- Biblioteca, notas, jobs e resultados vazios em SwiftData.
- Preferências de processamento em armazenamento local do sistema.

## Dados que não saem do aparelho

Não existem SDKs de backend, analytics, IA externa ou webhook configurados.
Quando a pessoa mantém a opção **Sincronizar automaticamente** ativada, o
Prometheus envia ao banco privado do iCloud um envelope versionado e o áudio
original imutável. Isso permite preparar o segundo processamento no Mac sem
usar um servidor próprio. A biblioteca SwiftData permanece local nesta versão.
O companion macOS consulta esses envelopes no mesmo banco privado e, somente
por ação explícita, baixa uma cópia do áudio para Application Support do Mac.
Ele não sobrescreve a cópia de origem no iPhone. Também por ação explícita, ele
pode analisar somente a transcrição com Foundation Models local e publicar um
resultado estruturado no mesmo banco privado. O iPhone aceita esse resultado
apenas se o identificador da transcrição ainda corresponder à versão atual.
No download, o Mac confere tamanho e SHA-256 de cada arquivo quando presente
no descritor. Copia primeiro para uma tentativa isolada no volume de destino,
valida por blocos e só então promove o arquivo. Uma cópia anterior substituída
é preservada como `.previous-*` no mesmo diretório privado. Tentativas com
falha não são usadas como áudio completo; arquivos válidos são reutilizados
na próxima tentativa. Registros antigos sem hash mantêm somente conferência
de tamanho. Não há upload, reencodificação ou modificação do original nesse
caminho de validação local.
O Mac persiste os envelopes e refinamentos em seu próprio sandbox, em
`Application Support/Prometheus/Library/library-v1.json`. Ao abrir, essa cópia
é restaurada antes de consultar o iCloud, permitindo consultar e exportar o
conteúdo offline e ouvir áudio que já tenha sido baixado. Um novo refinamento
é gravado localmente com o estado de envio pendente antes da publicação.
Quando o iCloud voltar a responder, o mesmo resultado e ID são reenviados,
sem nova execução do modelo. A transcrição de origem é conferida novamente.
Não há repetição de alertas para falhas de atualização automática.
A aba Transcrição também permite iniciar explicitamente o SpeechAnalyzer no
Mac a partir da cópia de áudio já baixada. O motor lê o original e cria apenas
trechos temporários de 60 segundos para reconhecimento local. Cada trecho
concluído é persistido atomicamente em `Prometheus/Transcriptions/<id>.json`;
os temporários da tentativa são removidos ao encerrar o pipeline. A versão
do Mac é consultável e exportável separadamente. A ação **Enviar versão ao
iPhone** publica somente o texto e os timestamps em um asset do banco privado,
com uma fila atômica em `Prometheus/TranscriptionDelivery/<id>.json`. Falhas
de rede retomam o mesmo ID, sem repetir reconhecimento nem enviar áudio.
O iPhone valida o áudio e a transcrição de origem antes de persistir um
`ProcessingResult` independente, com payload opcional em armazenamento externo
do SwiftData. O resultado ativo e a transcrição oficial não mudam. Nomes e
atribuições de falantes da versão do iPhone continuam
associados àquela versão; o envio simples não acrescenta novas identidades.
Quando a pessoa escolhe **Identificar vozes no Mac**, o motor acústico
FluidAudio/Core ML processa janelas da cópia já baixada. A primeira execução
pode baixar pesos do modelo; não envia áudio para esse serviço. Janelas,
perfis e nomes do Mac permanecem no checkpoint local como dados separados.
O texto base e sua análise não são regravados por essa etapa; atualizações
parciais são conciliadas pelo mesmo actor de persistência. O alinhamento
exibido não é publicado automaticamente no iPhone.
Foundation Models também pode analisar explicitamente a transcrição produzida
no próprio Mac. O resumo e os itens ficam ligados àquele checkpoint, sem
reexecutar SpeechAnalyzer. O envelope v2 pode levar essa análise no mesmo asset;
o iPhone aceita somente tarefas/decisões apoiadas em timestamps exatos dessa
versão. Uma revisão é identificada pelo ID da análise, e atualiza apenas o
resultado alternativo correspondente; não cria duplicatas nem apaga a análise
da transcrição oficial. Envelopes v1 sem análise continuam legíveis.
Uma ação separada, **Enviar com vozes do Mac**, confirma o compartilhamento de
uma fotografia das atribuições e nomes no contrato v3. Seu ID é derivado
deterministicamente de conteúdo e origem, sem perfis acústicos ou histórico.
Nomes ou atribuições diferentes criam versões alternativas novas; enviar a
mesma fotografia reutiliza seu ID. A revisão da análise inclui também o ID
da fotografia para que uma confirmação antiga não limpe a fila de outra
versão com o mesmo resumo. O iPhone valida referências e persiste os nomes
apenas no payload do resultado alternativo, sem criar modelos Speaker nem
reatribuir falas oficiais. A leitura distingue vozes por ID, mesmo quando os
nomes são iguais. O envio simples permanece em v2 para compatibilidade.
Os nomes de falantes podem ser revisados no Mac, também por ação explícita:
somente pares `id do grupo → nome` retornam ao banco privado, e o iPhone só
aceita IDs de grupos já presentes na mesma versão da transcrição.
A exportação é manual: uma cópia local é
preparada apenas após a ação explícita e só deixa o aparelho se houver escolha
de destino no share sheet. Essas cópias temporárias ficam elegíveis para
limpeza após 24 horas e são removidas na próxima abertura ou exportação. A tela
de privacidade torna esse estado visível ao usuário.

Lembretes e Calendário também só recebem uma ação após revisão e confirmação.
O Prometheus organiza candidatos da análise local em listas separadas de
tarefas e agenda; a pessoa pode selecionar, desmarcar e editar os itens antes
de criar Lembretes em lote ou abrir cada compromisso no editor nativo do
Calendário. O Prometheus envia somente o título e a data revisados: não envia
áudio, transcrição, notas, participantes ou arquivos. A sincronização posterior
desses apps, caso exista, é controlada pela conta Apple e pelas configurações
do sistema, não pelo Prometheus.

A busca também é estritamente local: consulta título, notas, resumos e textos
de transcrição já persistidos no SwiftData. O contexto exibido no resultado é
derivado no momento da busca e não cria um índice externo ou uma nova cópia do
conteúdo.

## Proveniência dos resultados sincronizados

O contrato principal `CloudRecordingEnvelope` v3 contém
`analysisSourceTranscriptID`. O iPhone seleciona somente uma análise vinculada
à transcrição enviada, não o resumo globalmente mais recente da reunião.
Decisões, tarefas e acompanhamentos precisam de timestamps presentes nessa
transcrição; payloads sem evidência válida não são publicados como resumo atual.
Isso não altera nem remove os registros locais antigos.
A apresentação de sugestões e a exportação do iPhone também conferem vínculo
e evidências; não reutilizam resumo de uma transcrição anterior como atual.

O Mac continua lendo envelopes v1/v2 e seus áudios/textos/notas. Como esses
contratos não demonstravam a origem do resumo, a análise legada permanece no
cache bruto, mas não é usada na apresentação, busca ou exportação. O próximo
sync do iPhone atualizado publica v3 e torna disponível a análise compatível,
sem nova inferência e sem reenviar áudio já sincronizado. Ambos os apps precisam
da atualização; versões antigas do Mac não leem o novo schema principal.
Esse schema é independente do contrato de transcrição alternativa v2/v3.

Refinamentos do Mac passam pela mesma validação de evidências nos dois apps,
além de conferir schema, UUID da reunião, transcrição, perfil e versão do motor.
No iPhone, IDs de análise/itens já existentes nunca provocam upsert em outra
reunião. Resultados anteriores à análise atual não a substituem, e datas de
criação recebidas são preservadas. Falhas de persistência não são anunciadas
como sucesso; a transação nova é desfeita em memória, sem rollback de edições
manuais não relacionadas. No Mac, análise inválida não entra na fila de envio
nem substitui o cache correto; resposta remota antiga não regride a versão local.

A análise manual no iPhone usa uma fotografia imutável do texto, tempos,
atribuições e duração. Ao concluir a inferência, confere novamente origem,
cancelamento e exclusão antes de persistir. Alteração durante a execução exige
nova análise explícita. Somente o resultado ativo da mesma transcrição pode ter
seu resumo atualizado; versões alternativas recebidas continuam separadas.

## Escolha principal local no iPhone

`Recording.preferredTranscriptChoiceData` é um campo opcional de metadados
SwiftData: escolha, resultado, transcrição de origem e identidade do áudio.
Não duplica texto, áudio ou perfis acústicos e não é incluído no envelope
CloudKit. Sua ausência em bancos anteriores mantém a versão do iPhone.

O comando **Usar como principal neste iPhone**, em Resultados, exige confirmação
nativa e captura reunião, resultado, revisão e identidade do áudio. Ao confirmar,
confere novamente esses valores e a ausência de processamento/exclusão. A operação
altera somente o campo de escolha; falha ao salvar restaura o valor anterior em memória, sem
rollback das notas manuais. A escolha é idempotente e **Voltar à versão do
iPhone** também confere o identificador da escolha antes de limpar esse campo.

Um único resolvedor fornece texto, vozes, análise e sugestões para leitura,
busca e exportação. Markdown identifica a origem; JSON inclui origem e ID da
transcrição exportada. TXT contém o texto da versão escolhida. Não combina
nomes ou análise de versões diferentes. Ausência de resumo/vozes do Mac não
autoriza usar os derivados do iPhone. A nomeação dos grupos do Mac continua no
companion; a gestão de falantes do iPhone permanece explicitamente separada.

Um payload recebido é decodificado e validado em cache de memória limitado;
mudar seus bytes invalida a entrada. Uma análise válida mais nova da mesma
transcrição pode atualizar o resumo sem repetir reconhecimento e sem mudar a
escolha. Uma análise legada inválida pode ser reparada por uma revisão válida
de texto/vozes/origem idênticos; schemas futuros não são sobrescritos.

Alterar origem, duração, captura ou metadados do áudio invalida a escolha para
leitura. Dados de escolha inválidos/futuros são preservados; a tela avisa e
retorna à versão do iPhone, até revisão explícita. Reabrir com escolha válida
não reinicia o processamento automático do iPhone. A limpeza de tentativas
incompletas preserva resultados recebidos e sua origem.

Esta é uma preferência local reversível, não a substituição global da origem.
O envio principal ao Mac continua baseado na transcrição do iPhone; isso evita
reimportar uma versão do Mac como nova origem e invalidar suas próprias filas.
Nenhuma criação EventKit é disparada pela troca. Claim distribuído, propagação
da escolha e certificação física entre aparelhos continuam em etapas futuras.

## Exclusão coordenada

A exclusão no iPhone exige confirmação explícita de que reunião, áudio e
resultados serão removidos dos aparelhos sincronizados e do iCloud. Primeiro
é gravada uma intenção atômica em `Prometheus/Deletions/<UUID>.json`, fora do
SwiftData. Só depois são removidos o áudio local (M4A ou sessão segmentada) e
os modelos relacionados. Se houver upload em curso, o objeto local permanece
válido até ele terminar. Gravações em processamento não podem ser excluídas
manualmente até o processamento terminar. Falhas de limpeza ficam pendentes.

As bibliotecas usam um alerta nativo central, com Cancelar e Excluir. A ação
captura o UUID do valor apresentado antes de agendar trabalho assíncrono;
não relê a seleção/Binding já limpo pelo sistema. No iPhone o objeto é buscado
novamente por esse UUID no SwiftData. No Mac a exclusão pode ser iniciada pela
barra, menu de contexto ou Delete na sidebar; também grava intenção durável
antes de ocultar a reunião ou remover arquivos/cache. A fila do Mac é retomada
ao reabrir/atualizar, com aviso "Exclusão aguardando iCloud" se estiver offline.
Atualizações remotas atrasadas são filtradas pelos UUIDs excluídos, inclusive
antes de reaplicar os estados na interface.

O transporte publica `deletedAt` no próprio `PrometheusRecording`, usando
`ifServerRecordUnchanged` e repetindo conflitos de changeTag. Remove o envelope
com conteúdo e depois os registros determinísticos de áudio, refinamento,
nomes e transcrição alternativa. A pequena lápide, data e nomes técnicos de
artefatos permanecem para impedir ressurreição; o catálogo mantém esse ID para
descoberta pelos dispositivos offline. Não se apaga o registro-pai nem se
deduz exclusão comparando uma biblioteca vazia com outra.

O iPhone confirma a fila somente após a limpeza remota concluir. Rede ausente,
falha parcial ou encerramento do app mantêm a intenção. Com sincronização
desativada, o envio aguarda sua reativação. Envios derivados no Mac verificam
o pai antes/depois de salvar; o iPhone repete a varredura no launch e, enquanto
aberto, com intervalo mínimo de cinco minutos entre varreduras bem-sucedidas,
para artefatos tardios cuja verificação pós-envio tenha falhado por perda da
conexão. Tentativas malsucedidas continuam pendentes para o próximo ciclo.

O Mac lê envelope e lápide na mesma atualização, persiste os UUIDs excluídos
antes de descartar cache, e remove somente `Imported/<UUID>`, o checkpoint e a
fila de publicação desse UUID. Escritas tardias de checkpoints/publicações
também consultam o marcador local. Não há remoção por mera ausência, erro de
rede ou catálogo vazio. O ciclo de consulta atual é de 30 segundos no Mac e
60 segundos no iPhone em primeiro plano; não há garantia de entrega imediata
com o app fechado. Cópias exportadas e backups gerenciados pelo sistema não
são abrangidos por esse fluxo.

Exclusões feitas antes desta implementação não tinham intenção persistida.
Não é seguro deduzir quais itens remotos foram excluídos: sua limpeza exige
seleção/confirmação dedicada, não uma varredura automática da biblioteca vazia.
