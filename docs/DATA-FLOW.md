# Fluxo de dados vigente — 05/11/2026

Esta é a referência atual. O [texto anterior](DATA-FLOW-HISTORY-2026-11-05.md)
é histórico; descrições de ausência de STT/vozes automáticas, recibo legado
como prova de envio e ausência de transporte de restaurações foram superadas.

## Captura e processamento local

1. A pessoa inicia gravação e o app solicita as permissões necessárias.
2. Áudio e diário ficam no sandbox; captura não depende da nuvem. No telefone,
   retomadas permanecem na mesma sessão lógica de partes AAC. No Mac, fontes
   online e microfone podem alimentar a cópia AAC sem sobrescrever fontes.
3. Após finalização, jobs/checkpoints coordenam STT, identificação de vozes,
   alinhamento e análise. Etapas são retomáveis; abrir uma reunião não é
   autorização para retranscrever toda a biblioteca.
4. Speech recebe áudio local; FluidAudio usa áudio local; Foundation Models
   recebe transcrição local. Downloads de assets/idioma são diferentes do
   envio do conteúdo da reunião. Ver [arquitetura](ARCHITECTURE.md).

## Biblioteca entre aparelhos

Com sincronização autorizada, gravação salva pode publicar automaticamente
seu áudio e envelope no CloudKit privado. O banco SwiftData permanece local.
Arquivos são validados antes da publicação/adoção; IDs determinísticos e
checksums permitem retry sem duplicar reuniões ou substituir originais.

O Mac confirma publicação na conta/container/ambiente atuais, inclusive
catálogo e metadados dos artefatos. `cloud-upload.json` ou estado legado
`sync=ok` não bastam. No telefone, a verificação remota também precede a
escolha entre enviar áudio e atualizar metadados. Falha de rede não é exclusão.
[Correção do envio](SYNC-REPAIR-2026-11-04.md).

Capturas Mac são recebidas pelo telefone em staging, verificadas e só então
adotadas no SwiftData. Título/notas têm documento independente com tokens por
campo; conflito preserva a alternativa para revisão, sem escolher por relógio.
Pausar sync impede novas operações; chamadas já encaminhadas podem terminar.

## Preferir Mac, fallback e refinamento

O pedido inicial carrega perfil, idioma, agenda e deadline de fallback.
O Mac aberto e elegível adquire lease CAS com owner/token (90 s, renovação
em torno de 20 s). O resultado só é referenciado por claim válido; posse
perdida não autoriza publicar conclusão para outro proprietário.

O fallback original é de 30 minutos. Execução efetiva depende dos apps e
condições do sistema; não é promessa de despertar no minuto exato com os apps
encerrados. Enriquecimento/refinamento posterior usa outro claim e pode
produzir resumo/vozes além da transcrição. Resultados e revisões conservam
proveniência; Preferir Mac escolhe automaticamente a versão Mac válida.

## Exclusão

A confirmação registra intenção no diário antes de ocultar/remover cópias
próprias. O pai remoto recebe tombstone terminal; artefatos e resultados são
limpos. O marcador permanece para bloquear ressurreição por aparelho offline.
Mac e telefone fazem retry e limpeza limitada de uploads tardios. Tombstone
na verificação de publicação é suficiente mesmo com catálogo atrasado.
[Correção e evidências](SYNC-DELETION-HARDENING-2026-11-05.md).

Isso não apaga exportações externas nem itens já criados nos apps Apple.
SYNC-01/02 continuam abertos para confirmação real entre aparelhos.

## Backup, fontes e restauração

Backups portáteis podem preservar fontes originais. Transferência de reuniões
restauradas usa envelope 4 e manifesto schema 2 com fontes opcionais; arquivos
são verificados antes da adoção. Não é sincronização contínua de todas as
alterações posteriores do histórico. Capturas normais mantêm o contrato
próprio e ainda precisam de extensão para todas as fontes adicionais.
[Contrato e limites](LIBRARY-TRANSFER.md); tarefas SYNC-05/06/09 e PORT.

## Calendário e Lembretes

Sugestões não executam ações. Após revisão e confirmação, EventKit recebe os
campos do item revisado (título/datas e destino pertinente), não áudio ou
transcrição. Reservas/recibos por item usam armazenamento local e coordenação
CloudKit quando aplicável. A dupla gravação não é uma transação distribuída;
commit incerto permanece para conferência humana.

## Evidência

[TESTING](TESTING.md) registra resultados por entrega;
[última distribuição](../Release/STATUS-2026-11-05.md) confirma Mac 1.0 (9)
no TestFlight interno. Distribuição não comprova instalação ou funcionamento
de um áudio pessoal em outro aparelho. Nenhum teste físico novo nesta revisão.
