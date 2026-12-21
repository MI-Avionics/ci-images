# ci-images

`ci-base` is the standard job container for MI-Avionics' self-hosted runners (`runs-on: [self-hosted, onprem]`). Those runners require every job to run in a container, so that each job starts clean instead of inheriting whatever earlier jobs left on the host.

Each runner VM builds this Dockerfile itself, at a commit pinned in the Ansible role (`github_runner_ci_base_ref`), and serves it from a registry that only that VM can reach. Jobs refer to it as `localhost:5000/ci-base:1` and need no registry login. The org doesn't allow public packages, so jobs can't pull from ghcr.io without a login. The copy this repo's workflow pushes to `ghcr.io/mi-avionics/ci-base` is private, and isn't what jobs use.

```yaml
jobs:
  build:
    runs-on: [self-hosted, onprem]
    container: localhost:5000/ci-base:1
    steps:
      - uses: actions/checkout@3d3c42e5aac5ba805825da76410c181273ba90b1 # v7.0.1
      - run: terraform version
```

New workflows can start from the org template: **Actions → New workflow → On-prem CI**.

## What's in it

Ubuntu 26.04 (the runner VMs' release, so cached tools work in both) plus:

| Tool | Source |
|---|---|
| git, git-lfs, curl, wget, jq, zip/unzip, rsync, make, build-essential | Ubuntu |
| Python 3 + pip + venv (`python` → `python3`) | Ubuntu; `pip install` works outside a venv (`PIP_BREAK_SYSTEM_PACKAGES=1`); pip caches in `/root/.cache/pip` (`PIP_CACHE_DIR`), not the runner-owned `/github/home` |
| `/bin/sh` is bash; git trusts any directory (also via `SUDO_UID`, set per VM) | So `run:` steps behave as on the host, and root can use the runner's workspace |
| `AGENT_TOOLSDIRECTORY=/opt/hostedtoolcache` | `setup-python` installs a fresh Python per job instead of reusing the runner's host-built cache |
| Node.js 24 LTS + npm | NodeSource |
| Terraform 1.17.0 | HashiCorp apt repo (pinned in the Dockerfile) |
| AWS CLI v2 | AWS installer |
| GitHub CLI (`gh`) | GitHub apt repo |
| Salesforce CLI (`sf`) | npm |
| Salesforce validation plugins | Pinned `sfdx-git-delta` and Code Analyzer under `/opt/mi-sf-validation`, linked only by jobs that need them |
| Java runtime (`default-jre-headless`, OpenJDK 25) | Ubuntu; for Salesforce Code Analyzer (PMD, CPD) |
| actionlint 1.7.12 | GitHub release, sha256 pinned per architecture |
| Docker CLI + buildx | Docker apt repo (talks to the runner VM's Docker; see below) |

`actions/setup-python`, `actions/setup-node` and `hashicorp/setup-terraform` still work inside it, if a job needs a different version.

## Versions

Jobs use `localhost:5000/ci-base:1`. Each runner VM rebuilds it weekly from the pinned commit, without cache, so OS and tool updates arrive without any change here. A new major (`2`) would only come with a breaking change, such as a new Ubuntu release or a removed tool, so `ci-base:1` users don't break.

## Docker access

Every job container already has the runner VM's Docker socket. The Actions runner mounts `/var/run/docker.sock` into all job containers on Linux, and neither the image nor the workflow can turn that off. So `docker build` / `docker run` work with no extra `options:`.

Docker access is root on the runner VM. A container gives each job a clean, repeatable toolset, but it is **not** a security boundary between jobs: a job can reach the host, other jobs' containers and their work directories through Docker. Treat every workflow that runs on these runners as trusted. That's what the `onprem-trusted` runner group's repository list is for.

**Why not a "no-Docker" variant of this image for untrusted code?** Running jobs as a non-root user does block the socket. It was tested on hq-dev-shared: uid 994 gets "permission denied". But it isn't enough:
- A workflow can hand Docker straight back with `container: options: --group-add <docker gid>` or `--user 0`.
- To use its workspace, the job has to run as the runner's uid. That uid can write the agent's whole work area: other repos' checkouts, cached actions and the shared tool cache. All of that persists into the next job on that agent.

Untrusted code (fork PRs, outside contributors, unreviewed third-party code) needs a separate runner pool: its own VM and runner group, rootless Docker, a stricter firewall, and ideally one job per agent. See the Ansible repo's `roles/github_runner/README.md`, "Trust model".

## Adding a tool

1. Edit the `Dockerfile`, add the tool's version check to the smoke test in `.github/workflows/build.yml`, and open a pull request. The workflow builds and smoke-tests it.
2. Once it's merged, set `github_runner_ci_base_ref` in the Ansible repo's `roles/github_runner/defaults/main.yml` to the new commit and run the runner play (`--tags github_runner`). Each runner VM then rebuilds ci-base before its next job.


## Updating the Salesforce validation tools

Copy both package manifests from the reviewed `salesforce-metadata/.github/validate/` directory into `salesforce-validation/` together. The Docker build reinstalls that layer when either file changes. Its smoke test checks versions and command discovery under a fresh job HOME. The Salesforce workflow compares both manifests against trusted main before use. Older images can continue validating while the image pin rolls out. Runner build contexts must include this directory alongside the Dockerfile.
