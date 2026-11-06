# Histórico — PRIVACY

Texto anterior à consolidação de 05/11/2026. Pode conter descrições superadas;
o estado vigente está em [PRIVACY.md](PRIVACY.md). Preservado como histórico,
não como especificação da versão atual.

# Privacidade

## Importação de áudio externo — 28/10/2026

Só lê o documento escolhido pelo seletor nativo, com escopo de acesso limitado
à preparação. Não solicita microfone nem consulta pastas externas. Confirmação
é necessária para entrar na biblioteca e seguir processamento/sync configurados.
Arquivo externo intacto, cópia recebida preservada no aparelho importador e
cópia M4A para o pipeline existente. Só o M4A segue ao iCloud/backup atual;
esse escopo é mostrado na revisão. Compartilhar a cópia recebida exige ação
no detalhe. Exclusão limpa cópias internas, não o documento externo selecionado.
Detalhes e limites em `EXTERNAL-AUDIO-IMPORT.md`.

## Reunião online no Mac — 27/10/2026

Botão de gravação do Mac usa microfone e áudio do sistema por padrão, com rótulo
visível na biblioteca. Toggle permite somente microfone. Iniciar solicita as
permissões macOS necessárias; abrir o painel não grava. Negação da permissão
de captura não inicia fallback silencioso. Pode incluir áudio de outras abas,
aplicativos e notificações. Não captura câmera/vídeo.
Trilhas separadas ficam no MOV local; só a cópia combinada AAC segue para a
sincronização autorizada e o processamento local existentes. As fontes separadas
ainda não estão no backup portátil. Nenhum bot ou API do Meet recebe conteúdo.
Detalhes e limites em `ONLINE-RECORDING.md`.

## Apps Apple — autorização opcional nos Ajustes — 26/10/2026

No iPhone é possível autorizar Calendário/Lembretes antes de revisar uma
sugestão. Abrir a tela só consulta status local, sem mostrar prompts, ler a
agenda/lista de lembretes ou criar itens. “Permitir” aciona somente o pedido
escolhido: escrita no Calendário ou acesso completo aos Lembretes exigido pelo
iOS. “Abrir Ajustes” aparece após negativa; não tenta repetir o prompt sozinho.
Restrições gerenciadas não são interpretadas como autorização nem contornadas.
Voltar do app Ajustes atualiza o status real, sem gravar flags de permissão
fictícios. O texto do pedido de Lembretes foi ajustado a essa entrada opcional.
Permissão concedida não substitui a revisão/confirmar de cada tarefa ou evento.
Esta tela não lê lembretes existentes; o fluxo de criação pode consultar nomes
das listas de destino após autorização, como antes. Não altera o fluxo do Mac.

## Conexão CloudKit de restaurações — 26/10/2026

A solicitação explícita de conectar a camada habilitou o envio do snapshot
restaurado no Mac para o iCloud privado, incluindo áudio, histórico e partes.
A configuração existente de sync é respeitada, sem exposição pública ou IA
externa. Avisos da revisão foram atualizados: o modo local descrito na entrega
inicial abaixo não é mais a regra quando a sincronização está ativada.
Não se apagam dados para reinstalar e não se executa IA ao receber o snapshot.

## Base de transferência integral — 23/10/2026

Preparação/recepção/importação integral existem como componentes testáveis, mas
não são chamadas pelo upload ou polling CloudKit. Nenhum novo consentimento,
envio, processamento ou interface foi habilitado nesta etapa. Manifestos contêm
nomes relativos e hashes, sem paths locais, credenciais ou perfis acústicos.
Arquivos recebidos permanecem em staging privado até a confirmação da transação;
cancelamento/erro limpa apenas essa preparação. A futura integração exigirá
autorização para cópias antes prometidas como locais e verificações de exclusão.

## Restauração manual — 23/10/2026

O fluxo separado “Restaurar backup completo” prepara uma cópia privada do ZIP
escolhido, sem importação até revisar e confirmar. As cópias novas ganham outros
IDs e seguem a configuração/consentimento de iCloud existente, explicitado na
revisão. Não altera as reuniões atuais nem executa IA automaticamente. Não
cria eventos/lembretes; os recibos desses serviços não são restaurados e as
sugestões exigem nova revisão humana. Cancelamento/erro antes da confirmação
descarta somente a área preparada; o backup externo permanece intocado.

