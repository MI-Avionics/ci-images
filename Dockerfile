# ci-base -- the standard job container for MI-Avionics' self-hosted
# runners (runs-on: [self-hosted, onprem]). Those runners require every job
# to declare `container:`, so this image carries the tools the org's
# workflows use. See README.md for the contents and how to add a tool.
#
# Same Ubuntu release as the runner VMs (26.04), on purpose: the runner's
# tool cache (setup-python etc.) is shared between host and container jobs,
# and a Python cached by a host job is linked against the host's OpenSSL
# (3.5). On 24.04's OpenSSL 3.0 its ssl module fails to load.
FROM ubuntu:26.04@sha256:c098726dd9b9733f3e885f8de0ef375206a311b0a317eadc40d347b1115fb944

ARG TERRAFORM_VERSION=1.17.0
ARG NODE_MAJOR=24

# PIP_BREAK_SYSTEM_PACKAGES: Ubuntu's Python refuses `pip install` outside a
# venv (PEP 668). Each job gets a fresh copy of this image, so installing
# into the system Python is harmless here and matches what workflows
# written for ubuntu-latest expect.
# PIP_CACHE_DIR: jobs run as root, but the runner sets HOME to /github/home,
# a host folder the runner's own user owns. Pip run as root refuses a cache
# folder root doesn't own, disables the cache and warns on stderr, which
# actions/setup-python reports as an error annotation. /root is root's.
ENV DEBIAN_FRONTEND=noninteractive \
    LANG=C.UTF-8 \
    PIP_BREAK_SYSTEM_PACKAGES=1 \
    PIP_CACHE_DIR=/root/.cache/pip \
    PIP_ROOT_USER_ACTION=ignore

SHELL ["/bin/bash", "-o", "pipefail", "-c"]

