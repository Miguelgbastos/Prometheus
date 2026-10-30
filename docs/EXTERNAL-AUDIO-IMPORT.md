# Importação de áudio externo

## Fluxo disponível

iPhone, iPad e Mac: **Biblioteca → Importar áudio → Escolher áudio → revisar
nome/data → Importar**. O seletor é Arquivos no iOS/iPadOS e o seletor de
documentos do Mac. Nada entra na biblioteca antes da confirmação. Não solicita
permissão de microfone para importar. Provedores de arquivos podem precisar
baixar o documento selecionado antes de entregá-lo ao app.

Um arquivo por vez, até 2 GB e 12 horas. Extensões aceitas: M4A, MP3, WAV,
AIFF/AIF, CAF e AAC, dependendo do codec que o AVFoundation consegue ler.
Recusa arquivo vazio, link simbólico, áudio ilegível/protegido, vídeo e múltiplas
trilhas de áudio. Uma trilha estéreo é aceita. OGG/Opus e importação em lote
não fazem parte desta entrega. Ainda não há extensão “Compartilhar com
Prometheus”; use Salvar em Arquivos e importe pela biblioteca.

## Preservação e publicação

- Acesso security-scoped balanceado pelo tempo da preparação; nenhum bookmark
  externo ou URL do provedor é salvo.
- O arquivo é copiado em blocos para staging privado, com nome interno fixo,
  tamanho e SHA-256. Nome original vira apenas metadado, nunca um caminho.
- M4A AAC é copiado byte a byte para o áudio de trabalho. Outros formatos
  recebem uma cópia AAC M4A separada. A fonte externa e sua cópia recebida não
  são alteradas. Exportação e duração são verificadas antes da revisão.
- Revisão informa conversão, duração, tamanho e escopo do iCloud/backup.
  A data escolhida serve como contexto para os prazos citados na reunião;
  no Mac, o prazo operacional começa na importação, não nessa data histórica.
- Confirmação valida novamente hashes, publica uma pasta exclusiva por UUID
  e só então salva o índice local. Falha tratada ou captura iniciada durante
  a publicação remove apenas a cópia própria ainda não confirmada.
- Duplicados são reconhecidos pelo hash exato do original importado local ou
  da cópia AAC conhecida. Não sobrescreve títulos, resultados ou transcrições
  existentes. Não promete deduplicar conversões diferentes entre aparelhos.
- Uma gravação ativa bloqueia a preparação/commit; se começar durante a
  preparação, a tela cancela o trabalho. O Mac bloqueia nova captura durante
  o commit pela trava de manutenção já existente.

## Biblioteca e sincronização

No iPhone/iPad, SwiftData recebe Recording/AudioAsset e a fila de processamento
existente, respeitando perfil, idioma, agenda e preferência por Mac. No Mac,
usa o mesmo armazenamento de capturas próprias, recuperação, fila e transporte
existentes. A preferência de processamento pode adiar a transcrição.

Cada importação mantém `source.<extensão>`, `audio.m4a` e `import.json` no
aparelho importador. O detalhe oferece **Compartilhar arquivo recebido** quando
essa cópia está disponível. Excluir a reunião limpa suas cópias internas;
nunca remove o arquivo originalmente escolhido em Arquivos/Finder.

O contrato atual CloudKit/backup transporta **somente `audio.m4a`**, com os
resultados existentes. O arquivo no formato recebido permanece local. Esse
limite aparece antes da confirmação; não é uma sincronização integral das
fontes. O banco não ganhou campos SwiftData nem houve mudança de schema de nuvem.

## Verificação e limites

Fixtures de áudio, armazenamento em memória e transportes simulados testam
conversão, integridade, duplicação, cancelamento, exclusão e publicação única.
Não importam gravações pessoais, não abrem o microfone e não enviam dados ao
iCloud real. Renders da revisão no iPhone/iPad/Mac estão registrados nos testes.

Continuam pendentes: provedores reais de Arquivos, exemplos de MP3/AAC de
terceiros, importação longa em aparelho físico e force-quit nas fronteiras de
filesystem/banco. Arquivos privados podem permanecer para recuperação após
encerramento forçado; não há certificação de limpeza desses órfãos nesta etapa.

Referências Apple: [fileImporter e security-scoped URLs](https://developer.apple.com/documentation/swiftui/view/fileimporter%28ispresented%3Aallowedcontenttypes%3Aoncompletion%3A%29),
[exportação M4A](https://developer.apple.com/documentation/avfoundation/avassetexportpresetapplem4a).
