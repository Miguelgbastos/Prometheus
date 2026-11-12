# Preferências de análise e datas — verificação em 12/11/2026

Implementação em `6300d8f`, reavaliada com os scripts locais neste ciclo.

## AI-03 — concluída no escopo implementado

25 controles temporais pt-BR aprovados: datas relativas à reunião, virada de ano,
meses/dias falados, quartos de hora, ambiguidade e fuso. Expressões sem suporte
permanecem para revisão. Horário de referência usado para preencher o editor
não é tratado como prazo confirmado; a criação exige revisão quando faltam
horário/data válidos. Não significa compreender toda expressão coloquial.

## AI-05 — concluída

Contrato estruturado compartilhado com três templates versionados: Reunião,
Executivo e Próximos passos; saída pt-BR, inglês ou espanhol. Configuração
capturada no começo da análise e preservada como proveniência do resultado,
inclusive no envelope opcional compatível com resultados anteriores. Alterar
preferências não reprocessa reuniões salvas. Citações, responsáveis e expressões
temporais permanecem na língua da evidência; o template não autoriza inventar
campos ausentes. A disponibilidade do idioma é conferida no modelo Apple.

A UI nativa de preferências é compartilhada pelo iPhone/iPad e Mac. Renderização
Mac claro/escuro aprovada. Os 30 controles de preferências incluem as nove
combinações de formato/idioma. Treze controles de evidência/reconciliação e dois
cenários de timeout/cancelamento também passaram com modelo simulado.
Qualidade semântica real e localização completa permanecem em AI-01/UX-03.

## SYNC-07 — implementação concluída

UserSettings usa payload tipado, versionado e limitado na base privada CloudKit.
Idioma de saída/template são globais. Microfone, cache, energia, idioma de
captura e política local de processamento continuam DeviceSettings.

Somente edições pendentes são enviadas; um aparelho novo não publica defaults
sobre preferências remotas. Retentativas de conflito usam revisão do registro;
edições de campos diferentes são combinadas. Alteração local posterior a uma
requisição em curso continua pendente e não é apagada por uma resposta antiga.
O estado offline sobrevive à reabertura. A sincronização de preferências não
bloqueia a inicialização de captura/biblioteca. Nenhum segredo integra o payload.

30 controles com transporte simulado passaram. O schema PrometheusUserSettings,
campo payload BYTES, foi publicado e conferido em Production no ciclo de 07/11;
este ciclo não modificou o schema nem preferências particulares da conta.
A confirmação física de roundtrip entre aparelhos segue dentro das validações
de sincronização; não está sendo apresentada como executada.

## Evidências e distribuição

Scripts: `run-user-settings-checks.sh`, `run-organizer-date-checks.sh`,
`run-analysis-policy-checks.sh`, `run-user-settings-layout-checks.sh` em MacChecks.
Logs e imagens sintéticas ficam em build, fora do Git. Build-for-testing iOS
arm64 aprovado neste ciclo; execução completa iOS/CI e distribuição de novo
build são etapas distintas, sem serem inferidas de compilação bem-sucedida.