## Verificação de backup escolhido — 23/10/2026

“Verificar backup salvo” abre o seletor nativo e lê somente o ZIP escolhido,
durante a verificação, sem guardar uma autorização persistente de acesso.
Áudios são lidos em blocos para conferir integridade; não são reproduzidos,
transcritos, usados para perfis de voz nem enviados ao iCloud ou à IA.
O resultado contém títulos e contagens, fica em memória e não é importado na
biblioteca. A operação é cancelável e bloqueada durante captura. Não se deve
confundir integridade com autoria: os backups não possuem assinatura digital.

## Backup portátil — 23/10/2026

Preparar backup é uma ação explícita, estritamente local. Áudio e conteúdo
disponíveis no aparelho entram em um ZIP privado e não protegido por senha;
a tela informa esse risco e só compartilha após escolha explícita de destino.
Nenhum dado é enviado a um provedor de IA ou automaticamente ao CloudKit.
Áudios ausentes não são baixados como efeito colateral. A exportação apenas de
textos avisa que não contém originais e não é backup completo de gravações.

O formato inclui nomes/citações/anotações já existentes, mas exclui caminhos
internos, contas/chaves, permissões, perfis acústicos, recibos EventKit, claims
e filas. Cópias temporárias são excluídas do backup do sistema; pastas próprias
com mais de 24 horas são limpas na próxima preparação, não em um prazo rígido.
Uma ação permite remover só a cópia temporária; um ZIP guardado fora do app
pertence à pessoa e não é removido pelo Prometheus. Não é restauração automática.
Formato, limites e validação em `LIBRARY-BACKUP.md` e `TESTING.md`.

## Evidência, revisão e recibos de criação — 23/10/2026

As análises novas persistem uma citação de evidência e os fragmentos literais de
data/hora/local usados na sugestão. Esses campos participam do iCloud privado já
autorizado, junto da análise; não vão a outro provedor. Data/fuso de captura são
metadados opcionais para não interpretar "amanhã" pelo dia de reprocessamento.

Somente título, datas opcionais e local confirmados são enviados ao EventKit.
Citação, áudio e perfis acústicos não são copiados para Lembretes/Calendário.
O título revisado pode conter nomes se a pessoa decidir mantê-los. Permissão
nunca cria itens por si só: a pessoa precisa confirmar novamente. Calendário
solicita apenas escrita, sem ler a agenda. Nenhuma integração nova com contatos.

Com sync ativo, a criação exige reserva online `organizerReceipts` no registro
privado da reunião. Esse campo contém hashes da identidade da sugestão, tokens
aleatórios e estados (reservado/criado/incerto), sem texto ou IDs EventKit. A
exclusão terminal da reunião limpa o campo. Sem rede não há escrita externa nessa
modalidade; com sync pausado existe apenas proteção local. Recibos locais são
duráveis para não repetir um commit ambíguo; os legados do Mac podem conter IDs
EventKit e permanecem somente no Mac, nunca são sincronizados.

Reidentificação iPhone arquiva nomes/grupos/atribuições anteriores localmente em
`Application Support/Prometheus/SpeakerReviewHistory/<recordingID>/` antes de
substituí-los. Não contém áudio/embeddings nem é enviado ao iCloud; é removido
com a reunião. Serve como recuperação técnica, sem nova tela de restauração.

O Atalho Revisar ações apenas navega no app em primeiro plano e exige aparelho
desbloqueado. Não devolve nomes, resumos ou gravações ao sistema como App Entities
nem indexa reuniões no Spotlight. Não inicia geração ou criação automaticamente.
Foundation Models permanece local; nenhum consentimento para PCC foi inferido.

## Acompanhamento por etapa — 22/10/2026

Feedback do Mac e datas de nova tentativa ficam em memória e são reconstruídos
dos pedidos/progresso existentes ao reabrir; não são um novo canal de telemetria.
Nenhum log remoto ou analytics foi adicionado. A confirmação da fila local não
é confirmação de recebimento pelo iPhone. O botão Tentar novamente usa o mesmo
pedido autorizado, sem ampliar acesso nem criar tarefas/eventos nos apps Apple.
No iPhone, tokens efêmeros de tentativa impedem callbacks antigos de publicar
texto ou gravar checkpoints na execução atual; não alteram IDs das reuniões.

## Continuidade AAC após interrupções

