# Aprendizado de máquina no Prometheus

Estado da implementação conferido em 04/11/2026. Este documento descreve o
código atual; não certifica acurácia das gravações reais nem capacidades de
outros produtos. Pendências e critérios de conclusão estão em
[ROADMAP-TASKS-2026-11-04.md](ROADMAP-TASKS-2026-11-04.md).

## Resposta direta

O app usa modelos pré-treinados para fazer inferência local: transformar áudio
em texto, agrupar falas por voz e gerar resumo/decisões/sugestões. **Não temos
treinamento próprio, fine-tuning nem aprendizado contínuo com as reuniões da
pessoa.** Corrigir um falante ou uma tarefa não modifica os pesos dos modelos.

Existe adaptação dentro de uma gravação: o agrupamento atualiza representações
acústicas para ligar as vozes entre trechos. Essa operação é diferente de
treinar uma rede e de reconhecer uma pessoa em reuniões futuras.

## As três etapas atuais

| Etapa | iPhone/iPad | Mac | Papel do modelo |
|---|---|---|---|
| Transcrição | Apple Speech; padrão atual `SFSpeechRecognizer` exigindo reconhecimento no aparelho. Caminho `SpeechAnalyzer` opt-in com fallback. | Apple `SpeechAnalyzer` / `SpeechTranscriber`. | Converter fala em texto com referências temporais. Não usa o LLM de resumo para transcrever áudio. |
| Separação de falantes | `FluidAudioDiarizationProvider`, usando FluidAudio 0.15.6 e modelos Core ML pré-treinados. | O mesmo provedor compartilhado, com adaptação dos contratos do Mac. | Detectar fala, obter representações acústicas e agrupar segmentos em vozes. Não atribui nomes reais. |
| Resumo, decisões, tarefas e eventos | Foundation Models, `SystemLanguageModel.default`. | Foundation Models, `SystemLanguageModel.default`, também no refinamento. | Analisar a transcrição usando geração estruturada e evidências. Não cria itens no Calendário/Lembretes automaticamente. |

O modelo de linguagem é gerenciado pelo sistema. O app não fixa um nome
comercial ou uma quantidade de parâmetros. Disponibilidade depende das
verificações de aparelho/sistema/idioma feitas pelos provedores.

O prompt compartilhado está na versão **`meeting-v5-directed-negation`**. Ele
orienta extração com evidência, reconciliação de negações/cancelamentos e
tratamento de datas; o motor consolida os trechos de transcrições maiores.
Isso estabelece regras de geração, mas não comprova sozinho a qualidade do
resultado. Cobertura, omissões e ações indevidas ainda precisam da avaliação
humana independente prevista em AI-01 a AI-04.

## Como separam as vozes

1. O provedor processa janelas de até dez minutos, com vinte segundos de
   sobreposição para ajudar na continuidade entre janelas.
2. Os modelos produzem segmentos de fala e vetores acústicos, chamados de
   embeddings. Eles representam várias características da voz; não são apenas
   a frequência grave/aguda ou o volume do áudio.
3. O agrupamento associa os segmentos a identificadores de voz. No fluxo
   normal, o número de falantes é estimado automaticamente.
4. A ligação entre janelas compara os vetores com os perfis já observados
   naquela gravação. Aplica critérios de similaridade e de separação entre os
   candidatos; uma associação sem margem suficiente não deve forçar uma união.
5. Os perfis podem ser atualizados por média ponderada, usando a duração de
   fala limpa. Trechos com sobreposição não recebem o mesmo tratamento de uma
   amostra isolada. O checkpoint mantém esses perfis e o progresso localmente.

Os parâmetros atuais incluem similaridade mínima de 0,76 e margem de 0,04 na
ligação dos perfis. **Esses números não são percentuais de certeza ou acurácia.**
Sua adequação precisa ser medida em ML-01 a ML-05. O checkpoint atual é versão 7.

Não há um cadastro global de vozes para reconhecer a mesma pessoa entre
reuniões. O canal do microfone e o canal remoto também não são identidades:
um único canal do Meet pode conter várias pessoas.

## O que acontece com as correções manuais

Nomes, mesclas, separações e atribuições são dados da reunião. A revisão fica
numa camada reversível, vinculada à transcrição/diarização correspondente;
não reescreve a inferência como se ela tivesse acertado originalmente.

Exemplo: renomear “Voz 1” para “Miguel” muda a identificação apresentada naquela
reunião. **Não ensina o modelo a reconhecer Miguel na próxima gravação.**
Separar duas falas que foram misturadas também não recalibra automaticamente
os limiares do algoritmo para o restante da biblioteca.

Metadados de nomes/correções podem acompanhar as versões nos fluxos de
sincronização suportados. Os perfis acústicos de continuidade ficam nos
checkpoints locais da gravação; não constituem um serviço de identidade ou
uma base compartilhada de treinamento. O histórico portátil de revisão não
inclui áudio nem embeddings acústicos.

