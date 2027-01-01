# Cloud Run Toolkit

[![CI](https://github.com/flat-cloud/cloudrun_deploy/actions/workflows/ci.yml/badge.svg)](https://github.com/flat-cloud/cloudrun_deploy/actions/workflows/ci.yml)
[![License: MIT](https://img.shields.io/badge/License-MIT-yellow.svg)](LICENSE)

One command to deploy and run apps on Google Cloud Run. It asks when you do not
know the answer, and takes flags when you do.

Works with Node.js, TypeScript, Next.js, Python (Flask, FastAPI, Django), Go,
Java, .NET, Ruby, PHP, Laravel and static sites. Runs on Linux, macOS and Cloud
Shell with bash 3.2 or newer.

## Quick start

```bash
git clone https://github.com/flat-cloud/cloudrun_deploy.git ~/cloudrun_deploy
mkdir -p ~/.local/bin
ln -s ~/cloudrun_deploy/cloudrun ~/.local/bin/cloudrun   # must be in your PATH

cd ~/my-app
cloudrun start
```

`cloudrun start` checks your setup, offers to fix it, then deploys the app in the
current folder. You do not need Docker: Cloud Build builds the image.

Optional tab completion: add `eval "$(cloudrun completion)"` to `~/.bashrc`. For
zsh, run `autoload -U +X bashcompinit && bashcompinit` first.

## Commands

| Command | What it does |
|---|---|
| `cloudrun doctor` | Check tools, login, project, billing and APIs, and say how to fix each problem |
| `cloudrun setup` | Install the gcloud CLI, log in, enable the APIs |
| `cloudrun deploy` | Build and deploy the app in this folder |
| `cloudrun dockerfile` | Write a Dockerfile and .dockerignore for the detected app type |
| `cloudrun ci` | Create a GitHub Actions or Cloud Build pipeline |
| `cloudrun menu` | Everything below, from a menu |
| `cloudrun list`, `status`, `url` | See your services |
| `cloudrun logs` | `--follow`, `--since 2h`, `--severity ERROR` |
| `cloudrun metrics` | Requests, latency and instances in the last hour (needs `jq`) |
| `cloudrun env` | `set KEY=VALUE`, `unset KEY`, `file .env` |
| `cloudrun scale` | `--memory 1Gi --cpu 2 --min 0 --max 10` |
| `cloudrun traffic`, `rollback` | Canary releases and a quick way back |
| `cloudrun access` | `public`, `private` or one member |
| `cloudrun domains`, `image`, `export`, `cleanup`, `delete` | The rest of the life cycle |

Leave out the service name and the command shows a list to choose from. Every
command accepts `--project`, `--region`, `--yes`, `--dry-run` and `--debug`. Use
`--help` for details.

## Deploy

```bash
cloudrun deploy                                       # answer a few questions
cloudrun deploy my-api --public --yes                 # no questions
cloudrun deploy my-api --env-file .env --secret DB_PASSWORD=db-password:latest
cloudrun deploy my-api --docker                       # build on this machine
cloudrun deploy my-api --image REGION-docker.pkg.dev/PROJECT/REPO/IMAGE:TAG
cloudrun deploy my-api --dry-run                      # show the commands only
cloudrun deploy my-api -- --cpu-boost                 # any other gcloud flag
```

Good to know:

- **Settings that you do not give stay as they are.** A deployment does not reset
  memory, scaling, variables or access that you changed elsewhere.
- **Settings are saved** in `.cloudrun_deploy_SERVICE.conf` for the next time.
  Variable values are never written to this file. The path of `--env-file` is.
- **A failed deployment can be continued.** Run `cloudrun deploy` again within a day.
- **Order of importance:** flags, then environment variables (`SERVICE_NAME`,
  `REGION`, `PROJECT_ID`, `MEMORY` and so on), then the saved file, then defaults.
- New services are private unless you choose `--public`.

### Canary release

```bash
cloudrun deploy my-api --no-traffic --tag canary   # has its own URL, no users yet
cloudrun traffic my-api my-api-00007-abc=90 my-api-00008-xyz=10
cloudrun traffic my-api --latest                   # everyone gets the new version
```

### Roll back

```bash
cloudrun rollback my-api
```

After a rollback or a split, traffic is pinned: new deployments get no users until
you run `cloudrun traffic my-api --latest`. `cloudrun deploy` warns you about this.

## CI/CD

```bash
cloudrun ci github       # recommended
cloudrun ci cloudbuild
```

`cloudrun ci github` writes the workflow and can set up Workload Identity
Federation: GitHub logs in without a key file, and only your repository can use the
deployer account. It deploys one branch, not pull requests. With the `gh` CLI it
also saves the three repository secrets.

Files that you already have are replaced only after you agree, and a `.bak` copy is
kept. Use `--files-only` to write files and change nothing in Google Cloud.

## Scripts and automation

```bash
# One service
URL=$(cloudrun url my-api --region us-central1)

# Environment variables instead of flags
NON_INTERACTIVE=true SERVICE_NAME=my-api REGION=us-central1 cloudrun deploy
```

`cloudrun helper` lists small functions for your own scripts, such as
`wait_for_service`, `create_secret` and `estimate_cost`.

`--yes` also confirms deletions. `NON_INTERACTIVE=true` alone never does.

The original script names still work: `quick_start.sh`, `setup_gcp_environment.sh`,
`deploy_to_cloudrun.sh`, `manage_cloudrun.sh`, `cloudrun_ci_cd.sh`,
`cloudrun_examples.sh` and `cloudrun_helpers.sh`.

## Choosing resources

| App | Memory | CPU | Concurrency |
|---|---|---|---|
| API | 512Mi | 1 | 80 |
| Web app with server rendering | 1Gi | 1-2 | 40-80 |
| Data processing | 2Gi-4Gi | 2-4 | 1-20 |

Start with the defaults, then look at `cloudrun metrics`. Minimum instances above 0
avoid cold starts and cost money all the time.

## Custom domains

```bash
cloudrun domains create my-api app.example.com
```

Add the DNS records that the command prints at your domain provider. Google creates
and renews the certificate. Domain mappings are a preview feature and do not exist in
every region. Google recommends a load balancer for production.

## Problems

| You see | Do this |
|---|---|
| Anything about setup or login | `cloudrun doctor` |
| "container failed to start" | `cloudrun logs my-api --severity ERROR`. The app must listen on `0.0.0.0` and the port in `$PORT`. |
| The new version is live, but users see the old one | `cloudrun traffic my-api --latest` |
| HTTP 403 | The service is private: `cloudrun access my-api public`, or call it with an identity token |
| A script stops without a clear reason | Run it again with `--debug`. Check the output for secrets before you share it. |

## Development

```bash
tests/run.sh                                   # no Google Cloud account needed
shellcheck -x -S warning cloudrun *.sh tests/*.sh
```

[sample-apps](sample-apps/README.md) has small apps to deploy. See
[CHANGELOG.md](CHANGELOG.md) for changes.

## License

[MIT](LICENSE)
