# Pipeline local de análise

## Implementação atual — meeting-v4-reconciled — 23/10/2026

`MeetingStructuredAnalysisEngine`, em `MeetingAnalysisPrompt.swift`, é compartilhado
entre iPhone e Mac. Continua usando `SystemLanguageModel.default`, sem ferramentas
que escrevem fora do app, PCC, MLX ou provedor externo. A versão exata do modelo é
gerenciada pela Apple; mudanças de sistema exigem repetir as avaliações.

1. Notas/resumo e registros de compromissos são extraídos separadamente, com
   esquemas Swift tipados. Se uma chamada satura, o trecho é subdividido; não se
   conserva apenas o começo. Há limites operacionais explícitos: até 100 itens
   finais, 1.000 candidatos e orçamento de chamadas/contexto. Exceder falha antes
   de publicar, sem salvar lista silenciosamente truncada.
2. Registros distinguem tarefa/encontro e estado ativo, alterado, cancelado,
   negado, concluído ou hipotético. Uma conferência posterior reconcilia registros
   relacionados, exigindo evidência temporal e lexical além da decisão do modelo.
   Duplicação por paráfrase é conservadora; trabalhos/responsáveis/datas distintos
   não devem ser unidos apenas pelo tema. Não é prova semântica universal.
3. Cada item mantém citação de origem, âncora e campos literais opcionais de data,
   início, fim e local. Citação pode atravessar runs reais contíguos da mesma voz,
   sem atravessar salto temporal. O timestamp vem do primeiro run citado. Apenas
   delimitadores externos de apresentação são normalizados; não se adivinha a
   pontuação interior nem se corrige timestamp dividindo por mil.
4. Datas relativas usam a data/fuso da captura, nunca o dia do processamento.
   Formatos numéricos, meses e algumas horas faladas em português são resolvidos
   por regras determinísticas. Expressões incertas, semana ambígua e horário de
   verão exigem revisão. Falta de data não vira prazo inventado.
5. Tarefas e eventos têm revisões separadas. Lembrete pode ser criado sem prazo;
   data/duração de apoio exige confirmação. Recibos/reservas antecedem EventKit.
   Com sync ativo, CAS no pai CloudKit bloqueia dois aparelhos online para a mesma
   identidade. Sem confirmação de rede não cria. Com sync pausado a proteção é
   apenas local; título/citação reformulados e recibos históricos sem evidência
   não garantem reconhecimento de toda duplicação. Não existe transação conjunta
   CloudKit/EventKit: falha ambígua mantém reserva e exige conferência humana.

A classificação do compromisso e os detalhes opcionais são etapas menores.
Recusa de segurança ou resposta malformada nessa extração não inventa dados
nem apaga o resumo ancorado: uma classificação incerta não produz sugestão
executável; data/hora ausente exige definição e confirmação humana. As
proteções de segurança do modelo Apple permanecem ativas. Citação literal
é condição necessária, mas não prova que a interpretação semântica está certa.

Contagem de tokens tem prazo de segurança de 30 s e cada geração, 120 s.
Cancelamento/timeout encerra a espera do app e descarta a resposta tardia;
uma reserva impede outra chamada enquanto a anterior não terminar de fato.
Isso não afirma interromper os processos internos da Apple. Falha preserva
áudio, transcrição e resultado já salvo; não publica sucesso parcial.

Resultado antigo não é regenerado ao abrir. Payloads sem `organizer` continuam
legíveis, mas não produzem eventos por uma categoria genérica; gerar nova análise
habilita a separação tipada. A nova extração não substitui áudio nem transcrição.
Campos opcionais preservam compatibilidade de leitura, mas proteção completa de
criação requer ambos os apps atualizados. Evidências de validação e instalação
ficam em `docs/TESTING.md`; compilação não equivale a instalação no aparelho.

