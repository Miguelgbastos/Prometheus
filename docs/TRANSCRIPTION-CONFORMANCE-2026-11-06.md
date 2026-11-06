# Conformidade externa WER/CER — 06/11/2026

Avanço parcial de ML-02. O medidor local foi comparado com
[JiWER 4.0.0](https://pypi.org/project/jiwer/4.0.0/), que usa RapidFuzz para a
distância de edição. São implementações externas ao medidor do projeto; JiWER
e RapidFuzz não são duas referências independentes entre si.

## Referência isolada e reprodução

Os três wheels oficiais são fixados por versão e SHA-256 em
[wer-reference-requirements.txt](../MacChecks/wer-reference-requirements.txt):
JiWER 4.0.0, RapidFuzz 3.14.3 e Click 8.3.1. O lock aceita os wheels para
CPython 3.14 padrão em macOS arm64. Ele não admite código-fonte compilado
localmente ou substituição silenciosa de versão. A CI seleciona Python 3.14.6
arm64 por uma ação oficial fixada por SHA.

O ambiente de referência fica dentro de `build/`, ignorado pelo Git. Nenhum
pacote foi adicionado aos targets do app, ao Swift Package Manager ou aos
artefatos de distribuição. A preparação instala somente no ambiente separado:

```sh
python3.14 -m venv build/wer-reference-314
build/wer-reference-314/bin/python -m pip --isolated install \
  --disable-pip-version-check --index-url https://pypi.org/simple \
  --only-binary=:all: --require-hashes -r MacChecks/wer-reference-requirements.txt

# Depois da preparação, a comparação é offline e aceita apenas suas fixtures.
build/wer-reference-314/bin/python MacChecks/check_transcription_conformance.py
python3 -m unittest discover -s MacChecks -p 'test_transcription*.py' -v
```

O runner não tem modo de entrada para áudio, transcrições pessoais ou arquivos
externos. Argumentos adicionais são recusados sem eco. Versão incompatível de
Python/biblioteca, ausência de dependência ou comparação incompleta encerra
com erro. O lock protege a instalação dos wheels; não é uma atestação de um
ambiente que tenha sido alterado manualmente depois da instalação.

## Convenções e resultados locais

A normalização é aplicada pelo medidor do projeto antes de alimentar ambas as
implementações. **Esta comparação valida a distância, agregação e taxas; não
confere independentemente a normalização.** As regras e testes de Unicode,
acentos, números, espaços e pontuação continuam no
[registro do medidor](TRANSCRIPTION-EVALUATION-2026-11-06.md).
O JiWER recebe transforms explícitos de tokenização para preservar essas
entradas. [API oficial de transforms e agregação](https://jitsi.github.io/jiwer/usage/).

Resultados locais, com Python 3.14.6/Unicode 16.0.0:

- **1.179 casos sintéticos**, em duas políticas (`literal` e `speech`) e duas
  unidades (palavras/caracteres): **4.716 comparações de totais**, sem
  divergência nas unidades da referência/hipótese e no total de erros.
- **4.568 taxas comparáveis**, sem divergência (tolerância absoluta 1e-12).
- **148 comparações de taxa excluídas por denominador zero**. Não contam como
  concordância de taxa. As contagens de inserções continuam sendo comparadas.
- **44 comparações com alinhamento único** também conferem individualmente
  substituições, deleções, inserções e acertos.
- Nos demais alinhamentos, houve diferenças de distribuição S/D/I/acertos em
  240 comparações de palavras e 109 de caracteres. Os mesmos erros mínimos
  podem ter alinhamentos distintos. Essas diferenças são registradas, não
  removidas da amostra nem apresentadas como identidade de todos os componentes.
- Corpus: 15 controles manuais, 961 pares exaustivos de sequências binárias,
  200 casos com seed `20261106` e três controles de fronteira, ponderação e
  silêncio misto. Não contém reuniões ou previsões reais do app.

A [documentação do JiWER](https://jitsi.github.io/jiwer/#a-note-on-empty-references)
define uma política própria para referência vazia (zero para silêncio correto,
contagem de inserções para fala extra). O projeto conserva `null` para taxa
sem denominador. O runner verifica a convenção externa e compara somente as
contagens nesses casos; não converte a taxa externa em aprovação de silêncio.

Dez testes do comparador passaram, além dos 13 do medidor: tipos/contagens
impossíveis, taxas inválidas, alinhamentos ambíguos, referências vazias, versões
incompatíveis, corpus vazio, ordem reprodutível e mensagens sem texto privado.

## Evidência e o que permanece aberto

[Relatório agregado](evidence/TRANSCRIPTION-CONFORMANCE-2026-11-06.json) registra
as versões, checksums das ferramentas/lock, quantidade de comparações,
exclusões e diferenças de alinhamento. Não contém texto, nomes, caminhos de
arquivos pessoais ou identificadores de reuniões.

Isso confere os medidores nesses casos; não mede a precisão do Speech ou a
separação de falantes do Prometheus. ML-01 e ML-02 permanecem abertas para
referência humana independente/autorizada, linha de base real, confusão,
split/merge e sobreposição. Parâmetros de clustering e prompts não mudaram.

## Entrega verificada

Commit `daea07f`, [execução 42275991914](https://github.com/Miguelgbastos/Prometheus/actions/runs/42275991914),
aprovada. Os relatórios de conformidade local e remoto foram comparados e
coincidem integralmente, inclusive versões e checksums. Os dez testes do
comparador e 13 do medidor passaram no GitHub, junto com build Mac Release
arm64 e demais regressões sintéticas. iOS: 39 testes aprovados (66 execuções
incluindo parâmetros), zero falhas, skips e avisos de execução.

Não houve alteração de comportamento ou distribuição do app. O checklist
mantém 74 tarefas abertas; ML-02 avançou na conferência dos medidores, mas
continua dependente de referência humana e avaliação em amostras reais.
