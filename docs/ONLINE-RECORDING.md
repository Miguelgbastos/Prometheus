# Reuniões online no Mac

Na biblioteca, o botão vermelho inicia **microfone e áudio do Mac** em um toque,
sem escolher navegador ou aplicativo. Esse é o fluxo solicitado pela pessoa
usuária ao citar o Record Mode como referência de experiência, sem alegar
paridade com a implementação interna do ChatGPT. No painel, desligar
**Incluir áudio do Mac** mantém apenas o microfone na próxima gravação.
O microfone usa a entrada padrão do Mac. Abrir o painel não pede permissão;
iniciar solicita as autorizações necessárias. Negar captura não causa fallback
silencioso para somente microfone.

O escopo inclui sons de todos os aplicativos, abas e notificações do Mac.
Use fones para evitar captar o alto-falante novamente pelo microfone. O app
não entra na chamada e não recebe nomes ou a lista de participantes do Meet.
Não há acesso à câmera nem gravação de vídeo.

## Arquivos e processamento

- `capture.json` identifica o modo online com campo opcional, mantendo diários
  antigos legíveis. UUID e pasta não mudam durante pausa/retomada.
- `online-sources.mov` conserva trilhas AAC distintas: sistema/microfone.
  Só há outputs `.audio` e `.microphone`; nenhum output de tela ou frame salvo.
- Timestamps usam o relógio host e a mesma origem/duração de pausa nas duas
  fontes. Callbacks antigos recebidos depois de retomar são descartados.
  O codificador converte taxas de entrada para 48 kHz.
- Ao fechar, `audio.m4a` é exportado com as duas trilhas a 50%, mantendo o
  alinhamento e reduzindo saturação. Arquivo temporário exclusivo só é
  publicado após a exportação e verificação do áudio.
- Quando o sistema não entrega amostras, a gravação só com microfone também é
  válida: a trilha é reconhecida pelo título de metadados e exportada a 100%.
  Uma fonte só de áudio remoto não é aceita como gravação completa de microfone.
- O MOV permanece imutável localmente. Reprodução, transcrição e CloudKit
  atuais usam a cópia combinada AAC. Trilhas separadas ainda NÃO entram no
  CloudKit nem no backup portátil atual. A diarização continua usando a cópia
  combinada; ainda não usa canais para identificar automaticamente a voz local.

## Falhas e limites

Parar espera stream/writer antes de publicar a reunião. Falha mantém a sessão
aguardando salvamento; retry não recria o capturador. Backpressure é falha
explícita, sem Tasks ilimitadas ou perda silenciosa. Falta de microfone impede
publicar a gravação como completa; silêncio do sistema não impede salvar.

Na reabertura, a recuperação tenta materializar MOVs legíveis de sessões
interrompidas. Arquivos ilegíveis ficam conservados. Fragmentos de cinco
segundos não garantem recuperar qualquer force-quit. Lápides são conferidas
antes e depois da preparação para não ressuscitar reuniões excluídas.

Pendente: permissões reais, Meet/fones, troca de entrada, silêncio prolongado,
sessão longa, revogação da captura e force-quit. O harness testa o writer e o
exportador reais com sinais sintéticos; não testa um SCStream real.

Referências: [ScreenCaptureKit](https://developer.apple.com/documentation/screencapturekit),
[microfone e áudio do sistema — WWDC24](https://developer.apple.com/videos/play/wwdc2024/10088/).
