# Sequência autorizada de dez passos

> Atualização de 04/11/2026: esta tabela conserva o levantamento histórico de
> 03/11. O backlog vigente está em [ROADMAP-TASKS-2026-11-04.md](ROADMAP-TASKS-2026-11-04.md)
> e as entregas posteriores em [STATUS-2026-11-04.md](../Release/STATUS-2026-11-04.md).
> **Apple Watch está suspenso por tempo indeterminado** e fora da sequência ativa.


Estado conferido em 03/11/2026. Implementação, teste sintético, teste físico e
disponibilidade na Apple são estados distintos. Não há aprovação automática
de acurácia pelo número de vozes ou pela existência de uma ferramenta.

| Passo | Entrega atual | Falta para encerrar |
| --- | --- | --- |
| 1. Avaliar resultados nativos | Leitura direta de checkpoint Mac, vínculo à reunião/duração, rejeição de parciais; relatório agregado. | Leitura do checkpoint SwiftData bruto do iPhone, se necessária. |
| 2. Referência independente | Comando cria rascunho sem copiar vozes previstas; exige revisão humana integral para avaliar. | Escuta e anotação independente de uma amostra autorizada. Nenhuma foi inventada. |
| 3. Refinar falantes | Motor compartilhado e testes de identidade/merge/split mantidos. | Medir e comparar correções na referência do passo 2 antes de alterar parâmetros. |
| 4. Usar fontes do Mac | Duas trilhas originais preservadas no backup/restauração; cópia combinada continua alimentando o motor. | Preparação/avaliação de diarização por fonte e tratamento de eco/sobreposição. Não atribuir uma pessoa só pelo canal. |
| 5. Resumo e sugestões | Sete cenários com Foundation Models local passaram: negação, tarefa, evento, cancelamento, mudança de prazo e responsáveis distintos; políticas determinísticas passaram. | Comparação de cobertura/omissões em uma referência revisada. Não houve mudança arbitrária do prompt após os controles passarem. |
| 6. Captura | Regressões sintéticas de duas fontes, pausa, finalização, recuperação e fila passaram. | Meet/fones, rotas, interrupções e sessão longa no dispositivo físico. Aceites antigos não são apresentados como testes novos. |
| 7. Sincronização | Exclusão offline, conflito de metadados, fila e retomada passaram; fontes de reuniões restauradas entram no transporte verificado. | Ensaio físico do novo protocolo; histórico editado depois da restauração ainda não se atualiza integralmente. |
| 8. Preservação | Backup schema 2 conserva fontes online/importadas, restaura no Mac/iPhone/iPad e reexporta; corrigido backup de ImportedAudio. | Levar fontes adicionais nas capturas normais pelo CloudKit; atualmente só as restaurações usam o novo transporte. |
| 9. Apps Apple/acabamento | Regressões EventKit simuladas e renders Mac passaram; 44 testes iOS de backup/restauração passaram no iOS 27.2. | Testes físicos Siri/EventKit/Live Activities e auditoria final de acessibilidade nas três plataformas. Nenhum evento real foi criado. |
| 10. TestFlight | CloudKit Production publicado e confirmado; registros iOS 6830157473 e Mac 6830264018 criados; grupos pessoais internos com apenas o titular. iPhone/iPad 1.0 (5) e Mac 1.0 (6) em testes nos grupos pessoais; convites entregues. CloudKit Production confirmado. | Instalação/uso pelo titular e validações físicas dos passos 6, 7 e 9. Distribuição pública não solicitada. App Store público não solicitado. |

## Evidência desta entrega

- Mac Debug compilado com SDK 27.2; regressões de backup/restauração e
  transporte de fontes aprovadas, sem ler gravações pessoais.
- 44 testes de quatro suítes no simulador iOS 27.2 aprovados, incluindo fonte
  recebida, restauração, backup subsequente e áudio importado.
- Host XCTest agora injeta transporte offline em `App.init`: não cria
  `CKContainer` antes de conectar o runner, nem faz operações iCloud reais.
- iOS 1.0 (4) compilado, exportado e verificado com o host XCTest corrigido;
  upload interno aceito, mas validação posterior recusou a descrição do Atalho
  (ITMS-90626). A tentativa (3) revelou entitlement KVS
  com curinga; a assinatura foi corrigida nos dois apps e o verificador agora
  detecta a regressão antes do envio.
- Mac Apple silicon compilou em Release e exportou pacote assinado (5).
  O envio revelou a categoria obrigatória ausente no Info.plist; correção e
  teste local adicionados. A preparação (6) compilou, exportou com categoria e
  assinatura verificadas, upload aceito e processamento concluído. Está “Em
  testes”, no grupo pessoal, com convite do titular entregue.
- CloudKit Console confirmou os oito tipos do app em Production. Nenhum
  registro privado foi consultado nem conteúdo de gravações foi publicado.
- Descrições beta e e-mail de feedback salvos; nenhuma revisão pública
  foi submetida e nenhum tester além do titular foi adicionado.
- Build outputs, perfis, IPAs, logs e dados de referência pessoais não entram
  no Git. Nenhum teste acima certifica DER/WER em reuniões reais.

- A descrição do início de gravação perdeu a referência ao aparelho, recusada
  pela validação Siri. O verificador agora lê `extract.actionsdata` compilado,
  inclusive da extensão, e rejeita a reprodução do erro no IPA (4).
- Declaração de criptografia limitada aos frameworks do sistema conferida no
  código/dependência. Mac (6) teve a informação salva no App Store Connect;
  os próximos builds declaram a isenção no Info.plist para evitar repetição.

- Em 03/11 às 20:21 BRT, o build iOS (5) apareceu “Pronto para testar” e foi
  vinculado ao grupo pessoal. A leitura posterior confirmou “Em testes”. Mac
  (6) também está “Em testes”. Isso encerra a preparação/disponibilização
  interna; não comprova instalação nem validação das funcionalidades físicas.
