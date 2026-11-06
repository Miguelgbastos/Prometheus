# Correção da confirmação de envio — 04/11/2026

## Problema

O Mac podia considerar uma captura sincronizada usando apenas `cloud-upload.json`.
Esse comprovante continha o descritor do áudio, sem identificar conta, container
ou ambiente. Depois da passagem de Development para Production, o comprovante
antigo impedia a republicação dos arquivos no banco novo. A biblioteca local
permanecia visível, mas o iPhone não recebia a reunião.

## Comportamento corrigido

- Recibos novos (`cloud-publication-v1.json`) identificam container, ambiente
  efetivo da assinatura e hash do identificador da conta. Recibos antigos ou
  ilegíveis não confirmam sincronização. Os arquivos antigos são preservados.
- O envio verifica no banco privado atual a reunião, os metadados de todos os
  artefatos e a presença no catálogo. Essa verificação não solicita CKAssets.
- A falta de registros provoca envio com os mesmos IDs. Falhas de rede mantêm
  a transferência pendente; não são interpretadas como ausência ou exclusão.
- Um comprovante em disco só pode produzir estado confirmado depois da
  verificação na sessão atual. A conta é conferida novamente antes do recibo.
- Exclusões remotas continuam terminais; não são desfeitas pela recuperação
  do envio. A fila automática aguarda a confirmação da publicação.
- No iPhone, o estado legado `synced` também deixa de dispensar a confirmação
  remota antes de escolher entre envio do áudio e atualização dos metadados.
- Sessões sem dados nos arquivos de áudio, inclusive MOV de zero bytes, ficam
  com recuperação desabilitada e mensagem específica. Exportar seus arquivos
  para análise continua disponível; nenhum original é removido.

## Validação

- `MacChecks/run-capture-checks.sh`: comprovante legado; troca de ambiente e
  conta; publicação remota ausente; idempotência; offline; integridade dos
  originais; sessão vazia; recuperação/exportação; renders claro e escuro.
- Verificador remoto sintético: pai, metadados dos artefatos, catálogo,
  divergência de checksum, rede indisponível e exclusão terminal. Nenhuma
  solicitação de download do campo `audio`.
- `MacChecks/run-library-restore-checks.sh`: restauração e publicação do
  histórico preservadas, sem acesso à nuvem real.
- `MacChecks/run-automatic-processing-checks.sh`: fila aguarda publicação
  confirmada; STT/enriquecimento, reabertura, fallback e interrupções simuladas
  aprovados. Inclui 16 renders do painel de status.
- iOS Simulator 27.2: 17 testes aprovados, sem falhas ou avisos de execução,
  incluindo migração do estado legado, exclusões, importação do Mac e
  restauração. Resultado local em `build/sync-fix-phone-tests-final.xcresult`.
- Compilação Release do Mac arm64 aprovada; compilação e testes do iPhone
  aprovados. Esses builds de validação não foram assinados para distribuição.

## Entrega

Distribuída no TestFlight interno: iPhone/iPad 1.0 (6) e Mac 1.0 (7), ambos
confirmados como “Em testes” no grupo Teste pessoal. Detalhes em
[STATUS-2026-11-04.md](../Release/STATUS-2026-11-04.md).

Os testes usaram arquivos sintéticos e bancos simulados. Nenhum áudio pessoal
foi alterado, removido ou enviado durante a correção/distribuição. A atualização
nos aparelhos e a chegada dos dois áudios ao iPhone ainda precisam ser
confirmadas em produção; publicação no TestFlight não comprova esse envio.
