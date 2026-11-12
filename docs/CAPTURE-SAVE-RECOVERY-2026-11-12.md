# Salvamento e recuperação — 12/11/2026

## Problema e comportamento entregue

Se a finalização do áudio terminava, mas o SwiftData recusava a gravação da
reunião, o motor ficava ocioso sem reter o rascunho como recuperação. A tela
mostrava erro e não oferecia nova tentativa direta. A consulta de duplicatas
usava `try?`, permitindo continuar a inserção mesmo se a leitura do banco
falhasse. São problemas identificados na revisão; os registros históricos não
permitem afirmar que foram a causa do incidente de 10/11.

- Ao terminar a captura, o motor mantém a mesma sessão pendente até o índice
  ser salvo ou a pessoa descartar explicitamente o rascunho. Uma nova captura
  é recusada antes de solicitar microfone enquanto o rascunho estiver pendente.
- Falha ao persistir oferece **Tentar salvar novamente**. Uma nova tentativa
  conserva a sessão e não dispara processamento/sync antes de salvar.
- Consulta e persistência propagam falhas. A idempotência usa somente registros
  já persistidos; uma consulta malsucedida não equivale a “não existe”.
- Áudio ausente, ilegível ou duração não positiva/finita não vira sucesso de
  salvamento. Não há remoção de áudio como tratamento de falha.
- A recuperação resolve caminhos absolutos legados dentro do sandbox atual.
  Diário ilegível ou áudio inacessível não são descartados apenas pela leitura.
  Diário de outra sessão não é apagado ao concluir um salvamento.
- Falhas de finalização mantêm os controles de captura interrompida disponíveis.

## Diagnóstico local

`Library/Application Support/CaptureDiagnostics/failures.json` contém no máximo
64 entradas: data, etapa, UUID técnico da sessão quando disponível, build e
código/domínio de erro. Não inclui voz, texto, título, nome de pessoa, caminho,
`localizedDescription`, `userInfo`, tokens ou perfis acústicos. Domínio de erro
não reconhecido é reduzido a `ApplicationError`.

Histórico ilegível ou maior que 64 KiB não é sobrescrito silenciosamente.
Falha de diagnóstico nunca interrompe a operação principal. Este arquivo fica
local e não é acrescentado ao payload CloudKit. Ele pode ser coletado do
contêiner do app durante uma investigação autorizada, sem depender da retenção
dos logs unificados do iOS.

## Validação

- `MacChecks/run-capture-save-checks.sh`: oito testes Swift Testing usam os
  arquivos reais de recuperação, persistência SwiftData e inspeção de áudio e
  o mesmo arquivo de testes do iPhone. Incluem falha de commit simulada,
  rollback, retry idempotente, bytes sintéticos preservados, caminhos legados,
  diário incompleto, áudio inválido e histórico limitado/sem mensagem privada.
- O harness Mac exclui a decodificação Cloud de resultados, sem participação
  neste fluxo; pequenas fachadas estão explicitamente identificadas no script.
  Não é evidência de sincronização ou de qualidade de IA.
- Montagem/retomada M4A sintética aprovada pelo script existente, sem microfone
  ou ligação real.
- `build-for-testing` do aplicativo e testes iOS Simulator arm64 aprovado em
  Xcode 27.2. O teste adicional do motor (`unsavedDraftBlocksNewCapture...`)
  está compilado e incluído na seleção de CI; não foi executado localmente,
  pois o runtime iOS não está instalado neste Mac.
- A tentativa genérica inicial incluiu x86_64 e falhou no linker da dependência
  FluidAudio arm64; a compilação explícita arm64 foi aprovada. Isso não é
  classificado como erro do fluxo de salvamento.

## Limites e pendências

A investigação histórica encontrou dois intervalos de bloqueio da interface
em 10/11, às 11:43 e 11:48, sem pilha que permita atribuir a operação causadora.
Não foi encontrado erro explícito de salvar/recuperar nem áudio pendente dessa
sessão. Nenhuma causa histórica ou recuperação de arquivo perdido é certificada.

CAP-04 permanece aberta: faltam reprodução acompanhada em iPhone, cenário de
encerramento do processo em captura ativa e revisão de sessões órfãs sem diário
válido. Preservar metadados na leitura não implementa descoberta automática de
toda sessão órfã. Não há promessa de recuperar bytes nunca gravados.

Esta entrega altera fonte/testes; não substitui a versão instalada 1.0 (6) nem
representa upload ou distribuição de novo build no TestFlight.
