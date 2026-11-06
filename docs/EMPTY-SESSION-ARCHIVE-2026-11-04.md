# Arquivamento de sessões vazias — Mac

## Comportamento

A revisão de gravações passa a oferecer **Arquivar sessão vazia** quando a
pasta contém somente o diário válido da captura e arquivos de áudio ausentes
ou de zero bytes. Arquivar dispensa o aviso persistente, inclusive depois de
reabrir o app, sem remover nem mover os arquivos originais.

**Mostrar sessões vazias arquivadas** permite consultar os registros e usar
**Restaurar aviso**. A exportação para análise permanece disponível, incluindo
os arquivos vazios. Apenas a exportação de diagnóstico permite entradas de
zero bytes; o backup normal continua recusando um original vazio.

O marcador local contém versão, identidade da captura e data. Ele não é uma
exclusão, não cria áudio ou resultados e não é publicado no iCloud. Uma sessão
com arquivos desconhecidos, links, metadados inválidos ou falha de leitura não
pode ser arquivada como vazia. Se o arquivo de áudio ganhar dados depois, o
marcador deixa de ocultá-lo e a sessão volta à lista de revisão.

As ações ficam indisponíveis durante uma gravação ou outra manutenção da
biblioteca. O arquivamento não confirma sincronização nem altera reuniões
válidas.

## Validação

- Arquivar/fechar/reabrir: sessão sai da lista e o aviso é dispensado.
- Desarquivar: o aviso e a sessão voltam à revisão.
- Áudio que surge depois: sessão reaparece; novo arquivamento é recusado.
- Recusa de sessões com áudio, arquivos desconhecidos e links.
- Marcador corrompido não oculta a sessão.
- Diário, arquivo vazio e arquivo externo permanecem byte a byte.
- Exportação de diagnóstico com arquivo vazio e bloqueio padrão no backup.
- Verificações de captura/retomada/publicação e backup ZIP64 aprovadas com
  arquivos sintéticos; telas verificadas nos modos claro e escuro.
- 20 testes de backup/inspeção do iPhone aprovados no Simulator 27.2, sem
  falhas ou avisos de execução. O teste garante compatibilidade do escritor
  ZIP compartilhado; nenhuma atualização iOS é necessária para esta tela Mac.

## Distribuição

Mac 1.0 (8) disponível no TestFlight interno, confirmado como **Em testes**
no grupo **Teste pessoal** após o processamento da Apple. A captura local
`build/releases/evidence/testflight-mac-8-ready.png` registra a confirmação.

Esta alteração não foi instalada automaticamente nem arquivou uma sessão
pessoal por conta própria. Após atualizar o Mac pelo TestFlight, o usuário
escolhe **Arquivar sessão vazia** na tela de revisão. Não é necessário
atualizar o iPhone para este ajuste.
