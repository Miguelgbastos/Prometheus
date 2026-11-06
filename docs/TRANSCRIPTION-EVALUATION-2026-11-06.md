# Avaliação offline da transcrição — 06/11/2026

Avanço parcial de ML-02. O novo medidor avalia WER (erros por palavra de
referência) e CER (erros por caractere de referência). Não altera a captura,
o Speech, o agrupamento de vozes, o prompt ou as versões distribuídas do app.
Também não treina um modelo nem estima qualidade real sem referência humana.

## Entrada e reprodução

Use pares de segmentos da mesma reunião com limites correspondentes. A
referência deve ser escrita/revisada a partir do áudio por uma pessoa,
independentemente da previsão. Não use a transcrição automática como verdade.
O programa não verifica se essa revisão humana aconteceu e não abre áudios,
checkpoints, bibliotecas, iCloud ou rede. Entradas reais ficam fora do Git, por
exemplo em `build/evaluation-private/`; o repositório contém somente testes
sintéticos. Exemplo exclusivamente sintético:

```json
{
  "schemaVersion": 1,
  "items": [
    {"reference": "A tarefa foi cancelada.", "hypothesis": "A tarefa foi criada."},
    {"reference": "", "hypothesis": "fala extra"}
  ]
}
```

```sh
python3 MacChecks/transcription_error.py build/evaluation-private/pares.json --normalization literal
python3 MacChecks/transcription_error.py build/evaluation-private/pares.json --normalization speech
python3 -m unittest discover -s MacChecks -p test_transcription_error.py -v
```

A CLI exige escolha explícita da normalização. A saída contém somente
contagens agregadas, convenções e versão do avaliador/Unicode, sem texto,
nomes de arquivo, identificadores de reunião, hashes de texto ou amostras.
Erros de leitura/JSON/limite são genéricos. Isso não torna a entrada pública:
o arquivo original de pares continua contendo texto privado.

## Convenções que precisam acompanhar qualquer comparação

- Distância de Levenshtein com custo unitário. Desempates priorizam acerto,
  substituição, deleção e inserção. Contagens detalhadas em alinhamentos
  ambíguos podem diferir de outro avaliador, mesmo com o mesmo erro total.
- `literal`: Unicode NFC e espaços normalizados; mantém maiúsculas, acentos,
  números e pontuação. É a avaliação principal para não esconder diferenças.
- `speech`: além disso, aplica casefold e troca pontuação Unicode por espaços.
  Não remove acentos nem converte números em palavras. Exemplo: `1.000` vira
  `1 000`; esse modo não certifica fidelidade de datas, valores ou nomes.
  Resultados de políticas diferentes não são comparáveis diretamente.
- CER conta pontos de código Unicode, incluindo espaços normalizados, e não
  grafemas visuais. Emojis compostos e marcas combinantes podem usar mais de
  uma unidade. Não representa porcentagem de caracteres visualmente errados.
- Cada segmento é alinhado separadamente. O erro agregado é a soma dos erros
  dividida pela soma das unidades de referência, não a média das taxas dos
  segmentos. Limites divergentes podem penalizar fala movida entre segmentos;
  mantenha a mesma segmentação em comparações e não escolha limites para
  favorecer uma previsão.
- Referência vazia mantém inserções; taxa com denominador zero é `null`,
  inclusive silêncio correto. Em conjunto com segmentos com fala, inserções
  extras participam da taxa agregada. A taxa pode ser maior que 1 (100%).
- Limites: arquivo até 4 MiB, 2.000 pares, 20.000 pontos de código por texto e
  orçamento total de 5 milhões de células de alinhamento WER+CER. Excesso
  encerra com erro antes de pontuar, sem truncar texto ou publicar média parcial.
  Divida amostras extensas em avaliações explícitas; não descarte os trechos
  difíceis para satisfazer os limites. Links simbólicos e chaves JSON
  duplicadas são recusados.

## Verificação e limites do aceite

13 testes aprovados localmente: cada operação de edição, repetição,
transposição, ponderação, fronteira entre segmentos, fala toda ausente,
silêncio, inserções extras, taxas acima de 100%, Unicode, limites globais,
entrada malformada e ausência de texto nos resultados/erros. O teste exaustivo
compara 961 pares de sequências binárias com busca em grafo independente da
recorrência dinâmica e confere as identidades das contagens S/D/I/acertos.

WER/CER medem diferenças de texto, não fidelidade semântica do resumo ou
atribuição de palavras a falantes. Uma única negação perdida pode ter baixo
peso numérico e grande impacto na ação sugerida; AI-01/02/04 continuam
exigindo revisão de evidência. DER e análise de confusão de vozes devem
acompanhar a avaliação textual na mesma amostra, sem somar métricas distintas.

Essa busca é um controle interno, não uma anotação de reuniões reais.
A etapa seguinte acrescentou [comparação externa com JiWER fixado](TRANSCRIPTION-CONFORMANCE-2026-11-06.md),
com as mesmas convenções de entrada e diferenças explícitas de alinhamento e
referência vazia. ML-02 permanece aberta para referência humana autorizada e
linha de base real. A conformidade externa de DER é separada e não valida
WER/CER por associação.

A CI executa esses testes com fixtures sintéticas. Também passa a conferir o
resumo do `.xcresult` do iOS: no mínimo 39 testes aprovados, zero falhas, testes
ignorados ou avisos de execução. Um build que não executa as suites esperadas
não pode ser aprovado apenas pelo retorno do comando.

[Registro sintético agregado](evidence/TRANSCRIPTION-EVALUATION-2026-11-06.json)
inclui checksums dos dois arquivos avaliados, contagens e convenções. Não
contém o texto das fixtures. Os exemplos usados são sintéticos e não
representam uma taxa de erro medida do Prometheus.

## Entrega e CI

Commit de código `697eb00`, [execução 42273483729](https://github.com/Miguelgbastos/Prometheus/actions/runs/42273483729),
aprovada: 13 regressões WER/CER no Mac, demais regressões sintéticas e build
Mac Release arm64; iOS com 39 testes (66 execuções incluindo parâmetros), zero
falhas, skips ou avisos de execução. O novo gate leu o resumo do `.xcresult` e
aprovou a quantidade esperada. Nenhum upload Apple ou atualização do app foi
feito, pois esta entrega altera ferramentas de avaliação e CI.
