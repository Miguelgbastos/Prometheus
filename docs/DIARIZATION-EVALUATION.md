# Avaliação local da separação de vozes

Incremento de 02/11/2026 para a evolução pós-Gate B. A contagem correta de
vozes não prova atribuição correta. Este harness mede DER em uma referência
rotulada, além do teste de atribuição de um único falante já existente.
Não carrega modelos, não abre áudio, não altera checkpoints e não usa rede.
Não foi executada avaliação humana de uma reunião privada nesta entrega.

Atualização de 06/11/2026: comparação independente com md-eval 22 aprovada
em 214 casos sintéticos. Dois controles sem referência falada são declarados
não comparáveis, sem serem contados como concordância. Comandos, versão fixada,
escopo e limites em [DIARIZATION-CONFORMANCE](DIARIZATION-CONFORMANCE-2026-11-06.md).

## Execução

No diretório do projeto, em um Mac com Xcode e Swift 6:

```sh
bash MacChecks/run-diarization-error-checks.sh
bash MacChecks/evaluate-diarization.sh MacChecks/fixtures/diarization-error-example.json
```

O exemplo é sintético: duas vozes sucessivas na referência e uma única voz
prevista. O resultado esperado é DER 0,5, cinco segundos de confusão, sem
fala perdida nem falsa detecção. Os nomes dos clusters podem ser quaisquer:
a correspondência um-para-um é otimizada para a gravação inteira, sem depender
dos nomes manuais ou da ordem em que o app detectou as vozes.

Para uma avaliação real, prepare um JSON com `durationSeconds`, `reference`
e `predicted`, no formato do exemplo. Cada intervalo tem `speakerID`, `start`
e `end`, em segundos. A referência deve ser conferida por escuta, separadamente
do resultado automático, incluindo regiões silenciosas e vozes simultâneas.
A previsão deve conter os turnos acústicos completos, antes das correções
manuais; não usar blocos de texto como substituto dos turnos.

Guarde entradas pessoais fora do repositório. Use rótulos opacos, sem nomes.
O comando lê somente o JSON informado e escreve agregados na saída padrão;
não cria arquivos de resultado, não exporta rótulos/intervalos e não transmite
conteúdo. Erros não mostram caminhos, rótulos ou detalhes privados do decoder.
O formato de entrada é dedicado: não importa RTTM ou UEM. O teto da referência
é 16 MB, 128 vozes e 100 mil intervalos por fonte.

## Checkpoint nativo e referência independente

```sh
bash MacChecks/evaluate-diarization.sh --prepare-reference checkpoint.json
bash MacChecks/evaluate-diarization.sh referencia-revisada.json --checkpoint checkpoint.json
```

O primeiro comando emite um rascunho local com `recordingID`, duração,
`reviewStatus: "draft"`, `reviewedDurationSeconds: 0` e `reference: []`.
Não copia grupos automáticos para a referência humana. Anote os intervalos por
escuta independente; somente depois da revisão integral, marque
`reviewStatus: "humanReviewed"` e a duração conferida em `reviewedDurationSeconds`.
Um rascunho não pode ser usado como referência aprovada.

O segundo comando projeta os turnos acústicos do checkpoint Mac (até 64 MB),
sem carregar modelos nem copiar texto, nomes, revisões manuais ou embeddings
para o relatório. Exige a mesma reunião/duração, transcrição e diarização
concluídas, janelas contíguas e tempos dentro da janela proprietária. Versões
acústicas 4 a 7 são legíveis. Checkpoints parciais e formatos desconhecidos
são recusados. Essa leitura pode avaliar um resultado do motor compartilhado,
mas ainda não decodifica o banco SwiftData ou seu checkpoint bruto no iPhone.

## Convenções da medição

- Janela de avaliação: toda a duração declarada, incluindo silêncio.
- Sem tolerância nas fronteiras (`collar = 0`) e com sobreposição incluída.
- Mapeamento global ótimo pelo algoritmo húngaro, com correspondência
  um-para-um; grupos extras não podem compartilhar uma identidade de referência.
- Em cada região constante: perda = max(0, referência − previsão), falsa
  detecção = max(0, previsão − referência), confusão = min(referência,
  previsão) − vozes corretamente mapeadas. Os valores são ponderados pela duração.
- Denominador de DER: segundos de falante da referência; duas pessoas falando
  por cinco segundos somam dez segundos. DER é fração, pode exceder 1 em casos
  de falsa detecção extensa e não tem valor quando não há fala de referência.
- Precisão/recall de sobreposição usam tempo com pelo menos duas vozes ativas.
  Um denominador ausente não vira aprovação: o campo correspondente fica ausente.
- Intervalos repetidos da mesma voz são unidos por atividade; não inventam
  sobreposição. Na fronteira, os intervalos são semiabertos `[início, fim)`.

As convenções seguem a avaliação com sobreposição e sem collar descrita em
[dscore](https://github.com/nryant/dscore/blob/master/README.md). Esta implementação
é independente; a comparação com md-eval/dscore agora está registrada no
relatório de conformidade acima, para os casos e convenções especificados.
Não há threshold de aprovação automático nem ajuste de parâmetros do modelo.

## Verificação e próximo gate

Os testes cobrem permutação de rótulos, merge, split, identidade trocada entre
trechos, silêncio, falsa detecção, fala perdida, sobreposição, intervalos
duplicados, entradas inválidas e ausência de rótulos no relatório. O otimizador
foi comparado com busca exaustiva independente em 120 matrizes de até seis vozes.

O próximo gate exige uma amostra autorizada e rotulada, com escuta independente,
e avaliação representativa de áudio. A conformidade sintética com o avaliador
de referência está documentada, mas não mede acurácia do modelo. Testes sintéticos não
certificam a identificação dos participantes em reuniões reais nem mudam as
gravações já salvas.
