# Retomada após ligação — 21/10/2026

## Retorno de uso real — 23/10/2026

Usuário informou que, durante uma gravação em 22/10, recebeu uma ligação
e depois o app seguiu normalmente. Evidência de aceitação relatada pelo
usuário, não verificação de logs, continuidade de todas as amostras ou do
arquivo final. Não certifica outras rotas/interrupções nem gravação longa.

## Evidência e limites do diagnóstico

Relato do usuário: ligação interrompeu a captura; Retomar exibiu gravação do
zero. Consulta limitada ao container físico encontrou um M4A de cerca de 6 MB
finalizado às 12:10, sem diário ativo, e apenas dois crashes históricos de
20/10. Não foi copiado áudio, transcrição ou banco de dados. O benchmark
detalhado era opt-in e não estava ativado na distribuição comum.

Esses dados **não provam** se o áudio anterior foi truncado ou se apenas seu
relógio reiniciou. O caminho vulnerável foi confirmado no código instalado:
`resume()` reativava a sessão e chamava `record()` no mesmo AVAudioRecorder,
sem distinguir pause de writer encerrado/interrompido pelo sistema. O timer
dependia diretamente de `currentTime`. A API documenta retomada de `pause`,
mas não devemos depender dessa identidade após o sistema fechar a captura.

## Correção

- Mantido AVAudioRecorder/AAC, não ativado o tap de AVAudioEngine que já teve
  problemas físicos de áudio mudo neste aparelho.
- `M4AContinuationRecorder` mantém uma sessão lógica e cria um writer/caminho
  novo a cada retomada. Pause/interrupção sela a parte anterior. Nenhuma parte
  é reaberta para gravar e nenhum trecho é sobrescrito por Retomar.
- Tempo acumulado vem das partes seladas e da parte ativa, monotônico mesmo
  se o relógio do framework voltar a zero. A ligação não conta como áudio.
- Manifesto atômico precede a abertura de cada writer; confirma o start e
  guarda eventos técnicos, sem título/transcrição/nome de participante.
- Callback de writer antigo é ignorado pela identidade. Finalização inesperada,
  retorno ao foreground e timer detectam backend parado e preservam a sessão
  como interrompida. Falha ao reativar o microfone não oferece uma nova sessão.
- Parar gera um único M4A de leitura/reprodução para biblioteca/STT/iCloud.
  Tenta remux passthrough; se AVFoundation recusar esse meio/preset, gera uma
  cópia compatível Apple M4A. **As partes AAC captadas permanecem intactas**,
  inclusive quando essa cópia exige recodificação. Não afirmar que o container
  montado é byte-idêntico às partes ou que toda montagem é lossless.
- Partes ficam em `OriginalAudio/recording-UUID.m4a.parts/`, com manifesto.
  Isso mantém a evidência original, mas usa espaço adicional além do M4A de
  leitura. Excluir a reunião remove também sua pasta de partes, no mesmo
  escopo de exclusão seguro. Outras gravações não são atingidas.
- Recuperação recompõe as partes válidas da mesma sessão. Parte confirmada
  ausente/corrompida não vira uma conclusão parcial silenciosa; arquivos ficam
  preservados para nova tentativa. Um start recusado que não gerou arquivo
  não é tratado como conteúdo perdido.
- M4As legados continuam legíveis. A correção não promete recuperar áudio que
  já tenha sido perdido antes da atualização.

## Verificação

Build iOS assinado aprovado. Quatro testes específicos de iPhone no simulador
passaram em `/private/tmp/prometheus-call-targeted-final.xcresult`, sem falhas,
ignorados ou runtime warnings. Incluem reset do relógio, não reutilização do
writer, mesmo sessionID, retry após start recusado, montagem/recuperação
idempotente e recusa de parte confirmada ausente. Arquivos sintéticos gerados
por AVAudioFile, sem microfone ou ligação real.

Verificador nativo `MacChecks/run-m4a-continuation-checks.sh` passou usando o
mesmo núcleo e arquivos sintéticos. Neste macOS o passthrough composto em M4A
foi recusado (`AVFoundationErrorDomain -11838`); a cópia Apple M4A compatível
passou, com hash dos originais inalterado. Isso não é prova de comportamento
de captura no iPhone. Regressão completa e instalação são registradas no
fechamento de `TESTING.md`, somente após serem concluídas.

O Gate A anterior não certifica a alteração de continuidade desta entrega.
Pendente: ligação real durante captura no iPhone, Retomar, mesma reunião,
áudio antes/depois, tela bloqueada e duração longa. Não simular essa certificação
com os testes acima.

Referências Apple: [AVAudioRecorder](https://developer.apple.com/documentation/avfaudio/avaudiorecorder),
[pause()](https://developer.apple.com/documentation/avfaudio/avaudiorecorder/pause()),
[interrupções](https://developer.apple.com/documentation/avfaudio/handling-audio-interruptions).
