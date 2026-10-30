# Restauração de biblioteca — iPhone e Mac, formato 1

Transferência integral conectada ao CloudKit em 26/10/2026: ver
`LIBRARY-TRANSFER.md`. As seções datadas da entrega inicial abaixo descrevem
o modo local anterior; agora o snapshot restaurado segue a configuração de sync.

## Escopo

Central de privacidade → Restaurar backup completo. O seletor nativo permite
escolher um ZIP do Prometheus, que é verificado e extraído em área privada,
antes de mostrar o plano. Somente a confirmação explícita publica novas
reuniões. A verificação isolada continua disponível no iPhone e no Mac.
No Mac, Ajustes → Portabilidade → Restaurar backup completo recupera cópias
LOCAIS com revisão. As diferenças e limites estão na seção Mac abaixo.

## Mac: publicação local e histórico

Até 20 reuniões/20 mil registros derivados por arquivo, M4A AAC com hash,
tamanho, duração e leitura inicial válidos. O ZIP externo não é modificado.
Preparação é cancelável; confirmação antiga não pode importar um plano novo.
O commit impede iniciar microfone em qualquer janela do mesmo app.

O `MacLocalRecordingStore` serializa os movimentos. Antes deles grava recibo
em `Captures/.restore-journals/<lote>.json`. Cada nova pasta UUID carrega seu
`restore-batch.txt`; o scanner não a mostra até o índice
`Captures/.restore-committed/<lote>.json` conter seu ID. O índice é publicado
atomicamente apenas depois de todos os arquivos. Falha antes do índice limpa
somente as novas pastas próprias. Estado ambíguo conserva arquivos. Uma queda
anterior ao commit deixa o lote invisível; a próxima preparação valida recibo
e propriedade das pastas antes de limpar/repetir. Não certifica perda de energia.

Os IDs são novos e vínculos remapeados. A versão selecionada válida (ou última
disponível) vira o envelope principal. `restored-backup.json` preserva as demais
transcrições, resultados e versões do Mac; próximas exportações mesclam esse
histórico com título/notas/versões atuais. Partes AAC presentes são copiadas e
reexportadas, sem retomar uma captura física ou recodificar o original.

**Limite de sincronização:** nesta etapa as reuniões restauradas no Mac ficam
locais, explicitamente informado antes de confirmar. O contrato atual de
upload de captura Mac exige ausência de transcrição/análise/falantes. Não se
remove esse histórico para forçar um envio. Essas reuniões ficam fora dessa
fila e não contam como upload pendente; nenhuma requisição automática de IA
é criada. A transferência integral do histórico ao iPhone ainda é pendente.
O comportamento de iCloud da restauração no iPhone continua o descrito abaixo.

Recibos não restauram permissões, perfis acústicos nem confirmações EventKit.
Revisão e criação de sugestões continuam explícitas. Ainda não há uma tela de
seleção de todas as versões históricas do arquivo recuperado: a biblioteca
mostra a principal e o histórico é preservado no documento e na reexportação.

A primeira versão aceita backups completos com `audio.m4a` AAC que permita
abertura e leitura inicial de amostras PCM,
até 20 reuniões por arquivo e 20 mil objetos derivados oficiais no lote.
Documentos parciais explicitamente marcados, formatos legados não reconhecidos
e exportações somente de textos são recusados sem tocar na biblioteca. Os
limites gerais de leitura do ZIP continuam em `LIBRARY-BACKUP.md`.
O áudio fechado precisa corresponder à duração declarada (tolerância de 1 s),
ao tamanho e ao SHA-256. Não é recodificado. Partes AAC disponíveis e seu
manifesto também são mantidos, sem retomar a sessão física original.
Não se certifica a decodificação de cada frame até o fim do áudio somente
pela abertura/leitura inicial; o hash confere os bytes presentes no backup.

## Identidade e preservação

- Reunião com ID original já presente, origem já restaurada ainda presente ou
  hash de áudio conhecido é ignorada. O título não é critério de deduplicação.
