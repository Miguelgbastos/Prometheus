# Backup portátil da biblioteca — formatos 1 e 2

## Fontes originais — 03/11/2026

Backups que contêm fontes adicionais usam schema 2; os demais continuam em
schema 1. O leitor atual aceita ambos. Clientes antigos recusam schema 2,
evitando uma restauração aparentemente completa que descarte fontes.

`originals/` preserva `online-sources.mov`, `import.json` e `source.<formato>`
(M4A, MP3, WAV, AIFF/AIF, CAF ou AAC), quando presentes neste aparelho. Nomes
são limitados por allowlist, links são rejeitados e tamanho/hash são verificados.
O áudio principal para reprodução continua `audio.m4a`. A fonte não é recodificada.

A restauração conserva essa pasta no Mac e, no iPhone/iPad, como pasta irmã
`<audio>.originals`. Reexportação e exclusão reconhecem essas cópias. Corrigida
também a preparação de backups de reuniões importadas em `ImportedAudio` no
iPhone, que antes era rejeitada pelo limite à pasta `OriginalAudio`.

Reuniões restauradas no Mac transportam as fontes pelo manifesto CloudKit
schema 2, sem novos campos/tipos no servidor. Isso não amplia ainda o transporte
das capturas normais: suas fontes separadas continuam locais. O protocolo não
promete que um aparelho possua arquivos que nunca recebeu. Antes de publicar
um backup completo, baixe/conserve suas fontes no aparelho de origem.

Verificados: ZIP, restauração Mac, transporte simulado, adoção no iPhone e nova
exportação preservando bytes. Não equivale a um ensaio físico com iCloud.

Entrega de exportação local para iPhone e Mac. Não é um clone do sandbox nem
uma função de restauração automática. A recuperação manual de backups completos
no iPhone e a restauração local no Mac estão em `LIBRARY-RESTORE.md`;
restauração somente de textos e transferência integral dos históricos recuperados
no Mac ao iPhone ainda estão pendentes. Não copie arquivos manualmente para o banco SwiftData.

## Acesso

- iPhone: Ajustes → Central de privacidade → Exportar biblioteca em ZIP.
- Mac: Ajustes → Portabilidade → Exportar biblioteca em ZIP.
- Preparar cria uma cópia local. Salvar/compartilhar exige outra ação e um
  destino explícito. Não existe envio automático deste ZIP ao CloudKit.

Com áudio habilitado, todos os originais das reuniões incluídas precisam estar
disponíveis localmente. Falta, alteração ou checksum incorreto aborta a cópia;
não há download nem publicação silenciosa de backup incompleto. No iPhone,
partes AAC e manifesto de uma sessão retomada também são preservados quando
existem. O Mac inclui os artefatos que possui; não inventa partes não sincronizadas.

A opção somente textos gera `Prometheus-textos.zip`, com `includesAudio=false`
e `audioIncluded=false` por reunião. A tela avisa que não é backup completo de
gravações. A cópia limita-se à biblioteca reconhecida neste aparelho; dados
que ainda não chegaram de outros aparelhos não podem ser incluídos.

## Estrutura

```text
metadata.json
recordings/<recording-uuid>/
    meeting.json
    transcripts.txt
    notes.txt
    audio.m4a                 # quando incluído
    parts/                    # quando disponíveis
        aac-continuation.json
        part-<uuid>.m4a
```

`metadata.json` identifica formato/schema, origem, instante de criação,
reuniões e arquivos, com tamanho e SHA-256 por entrada. O índice não contém
seu próprio hash. `meeting.json` contém título, datas/fuso conhecidos, notas,
transcrições, nomes, análises vinculadas à origem e resultados disponíveis.
No iPhone também inclui versões alternativas recebidas do Mac. No Mac inclui
o checkpoint reconhecido, inclusive parcial, marcado em
`transcriptCompleteness`, e os dados de revisão de fala aplicados ao texto.
Análises históricas sem vínculo conhecido não são reclassificadas como atuais.

Não inclui paths do sandbox, API keys, contas, permissões, recibos EventKit,
claims/tokens CloudKit, filas operacionais, embeddings/perfis acústicos ou
arquivos técnicos arquivados fora da biblioteca. Nenhum arquivo de origem é
movido, recodificado, sobrescrito ou removido.

