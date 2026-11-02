# Prometheus

Avaliação local da separação de vozes: [procedimento e ferramenta DER](docs/DIARIZATION-EVALUATION.md).

Desenvolvimento: Xcode 27+, Swift 6; targets iPhone/iPad (iOS 27+) e Mac
(macOS 27+), no mesmo repositório. Abra `Presenca.xcodeproj`; use os schemes
`Prometheus` e `Prometheus Mac`. Dependências fixadas em `Package.resolved`.

No Mac, **Recuperar gravações** lista sessões interrompidas, permite tentar
recuperação e exportar uma cópia dos arquivos. Fontes e metadados são mantidos
quando não é possível recuperar; o app não descarta o original ao tentar.


Processamento agora mostra a etapa em execução e os motivos de espera. No Mac,
o cartão da reunião oferece nova tentativa com progresso preservado. No iPhone,
a barra representa só a posição de áudio analisada na etapa de transcrição;
preparação e falantes não exibem um percentual estimado do trabalho inteiro.

Captura no iPhone agora preserva a mesma sessão em partes AAC após pausas e
interrupções: Retomar não reabre o writer anterior e o timer é acumulado.
Ao parar, gera o M4A completo para leitura, mantendo as partes originais locais.
Veja [diagnóstico e limites](docs/INCIDENT-CALL-RESUME-2026-10-21.md);
confirmação de ligação física com a nova versão ainda é necessária.

O Mac também permite escolher/restaurar a versão principal local, buscar em
transcrições salvas ainda não abertas e pausar novas transferências em Ajustes.
Uma transferência iniciada antes da pausa pode terminar. Ao abrir um achado,
a escolha principal não é alterada e o áudio local fica posicionado sem tocar.

O primeiro processamento de pedidos **Preferir Mac** respeita Automática,
Carregando ou Wi‑Fi + carregando. As condições são verificadas no Mac; estar
na tomada atende Carregando em desktops. Ethernet sozinha não atende a opção
Wi‑Fi. A espera e a retomada não estendem o prazo original de 30 minutos.
Depois do STT, resumo e vozes entram na fila automática. O prazo inicial
não limita o refinamento posterior ao fallback do iPhone. Cada fase salva
progresso e usa uma versão independente; nada troca sua leitura principal.
Desative **Processar automaticamente neste Mac** para manter ações manuais.
Ao reabrir o Mac, transcrições locais já concluídas retomam resumo/falantes
sem precisar abrir a reunião; originais sem texto e checkpoints parciais não
iniciam reconhecimento só por estarem na biblioteca.

Mac: consulte o [mapeamento iPhone × Mac](docs/MAC-PARITY.md). Em Resultados,
as análises oferecem revisão de tarefas/eventos para Lembretes e Calendário,
com criação somente após confirmação. Ajustes (⌘,) reúne idioma/recursos,
perfil dos resumos e processamento automático. Título e notas agora têm
sincronização bidirecional: campos independentes são combinados e edições
concorrentes do mesmo campo aparecem em **Edições a revisar**. A implantação
desse protocolo no CloudKit Development passou com fixture sintética assinada;
o fluxo físico completo iPhone ↔ Mac ainda precisa ser conferido em uso.
Exportação inclui TXT, Markdown, JSON e cópia do áudio.

MVP de gravação presencial, local-first, para iPhone/iPad. Não usa backend,
Supabase, Firebase nem provedores de IA externos.

As referências visuais enviadas para iOS/iPadOS 27, macOS 27, ícone,
Atalhos e Atividades ao Vivo estão em [Referências de design](docs/DESIGN-REFERENCES.md).

## O que está funcional

- Gravação local M4A com AVFoundation, permissão de microfone, pausa, retomada
  e parada.
- Sessão de áudio apropriada para gravação, incluindo tratamento seguro de
  interrupções e modo de áudio em segundo plano.
