# Sequência autorizada de dez passos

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
| 10. TestFlight | Configurações Release/Production, manifestos de privacidade, archive/export e verificador local de IPA. Registro iOS criado: App Store Connect 6830157473. | Pacote atual, schema Production confirmado, upload/processamento e disponibilidade ao testador. App Store público não solicitado. |

## Evidência desta entrega

- Mac Debug compilado com SDK 27.2; regressões de backup/restauração e
  transporte de fontes aprovadas, sem ler gravações pessoais.
- 44 testes de quatro suítes no simulador iOS 27.2 aprovados, incluindo fonte
  recebida, restauração, backup subsequente e áudio importado.
- Host XCTest agora injeta transporte offline em `App.init`: não cria
  `CKContainer` antes de conectar o runner, nem faz operações iCloud reais.
- Archive iOS 1.0 (2) e exportação App Store concluídos; IPA passou no
  verificador local de assinatura/perfil/ambiente/privacidade/extensão.
  Esse archive antecede o ajuste do host XCTest: uma nova preparação é
  necessária para vincular a distribuição ao estado final das fontes.
- Build outputs, perfis, IPAs, logs e dados de referência pessoais não entram
  no Git. Nenhum teste acima certifica DER/WER em reuniões reais.
