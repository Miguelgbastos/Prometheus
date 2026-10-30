# Fechamento da Biblioteca ao excluir — 27/10/2026

## Evidência do aparelho

Relatório `Prometheus-2026-10-27-132556.ips`, iOS 27.2, incidente
`34E9B492-88E1-4B7C-B5A8-D24F85747FF0`. Exceção `SIGABRT` na thread principal,
com `UICollectionView ... Invalid_Number_Of_Items_In_Section`, seguida por
`UpdateCoalescingCollectionView.performBatchUpdates` e
`UICollectionViewListCoordinatorBase.performUpdates`.

Isso confirma uma inconsistência na atualização da lista, não uma exceção do
motor de transcrição. O diário local contém exclusão às 13:25:54 com confirmação
do iCloud; esse estado foi lido posteriormente ao fechamento. Não certifica
o instante em que o Mac aplicou a exclusão. O relatório bruto permanece em
`/private/tmp/Prometheus-deletion-2026-10-27.ips`, fora do código do projeto.

## Correção

- O gesto de deslizar é vermelho, mas não tem papel destrutivo nem full swipe:
  ele apenas abre a confirmação. A ação destrutiva fica no alerta.
- A List da Biblioteca permanece montada ao ficar vazia; o estado vazio é overlay.
- As células recebem snapshots de valores; a navegação usa UUIDs, sem manter
  referências SwiftData que possam ser invalidadas pela exclusão.
- A confirmação retira o destino da navegação antes da remoção durável. Exclusões
  recebidas pela sincronização também retiram destinos que deixaram de existir.
- A mesma antecipação da remoção foi retirada do gesto do iPad, que limpa sua
  seleção antes de excluir. O diário, as proteções de arquivos e o transporte
  CloudKit não foram substituídos.

O relatório não identifica sozinho qual atualização produziu o diff inválido.
O papel destrutivo antecipado, a troca de List por estado vazio e a atualização
por filtro/SwiftData eram caminhos concorrentes encontrados no código e tratados
na correção.

## Validação

`LibraryDeletionFlowTests` hospeda a LibraryView de produção com SwiftData em
memória e iCloud desativado. Abre/cancela o alerta, confirma exclusões em sequência,
verifica contagens no UICollectionView e no banco, preserva a mesma List ao
excluir o último item e verifica exclusão externa enquanto o detalhe está aberto.
Os testes acionam os mesmos handlers da tela; não simulam um toque físico no
gesto do aparelho pessoal. Nenhum áudio pessoal é usado ou excluído.

Resultado: **11 testes aprovados**, zero falhas, ignorados ou runtime warnings
em `build/deletion-fix-check-2026-10-27.xcresult`, iPhone 18 Pro simulado com
iOS 27.0. Inclui os testes existentes de exclusão durável e layout do alerta.
O fechamento original ocorreu em iOS 27.2 no aparelho; a validação física da
nova versão ainda deve ocorrer após sua instalação.

Nas primeiras tentativas, o auxiliar de teste precisou de `self` explícito
para Swift 6. O harness também tentava dispensar o alerta antes de terminar sua
apresentação, o que gerou falha de cancelamento e interferência de aparência.
Foi corrigido para aguardar a transição e dispensar o controller nativo, mantendo
as verificações de contagem, persistência e identidade da lista.
