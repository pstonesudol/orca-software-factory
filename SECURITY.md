# Security

This template installs scripts that use your own `gh` and Linear sign-ins to read tickets, push branches, open pull requests and, only if you turn it on, merge them. It ships with the master switch off, bot merging off and merge approval required. Treat any change to those defaults as a security decision.

## Reporting a problem

If you find a vulnerability or an unsafe default (for example a way for ticket or PR text to make a bot run an unrelated command, leak a credential, or merge without the owner's approval), please report it privately. Use this repository's Security tab ("Report a vulnerability") if private vulnerability reporting is enabled, or contact the owner [@pstonesudol](https://github.com/pstonesudol) directly. If neither is available to you, open an issue that says only that you have a security report, without technical detail, and wait for a reply.

## What to know before you run it

- The factory treats ticket, PR and comment text as untrusted data, but that is an instruction to the models, not an enforced sandbox. Run it only on repositories and tickets you trust.
- Never put tokens or keys in the policy, the scripts or the bot files. `gh`, `orca` and OpenCode keep their own sign-ins, and `setup/init.sh` refuses values that look like secrets.
- Read every script before you enable the factory, and keep `merge.allowBotMerge` false until you have watched it work.

Authored by AI
