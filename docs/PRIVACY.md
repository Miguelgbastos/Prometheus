# Privacidade

O app funciona sem cadastro e sem servidores próprios. A permissão de
microfone é solicitada apenas antes da gravação. O conteúdo não é registrado
em logs da aplicação.

A exportação manual cria uma cópia temporária local e só a envia se a pessoa
escolher um destino no share sheet do iOS. As cópias ficam isoladas em
`Application Support/MeetingExports` e ficam elegíveis para limpeza após 24
horas; a limpeza acontece na próxima abertura do app ou nova exportação. Elas
nunca alteram o áudio original ou a biblioteca.

Futuras integrações (iCloud e webhooks) deverão ser opt-in e mostrar claramente
quais dados deixam o aparelho. Segredos de integrações futuras pertencem ao
Keychain e nunca ao SwiftData, CloudKit ou logs.