Cada retomada usa outra parte AAC local da mesma sessão, sem reabrir originais.
As partes e o manifesto técnico ficam na pasta `.m4a.parts` da gravação; não
incluem título/transcrição. A biblioteca e o iCloud usam o M4A completo de
leitura, que pode ser recodificado por compatibilidade, sem alterar as partes
originais. Elas ocupam armazenamento adicional e são removidas junto com a
reunião. Não há sincronização separada de cada parte bruta neste incremento.

## Automação do Mac — 21/10/2026

O pedido Preferir Mac autoriza também processamento posterior ao fallback,
com o áudio original que já participa do iCloud privado. Capturas próprias e
transcrições iniciadas manualmente no Mac podem receber resumo/falantes sem
outro botão, enquanto **Processar automaticamente neste Mac** e sync estiverem
ativos. Desligar interrompe novas etapas; progresso e originais ficam salvos.

Foundation Models recebe somente a transcrição local. FluidAudio processa o
áudio local; seus perfis acústicos/checkpoints/revisões não entram no resultado
CloudKit. Só texto, grupos e nomes revisados, resumo e sugestões são enviados.
Nenhuma voz é usada como identificação nominal de pessoa. Não há provedor de
IA externo. Nenhum lembrete/evento é criado sem revisão e confirmação.

O teste opt-in de transporte Debug cria apenas uma fixture sintética própria
e aplica exclusão terminal ao seu UUID. O relatório guarda resultados booleanos
e horário, não conteúdo de reuniões reais. Ele não coleta o banco SwiftData,
áudio pessoal ou lista de tarefas/calendários da pessoa usuária.

## Edições de título e notas

Com iCloud ativo, títulos e notas editados em qualquer aparelho participam
do mesmo banco privado já autorizado para a reunião. `meetingMetadata`
guarda somente esses textos e tokens de revisão, sem perfis acústicos,
telemetria ou nova cópia do áudio. Não há envio a outro provedor.

Se ambos editarem o mesmo campo, o app mantém o texto local e uma cópia da
alternativa remota para revisão. A escolha confirmada substitui esse campo;
não é um histórico ilimitado nem união automática de parágrafos. Exclusão
terminal também limpa esse documento. Pausar sync preserva as edições no
aparelho; uma operação remota já iniciada pode terminar.

## Preferências de leitura, busca e pausa de sincronização no Mac

A versão principal escolhida fica no cache local, identificada por fonte,
transcrição, análise e descritor do áudio. Não modifica o original nem a
escolha do iPhone. Fontes alteradas deixam de ser usadas silenciosamente:
a interface informa o fallback para uma leitura válida.

A busca carrega texto de checkpoints locais concluídos em memória; não
indexa em Spotlight, não executa IA nem baixa áudio. Perfis acústicos não
entram no índice e um arquivo inválido é preservado, não apagado. Abrir uma
ocorrência não muda a preferência de versão nem inicia reprodução/download.

Pausar sincronização bloqueia novas operações de nuvem deste Mac, inclusive
o worker automático. Uma operação já encaminhada pode terminar; a pausa
não promete revogar um commit em andamento no CloudKit. Captura, reprodução,
análise local e filas duráveis continuam disponíveis. Exclusões feitas com
sync pausado ficam pendentes até reativação. Downloads de modelos/idioma
solicitados explicitamente e os apps Apple têm controles próprios, não são
interrompidos pelo interruptor do iCloud do Prometheus.


## Lembretes, Calendário e Atalhos no Mac

A integração EventKit do Mac é manual. Abre uma revisão por versão de análise;
permissões só são solicitadas ao clicar em Autorizar. Lembretes permite listar
listas editáveis sem consultar os lembretes existentes. Eventos usam apenas
acesso de escrita no calendário padrão. Só título e data são enviados.
Áudio, transcrição, notas e nomes de falantes não entram nesses itens.

Recibos/reservas locais impedem reenvio dos mesmos itens dessa análise no Mac;
não são sincronizados, não deduplicam criações no iPhone e não autorizam
exclusão dos itens Apple ao apagar a reunião. Falha ambígua pede conferência
humana antes de outra tentativa, em vez de repetir automaticamente.

