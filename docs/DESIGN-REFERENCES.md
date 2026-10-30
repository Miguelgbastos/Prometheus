# Referências de design do Prometheus

## Recuperação de captura — 30/10/2026

Consultados contexto e screenshot do botão macOS `13:408` no arquivo
`RpvCUIWktj27Ckz2dp31lX`, sessão `8b27494a-132b-40d8-9b7d-fc6873de2188`,
com skills Figma/SwiftUI e design-to-code. Painel composto com List, tipografia
e cores semânticas; botões nativos adaptáveis e compartilhamento do sistema.
Nenhum asset bitmap ou ícone foi extraído do kit. Renders claro/escuro em
`build/capture-recovery-review-2026-10-30/`, usando sessões sintéticas.


## Importação externa — 28/10/2026

Skills Figma/SwiftUI e design-to-code, contexto/screenshot dos controles
`13:403`/`13:408` do arquivo `RpvCUIWktj27Ckz2dp31lX`, sessão
`a8ab6aca-54bf-4027-a87d-b53f06ddb485`. Form, LabeledContent, DatePicker,
seletor nativo e confirmação explícita, sem assets bitmap do kit. Cabeçalho
compacto no iOS para texto acessível; controles explícitos no cabeçalho do Mac.
Renders sintéticos em `build/external-audio-import-review-2026-10-28/` e
attachments dos resultados Xcode, sem importar dados pessoais.

## Reunião online no Mac — 27/10/2026

Consultado pelo MCP o controle macOS `13:408`, arquivo
`RpvCUIWktj27Ckz2dp31lX`, sessão `a418806b-b96f-49c8-80b8-de3762b797a3`,
com contexto/screenshot e skills Figma/SwiftUI e design-to-code.
Painel simplificado por solicitação da pessoa: um disco de captura e um Toggle
para incluir áudio do Mac, sem menu de aplicativos. Rótulo na biblioteca informa
as fontes antes de iniciar. Reconsultado o mesmo contexto/screenshot no MCP.
Sem imagens do kit como assets.
Renders sintéticos em `build/online-capture-review-2026-10-27/`, larguras
600/800 pt, claro/escuro; nenhuma permissão real solicitada na renderização.

## Captura e biblioteca do iPad — 27/10/2026

Referência principal: screenshots do Gravador Apple e do Prometheus fornecidos
pelo usuário. Aplicadas as skills Figma/SwiftUI e design-to-code; consultados
contexto e screenshot do controle nativo macOS `13:408`, arquivo
`RpvCUIWktj27Ckz2dp31lX`, sessão `6f43f41d-2381-410a-9328-b389b9c770af`.
O kit orienta materiais/controles nativos, não oferece uma tela de gravador a
ser copiada. O controle específico de captura é um Button com disco vermelho
e borda, rótulo acessível e estado ocupado; não usa screenshot como asset.

No Mac, o controle fica centralizado no rodapé da biblioteca e inicia a captura
com um toque; durante uma sessão, volta ao gravador sem abrir outra captura.
O mesmo controle substitui o botão textual na tela de gravação do iPhone/iPad.
No iPad, NavigationSplitView mantém biblioteca e detalhe com as seções Visão
geral, Transcrição, Falantes e Resultados. Em janela compacta a navegação
colapsa nativamente e o seletor de seção passa a menu. Serviços, dados e
recuperação continuam sendo os do iOS; não instancia os serviços do Mac.

O cabeçalho da reunião preserva nome/data mesmo com o seletor na toolbar.
O player fica fixo no detalhe, com play/pause, saltos de 15 segundos e tempos
decorrido/restante, inclusive nas outras seções. Em janela estreita passa a
duas linhas; texto acessível troca o seletor de seções por menu. Capturas usam
um CAF sintético silencioso de três segundos, sem gravar microfone pessoal.

## Apps Apple — 26/10/2026

