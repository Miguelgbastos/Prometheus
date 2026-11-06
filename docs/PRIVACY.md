# Privacidade vigente — 05/11/2026

Estado baseado no código, não uma alegação de que todos os componentes do
sistema operacional ou serviços Apple sejam offline. O
[texto anterior](PRIVACY-HISTORY-2026-11-05.md) fica preservado como histórico.

## Conteúdo e destinos

| Operação | Conteúdo/destino | Controle |
|---|---|---|
| Captura | Áudio/fontes e diário no sandbox do aparelho | Início explícito e permissões do sistema |
| STT/vozes/análise | Áudio/texto processados localmente pelos provedores atuais | Perfil, disponibilidade e agenda |
| Preparar modelos | Assets Apple/FluidAudio obtidos dos respectivos serviços | Necessário para recursos ainda indisponíveis; sem upload do áudio nesse download |
| CloudKit | Áudio, envelope, versões e metadados no banco privado da conta Apple | Sincronização autorizada; pode ser automática |
| Revisões | Nomes/atribuições podem acompanhar versões; perfis acústicos locais não entram no resultado enviado | Contratos versionados e ações/políticas de sincronização |
| Calendário/Lembretes | Item revisado e campos pertinentes nos apps Apple | Revisar, autorizar e confirmar criação |
| Exportar/backup | Cópia escolhida pela pessoa no destino selecionado | Ação explícita; backup pode conter conteúdo privado |

Sem backend/conta próprios obrigatórios, analytics de conteúdo, LLM externo,
MLX/Ollama ou Private Cloud Compute conectado ao processamento atual. Não há
treinamento com reuniões nem cadastro nominal global de vozes. Corrigir nomes
não treina o modelo para reconhecer a pessoa em reuniões futuras.

## Captura e permissões

iPhone/iPad usam microfone e proteção de sessão em segundo plano. Encerramento
forçado do processo não oferece garantia de gravação. No Mac, o modo online
usa ScreenCaptureKit para áudio do Mac e microfone, com autorização do sistema;
a opção microfone isolado continua disponível. Não é correto descrever toda
captura Mac como incapaz de obter áudio de outros apps.

App Intents/Atalhos controlam a sessão, sem expor transcrições como entidades
públicas do sistema. Live Activities representam a gravação no iPhone.
Apple Watch permanece suspenso.

## Sincronização, cópias e exclusão

Sincronização automática envia conteúdo ao iCloud privado: não significa
que todo áudio fique somente no aparelho que o capturou. Pausar bloqueia novas
operações, mas não revoga uma chamada CloudKit já encaminhada. Cache e filas
locais permitem retomar trabalho sem repetir inferência concluída.

Exclusão confirmada registra intenção durável e remove cópias pertencentes à
reunião no app/nuvem/aparelhos sincronizados conforme conectividade e execução.
Marcadores técnicos terminais permanecem para impedir ressurreição; não são
histórico de conteúdo. A ação não remove exportações externas, backups do
sistema nem lembretes/eventos já criados. Nenhuma ausência de catálogo ou erro
de rede autoriza apagar áudio. [Fluxos e limites](DATA-FLOW.md).

Backups/restaurações suportam fontes originais nos contratos atuais. A
transferência do snapshot restaurado já está ligada ao CloudKit; atualizações
posteriores de todo o histórico e fontes de capturas normais continuam
pendentes. Não equiparar backup portátil com sync contínuo.

## EventKit e prevenção de duplicação

Criação é iniciada pela pessoa após revisar sugestões. O Mac pede acesso de
escrita para eventos e acesso de Lembretes conforme o serviço; o iPhone usa
seu fluxo nativo e permissões correspondentes. O app não envia áudio,
transcrição ou embeddings para os itens criados.

Existem recibos locais e reservas CloudKit por chave de item. Eles contêm
metadados técnicos de criação, não o áudio. Não há transação atômica entre
CloudKit e EventKit; resultado incerto não expira automaticamente para gerar
nova cópia. INT-01/02 ainda exigem confirmação física nos apps Apple.

## Diagnóstico e trabalho pendente

Diagnósticos comuns devem excluir conteúdo de reunião, segredos e perfis de
voz. Relatórios/ZIPs escolhidos para exportação podem conter dados privados;
não devem ser publicados no Git ou enviados como telemetria automática.

A central de privacidade já existe no telefone, com paridade parcial no Mac.
Detalhamento de disco, exclusão integral segura, revisão de permissões/arquivos,
minimização de logs e visualização completa dos destinos seguem em PRIV-01 a
PRIV-06. Esta documentação não os marca como concluídos.

[Evidência de testes](TESTING.md), [ML atual](MACHINE-LEARNING-2026-11-04.md)
e [checklist](ROADMAP-TASKS-2026-11-04.md). Não foram examinadas gravações
privadas nem executados novos testes físicos nesta consolidação.
