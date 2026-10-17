# Testes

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

## Gate B / Diarização local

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
