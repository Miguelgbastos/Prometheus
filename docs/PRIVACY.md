# Privacidade

O app funciona sem cadastro e sem servidores próprios. A permissão de
microfone é solicitada apenas antes da gravação. O conteúdo não é registrado
em logs da aplicação.

Futuras integrações (iCloud, exportação e webhooks) deverão ser opt-in e
mostrar claramente quais dados deixam o aparelho. Segredos de integrações
futuras pertencem ao Keychain e nunca ao SwiftData, CloudKit ou logs.
