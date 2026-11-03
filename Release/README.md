# Preparação de beta

Equipe pessoal `NS65NRP625`; iPhone/iPad `com.miguelbastos.prometheus`, Mac
`com.miguelbastos.prometheus.mac`. Registros separados preservam esses IDs.
Registro iOS criado no App Store Connect: `6830157473`, idioma pt-BR.

Debug mantém CloudKit Development. Release usa entitlements separados para
Production, sem alterar a biblioteca instalada. O perfil efetivamente assinado
e o IPA exportado precisam ser conferidos, não apenas os arquivos de fonte.

```sh
bash Release/archive.sh ios 3
xcodebuild -exportArchive \
  -archivePath build/releases/ios-3/Prometheus.xcarchive \
  -exportPath build/releases/ios-3/export \
  -exportOptionsPlist Release/ExportOptions.plist -allowProvisioningUpdates
python3 Release/check-artifact.py build/releases/ios-3/export/Prometheus.ipa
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
