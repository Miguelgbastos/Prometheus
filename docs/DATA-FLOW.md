# Fluxo de dados

## Dados que ficam no aparelho nesta entrega

- Áudio M4A original em Application Support.
- Biblioteca, notas, jobs e resultados vazios em SwiftData.
- Preferências de processamento em armazenamento local do sistema.

## Dados que não saem do aparelho

Não existem SDKs de backend, analytics, IA externa, webhook, CloudKit ou
exportação automática configurados. A tela de privacidade torna esse estado
visível ao usuário.

## Exclusão

A exclusão da biblioteca exige confirmação e só então remove o M4A local e os
metadados relacionados. Não existe apagamento global nesta etapa, pois ele
precisa de uma verificação de arquivos e confirmação dedicada.