## Segurança e consistência

- ZIP64 armazenado sem compressão, escrito em blocos de até 1 MiB de áudio.
  Textos/metadados são fotografias imutáveis; não se lê todo o áudio em RAM.
- Nomes de diretórios usam UUID, nunca o título da reunião. Nomes inseguros,
  duplicados e links simbólicos são recusados; arquivos ficam sob raízes
  aprovadas. A criação do ZIP/pasta é exclusiva, sem adotar destinos existentes.
- CRC32 padrão de ZIP e SHA-256 por entrada. Tamanho/checksum de origem são
  conferidos quando conhecidos. `fstat/lstat` detectam alteração/substituição
  durante a leitura sem depender do cache de `URLResourceValues`.
- Arquivo `.partial` só vira ZIP depois do fechamento. Erro/cancelamento limpa
  a pasta temporária própria, nunca a biblioteca. No final, uma nova fotografia
  dos metadados/origens precisa corresponder à inicial antes de disponibilizar
  a cópia. Mudanças pedem nova preparação; não se publica um estado misturado.
- Captura ativa bloqueia preparação; iniciar gravação, sair da tela ou ir ao
  segundo plano no iPhone cancela trabalho em andamento. Não usa uma tarefa
  de background para competir com a captura nem repete IA.
- Cópias ficam isoladas em `Application Support/LibraryBackups/<uuid>`;
  permissões privadas, proteção de arquivo do iOS e exclusão de backup do
  sistema. Pastas próprias com mais de 24 h são elegíveis à limpeza na próxima
  preparação. Há ação de remover somente a cópia temporária. Destinos salvos
  fora do app não são apagados por essa limpeza.
- O ZIP não tem senha/criptografia própria. A pessoa é avisada para escolher
  destino seguro. Compartilhamento/salvamento não é confundido com a preparação.

## Verificar um arquivo salvo

iPhone: Central de privacidade → Verificar backup salvo. Mac: Ajustes →
Portabilidade → Verificar backup salvo. O seletor nativo concede acesso somente
ao ZIP escolhido durante a operação; nenhum bookmark persistente é guardado.
Há cancelamento e interrupção quando uma captura começa. No iPhone, ir ao
segundo plano cancela a leitura.

O leitor aceita somente o ZIP64 sem compressão emitido pelo formato 1 do app,
sem senha, comentários ou múltiplos discos. Não tenta abrir ZIPs genéricos nem
descompacta caminhos recebidos. Confere consistência dos diretórios/headers,
descritores, nomes únicos, offsets contíguos, CRC32 e SHA-256 de todas as
entradas. O manifesto precisa corresponder exatamente aos arquivos existentes.
Dados de reunião são decodificados em DTOs, nunca em objetos SwiftData vivos.
O arquivo aberto é revalidado por descritor/caminho ao final para detectar
substituição ou mudança durante a operação.

Limites operacionais desta versão: 256 GiB de arquivo, 100 mil entradas,
10 mil reuniões, 64 MiB de diretório central, 16 MiB por JSON e 64 MiB somados
de documentos de reunião. Limites são proteções de recursos, não certificação
de exportação/importação real nesses tamanhos. Áudio é lido em blocos de 1 MiB.

Um resultado aprovado mostra a origem declarada, data, reuniões e quantidade
de arquivos. Não escreve na biblioteca, não restaura, não sincroniza e não
executa IA. CRC/hash detectam corrupção mas não comprovam autoria: um ZIP não
assinado pode ser forjado com hashes novos. Abra somente arquivos confiáveis.
Uma futura importação precisa revalidar o arquivo e tratar conflitos antes
de qualquer escrita; a prévia atual não é autorização de restauração.

## Evidências e validação

Verificações usam somente fixtures. O ZIP é lido pelo `unzip` do macOS e os
arquivos extraídos são comparados por hash/bytes. Isso não certifica restauração,
arquivos reais acima de 4 GiB, Files/iCloud Drive físicos, todos os provedores
de compartilhamento ou recuperação após término forçado no meio da cópia.
Um término forçado pode deixar `.partial` privado, elegível à limpeza posterior.
Evidências e builds ficam em `TESTING.md`.
