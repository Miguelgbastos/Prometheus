# Preparação de beta

Equipe pessoal `NS65NRP625`; iPhone/iPad `com.miguelbastos.prometheus`, Mac
`com.miguelbastos.prometheus.mac`. Registros separados preservam esses IDs.
Registros criados no App Store Connect, idioma pt-BR: iOS `6830157473`
e Mac `6830264018` (Prometheus Mac).

Debug mantém CloudKit Development. Release usa entitlements separados para
Production, sem alterar a biblioteca instalada. O perfil efetivamente assinado
e o IPA exportado precisam ser conferidos, não apenas os arquivos de fonte.

```sh
bash Release/archive.sh ios 5
xcodebuild -exportArchive \
  -archivePath build/releases/ios-5/Prometheus.xcarchive \
  -exportPath build/releases/ios-5/export \
  -exportOptionsPlist Release/ExportOptions.plist -allowProvisioningUpdates
python3 Release/check-artifact.py build/releases/ios-5/export/Prometheus.ipa
```

O número é explícito e não pode sobrescrever uma preparação. Confirme que é
novo no App Store Connect. A ação de archive compila/assina; export gera cópia
com certificado de distribuição. Nenhum desses comandos envia nem instala.
O archive pode usar assinatura de desenvolvimento antes da exportação;
falhar no verificador de distribuição nessa etapa não significa falha de build.

O verificador de IPA extrai em pasta temporária própria, rejeita travessia de
paths/links/volume excessivo, confere assinatura, certificado de distribuição,
equipe, perfil App Store, ambiente iCloud Production, manifesto de privacidade
e build da Atividade ao Vivo. O relatório mantém pendentes os gates externos.
Archive/IPA aprovado localmente não significa upload nem TestFlight disponível.

Para o teste pessoal, após validar o IPA do mesmo archive:

```sh
xcodebuild -exportArchive \
  -archivePath build/releases/ios-5/Prometheus.xcarchive \
  -exportPath build/releases/ios-5/upload-internal \
  -exportOptionsPlist Release/UploadInternal.plist -allowProvisioningUpdates
```

Este comando **envia** à Apple. `UploadInternal.plist` restringe o build ao
TestFlight interno (`testFlightInternalTestingOnly`, suportado pelo Xcode 27.2).
Não habilita teste externo nem publicação na App Store. Usa a conta já
autenticada no Xcode; não contém senhas nem chaves. Upload concluído ainda
exige conferir o processamento e adicionar o build ao grupo no App Store Connect.

Em 03/11/2026, o console confirmou “Changes Deployed” para o schema do
container `iCloud.com.miguelbastos.prometheus.sync` em Production. O grupo
interno “Teste pessoal” foi criado, com apenas a conta do titular e distribuição
automática desativada. O registro Mac usa seu próprio bundle ID.

Manifestos declaram apenas uso local de preferências, metadados de arquivos
do app/documentos escolhidos e, no iOS, espaço livre para gravação. As respostas
de privacidade da página do app ainda exigem revisar o fluxo final e o SDK
embarcado; o manifesto não é um formulário de App Privacy preenchido.

Antes de distribuir: conferir schema do container privado em Production,
autenticação/contratos da equipe, processamento do build na Apple, informações
de teste e concessão ao testador interno. Não lançar a versão pública por esta
sequência. Preservar o áudio e as bibliotecas existentes.