- App Shortcuts para iniciar, pausar e retomar a gravação no iPhone, com
  autenticação local e frases em português do Brasil. Os controles de pausa
  e retomada usam a sessão existente e não criam gravações adicionais.
- Arquivos originais únicos em `Application Support/OriginalAudio`; o app não
  sobrescreve ou altera o áudio capturado.
- Diário local de gravação para recuperar uma captura que tenha ficado sem ser
  salva após interrupção inesperada do app.
- Biblioteca persistida em SwiftData e detalhe de cada reunião.
- Renomear e exclusão explícita da reunião, incluindo remoção do áudio original
  apenas quando a exclusão é confirmada.
- Modelos de domínio para áudio, transcrições, speakers, análise e resultados
  inicial/refinado, com perfis eficiente, equilibrado e qualidade.
- Preferência de Mac com primeiro STT delegado, posse temporária e fallback
  local após trinta minutos. Os apps precisam estar abertos nas condições
  descritas; não é coordenação completa com execução em aparelhos encerrados.
- Busca local por título, notas, transcrições e resumos já persistidos, além de
  uma Central de Privacidade que mostra o que permanece no aparelho.
- Provider de transcrição posterior à captura usando Apple SpeechAnalyzer e
  SpeechTranscriber; ele consulta no runtime os idiomas instalados e nunca
  participa do caminho da gravação.
- Escolha reversível de uma transcrição recebida do Mac como principal no
  iPhone. Texto, vozes, resumo, sugestões, busca e exportação usam a mesma
  versão; áudio, dados originais e envelope de origem continuam preservados.

## Escolher a versão recebida do Mac

Em **Biblioteca → reunião → Resultados**, abra a transcrição recebida do Mac,
revise o conteúdo e confirme **Usar como principal neste iPhone**. A escolha
permanece ao reabrir e não repete a IA. Em Transcrição, **Voltar à versão do
iPhone** restaura a leitura anterior sem apagar a alternativa.

Esta preferência é local; não redefine a origem no iCloud nem a escolha no
companion. Se a origem/áudio mudar, o app pede nova revisão. Uma versão sem
resumo ou sem vozes não herda os dados do iPhone. Trocar a versão não cria
lembretes ou eventos automaticamente.

## Abrir e executar

Abra o projeto do Prometheus no Xcode e escolha um iPhone físico com uma equipe
de desenvolvimento configurada em **Signing & Capabilities**. A primeira vez,
o iOS solicitará acesso ao microfone.

Para uma compilação sem assinatura para simulador:

```sh
xcodebuild -project Presenca.xcodeproj -scheme Prometheus -sdk iphonesimulator \
  -destination 'generic/platform=iOS Simulator' build-for-testing CODE_SIGNING_ALLOWED=NO
```

Os testes cobrem a política de fallback de trinta minutos, os valores dos
perfis de processamento e a formatação de reuniões longas. O simulador iOS
está instalado nesta máquina; a build para testes é verificada antes de cada
execução no simulador.

## Roteiro para o primeiro teste no iPhone

1. Conecte seu iPhone ao Mac, selecione-o como destino no Xcode e configure a
   equipe em **Signing & Capabilities**.
2. Execute o app, abra **Gravar** e permita o microfone.
3. Grave uma fala curta, pause, retome e então pare. O áudio é salvo
   automaticamente; o título pode ser editado na Biblioteca.
4. Em **Biblioteca**, abra a reunião e use o botão de reprodução para
   conferir a captura local.
5. Em uma segunda gravação, bloqueie o iPhone por alguns segundos, volte ao
   app, retome se necessário e finalize. A gravação deve continuar disponível
   para salvar; áudio de chamadas e outras interrupções pode exigir a retomada
   manual.

No teste, confira principalmente se o microfone foi solicitado apenas uma vez,
se o arquivo é reproduzido no detalhe e se a biblioteca permanece após fechar
e reabrir o app.

## Gravar no Mac

### Preferir o Mac para transcrever gravações do iPhone

