# ADR-003 — Isolamento da gravação

**Decisão:** o pipeline de gravação não executa transcrição, diarização,
análise, embeddings ou rede.

**Consequência:** a gravação prioriza bateria, continuidade e preservação do
M4A. O trabalho de processamento começa somente após o encerramento seguro.
