# Prometheus

MVP de gravação presencial, local-first, para iPhone/iPad. Não usa backend,
Supabase, Firebase nem provedores de IA externos.

## O que está funcional

- Gravação local M4A com AVFoundation, permissão de microfone, pausa, retomada
  e parada.
- Sessão de áudio apropriada para gravação, incluindo tratamento seguro de
  interrupções e modo de áudio em segundo plano.
- Arquivos originais únicos em `Application Support/OriginalAudio`; o app não
  sobrescreve ou altera o áudio capturado.
- Diário local de gravação para recuperar uma captura que tenha ficado sem ser
  salva após interrupção inesperada do app.
- Biblioteca persistida em SwiftData e detalhe de cada reunião.
- Renomear e exclusão explícita da reunião, incluindo remoção do áudio original
  apenas quando a exclusão é confirmada.
- Modelos de domínio para áudio, transcrições, speakers, análise e resultados
  inicial/refinado, com perfis eficiente, equilibrado e qualidade.
- Preferência futura de Mac, incluindo a regra de fallback para iPhone após
  trinta minutos. A coordenação entre dispositivos ainda é propositalmente
  apenas um contrato de domínio.
- Busca local por título, notas, transcrições e resumos já persistidos, além de
  uma Central de Privacidade que mostra o que permanece no aparelho.
- Provider de transcrição posterior à captura usando Apple SpeechAnalyzer e
  SpeechTranscriber; ele consulta no runtime os idiomas instalados e nunca
  participa do caminho da gravação.

## Abrir e executar

Abra `Presenca.xcodeproj` no Xcode e escolha um iPhone físico com uma equipe
de desenvolvimento configurada em **Signing & Capabilities**. A primeira vez,
o iOS solicitará acesso ao microfone.

Para uma compilação sem assinatura para simulador:

```sh
xcodebuild -project Presenca.xcodeproj -scheme Presenca -sdk iphonesimulator \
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
3. Grave uma fala curta, pause, retome e então pare. Salve com um título.
4. Em **Biblioteca**, abra a reunião e use **Ouvir áudio original** para
   conferir a captura local.
5. Em uma segunda gravação, bloqueie o iPhone por alguns segundos, volte ao
   app, retome se necessário e finalize. A gravação deve continuar disponível
   para salvar; áudio de chamadas e outras interrupções pode exigir a retomada
   manual.

No teste, confira principalmente se o microfone foi solicitado apenas uma vez,
se o arquivo é reproduzido no detalhe e se a biblioteca permanece após fechar
e reabrir o app.
