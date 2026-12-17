# Deus ex Machina

This repository is the source of truth for Voce.app, Mani, both MCP integrations and the installed skills. On the development Mac use `~/Documents/deus-ex-machina`. The shared remote is `Sandrox2/deus-ex-machina`. Release from `origin/main`.

- Before editing, run `git status -sb` and `git fetch origin`. On a clean main branch update with `git merge --ff-only origin/main`. Preserve existing changes. Coordinate edits in the same checkout. Use a separate feature branch and a pull request for concurrent work on another Mac.
- Edit Swift in `macos/Voce`, services in `src` and skills in `skills`. Never compile from the vault, archives or temporary exports. Never patch an installed app bundle or create a second active installation.
- Run `python3 -m unittest discover -s tests` and `scripts/test-mac.sh`. Update the English changelog for user-facing changes. Inspect the staged diff for private data. Keep transcripts, credentials, site mappings and personal settings local.
- The GitHub repository is public: every push is visible to anyone, so the check for private data comes before the push, not after. Publish reviewed changes as requested. Never force-push. Confirm the remote SHA. Use `scripts/release-mac.sh` for installations. The app menu reports the Git revision. Development builds in build/ are for tests only.
- After installing, restart changed processes when the conversation is idle. Check `scripts/version.py` and verify the actual services. Never assume another Mac has updated automatically.
