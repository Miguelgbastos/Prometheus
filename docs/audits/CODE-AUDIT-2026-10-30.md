# Revisão de código — 30/10/2026

Escopo: leitura da captura iPhone/Mac, persistência dos checkpoints, fila local,
contratos de análise, leitura/busca assíncrona do Mac, exclusão e sincronização.
É uma revisão dirigida com regressões automatizadas; não certifica toda a base,
WER/DER, qualidade semântica da IA ou sessões físicas longas.

## Corrigido nesta rodada

1. **Busca antes da leitura pronta (P1).** Após a validação ter sido movida para
   segundo plano, a navegação podia encontrar `readingVersions` vazio e tratar
   uma ocorrência real como ausente. A navegação agora distingue carregamento
   de versão indisponível e é reavaliada ao concluir a leitura. Confere também
   a identidade da navegação depois da suspensão.
   Arquivos: `PrometheusMac/CloudLibraryView.swift`, `MacLibrarySearch.swift`.
2. **Validação antiga continuava após cancelamento (P2).** O worker destacado
   recebe cancelamento e a política verifica a interrupção entre versões;
   a tela só aplica a resposta se seus inputs ainda correspondem ao pedido.
   Isso não promete interromper instantaneamente uma operação síncrona já em curso.
   Arquivos: `CloudLibraryView.swift`, `MacLibraryCache.swift`.
3. **JSON aceito como resumo (P2).** A regra anterior rejeitava `[]`, mas ainda
   aceitava `[null]`, `[1]`, objetos com texto, strings JSON e escalares. Agora
   exige texto com letras e rejeita JSON bruto e blocos de código.
   Arquivo: `Presenca/MeetingAnalysisPrompt.swift`.
4. **Cópias repetidas de evidência (P2).** Cada anotação recriava a projeção de
   todos os segmentos. A análise reutiliza uma única projeção, com as mesmas
   regras de palavras/tempos e sem inferir responsável pelo grupo acústico.
   Arquivos: contratos `CloudRecordingContracts.swift` e `CloudRecordingTransfer.swift`.
5. **Checkpoint gravável, mas ilegível depois (P2).** A leitura tinha teto de
   64 MB e a escrita não. O limite agora é compartilhado e verificado antes do
   commit atômico, preservando o último arquivo válido caso o novo exceda o teto.
   Arquivo: `PrometheusMac/MacTranscription.swift`.
6. **Artefatos de avaliação elegíveis para Git (P2).** `build/` tinha ~707 MB de
   saídas/dependências locais e aparecia como não rastreado. Pasta ignorada no
   Git, sem apagar arquivos ou alterar dependências fixadas do projeto.

## Validação

- `run-reading-search-sync-checks`: aprovado. Inclui ocorrência antes/depois
  do carregamento, versão ausente após validação, cancelamento e tentativa de
  checkpoint acima do limite que preserva o progresso válido.
- `run-analysis-policy-checks`: aprovado. Casos JSON/prosa e regras de evidência.
- `run-analysis-consistency-checks`: aprovado.
- `run-capture-checks`: aprovado com captura/falhas/importação sintéticas.
- `run-deletion-checks`: aprovado, sem dados pessoais.
- `run-automatic-processing-checks`: aprovado, serviços simulados e renders nativos.
- Compilação Mac Debug: aprovada.
- Testes iOS no simulador: aprovados; prompt e consistência de análise.

## Pendências encontradas — implementação concluída, validação abaixo

- **Captura online do Mac:** ainda usa métodos de AVAssetWriter descontinuados
  pelo SDK 27 (`expectsMediaDataInRealTime`, `add`, `startWriting`,
  `isReadyForMoreMediaData`, `append`). Não foi reproduzida falha nesses métodos;
  migrar para receivers em entrega própria, com teste de microfone + áudio do
  sistema, pausa/retomada e finalização de sessão longa.
  Referência: `PrometheusMac/MacOnlineRecording.swift:64` e diagnósticos dos testes.