As citações agora são persistidas/sincronizadas com a análise (não só efêmeras).
Recibos remotos contêm apenas hashes, tokens e estados, nunca EventKit IDs ou o
conteúdo da evidência. A revisão pode exibir um responsável explicitamente dito,
sem deduzi-lo do agrupamento de voz e sem associar automaticamente um contato.

## Histórico — meeting-v2 (substituído para novas gerações)

## Referência de produto (histórico v2)

Pesquisa em 23/10/2026: a documentação pública do Plaud recomenda templates
estruturados e regras explícitas de extração por seção. Não é acesso ao seu
prompt interno, modelo ou implementação. Referências:

- https://support.plaud.ai/hc/en-us/articles/50636094914841-Custom-summary-templates
- https://support.plaud.ai/hc/en-us/articles/53793130069657-Transcribe-and-summarize

Adotamos a clareza do contrato de saída, sem copiar templates privados,
integrar Plaud ou enviar áudio/transcrição a outro serviço.

## Implementação (histórico v2)

Fonte única: `Presenca/MeetingAnalysisPrompt.swift`, compilada pelos dois apps.
Foundation Models/SystemLanguageModel.default permanece local. Nenhuma tela,
permissão, modelo acústico ou schema SwiftData foi alterado nesta etapa.

- Resumo proporcional à evidência, sem preenchimento artificial de seções.
- Tipos existentes: keyPoint, topic, decision, actionItem, followUp.
- Distinção explícita entre proposta, decisão, compromisso, negação e assunto pendente.
- No máximo 12 itens na consolidação; responsável só é aceito se seu nome
  estiver literalmente na citação. Pronomes não viram nomes por inferência.
- Cada candidato deve fornecer uma citação verificável. Citação única determina
  o timestamp do trecho real; não corrigimos números dividindo por mil nem
  interpretamos segundos como datas. Citação ambígua exige âncora válida.
- Negação/cancelamento explícitos bloqueiam nova tarefa/follow-up e sugestão
  de agenda. É uma barreira conservadora, não prova semântica universal.
- Entradas longas são divididas com orçamento real de tokens e repetição da
  âncora em cada continuação. Palavra indivisível que excede o orçamento falha
  com segurança, sem truncar ou enviar contexto excedente.
- Resumos parciais são consolidados separadamente. A consolidação não pode
  inventar novos itens: itens validados da primeira etapa são preservados.
- Regras e payload de geração não aceitam comandos embutidos na transcrição.
  Isso reduz risco, mas não representa certificação contra toda prompt injection.

## Compatibilidade e limites (histórico v2)

Resultados existentes não são apagados nem regenerados automaticamente.
O template vale para novas gerações. Perfis e consentimentos não mudaram.
Responsável usa campos já existentes no domínio e no payload CloudKit.
Citações de validação são efêmeras; não adicionamos perfis acústicos ou logs
de reuniões reais. A sonda de candidatos é opt-in e usada só com fixtures.

Datas relativas continuam literais no texto. Não há nova extração estruturada
de início/fim/local de evento nem resolução contextual de "amanhã" nesta entrega.
As sugestões de agenda ainda partem dos tipos gerais do domínio; revisão é
obrigatória e horários de rascunho não são fatos inferidos da reunião.

Próximo incremento de qualidade: contrato explícito de tarefa versus evento,
datas/horários com evidência e contexto de data/fuso da reunião, tratamento de
cancelamento/remarcação e compatibilidade dos payloads entre versões. Não criar
evento ou lembrete automaticamente e não usar a data atual para adivinhar prazo.

## Verificação (histórico v2)

`MeetingAnalysisPromptTests` cobre ancoragem, citações falsas/ambíguas, nomes,
negação, cancelamento, divisão longa, limites e consolidação.
`MacChecks/run-prompt-quality-checks.sh` executa o motor real em três transcrições
sintéticas: negação/cancelamento, decisão+tarefa e compromisso de reunião.
Falhas das primeiras sondas motivaram as barreiras atuais; não são escondidas
nem tratadas como aprovação. Evidências finais em `docs/TESTING.md`.