Referência enviada pela pessoa usuária: lista de conectores com ícone, nome,
descrição e status lateral. Adaptação aprovada para apenas Calendário/Lembretes,
sem reproduzir categorias/busca ou adicionar integrações sem função.
Consultado contexto e screenshot do Figma MCP `RpvCUIWktj27Ckz2dp31lX`, nó
`13:403`, sessão `ebd3d89d-f514-4776-abf2-e3f5960ee03a`, seguindo as skills
Figma/SwiftUI e design-to-code. Controles nativos, SF Symbols já usados no app,
fontes/cores semânticas, List plain, navegação do sistema e botões proeminentes.
Não reutiliza o screenshot como asset nem inventa ícones bitmap dos apps Apple.
Dynamic Type acessível reorganiza as linhas verticalmente; status autorizado
é texto, não um botão falso. O contador descreve autorizações reais, não contas.

## Revisão da restauração — 23/10/2026

Reconsultado pelo MCP o botão nativo iOS `13:403`, com screenshot/contexto,
seguindo as skills Figma/SwiftUI e design-to-code. Form/Section e estilos
semânticos existentes compõem contagens, data do backup, títulos e aviso de
iCloud/limites de deduplicação. Confirmar abre alerta nativo centralizado;
captura ou operação em andamento bloqueiam o início. Sem imagens, novo ícone
ou simulação de vidro. Os renders usam plano sintético sem importar dados.

## Revisão de backup salvo — 23/10/2026

Skills Figma/SwiftUI e design-to-code utilizadas, com contexto e screenshots
dos controles nativos `13:403`/`13:408` via MCP. Reutilizados Form, Section,
botão proeminente e estilos semânticos existentes, sem ativos bitmap ou vidro
artificial. Selecionar/verificar é distinto de restaurar; a tela não oferece
um botão de importação sem implementação. Renders sintéticos em
`build/backup-inspection-review-2026-10-23/`, sem abrir backup pessoal.

## Backup portátil — 23/10/2026

Skills Figma/SwiftUI e design-to-code utilizadas. Reconsultados contexto e
screenshot dos componentes iOS `13:403` e macOS `13:408` no MCP. A revisão
compõe Form/Section, Toggle, botão nativo proeminente e tipografia semântica,
reutilizando navegação/compartilhamento do app. Sem bitmap/SVG ou novo ícone;
a referência orienta os controles, não é uma tela completa copiada.

A tela distingue preparação local de escolha de destino, áudio completo de
textos sem áudio, cancelamento e remoção da cópia temporária. Textos longos
adaptam-se ao tamanho acessível; não há barra de tempo estimado. Progresso
informa arquivos efetivamente concluídos e bytes de áudio lidos.
Renders nativos sintéticos em `build/backup-review-2026-10-23/`, sem iniciar
exportação, acessar biblioteca pessoal ou abrir janela ativa do Mac.

## Revisão de ações com evidência — 23/10/2026

Reconsultados contexto e screenshot dos botões iOS `13:403` e macOS `13:408`
pelo MCP, seguindo Figma/SwiftUI e design-to-code. Revisões usam controles
nativos: seleção, campos de título, data/local, divulgação da citação e
confirmação explícita de horários provisórios. Sem bitmap, novo ícone ou
camadas artificiais de vidro. O Calendário do iPhone usa agora revisão
SwiftUI antes da escrita, para validar origem e reservar a criação antes
do EventKit; permissão não equivale a confirmar a criação.

Conferidos renders nativos de tarefas/eventos: iPhone em claro/escuro e
Dynamic Type accessibility5; Mac em claro/escuro nas larguras 600/800 pt.
O primeiro render acessível revelou corte nos seletores compactos de data;
foi corrigido com valor completo em várias linhas e controles separados.
Somente os seletores compactos têm crescimento limitado; os textos continuam
no tamanho acessível solicitado. Capturas finais em
`build/quality-review-2026-10-23/iphone-final/` e
`build/quality-review-2026-10-23/mac/`.

O harness não abre a biblioteca pessoal nem pede permissões; usa dados
sintéticos e escritor simulado com zero escritas. Não certifica VoiceOver
físico, contraste de botão inativo em janela ativa ou criação real nas
agendas. No render Mac offscreen o compositor pode escurecer botões glass
de janela inativa; não foi apresentado como captura de janela ativa.

## Estados de processamento — 22/10/2026

Skill Figma/SwiftUI + design-to-code utilizada; MCP retornou contexto e
screenshot do componente macOS `13:408`. Reutilizados `MeetingPanel`, controles
glass e tipografia semântica existentes, sem adicionar camadas artificiais de
vidro nem importar bitmap/SVG do kit. Não é uma cópia de tela completa do Figma.