- **Recuperação de captura:** sessão que não pode ser decodificada fica preservada
  e gera aviso genérico. Falta um fluxo para inspecionar cada sessão e orientar
  recuperação/exportação; o aviso atual só mostra detalhes no help.
  Referências: `MacLocalRecordingStore.swift:225`, `CloudLibraryView.swift:120`.
- **Falha de schema no bootstrap iOS:** permanece um `try!` ao construir o
  container em memória de fallback. Isso não é o tratamento da biblioteca
  persistente (que é recuperável); um erro de schema nessa segunda construção
  ainda encerra o processo. Risco de desenvolvimento sem reprodução atual.
  Referência: `Presenca/LocalLibraryBootstrap.swift:108`.
- **Entrega no GitHub:** muitas implementações atuais, incluindo `PrometheusMac/`,
  ainda estão como não rastreadas no Git local. Esta revisão não fez commit/push.
  Concluir a seleção de fontes e publicar antes de considerar o GitHub um backup
  atualizado do aplicativo.

## Resolução solicitada em 30/10/2026

- **Captura:** migrada para `AVAssetWriterInput.SampleBufferReceiver`,
  `inputReceiver(for:)`, `start()`, `appendImmediately` e `finish()`. Mantém
  fila serial, duas trilhas, a linha do tempo comum e sinaliza backpressure.
  A ponte de uma cópia CF pronta é isolada e documentada; buffers não são
  mutados depois de entregues ao receiver.
- **Recuperação:** novo painel “Recuperar gravações” no Mac, pelo aviso ou pela
  toolbar. Inspeciona arquivos da sessão, permite nova tentativa e cria uma
  cópia ZIP streaming para exportação nativa. Metadados inválidos são arquivados
  antes da reconstrução; falha mantém o áudio e restaura o caminho dos metadados.
  Links simbólicos são rejeitados. Recuperação e gravação são mutuamente exclusivas.
  Avisos de recuperação e de outros problemas de armazenamento foram separados.
- **Bootstrap iOS:** o container agora é opcional enquanto indisponível. Nenhum
  container em memória/`try!` é necessário para a tela de bloqueio/erro. Fábrica
  injetável permite testar falha de schema, desbloqueio e retomada sem biblioteca
  vazia. O contexto é instalado somente depois da abertura bem-sucedida.
- **GitHub:** fontes e recursos da árvore local selecionados para publicação no
  repositório privado configurado. Builds, modelos baixados, dados pessoais e
  diagnósticos temporários permanecem fora do Git. Confirmação remota registrada
  na entrega, após testes.

### Validação desta resolução

`run-capture-checks`: duas fontes AAC, mistura audível, pausa/retomada,
finalização repetida e recuperação de fonte fechada aprovadas. Fixture esparsa
exercita timestamps de duas horas e finalização; não é uma captura física de
duas horas contínuas. Recuperação/exportação testadas com áudio inválido,
metadados interrompidos e link externo; arquivos originais preservados.
Renders nativos claro/escuro em `build/capture-recovery-review-2026-10-30/`,
conferidos visualmente. Figma `RpvCUIWktj27Ckz2dp31lX`, nó `13:408`, sessão
`8b27494a-132b-40d8-9b7d-fc6873de2188`; sem assets extraídos do screenshot.
API oficial: https://developer.apple.com/documentation/avfoundation/avassetwriterinput/samplebufferreceiver

Compilação Mac Debug aprovada, sem os avisos de APIs migradas. Bootstrap iOS:
2 testes de falha/desbloqueio/retomada e 2 testes de retenção do contexto passaram.
Regressões de exclusão e fila automática passaram. Publicação confirmada em
02/11/2026: commit local e remoto `71095b1` na branch principal configurada
`pr1-current-state-audit`, no repositório privado `Miguelgbastos/Prometheus`. Permanecem
como limites de validação: microfone/ScreenCaptureKit físicos, sono/rotas e
sessão contínua de duas horas em aparelho físico.
Nenhuma gravação pessoal é usada nos testes ou incluída no repositório.
