# Transferência integral de reuniões restauradas — protocolo 1, envelope 4

Atualização de 03/11/2026: o manifesto schema 2 acrescenta `originals` opcional
para fontes preservadas no backup. Schema 1 sem fontes segue legível. Schema 2
exige fontes não vazias, nomes exatos de `LibraryBackupOriginals`, SHA-256,
até nove arquivos e 4 GiB somados (manifesto de importação até 16 KiB).
Arquivos entram no inventário de transferência/exclusão e são verificados
antes da adoção. Clientes anteriores rejeitam o manifesto 2. O snapshot de
histórico e os limites de atualizações posteriores descritos abaixo continuam
aplicáveis; isso não é sincronização contínua de novas edições de históricos.

## Estado desta entrega

Em 26/10/2026, após solicitação explícita de conexão, preparação/recepção/adoção
foram ligadas ao upload Mac e polling iPhone. A configuração de sincronização
existente continua sendo respeitada; pausá-la mantém o envio pendente. Arquivos
históricos usam CKAsset nos tipos/campos já existentes, sem novo tipo remoto.

Capturas normais continuam no envelope 3. Restaurações usam envelope 4 com
manifesto pequeno, sem embutir a transcrição grande no campo Data do pai.
Clientes antigos não o reconhecem, em vez de importar somente áudio. Atualize
ambos os aparelhos. O histórico grande permanece em `restored-backup.json`.

## Contrato e integridade

`LibraryRestoreTransferManifest` descreve uma reunião: áudio principal M4A,
`restored-backup.json` e partes AAC opcionais. O documento contém transcrições,
nomes, resultados, análises e versões alternativas, com os IDs já remapeados
na recuperação feita no Mac. O manifesto codificado não possui paths locais.

A revisão deriva do conteúdo codificado deterministicamente, incluindo os
hashes dos artefatos. Mudar o histórico/áudio/partes muda a revisão. SHA-256
confere integridade, não autentica o autor nem substitui a identidade do iCloud.

Limites desta base: 1 reunião por transferência; áudio principal até 4 GiB,
partes somadas até 4 GiB, documento até 16 MiB, até mil partes mais manifesto
AAC de até 4 MiB e 20 mil objetos derivados. Não promete transferir os limites
maiores do formato ZIP. Protocolo desconhecido, nomes arbitrários, caminhos
inseguros, hashes/tamanhos inválidos e relações incompatíveis são recusados.
Checkpoints explicitamente parciais não são promovidos a resultados completos.

## Mac: oferta sem copiar o original

`MacLocalRecordingStore.prepareRestoredTransfer` fotografa o documento histórico
de uma reunião restaurada e verifica seus arquivos. A oferta mantém referências
locais separadas dos dados codificados; não move nem recodifica áudio, não monta
ZIP e não publica nada. O documento é uma fotografia imutável na memória.

O helper atual usa o histórico da restauração original. A futura ação de envio
deverá fornecer ao planner a fotografia de apresentação atual (inclusive edições
posteriores/checkpoints), já mesclada com o histórico, tal como o exportador.
Não confundir esse helper técnico com sincronização contínua de novas edições.

## Recepção e iPhone

`LibraryRestoreTransferReceiver.receive` valida o manifesto antes de baixar,
cria uma pasta UUID privada `LibraryRestoreStaging`, verifica cada arquivo por
tamanho/hash e confere os vínculos do documento. Nenhum modelo é criado durante
o download. Erro/cancelamento limpa somente a nova preparação. Pastas recebem
proteção de arquivo no iOS e exclusão de backup do sistema; preparações antigas
seguem a limpeza restrita já existente.

`PhoneLibraryRestoreTransfer.adopt` conserva a identidade da reunião, falas,
vozes e resultados. Antes do único save local, revalida bytes e áudio fora do
MainActor, bloqueia captura/edições pendentes e reutiliza recibo, movimentos sem
sobrescrita e recuperação da restauração manual. A revisão ocupa o ID do job de
restauração, permitindo reconhecer uma repetição sem apagar título/notas já
editados. A importação não executa IA nem cria lembretes/eventos.

Uma identidade local com outra origem/revisão é conflito, não permissão para
mesclar ou sobrescrever. Duplicata por hash com outro ID também não gera cópia
silenciosa. Falha ambígua do save preserva arquivos/recibo como no fluxo manual.
Uma transferência incompleta nunca se anuncia como reunião concluída.

## Publicação, retomada e limites

O Mac prepara em prioridade utility fora do ator da captura. Verifica novamente
sync/captura/exclusão antes do envio. Arquivos são publicados antes do pai e
catálogo, com os mesmos IDs determinísticos. Um ACK separado em disco só é
escrito após concluir; reiniciar/offline mantém trabalho pendente. Um pai de
outra revisão não é reconhecido como sucesso. O inventário dos arquivos inclui
o documento e partes na exclusão, mesmo antes da publicação do pai.

O iPhone recebe todos os arquivos em staging, verifica bytes e relações e
reconfere exclusão/captura antes da adoção. Persiste o envelope de origem Mac
junto com os modelos no único save: polling posterior não reenvia o conteúdo
ao Mac nem repete IA. Falha de rede não cria reunião parcialmente visível.

Este envio é o snapshot da restauração original. Análises geradas depois e novas
edições de versões ainda exigem evolução do contrato de histórico, não uma
sobrescrita silenciosa. Título/notas usam o mecanismo de metadados já existente.

Pendente: ensaio físico de uma restauração real Mac → iPhone, offline/reabertura
e exclusão durante transferência. Não declarar esse gate aprovado pelos mocks.

Os testes de transporte simulado não certificam o servidor nem substituem esse gate.