Hoje essas correções melhoram a reunião revisada. Ainda falta conectá-las,
de forma opcional e controlada, a uma avaliação repetível de novas versões
do algoritmo (ML-06). Essa tarefa não significa ativar treinamento.

## Execução local, downloads e sincronização

- Os assets necessários podem precisar de download inicial. Preparar um modelo
  e executar inferência são operações distintas; offline requer os recursos
  compatíveis já disponíveis.
- Os provedores atuais de análise usam inferência no dispositivo. Não há
  MLX, Ollama, provedor externo de LLM ou Private Cloud Compute conectado ao
  processamento atual do app.
- CloudKit transporta o conteúdo da biblioteca conforme a configuração de
  sincronização, inclusive áudio para processamento no Mac. Isso não é
  treinamento remoto nem envio da reunião a um backend próprio de IA.
- Sugestões de tarefas/eventos exigem revisão e ação da pessoa para criação
  nos apps Apple; a saída do modelo não tem autorização de execução sozinha.
- Os perfis `efficient`, `balanced` e `quality` representam políticas do
  processamento. Não significam três LLMs diferentes. Por exemplo, o perfil
  eficiente já pode adiar a diarização automática; as demais diferenças de
  custo e qualidade ainda devem ser comprovadas em AI-06.

Estas afirmações descrevem os caminhos implementados no app, sem fazer
promessas sobre a telemetria de todo o sistema operacional ou dos serviços Apple.

## Como evoluir com evidência

1. **Criar uma referência independente, autorizada.** Uma pessoa marca fala,
   silêncio, sobreposição e quem falou em cada intervalo. A referência não
   pode ser simplesmente uma cópia da previsão do app. Não exige nomes reais.
2. **Medir a versão atual.** Para transcrição, erros de palavras/caracteres;
   para diarização, fala perdida, falsa detecção e confusão entre vozes, além
   de divisões/mesclas e sobreposição. O avaliador de DER já existe, mas a
   qualidade real ainda depende dessa referência e da conferência do avaliador.
3. **Mudar uma hipótese por vez.** Comparar ligação entre janelas, limiares,
   tratamento de eco e uso das fontes separadas do Mac. Acertar a quantidade
   de falantes não basta se as falas continuarem misturadas.
4. **Separar ajuste de avaliação final.** Reservar amostras que não orientaram
   os ajustes para detectar regressões, evitando melhorar só um exemplo.
5. **Avaliar o conteúdo das análises.** Conferir evidência, decisões, responsáveis,
   datas e cancelamentos contra a transcrição, sem usar o próprio LLM como
   única prova de correção.
6. **Medir recursos e versionar.** Registrar sistema/modelo quando identificável,
   FluidAudio, algoritmo, prompt, tempo, memória e energia. Disponibilizar
   comparação e retorno à versão anterior quando aplicável, sem reprocessar
   silenciosamente toda a biblioteca.

O passo prioritário é fechar essa avaliação, principalmente a mistura de
interlocutores. Trocar o LLM de resumo não corrige, por si só, a separação
acústica dos falantes.

## O que permanece futuro

- Usar correções como exemplos locais de avaliação: ML-06, ainda proposta.
- Comparar modelos locais alternativos no Mac, incluindo MLX/Core AI: ADV-01.
  Comparar ganho, requisitos, licenças e regressões antes de adotar.
- Busca semântica e consulta ao histórico: ADV-02. Os embeddings de texto
  dessa busca são diferentes dos embeddings acústicos de voz já utilizados.
- Treinamento/fine-tuning próprio: **não implementado e não ativado por este
  roadmap de tarefas**. Exigiria um objetivo mensurável, dados adequados,
  avaliação independente e uma decisão de produto específica.
- Apple Watch: suspenso por tempo indeterminado; não integra esse trabalho.

## Fontes no projeto

- [Transcrição iPhone/iPad](../Presenca/AppleSpeechTranscriptionProvider.swift)
  e [transcrição Mac](../PrometheusMac/MacTranscription.swift).
- [Diarização compartilhada](../Presenca/OnDeviceDiarization.swift),
  [bridge do Mac](../PrometheusMac/MacDiarizationBridge.swift) e
  [dependências fixadas](../Presenca.xcodeproj/project.xcworkspace/xcshareddata/swiftpm/Package.resolved).
- [Análise iPhone/iPad](../Presenca/AppleFoundationIntelligenceProvider.swift),
  [análise/refinamento Mac](../PrometheusMac/MacRefinementCoordinator.swift) e
  [prompt/motor compartilhados](../Presenca/MeetingAnalysisPrompt.swift).
- [Revisões no Mac](../PrometheusMac/MacDiarization.swift) e
  [histórico de revisão](../Presenca/DiarizationReviewHistory.swift).
- [Método de avaliação de diarização](DIARIZATION-EVALUATION.md).

Conferência estática de código e documentação. Não foram lidas reuniões
privadas, executados novos testes físicos ou treinados modelos nesta revisão.
