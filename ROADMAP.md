# Roadmap do MVP local-first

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
- Não introduzir CloudKit, webhooks, StoreKit ou BYOAI sem uma entrega e
  consentimento explícitos.

## Após os dois gates

1. Benchmarks e validação de idiomas do `AppleSpeechTranscriptionProvider`.
2. POC de diarização e alinhamento com a transcrição.
3. Fila de processamento recuperável e monitor de recursos.
4. Inteligência local estruturada e análise em chunks.
5. iCloud opcional, exportação, webhooks e StoreKit, cada um em entrega isolada.

### Entrega em andamento — integração de sistema local

- Atalho App Intents para iniciar uma gravação pelo Siri ou Atalhos. A ação
  exige primeiro plano e não publica reuniões, títulos, áudio ou transcrições
  no sistema. Abrir reuniões pelo Spotlight e expor entidades do app continuam
  bloqueados até uma configuração explícita de privacidade.
- Avaliação determinística local da saída de resumos: remove duplicatas e só
  preserva decisões, tarefas e acompanhamentos quando têm um timestamp
  verificável na transcrição. Não usa a reunião para treinar ou consultar um
  serviço externo.
- Exportação manual endurecida: cópias não sobrescrevem uma exportação anterior,
  não alteram o áudio original e ficam elegíveis para limpeza local após 24
  horas, na próxima abertura ou exportação. A preparação de iCloud continua
  separada e desativada até haver consentimento explícito e configuração própria.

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

## Deliberadamente fora desta entrega

- Inferência de fala/diarização/LLM.
- Coordenação entre Mac e iPhone, CloudKit, backend ou qualquer serviço externo.
- BYOAI e integrações de terceiros.

Esses itens permanecem fora para preservar o escopo local-first do MVP e não
introduzir egress de dados antes de um controle explícito do usuário.