- Toda reunião recuperada ganha novo UUID; identidades de transcrição,
  segmentos, vozes, análises, itens e resultados são remapeadas consistentemente.
  A restauração não remove lápides de exclusão nem reutiliza uma identidade
  remota apagada. Restaurar novamente após excluir a cópia é uma nova ação
  explícita, nunca uma ressurreição automática.
- A comparação usa a biblioteca local conhecida. Não há promessa de deduplicar
  dados ainda não sincronizados de outro aparelho nem gravações recodificadas.
- Títulos, notas, datas/fuso disponíveis, transcrições, nomes manuais e
  resultados são recriados no domínio. Campos que não tinham data no formato
  portátil usam a data da reunião para ordenação, sem fingir recuperar a data
  original da análise/transcrição. A escolha válida de leitura é preservada.
- Recibos EventKit, filas, claims, perfis acústicos, contas e permissões não são
  restaurados. As sugestões continuam exigindo revisão: tarefas/eventos antigos
  nos apps Apple podem ainda existir, mesmo sem recibos nesta cópia.

## Transação e recuperação

O ZIP não é extraído para o banco nem diretamente para `OriginalAudio`.
`LibraryRestoreStaging/<uuid>` é uma pasta nova, privada, excluída do backup do
sistema; entradas são abertas exclusivamente e seus CRCs/hashes conferidos.
Mudança da origem ou cancelamento descarta apenas essa preparação.
Preparações privadas abandonadas com mais de 24 horas ficam elegíveis à
limpeza na próxima preparação. Um plano aberto por mais tempo pode pedir
nova seleção do arquivo; a limpeza não remove dados já movidos para a biblioteca.

Antes da publicação, a biblioteca é consultada novamente. Uma mudança no plano
pede nova revisão. O contexto deve estar sem alterações pendentes: a operação
nunca usa rollback para descartar uma edição de outra tela. Durante a seção
crítica não há suspensão. Os arquivos são movidos sem sobrescrita para nomes
próprios `OriginalAudio/restored-<novo-uuid>.m4a`, e os modelos são persistidos
em um único `save` local. Um recibo preparado em
`LibraryRestoreJournal/<uuid>/receipt.json` precede esses movimentos.

Se houver erro, os modelos novos são revertidos. Uma consulta independente
verifica se o banco chegou a salvar antes de autorizar limpeza dos arquivos
próprios. Um estado ambíguo preserva arquivos e recibo. Na próxima preparação
de restauração, o recibo pendente é reconciliado: lote inteiro presente confirma
a conclusão; nenhum ID presente permite limpar só os caminhos conhecidos;
presença parcial exige investigação, sem apagar automaticamente os restantes.
Não há certificação de tolerância a perda de energia em todos os sistemas de
arquivos. A confirmação do banco, não um toast, determina o sucesso.

## Processamento e sincronização

Importar não inicia IA. Jobs restaurados recebem marcador próprio; a atualização
da versão do pipeline não autoriza processá-los automaticamente. “Processar
agora” continua explícito e usa o pipeline normal. Restaurar tampouco escreve
em Lembretes/Calendário.

As novas cópias seguem o consentimento/configuração de iCloud já existente e
podem chegar ao Mac pelo fluxo normal, sem alterar o schema remoto. O plano
explica isso antes da confirmação. Não há upload de fixtures nos testes.

## Limites e verificação

Testes usam M4A sintético e SwiftData local em memória, com CloudKit automático
explicitamente desativado. Falhas de save, deduplicação e pendências são
injetadas; isso não substitui ensaio físico com um backup real, armazenamento
cheio, encerramento forçado ou sincronização ponta a ponta. O backup pessoal
salvo pela pessoa usuária não é aberto pelos testes. Ver `TESTING.md` para as
evidências da entrega. Sincronização integral de históricos recuperados no Mac
e restauração somente de textos permanecem pendentes.
