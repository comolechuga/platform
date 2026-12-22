# Conventions

- All code, comments, docs and commit messages are in English.
- Commit directly to `main`; there are no pull requests. The `deploy` workflow is currently disabled in GitHub, so a push does not deploy. When it is enabled, CI deploys every push to `main`.
- Never run `terraform apply` locally. Only `terraform plan -var auth0_cli_login=true` and read-only commands.
- Contracts between repositories live in `docs/contracts.md`. Change it before changing an interface.