No iPhone, selecione **Preferir Mac**, agenda **Automaticamente** e mantenha a
sincronização ativa. Depois de salvar, o pedido acompanha o áudio no iCloud.
Com o Prometheus aberto, o Mac disponível assume o primeiro STT, baixa uma
cópia verificada, usa o idioma escolhido e devolve o texto automaticamente.
O iPhone mostra a posse recebida no próximo sync e escolhe o texto do Mac
como leitura quando não iniciou sua própria transcrição.

Após 30 minutos sem resultado aceito, o iPhone disponibiliza o fallback,
respeitando bateria/calor/agenda e sua disponibilidade de execução. O prazo
também encerra o pedido no Mac. Não promete iniciar exatamente no minuto 30
com iPhone suspenso/app fechado. Um resultado atrasado não troca uma fonte
mais nova. Capturar áudio tem prioridade e suspende a tentativa automática.
A verificação local do prazo ocorre a cada 30 segundos em primeiro plano,
mesmo com a sincronização do iCloud desativada ou indisponível.

Esta primeira fila automática faz **somente transcrição**. Resumo, vozes e
refinamento continuam nos controles existentes. Agendas carregar/Wi-Fi,
refinamento automático pós-fallback e funcionamento com apps fechados ainda
não foram implementados neste trabalhador. Resultados e originais existentes
não são reprocessados em massa.

### Gravação direta no Mac

Na barra do Prometheus Mac, clique em **Gravar** (⌘N), depois **Iniciar
gravação** e permita o microfone quando o macOS perguntar. Usa a entrada
selecionada em Ajustes do Sistema › Som. Há timer, nível real do microfone,
Pausar/Retomar e **Parar e salvar**, sem confirmação extra para salvar.
Ao parar, abre a reunião na biblioteca: reprodução e transcrição local na
aba Transcrição usam o mesmo áudio original. Minimizar não encerra a sessão.
Sair normalmente aguarda o salvamento; uma falha mantém a sessão para retry.

Capturas próprias ficam em `Application Support/Prometheus/Captures` dentro
do sandbox, separadas da cópia substituível do iCloud. Depois de salvar, o Mac
envia automaticamente o áudio original ao iCloud privado. Com sincronização
ativada, o iPhone recebe a reunião na Biblioteca quando o app está aberto ou
volta ao primeiro plano. Não é entrega instantânea com os apps encerrados.
A fila retoma falhas de conexão sem recriar a gravação. Um encerramento forçado pode deixar
um M4A incompleto: o app recupera arquivos legíveis e preserva os demais,
sem prometer reconstrução de um container inválido.

Depois de transcrever no Mac, **Enviar versão ao iPhone** envia o texto e o
resumo disponível; **Enviar com vozes do Mac** inclui nomes/atribuições, nunca
perfis acústicos. Na primeira versão de uma captura do Mac sem transcrição do
iPhone, o texto recebido vira a leitura principal. Uma escolha manual posterior
é preservada. O iPhone não reenvia o áudio recebido nem sobrescreve o envelope
de origem; mudanças de título/notas usam o documento separado de sincronização,
com revisão explícita quando o mesmo campo foi editado nos dois aparelhos.

## Siri e Atalhos no iPhone

Após instalar esta compilação, o app Atalhos oferece **Iniciar gravação**,
**Pausar gravação** e **Retomar gravação**. As frases em português são
“Iniciar gravação no Prometheus”, “Pausar gravação no Prometheus” e
“Retomar gravação no Prometheus”. O iPhone exige desbloqueio local e abre o
Prometheus. Sem uma sessão ativa, Retomar informa que não há gravação para
continuar; não começa outra. Pausar uma captura já pausada ou retomar uma
captura já em andamento não repete a operação.

As ações foram compiladas e testadas com controles simulados. O reconhecimento
real pela Siri e a continuidade física de áudio ainda exigem o roteiro em
[Testes](docs/TESTING.md). Nenhuma reunião é publicada como entidade do sistema.