Referências oficiais: [TestFlight](https://developer.apple.com/help/app-store-connect/test-a-beta-version/testflight-overview/),
[schema CloudKit](https://developer.apple.com/documentation/cloudkit/deploying-an-icloud-container-s-schema),
[motivos de uso de APIs](https://developer.apple.com/documentation/bundleresources/app-privacy-configuration/nsprivacyaccessedapitypes/nsprivacyaccessedapitypereasons).

A tentativa de upload 1.0 (3) foi rejeitada pela Apple porque o entitlement
KVS estava assinado com `NS65NRP625.*`. Debug e Release, no iOS e Mac,
agora resolvem o identificador para a equipe e bundle explícitos; o verificador
local rejeita o antigo pacote pelo mesmo motivo. Nenhum código do app usa
`NSUbiquitousKeyValueStore`; os registros/arquivos CloudKit continuam no mesmo
container. [Regra oficial de entitlements](https://help.apple.com/xcode/mac/current/en.lproj/dev298d7b2cb.html).

A preparação Mac é Apple silicon (arm64). O archive universal anterior tentou
compilar a dependência FluidAudio para Intel e falhou em `Float16`. A arquitetura
está explícita no comando de archive, incluindo os pacotes; nenhum
código da dependência foi modificado para contornar a incompatibilidade.

O build Mac (5) exportou, mas o upload foi recusado por ausência de
`LSApplicationCategoryType`. O target agora declara
`public.app-category.productivity` em Debug/Release, com regressão no
verificador. [Categoria exigida pela Apple](https://developer.apple.com/documentation/bundleresources/information-property-list/lsapplicationcategorytype).

```sh
python3 Release/test-artifact.py
bash Release/archive.sh mac 6
xcodebuild -exportArchive \
  -archivePath build/releases/mac-6/Prometheus.xcarchive \
  -exportPath build/releases/mac-6/export \
  -exportOptionsPlist Release/ExportOptions.plist -allowProvisioningUpdates
```

A exportação Mac gera um `.pkg`; verifique seu certificado com
`pkgutil --check-signature` e a assinatura/entitlements do app extraído em uma
pasta temporária própria antes de enviar pelo mesmo `UploadInternal.plist`.
Isso não instala nem abre uma segunda instância do aplicativo.

O upload iOS (4) passou no transporte, mas foi rejeitado no processamento
posterior (ITMS-90626): uma `IntentDescription` continha “iPhone”. O texto do
Atalho foi ajustado sem alterar o comportamento de gravação. O verificador lê
os metadados JSON compilados do app e da extensão, não apenas o Swift. O IPA
antigo reproduz a rejeição local, e a nova preparação usa (5).

O Mac (6) foi confirmado “Em testes” no grupo pessoal e o convite foi
entregue. A informação de criptografia foi respondida com base na inspeção do
app/dependência e na orientação da Apple: hashes CryptoKit e transporte pelos
frameworks do sistema, sem cifra própria/terceira. Os próximos pacotes trazem
`ITSAppUsesNonExemptEncryption = false`; revisar essa declaração se a
implementação ou dependências de criptografia mudarem.
[Documentação oficial](https://developer.apple.com/documentation/Security/complying-with-encryption-export-regulations).

As recomendações do Xcode 27.2 aplicadas na interface foram preservadas:
equipe herdada do projeto e análise de localização habilitada. A consulta de
settings para `archive` confirmou `ARCHS_STANDARD = arm64`, `ARCHS = arm64`,
`ONLY_ACTIVE_ARCH = NO` e a equipe pessoal no target Mac. O script mantém
`ARCHS=arm64` explícito também para as dependências.

## Registro de fontes nas próximas preparações

`archive.sh` grava `source-manifest.json` antes da compilação e verifica o
mesmo inventário depois, antes de validar o artefato. Alterações, adições e
remoções em fontes, recursos, projeto, schemes compartilhados, resolução de
pacotes e ferramentas de distribuição interrompem a preparação. O registro
contém caminhos relativos, tamanhos e SHA-256; não copia conteúdo ou áudio.
Uma preparação existente nunca é sobrescrita.

Antes de exportar ou enviar uma preparação nova, confira novamente:

```sh
python3 Release/source-manifest.py verify build/releases/mac-N/source-manifest.json
```

Troque `mac-N` pela pasta efetivamente preparada. Essa verificação compara
as entradas atuais com as registradas; não certifica assinatura, publicação,
reprodutibilidade binária ou todo o estado externo do compilador. Snapshots
antes/depois também não detectam uma edição temporária revertida durante a
compilação. O checkout isolado da CI complementa essa proteção. A ferramenta
não reconstrói retrospectivamente a procedência exata do iOS (6), que continua
pendente. Os 14 testes usam apenas arquivos sintéticos, inclusive para conferir
que o wrapper para quando uma entrada muda durante a compilação.