O cartão do Mac mostra etapa, motivo de espera, horário mínimo para reavaliar
e ação de nova tentativa. Sem percentuais de tempo estimados. iPhone reutiliza
a barra existente somente para a posição de áudio analisada; as demais etapas
têm estado textual e suporte a Dynamic Type. Mensagens/erros são específicos
da reunião/tentativa, e títulos iguais ao detalhe não são repetidos.

Conferidos renders nativos Mac em claro/escuro, 360/600 pt, com texto de espera,
erro e etapas; iPhone em tamanho padrão/acessível. Capturas em
`build/processing-status-2026-10-22/`. Renders e testes de política não certificam
VoiceOver físico, duração real de inferência ou sync ponta a ponta entre aparelhos.

## Retomada do acabamento — 21/10/2026 à noite

Reconsultados contexto e screenshot dos nós `13:408` e `3:4` pelo MCP, usando
Figma/SwiftUI e design-to-code. Conteúdo nativo da Atividade ao Vivo foi
extraído para `RecordingLiveActivityContent.swift`, compilado tanto no app
quanto na extensão, para testar o componente real e não uma cópia de teste.
Mantém componentes/símbolos existentes; não incorpora o SVG nem o fundo branco
incorreto da referência antiga e não altera o ícone da marca.

O cartão adapta timer e parada entre uma e duas linhas. Em largura insuficiente,
a parada fica só com símbolo, conservando área mínima de 44 pt e rótulo
“Parar e salvar gravação”. Estado curto visível conserva nome completo para
VoiceOver. O tamanho de texto deste cartão compacto cresce até accessibility1
para respeitar a altura disponível; isso não limita o texto do restante do app.
A [documentação de ActivityKit](https://developer.apple.com/documentation/activitykit/displaying-live-data-with-live-activities)
alerta para corte acima de 160 pt. Testes medem conteúdo sem as safe areas de
uma tela inteira, que não pertencem à ActivityConfiguration.

Conferência de capturas renderizadas e dimensões cobre 320/371/408 pt,
estados gravando/pausado/interrompido, duração longa e preferência de texto
acessível. Não certifica instalação no aparelho, VoiceOver real ou a ação
de parar com tela bloqueada. O ícone multicamada continua fora desta entrega.

## Automação, Atalhos e Atividade ao Vivo — 21/10/2026

Skills Figma/SwiftUI e design-to-code utilizadas. MCP retornou contexto e
screenshot do [botão nativo iOS 13:403](https://www.figma.com/design/RpvCUIWktj27Ckz2dp31lX?node-id=13-403)
e do [cartão de atividade 3:4](https://www.figma.com/design/RpvCUIWktj27Ckz2dp31lX?node-id=3-4).
O cartão antigo contém um fundo branco indevido na referência e não foi
copiado como bitmap. O app mantém seu componente nativo, com parada de 44 pt,
adaptação horizontal/vertical e rótulos de duração/estado para acessibilidade.

Ajustes oferece `ShortcutsLink`/`SiriTipView` no iPhone; no Mac essas APIs são
indisponíveis, então há link nativo para Atalhos e exemplo de frase. Não se
inventou componente do kit: a busca MCP por App Shortcut/App Icon não retornou
componentes acessíveis nesta biblioteca. O ícone já existente foi reutilizado
sem edição raster no catálogo do Mac e configurado para Debug/Release.
Isso não equivale a novo ícone multicamada do Icon Composer.

Conferida a tela real de Ajustes do Mac em claro, com rolagem e conteúdo
semântico. O sistema fornece navegação/materiais, sem pilhas artificiais de
vidro. Tela bloqueada/Dynamic Island físicos, VoiceOver real e Siri ainda
exigem conferência; compilação e previews não certificam esses comportamentos.

## Revisão de títulos e notas — 20/10/2026

Consultados contexto/screenshot dos botões nativos macOS [13:408](https://www.figma.com/design/RpvCUIWktj27Ckz2dp31lX?node-id=13-408)
e iOS [13:403](https://www.figma.com/design/RpvCUIWktj27Ckz2dp31lX?node-id=13-403),
seguindo as skills Figma/SwiftUI. Usados controles semânticos do sistema,
cores/tipografia adaptáveis e superfícies existentes. As duas escolhas têm
peso igual; não é uma cópia pixel a pixel do botão Play da referência.

O componente compartilhado oferece comparação expansível e textos longos
com rolagem limitada, ações em coluna quando falta espaço e rótulos completos
em acessibilidade. Nenhuma imagem do kit é embutida. Capturas iPhone em
`build/metadata-review-2026-10-20/`; revisão Mac nativa com dados sintéticos,
sem nuvem, confirmou comparação e troca do título também na biblioteca.
Essa conferência não certifica todos os aparelhos/orientações nem sync físico.

## Leitura e busca no Mac — 20/10/2026

Reconsultados contexto/screenshot do botão macOS 13:408 pelo MCP, seguindo
Figma/SwiftUI. Escolha de versão usa Menu, confirmação via alerta nativo e
botões glass do componente existente; não altera o kit nem embute imagens.
Janela sintética conferida em escuro: escolha, restauração e texto/timestamp
da busca. O botão da sidebar ganhou estilo borderless e abertura por Enter.
Ajustes reais conferidos com Form e rolagem; não certifica todos os tamanhos.

## Paridade Mac — 20/10/2026

Reconsultado pelo MCP, com screenshot e contexto, o botão macOS
[13:408](https://www.figma.com/design/RpvCUIWktj27Ckz2dp31lX?node-id=13-408),
usando Figma/SwiftUI e design-to-code. A revisão de sugestões, edição e
Ajustes compõem Form/Section, sheets, Settings Scene e botões nativos
glass/glassProminent, sem imagens dos kits nem superfícies artificiais.
Não é uma reprodução pixel a pixel de uma tela completa do Figma.
Build validado; conferência visual das novas telas pendente pelo Mac bloqueado.

## Captura no Mac — 20/10/2026

Consultado novamente o componente macOS [13:408](https://www.figma.com/design/RpvCUIWktj27Ckz2dp31lX?node-id=13-408)
pelo MCP, com screenshot/contexto, e usadas as skills Figma/SwiftUI.
A ação Gravar permanece na toolbar nativa. O painel de conteúdo reutiliza
material do sistema; iniciar/parar usam `glassProminent`/`extraLarge`,
pausa/retomada `glass`, com texto e símbolo acessíveis e alternativa vertical
por `ViewThatFits`. Não embute o screenshot do kit nem simula vidro por camadas.
Conferida a tela inicial na janela real do Mac; estados ativos são cobertos
por verificações de controlador com dispositivo sintético, não certificação
visual de todos os estados nem teste físico do microfone.


Recursos enviados pelo usuário e descrições públicas consultadas em
19/10/2026. Servem de referência visual, não são bibliotecas de código nem
substituem a documentação dos frameworks Apple.

| Recurso | Referência | Aplicação prevista no Prometheus |
| --- | --- | --- |
| iOS e iPadOS 27 | [Kit no Figma](https://www.figma.com/pt-br/comunidade/file/1651309003795292092/ios-and-ipados-27) | Navegação, controles, tipografia, cores e materiais das telas Gravar, Biblioteca, reunião e Ajustes. A descrição do kit destaca atualizações de Liquid Glass e efeitos nas bordas de rolagem. |
| macOS 27 | [Kit no Figma](https://www.figma.com/pt-br/comunidade/file/1651309434229735362/macos-27) | Sidebar, toolbar, menus, tabelas, janelas, estados de foco, claro/escuro e materiais do companion. |
| Live Activities | [Kit no Figma](https://www.figma.com/pt-br/comunidade/file/1367915437752334285/live-activities) | Revisão da atividade de gravação na tela bloqueada e Dynamic Island, com estado, timer e controles legíveis. Implementação continua com ActivityKit/WidgetKit e App Intents. |
| App Intents & Shortcuts | [Kit no Figma](https://www.figma.com/pt-br/comunidade/file/1367916969551216595/app-intents-shortcuts) | Apresentação das ações do Prometheus nas experiências do sistema, como Atalhos, Siri e Spotlight. O kit não implementa as ações. |
| App Icon Template — iOS, iPadOS and watchOS 27 | [Template no Figma](https://www.figma.com/pt-br/comunidade/file/1645923469870515372/app-icon-template-ios-ipados-and-watchos-27) | Evolução do ícone Prometheus e preparação de assets para Icon Composer. A descrição também cita macOS. Não implica suporte do app a watchOS. |

## Uso nas próximas entregas

- Reutilizar os componentes SwiftUI nativos e a organização já existente;
  consultar o kit correspondente antes de criar ou redesenhar uma tela.
- Usar materiais de vidro como parte dos controles e da navegação, sem
  prejudicar a leitura de transcrições longas e resultados.
- Conferir claro/escuro, contraste, acessibilidade e tamanhos de janela/tela.
- Manter os controles de gravação e reprodução acessíveis; nenhuma melhoria
  visual deve alterar captura, recuperação, arquivos originais ou persistência.
- Respeitar a licença de cada recurso e os requisitos de fontes e SF Symbols
  indicados pela biblioteca antes de importar ou exportar assets.

## Implementação incremental — 20/10/2026

O MCP do Figma localizou as bibliotecas publicadas **iOS and iPadOS 27** e
**macOS 27**. Foram importadas três instâncias de referência no arquivo
Design existente do Prometheus; contexto, imagem e variantes foram lidos:

- [Botão iOS grande com título e símbolo](https://www.figma.com/design/RpvCUIWktj27Ckz2dp31lX?node-id=13-403):
  `Button - Content Area`, Large / Bordered - Prominent / Title and Icon.
- [Botão iOS grande circular](https://www.figma.com/design/RpvCUIWktj27Ckz2dp31lX?node-id=13-406):
  Large / Bordered - Prominent / Icon only, 50 pt na referência.
- [Botão macOS com Liquid Glass](https://www.figma.com/design/RpvCUIWktj27Ckz2dp31lX?node-id=13-408):
  Dark / XL / Active / Idle. O tamanho nativo do controle continua adaptado
  à função: o transporte de áudio é maior que o exemplo genérico de 36 pt.

Tradução para o app, sem empacotar imagens dos controles:

- Gravar: controles nativos grandes com símbolos, estado explícito,
  timer escalável e área de ações separada do conteúdo rolável. Os botões
  de pausa/retomada e parada passam para duas linhas quando necessário.
- Reprodução no iPhone e amostra de falante: botão circular nativo
  `borderedProminent`, sem simular o fundo manualmente.
- Reprodução no Mac: play/pause circular destacado com `glassProminent`,
  saltos de 15 segundos com `glass` e ajuda acessível. O painel por trás
  usa superfície de conteúdo, evitando vidro sobre vidro.
- Atividade ao Vivo: ícones diferentes para gravando, pausada e interrompida
  em todas as apresentações; timer e parar na mesma linha quando há espaço,
  com alternativa de duas linhas na tela bloqueada. Mantidos o App Intent
  de parar/salvar e a ausência de títulos ou transcrições na tela bloqueada.
  Incluídos previews de duas horas nos três estados.

Complemento da referência: [Liquid Glass em SwiftUI](https://developer.apple.com/documentation/swiftui/applying-liquid-glass-to-custom-views)
e [HIG de Atividades ao Vivo](https://developer.apple.com/design/human-interface-guidelines/live-activities).
Esses ajustes usam controles do sistema; não constituem uma reprodução
pixel a pixel de todas as telas dos kits.

Validação: builds Debug de iOS Simulator (incluindo extensão) e Mac
concluídos; 122 testes de regressão passaram. Play/pause e avanço da minutagem
conferidos na janela do Mac. Conferência visual no iPhone, Dynamic Type,
Always-On e tela bloqueada ainda pendente; não houve instalação física nesta
entrega. O Xcode executa os testes de simulador, mas a interface Simulator.app
não foi localizada nesta instalação.

Atualização posterior no mesmo dia: revisão visual e proteção de reconstrução
de tela instaladas no iPhone, sem desinstalação; o processo da nova compilação
permaneceu ativo após a abertura. A listagem confirmou o áudio original com
mesmo tamanho e data de modificação. São 123 testes passando após a nova
regressão. Isso não certifica a inspeção visual física de todos os estados.

O ícone e a apresentação em Atalhos **não foram alterados** nesta entrega.
Os dois kits continuam como referências para a próxima revisão. A biblioteca
de Live Activities foi referenciada pela HIG; não foi importada uma cópia
completa desse kit. Não certificar conformidade global com os cinco recursos.

Evolução funcional posterior (20/10/2026): os App Shortcuts passam a oferecer
iniciar, pausar e retomar, com recursos de frases pt-BR/en. A apresentação
continua sendo a nativa do sistema, sem uma tela personalizada nova. Isso não
certifica uma revisão visual completa do kit App Intents & Shortcuts no Figma.
O ícone continua pendente; a execução física das novas ações também.

Os números nos links são identificadores da Comunidade Figma. Não devem ser
usados como `fileKey` de um arquivo Design. Para consultar componentes pelo
MCP do Figma durante uma implementação, obter primeiro o link do arquivo
Design acessível e o node específico; ler o contexto e a imagem do componente
antes de traduzi-lo para SwiftUI. Não presumir medidas ou IDs de nós.

## Escolha de versão principal — 20/10/2026

Reconsultados pelo MCP, com contexto e screenshot, o botão de conteúdo iOS
grande [13:403](https://www.figma.com/design/RpvCUIWktj27Ckz2dp31lX?node-id=13-403)
e o alerta iOS [14:261](https://www.figma.com/design/RpvCUIWktj27Ckz2dp31lX?node-id=14-261).
Traduzidos para botão SwiftUI `borderedProminent` / `large`, com rótulo da ação,
e alerta nativo de escolher/restaurar, com Cancelar. Nenhuma imagem do kit é
embutida. As superfícies e os controles existentes são reutilizados.

As capturas de `MeetingVersionLayoutTests` usam os componentes de produção
em uma tela sintética, em claro/escuro e Accessibility XXXL. São evidência dos
controles e confirmações, não uma certificação da tela completa de reunião ou
da instalação física. A mensagem ampliada usa a rolagem do alerta do sistema.
Na revisão visual, o formato de cápsula recortava o rótulo em Accessibility
XXXL. O botão agora usa `ButtonBorderShape.roundedRectangle` apenas nos
tamanhos de acessibilidade; a captura adicional após rolagem confirma o rótulo
integral. Nos tamanhos comuns mantém a cápsula nativa da referência.
As capturas finais estão em `build/version-selection-final-2026-10-20/`.

## Confirmação de exclusão — 20/10/2026

Consultados pelo MCP, com contexto e screenshot, os alertas oficiais:

- [Alerta iOS/iPadOS 27](https://www.figma.com/design/RpvCUIWktj27Ckz2dp31lX?node-id=14-261).
- [Alerta macOS 27](https://www.figma.com/design/RpvCUIWktj27Ckz2dp31lX?node-id=14-308).

Ambos foram traduzidos para um único modificador SwiftUI de alerta nativo,
com texto curto, Cancelar e Excluir (`destructive`). Não usa uma imagem do
kit, âncora de popover, dimensões fixas ou offsets. O sistema adapta materiais,
cores e layout de botões; em texto acessível máximo a mensagem pode rolar e
os botões passam para uma coluna. O alerta conserva o UUID confirmado em um
valor imutável, mesmo após dispensar a apresentação.

No Mac, a ação está na barra, no menu de contexto e no comando Delete da
sidebar. O alerta real foi aberto e cancelado sem modificar a gravação.
No simulador iPhone 18 Pro, o mesmo modificador foi renderizado em claro,
escuro e Accessibility XXXL, com ações visíveis e bounds dentro da janela.
As capturas finais estão em `build/delete-alert-review-final-2026-10-20/`.
Isso não certifica todos os aparelhos, orientações ou condições de contraste.

## Revisão de restauração no Mac — 23/10/2026

Referência consultada por Figma MCP: `RpvCUIWktj27Ckz2dp31lX`, nó `13:408`,
controle macOS 27. Traduzido para Button nativo, Form/Section agrupados e
alerta de confirmação do sistema, com cores/fontes semânticas. Sem texturas
de vidro artificiais ou screenshots usadas como assets. O formulário mantém
os limites de recuperação e ausência de sincronização visíveis antes da ação.