# Base tools, then the vendors' own apt repos for Node.js, the Docker CLI,
# the GitHub CLI and Terraform (newer than Ubuntu's, or not packaged there).
RUN apt-get update \
 && apt-get install -y --no-install-recommends \
      ca-certificates curl wget gnupg git git-lfs openssh-client \
      jq zip unzip xz-utils rsync make build-essential \
      python3 python3-pip python3-venv python-is-python3 \
 && install -d -m 0755 /etc/apt/keyrings \
 && curl -fsSL https://deb.nodesource.com/gpgkey/nodesource-repo.gpg.key \
      | gpg --dearmor -o /etc/apt/keyrings/nodesource.gpg \
 && echo "deb [signed-by=/etc/apt/keyrings/nodesource.gpg] https://deb.nodesource.com/node_${NODE_MAJOR}.x nodistro main" \
      > /etc/apt/sources.list.d/nodesource.list \
 && curl -fsSL https://download.docker.com/linux/ubuntu/gpg -o /etc/apt/keyrings/docker.asc \
 && echo "deb [signed-by=/etc/apt/keyrings/docker.asc] https://download.docker.com/linux/ubuntu resolute stable" \
      > /etc/apt/sources.list.d/docker.list \
 && curl -fsSL https://cli.github.com/packages/githubcli-archive-keyring.gpg -o /etc/apt/keyrings/githubcli.gpg \
 && echo "deb [signed-by=/etc/apt/keyrings/githubcli.gpg] https://cli.github.com/packages stable main" \
      > /etc/apt/sources.list.d/github-cli.list \
 && curl -fsSL https://apt.releases.hashicorp.com/gpg | gpg --dearmor -o /etc/apt/keyrings/hashicorp.gpg \
 && echo "deb [signed-by=/etc/apt/keyrings/hashicorp.gpg] https://apt.releases.hashicorp.com resolute main" \
      > /etc/apt/sources.list.d/hashicorp.list \
 && apt-get update \
 && apt-get install -y --no-install-recommends \
      nodejs docker-ce-cli docker-buildx-plugin gh "terraform=${TERRAFORM_VERSION}-*" \
 && git lfs install --system \
 && rm -rf /var/lib/apt/lists/*

# Match how the runner runs `run:` steps on the host. With no `shell:`, it
# uses `sh -e` inside a container but bash on the host, and these workflows
# are written for bash (`set -o pipefail`, [[ ]]). Pointing /bin/sh at bash
# keeps that without changing every workflow. (26.04's dash dropped the
# debconf `dash/sh` switch; the diversion keeps a dash upgrade from putting
# the link back.)
RUN dpkg-divert --local --no-rename --divert /usr/bin/sh.distrib --add /usr/bin/sh \
 && ln -sf bash /usr/bin/sh \
 && test "$(readlink -f /bin/sh)" = /usr/bin/bash

# Workspace files keep the host runner user's uid, but jobs run as root
# here, so git would refuse them as "dubious ownership". Fine in a
# throwaway CI container.
RUN git config --system --add safe.directory '*'

# The same, for git run with its config hidden (GIT_CONFIG_NOSYSTEM, as
# hermetic test harnesses do): as root, git treats directories owned by
# $SUDO_UID as safe. The runner VMs build this image with
# --build-arg RUNNER_UID=<their github-runner uid>; empty elsewhere.
ARG RUNNER_UID=
ENV SUDO_UID=${RUNNER_UID}

# setup-python installs into AGENT_TOOLSDIRECTORY when it's set, so each
# container job gets its own Python instead of the runner's shared tool
# cache. Pythons a host job cached there have the host path baked into
# their scripts (pip: "bad interpreter") and link the host's libraries.
ENV AGENT_TOOLSDIRECTORY=/opt/hostedtoolcache
RUN mkdir -p /opt/hostedtoolcache

# AWS CLI v2 isn't in apt; AWS's own installer.
RUN curl -fsSL "https://awscli.amazonaws.com/awscli-exe-linux-$(uname -m).zip" -o /tmp/awscli.zip \
 && unzip -q /tmp/awscli.zip -d /tmp \
 && /tmp/aws/install \
 && rm -rf /tmp/aws /tmp/awscli.zip

# Salesforce CLI (sf), used by salesforce-metadata.
RUN npm install -g @salesforce/cli \
 && npm cache clean --force

# Java runtime for Salesforce Code Analyzer (PMD and CPD need Java 11 or later; Ubuntu 26.04's
# default-jre-headless is OpenJDK 25). salesforce-metadata's pr-validate.yml analyze job (MILLIT-1042)
# needs it to scan Apex.
RUN apt-get update \
 && apt-get install -y --no-install-recommends default-jre-headless \
 && rm -rf /var/lib/apt/lists/*

# actionlint is not in Ubuntu's archive. Pinned release, checked against the sha256 from the
# release's actionlint_<version>_checksums.txt before it is unpacked.
ARG ACTIONLINT_VERSION=1.7.12
RUN case "$(uname -m)" in \
      x86_64)  arch=amd64; sum=8aca8db96f1b94770f1b0d72b6dddcb1ebb8123cb3712530b08cc387b349a3d8 ;; \
      aarch64) arch=arm64; sum=325e971b6ba9bfa504672e29be93c24981eeb1c07576d730e9f7c8805afff0c6 ;; \
      *) echo "no actionlint checksum for $(uname -m)" >&2; exit 1 ;; \
    esac \
 && curl -fsSL "https://github.com/rhysd/actionlint/releases/download/v${ACTIONLINT_VERSION}/actionlint_${ACTIONLINT_VERSION}_linux_${arch}.tar.gz" -o /tmp/actionlint.tar.gz \
 && echo "${sum}  /tmp/actionlint.tar.gz" | sha256sum -c - \
 && tar -xzf /tmp/actionlint.tar.gz -C /usr/local/bin actionlint \
 && rm /tmp/actionlint.tar.gz

# Keep the lockfile in the image so trusted jobs can compare both inputs before
# linking plugins into their own HOME. No install scripts or global sf state.
COPY salesforce-validation/package.json salesforce-validation/package-lock.json /opt/mi-sf-validation/
RUN npm ci --prefix /opt/mi-sf-validation --ignore-scripts --no-audit --no-fund \
 && npm cache clean --force
