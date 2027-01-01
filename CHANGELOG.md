# Changelog

## 2.0.1 - 2027-01-01

- `cloudrun doctor` checks that billing is on for the project.

## 2.0.0 - 2027-01-01

### New

- `cloudrun`: one command for everything, with help, tab completion and a service picker.
- `cloudrun doctor` finds setup problems and says how to fix each one.
- Every deploy setting has a flag. Extra `gcloud run deploy` flags go after `--`.
- App type detection, and Dockerfiles for FastAPI, Django, Next.js and static sites.
- `cloudrun rollback` finds the previous ready revision by itself.
- `cloudrun metrics` shows real numbers from the Monitoring API.
- `cloudrun ci github` can set up keyless login between GitHub and Google Cloud.
- Tests, and a CI workflow for Linux and macOS.

### Fixed: data loss and security

- "Set variables" deleted all other environment variables of the service. It now adds to them.
- Deploy ran its command through `eval`, so a variable value could execute code. Config files were executed too.
- The generated GitHub workflow deployed every branch and every pull request to production.
- "Make private" reported success even when it failed.
- Pipeline setup overwrote an existing `Makefile`, `cloudbuild.yaml`, `.gcloudignore` and `.env.example`.
- The checkpoint file, which can hold variable values, was copied into images. It now lives outside the app folder.
- Generated images had no `.dockerignore`, so `.env` and `.git` could end up in them. Most now run without root.
- Cloud Build got the right to act as every service account of the project. It now gets only the runtime account.
- Sample apps used Next.js, Gunicorn and other versions with known vulnerabilities.

### Fixed: things that did not work

- Missing tools were reported as installed.
- The documented dry run and non-interactive mode stopped at the first question.
- Saved settings could not be loaded again.
- Logs, metrics and image scans used gcloud commands that do not exist. The log time range was ignored.
- The generated GitHub workflow contained stray backslashes and was not valid.
- Images built on ARM Macs did not start on Cloud Run.
- One failing action closed the management menu.
- "Change project/region" did nothing when they were already set.
- Laravel images cached their configuration at build time and ignored Cloud Run variables.
- Sourcing `cloudrun_helpers.sh` closed the terminal on the first error.
- Image cleanup looked in the wrong place for Artifact Registry. It now also keeps the image that serves traffic.

### Faster

- One gcloud start instead of four to read account, project and region.
- APIs are enabled in one call, and only when they are missing.
- Unique image tags, build cache in both pipelines, and smaller images.

### Changed: read this before you upgrade

- Settings that you do not give are left alone. Version 1 reset them to its own defaults on every deployment.
- The default build is Cloud Build. Use `--docker` for a local build.
- Images go to Artifact Registry. Container Registry (`gcr.io`) is shut down. Saved version 1 settings still load and use the new location.
- `DRY_RUN=true` still asks questions. Add `NON_INTERACTIVE=true` to skip them.
- Removed: annotations (`gcloud run deploy` has no such flag), `cloud-build-local` (discontinued), triggers for Cloud Source Repositories and Bitbucket, the generated `deploy.sh` and the unused `.gcp_cloudrun_config`.
