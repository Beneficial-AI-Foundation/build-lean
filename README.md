# build-lean

Verilib's GitHub Action for confirming Lean executable builds (ENG-1017). Work in progress.

Right now this repo holds only the feasibility test (task F1):

- `scripts/verilib-build.sh` — the shared build script that the action and Verilib's `build-runner` will both run.
- `.github/workflows/feasibility.yml` — builds one commit of a public Lean project in two separate jobs and
  compares the SHA-256 of the executables.

Run it from the Actions tab (`feasibility` → Run workflow) with `repository`, `commit` (full SHA) and `target`.