Os App Intents do Mac oferecem iniciar/pausar/retomar/parar e salvar com
autenticação local e primeiro plano. Retomar nunca inicia uma nova captura.
Não retornam conteúdo nem transformam reuniões em entidades de busca do
sistema. A permissão de microfone continua no início explícito de captura.
Título e notas editados no Mac usam o protocolo acima, sem substituir o envelope remoto.
JSON não exporta perfis acústicos/paths/claims; o áudio exportado é cópia
integral somente no destino explicitamente escolhido.


## Pedido automático de transcrição pelo Mac

Somente Preferir Mac + agenda reconhecida em um job inicial autorizam o novo
trabalhador. Automática, Carregando e Wi‑Fi + carregando verificam condições
do Mac executor; Manual e valores desconhecidos não autorizam execução.
O estado de energia/rede fica em memória, sem histórico de redes, SSID,
telemetria ou envio a servidores. Ele pode baixar a cópia integral já autorizada no iCloud e preparar
os recursos Apple do idioma escolhido, mas nunca inicia o microfone. Não
varre/reprocessa toda a biblioteca. Lease e resultado automático ficam no
mesmo banco privado; contêm identificadores e texto, nunca perfis acústicos.
Resumo/diarização automáticos e refinamento posterior não foram ativados nesta fase.


## Microfone no Mac

A permissão só é solicitada ao clicar em Iniciar gravação. O app usa o
microfone de entrada padrão do macOS, não captura áudio do sistema nem
conversas de outros aplicativos. A gravação é AAC local; originais e diário
ficam no sandbox em `Prometheus/Captures`. Nenhuma nova captura é iniciada
por refresh/sync, abertura de janela ou falta de uma sessão para retomar.
Após salvar e com a sincronização autorizada, a captura do Mac é publicada no
iCloud privado da mesma conta Apple. O iPhone recebe uma cópia integral,
verificada, se a opção Sincronizar automaticamente estiver ativa. A captura
não depende de conexão e uma falha de upload não altera o original local.


O app funciona sem cadastro e sem servidores próprios. A permissão de
microfone é solicitada apenas antes da gravação. O conteúdo não é registrado
em logs da aplicação.

Siri e Atalhos recebem somente as ações estáticas de iniciar, pausar e
retomar, com frases e símbolos do app. As três exigem primeiro plano e
autenticação local do iPhone. Não há parâmetros de reunião nem retorno de
áudio, texto, nomes de participantes, caminhos ou IDs da biblioteca. Pausar
e retomar só acessam o gravador existente em memória, sem consultar SwiftData
ou acionar CloudKit. Uma retomada sem sessão ativa informa um erro em vez de
criar nova captura. O reconhecimento da frase pela Siri segue as configurações
do sistema; isso não implica que todo o serviço Siri seja local/offline.

A exportação manual cria uma cópia temporária local e só a envia se a pessoa
escolher um destino no share sheet do iOS. As cópias ficam isoladas em
`Application Support/MeetingExports` e ficam elegíveis para limpeza após 24
horas; a limpeza acontece na próxima abertura do app ou nova exportação. Elas
nunca alteram o áudio original ou a biblioteca.

