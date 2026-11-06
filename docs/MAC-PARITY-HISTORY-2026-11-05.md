# Histórico — MAC-PARITY

Texto anterior à consolidação de 05/11/2026. Pode conter descrições superadas;
o estado vigente está em [MAC-PARITY.md](MAC-PARITY.md). Preservado como histórico,
não como especificação da versão atual.

# Paridade funcional — iPhone e Mac

Mapeamento do código de produção atualizado em 21/10/2026. Implementação não significa
certificação física de microfone, Siri, EventKit ou iCloud. Não há promessa
de paridade completa nesta entrega.

| Função do iPhone | Mac antes | Mac nesta entrega |
| --- | --- | --- |
| Gravar, pausar, retomar, parar/salvar | Implementado | Mantido; comandos também por App Intents. |
| Medidor, timer e recuperação local | Implementado | Mantido; testes com dispositivo sintético. |
| Gravar fora de foco | Enquanto o processo roda | Mantido; encerrar o app salva, não grava com processo encerrado. |
| Biblioteca e exclusão sincronizada | Implementado | Mantido; exclusão também remove título/notas editados localmente. |
| Play/pause, posição e saltos | Implementado | Mantido. |
| Transcrição local e retomada de progresso | Implementado | Idioma configurável para novas capturas do Mac. |
| Resumo/decisões/tarefas | Foundation Models | Automático após STT, com checkpoint e perfil; criação nos apps Apple continua explícita. |
| Vozes, nomes, mescla e correção por trecho | Implementado na versão Mac | Agrupamento automático após STT; revisão/nomes manuais preservados. Pedidos delegados retornam uma versão separada automaticamente. |
| Sugestões de tarefas | Ausente | Revisão, seleção, título/data/lista e criação confirmada no Lembretes. |
| Sugestões de eventos | Ausente | Revisão de título/início/fim e criação confirmada no calendário padrão; acesso somente de escrita. |
| Editar título e notas | Somente leitura | Persistência local e protocolo bidirecional com iPhone; campos independentes combinam e conflitos pedem escolha explícita. Usado em biblioteca/busca/exportação. Teste físico deste protocolo pendente. |
| Ajustes/privacidade | Sem janela própria | Janela nativa (⌘,): perfil, idioma/recursos, Apple Intelligence, permissões, sync e aceitar pedidos automáticos. |
| Busca | Dados recebidos do iPhone | Índice em memória de checkpoints locais concluídos, inclusive reuniões ainda não abertas; título, notas, falantes, resumos e itens. Origem/trecho/timestamp, abertura por botão/Enter, posicionamento pausado no áudio local e sem alterar a escolha principal. |
| Exportar TXT/Markdown | Implementado | Mantido; TXT aceita texto Mac completo quando não há texto iPhone. |
| Exportar JSON | Ausente | Implementado, sem perfis acústicos, paths, claims ou resumos obsoletos. |
| Exportar áudio original | Somente Finder | Cópia M4A sem transcodificação; não substitui original nem destino existente. |
| Atalhos | Ausente | Iniciar/pausar/retomar/parar e salvar; primeiro plano e autenticação local. Sem indexar reuniões privadas. |
| Escolher versão principal reversível | Disponível no iPhone | Implementado no Mac com confirmação, restauração e persistência local. Resumo principal, transcrição de leitura e exportação seguem a escolha válida; fonte alterada causa fallback explícito, sem apagar o original. |
| Agendas carregando/Wi-Fi | Política iPhone | STT e enriquecimento respeitam condições do Mac. O STT tem deadline de 30 min; refinamento posterior tem claim separado, sem apagar o resultado do fallback. Manual/valores desconhecidos não autorizam. |
| Desligar sync no próprio aparelho | Disponível no iPhone | Ajustes → Sincronizar neste Mac. Bloqueia novas operações remotas (catálogo, áudio, exclusões, versões, nomes, refinamentos e worker automático). Transferências já iniciadas podem terminar; filas locais ficam preservadas. |
| Atividade ao Vivo/Dynamic Island | iPhone | Específico do iPhone; não simulado como Live Activity no macOS. |

## Lembretes e Calendário

Em **Resultados**, use **Revisar tarefas** ou **Revisar eventos** abaixo da
análise desejada. Selecione os itens, revise títulos/datas, autorize e confirme
**Criar**. Nada é criado ao transcrever, resumir ou sincronizar. Datas apenas
sugeridas são identificadas; não são tratadas como compromissos confirmados.

Lembretes permite escolher uma lista editável após autorização. Eventos usam
o calendário padrão do Mac, sem ler a agenda. Somente título e data são
enviados; nunca áudio, transcrição, notas ou nomes de falantes. O acesso
necessário segue a [documentação EventKit da Apple](https://developer.apple.com/documentation/eventkit/accessing-the-event-store).

Recibos locais por reunião/análise/item/destino impedem repetição entre
cliques, janelas e reabertura. Antes do commit externo, as chaves são
reservadas em disco. Falha ambígua exige conferência no app Apple, sem retry
automático. Não é deduplicação entre iPhone/Mac ou entre análises diferentes.
Itens criados nos apps Apple pertencem à pessoa e não são apagados ao excluir
a reunião no Prometheus.

## Lacunas reais

- Protocolo de título/notas implementado e testado sinteticamente; ainda
  falta conferir sua execução real iPhone↔Mac e o novo campo no schema CloudKit.
- A escolha de versão do Mac é local e não modifica a escolha do iPhone.
  Busca de arquivos inválidos pode ser parcial e sinaliza indisponibilidade;
  não há indexação Spotlight nem cópia persistente adicional do texto.
- Resumo/vozes automáticos e refinamento pós-fallback
  continuam no roadmap, não concluídos pela existência dos Ajustes.
- Siri/Atalhos e autorização/criação EventKit reais ainda exigem teste físico.

## Verificação

- `MacChecks/run-parity-checks.sh`: sugestões compartilhadas, datas, revisão,
  negação de acesso (fake), fonte obsoleta, duplicações, reserva ambígua,
  cache legado/edições/exclusão, JSON e cópia byte a byte.
- `MacChecks/run-capture-checks.sh`: captura sintética, idioma persistido,
  comandos, retomada sem sessão, recuperação e fila Mac → iPhone simulada.
- `MacChecks/run-automatic-processing-checks.sh`: preferência desativada,
  captura prioritária, lease, agendas de energia/Wi‑Fi, perda de energia no
  download/STT, retomada do mesmo checkpoint e publicação sem repetição.
- Build assinado e regressão iPhone: resultados finais em `TESTING.md`.

Nenhuma verificação cria lembretes/eventos reais, abre o microfone ou envia
fixtures ao iCloud.

## Incremento de leitura, busca e sincronização

`run-reading-search-sync-checks.sh` cobre persistência e restauração da
escolha, rejeição de fontes inválidas, exportação da escolha, busca por
acentos/timestamp em checkpoints não abertos, arquivos inválidos preservados,
pausa de todas as operações remotas, retomada de fila e exclusão offline.
`run-analysis-consistency-checks.sh` mantém resumos obsoletos fora da exportação.

Na janela DEBUG isolada `-previewReading`, conferidos escolha, confirmação,
restauração e ocorrência exclusiva do Mac com timestamp, mantendo a leitura
original. O ajuste de abertura por Enter e botão acessível foi compilado.
A demonstração usa /tmp, nega microfone e tem transporte sem CloudKit;
não é inserida na biblioteca real. A exclusão da demonstração durante a
conferência deixou somente sua lápide na pasta temporária, não no iCloud.
Autorizações EventKit/Siri e sincronização física continuam fora desse teste.
