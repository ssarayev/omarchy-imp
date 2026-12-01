# Security policy

## Supported versions

Security fixes go into the latest release and `main`.

## Reporting a vulnerability

Please report vulnerabilities **privately** through GitHub's private vulnerability reporting:

1. Open the repository's **Security** tab.
2. Choose **Report a vulnerability** (Security Advisories).
3. Describe the issue, the affected version (`imp version`), and steps to reproduce.

Please don't open a public issue, discussion or pull request for a vulnerability until a fix is
available. You'll get a reply on the advisory, and credit in the release notes if you'd like.

## Scope

omarchy-imp runs entirely on your machine: a systemd user service, a bar widget and a CLI, all
user-level (no sudo). Its only network traffic is HTTP to the Ollama URL you configure (default
`http://127.0.0.1:11434`). Things worth reporting include:

- the service, widget or installer writing or deleting files outside its own config, cache,
  plugin, unit and bin paths;
- window titles or other private signals reaching logs or disk when `debug` is off;
- command injection through window titles, model output, config files or `shell.json`;
- the installer or uninstaller modifying or deleting a directory that isn't this plugin.
