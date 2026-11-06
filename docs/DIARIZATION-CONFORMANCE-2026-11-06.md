# Conformidade do medidor de diarização — 06/11/2026

Avanço parcial de ML-02. O medidor Swift existente foi comparado com
`md-eval-22.pl`, implementação independente distribuída pelo projeto
[dscore](https://github.com/nryant/dscore).

## Referência fixada

- Repositório: `https://github.com/nryant/dscore`.
- Revisão: `e02f949ac6592279300a2c33d03daf9e0c12fd27`.
- Arquivo: `scorelib/md-eval-22.pl`, versão declarada 22.
- SHA-256: `872aa955cbc3d57e6d4fd6fe2e699791739c1cb716cc89105bb4717415b9400d`.
- [Fonte exata](https://github.com/nryant/dscore/blob/e02f949ac6592279300a2c33d03daf9e0c12fd27/scorelib/md-eval-22.pl).

O runner não incorpora código desse avaliador ao app ou ao repositório.
Download é opt-in, somente da URL fixada, limitado em tamanho e verificado por
SHA-256. A execução usa uma cópia dos bytes verificados em diretório temporário
privado, evitando substituição do cache durante a comparação. Arquivo ausente,
divergente ou link simbólico é recusado. Não instala pacotes Python.

## Reprodução

```sh
# Primeira preparação: acesso somente à fonte pública fixada.
python3 MacChecks/check-der-conformance.py --fetch-reference

# Com a referência preparada, avaliação offline, sem rede.
python3 MacChecks/check-der-conformance.py
python3 -m unittest discover -s MacChecks -p test_der_conformance.py -v
bash MacChecks/run-diarization-error-checks.sh
```

Requer Python 3, Swift 6/Xcode e Perl. O cache padrão fica em
`build/der-reference/md-eval-22.pl`, fora do Git. É possível fornecer
`--reference` com uma cópia dos mesmos bytes. O runner aceita apenas seus
casos sintéticos; não recebe áudio, biblioteca, checkpoint ou referência pessoal.

## Escopo e resultados

Resultado em 06/11/2026:

- **214 casos comparados, zero divergências**, com tolerância absoluta de
  1 microssegundo nos componentes temporais.
- 14 controles comparáveis: permutação, merge, split, fala perdida, falsa
  detecção extensa, sobreposição correta/perdida/excedente, intervalos
  duplicados, troca de identidade, fronteiras contíguas e decimais.
- 200 casos adicionais com seed `20261105`, até seis vozes por fonte,
  intervalos em grade de 250 ms e combinações de silêncio/sobreposição.
- Janela UEM cobre a duração inteira, `collar=0`; não usa `-1`, portanto
  não exclui fala simultânea da pontuação.
- São comparados segundos de falante da referência, perda, falsa detecção,
  confusão e DER calculado desses componentes. Não se usa o percentual
  arredondado apresentado pelo programa externo como valor exato.
- **Dois controles sem fala de referência não são comparados:** md-eval não
  produz o resumo ALL nesses casos. Eles aparecem em `notCompared` e não
  contam como concordância. O runner Swift existente continua verificando
  DER ausente, silêncio e falsa detecção nessas entradas.
- Seis testes Python passaram: parser, resumos ambíguos/incompletos, valores
  inválidos, percentuais/unidades errados, integridade da referência,
  preservação de arquivo local desconhecido e reprodutibilidade das fixtures.
- Regressões Swift passaram, incluindo checkpoint nativo, limites de entrada,
  privacidade, sobreposição, identidade global e 120 controles exaustivos do
  otimizador de atribuição.

Relatório agregado versionado: [DER-CONFORMANCE-2026-11-06.json](evidence/DER-CONFORMANCE-2026-11-06.json),
incluindo checksums das fontes avaliadas. Saída local original:
`build/der-conformance-final.json`. Não contém
gravações, texto, perfis acústicos ou rótulos pessoais. Arquivos RTTM/UEM
sintéticos e executável de teste são temporários e removidos ao terminar.
Falha de preparação ou parse encerra com erro; nunca vira um resultado aprovado.

## O que essa evidência não encerra

Isso confere o medidor nesses casos e convenções, não a qualidade do modelo
de falantes em áudio real, todas as entradas possíveis ou outras convenções
de collar/UEM. Precisão/recall de sobreposição do relatório Swift não foram
comparados por esse runner, que cobre os componentes de DER.

ML-01 continua exigindo referência humana independente e autorizada. ML-02
permanece aberta para linha de base real de texto/vozes e análise de confusão/
split/merge em dados representativos. O medidor textual e sua comparação
externa foram acrescentados em [registro próprio](TRANSCRIPTION-CONFORMANCE-2026-11-06.md);
isso não mede qualidade em reuniões reais. ML-03 a ML-05 não foram encerradas por
acerto do avaliador. Nenhum áudio pessoal foi aberto ou enviado; modelos,
parâmetros de clustering, captura e versão distribuída do app não mudaram.