Quando a opção **Sincronizar automaticamente** está ativa, o Prometheus envia
ao banco privado do iCloud uma cópia da reunião e do áudio original imutável.
Não há servidor próprio, analytics ou IA externa nesse fluxo. A cópia é usada
para continuidade entre dispositivos Apple e pode ser desativada em Ajustes.
Excluir uma reunião no iPhone ou no Mac, após confirmação, também solicita a remoção de
áudio, texto e resultados do iCloud e das cópias no Mac. A fila local persiste
mesmo offline; a propagação depende de conectividade e da próxima execução dos
apps. Um pequeno marcador técnico de exclusão, sem título, texto ou áudio,
permanece para impedir que um aparelho offline recrie a reunião. Exportações
manuais e backups do sistema não são apagados por essa ação. Exclusões antigas,
feitas antes da existência desse marcador, não são inferidas automaticamente.
Quando a pessoa solicita um refinamento no Mac, o modelo Apple local usa a
transcrição já sincronizada e apenas o resultado estruturado retorna ao mesmo
banco privado do iCloud; o áudio não é usado nem reenviado nessa etapa.
No Mac, uma cópia da biblioteca e dos resultados é preservada no sandbox para
uso offline. Refinamentos ainda não enviados também ficam locais e são
publicados no mesmo banco privado quando a conexão retorna. A fila guarda o
resultado pronto; ela não repete a inferência nem publica áudio adicional.
Se a cópia local estiver truncada, o arquivo inválido é preservado para
recuperação e a biblioteca pode ser reconstruída a partir do iCloud.
Ao solicitar transcrição no Mac, o SpeechAnalyzer usa a cópia local do áudio.
Os recursos de idioma são gerenciados pela Apple e preparados nessa ação;
o conteúdo da gravação não é enviado pelo Prometheus para reconhecimento
remoto. O resultado e os checkpoints ficam no sandbox do Mac, como uma
versão separada da transcrição do iPhone. Ao escolher **Enviar versão ao
iPhone**, essa versão (texto e timestamps) é publicada no mesmo banco privado
do iCloud. A fila guarda o resultado pronto até o envio, sem nova inferência
ou reenvio de áudio. O iPhone preserva a versão oficial, nomes e atribuições
de voz; não há nova identificação de falantes por esse canal.
A identificação de vozes no Mac é outra ação explícita, com modelos acústicos
locais FluidAudio/Core ML. O app pode baixar os pesos necessários pela rede;
essa conexão não é usada para enviar a gravação para reconhecimento. Perfis
acústicos permanecem no sandbox e nunca entram no asset de transcrição.
Grupos e nomes também ficam locais por padrão. A opção separada **Enviar com
vozes do Mac** pede confirmação antes de publicar seus IDs, nomes e atribuições
no mesmo iCloud privado, em uma versão alternativa. As vozes e os nomes da
transcrição oficial do iPhone permanecem intactos.
O resumo da transcrição do próprio Mac usa Foundation Models local. Quando
essa versão é enviada ao iPhone, o mesmo asset pode incluir resumo e sugestões
com timestamps de evidência; nada é criado automaticamente em Lembretes ou
Calendário. O build Debug guarda um diagnóstico mínimo de recebimento
(`CloudSyncDiagnostics/mac-return.json`), com data, estado e indicadores de
preservação. O schema 2 também registra se há grupos de voz nessa versão.
Ele não contém UUIDs, títulos, texto, áudio, nomes ou paths de
gravação e permite verificar o fluxo sem exportar o banco de reuniões.
Ao salvar nomes de falantes no Mac, somente os identificadores dos grupos já
existentes e os nomes escolhidos retornam ao mesmo banco privado. O Mac não
envia amostras de voz, embeddings, áudio, trechos ou nova atribuição de falas.
Segredos de integrações futuras pertencem ao Keychain e nunca ao SwiftData,
CloudKit ou logs.

A identificação feita a partir do áudio no próprio Mac e sua revisão são
separadas dos grupos recebidos do iPhone. Mesclagens locais e seu histórico
de até vinte alterações ficam no checkpoint local, junto de um hash que as
vincula à identificação original. O envio simples não inclui grupos nem
nomes. O envio opcional com vozes inclui a fotografia atual das atribuições
e nomes, mas nunca perfis acústicos ou histórico de correções.
Correções de trechos guardam somente seus IDs e o grupo escolhido, incluindo
a decisão explícita de não identificar uma fala. Novos grupos manuais não
criam nem alteram embeddings. Desfazer restaura a apresentação anterior, sem
reprocessar o áudio ou alterar o arquivo original. A revisão local não
substitui a transcrição nem os participantes do iPhone.

Depois de uma análise local válida, tarefas e compromissos aparecem apenas como
sugestões revisáveis. Ao selecionar e criar Lembretes ou abrir o editor do
Calendário, a pessoa compartilha somente o título e a data revisáveis naquela
tela. O áudio, a transcrição, as notas e os participantes não são
compartilhados. A permissão de Lembretes é solicitada apenas ao confirmar essa
criação; o Calendário usa o editor nativo do sistema para a escolha e
confirmação de cada evento.

## Recuperação local no Mac — 23/10/2026

O ZIP escolhido é lido somente durante a preparação autorizada, sem bookmark
persistente. A confirmação cria novas cópias privadas locais. Os documentos
de recuperação/recibos contêm dados privados e permanecem no suporte do app.
Nenhum upload, IA, evento ou lembrete é iniciado. Diferente da restauração no
iPhone, esta etapa do Mac não sincroniza as cópias restauradas: o aviso aparece
antes da confirmação. O ZIP externo e as reuniões existentes são preservados.
