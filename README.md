# Crypto Work

Build runner for the private Crypto project's Owner and Receiver Android preview packages. This public repository contains build orchestration only. It does **not** contain or publish the private project, build logs, APKs, a release, or Actions artifacts. The build and test output is delivered to one verified private Telegram chat.

## Setup

In **Settings → Secrets and variables → Actions** on this repository:

- Repository variable `CRYPTO_SOURCE_REPO`: the private project in `owner/repo` form, e.g. `Mostafameesr/Crypto`.
- Repository secret `CRYPTO_READ_TOKEN`: fine-grained GitHub token restricted to that one private repository with **Contents: Read-only** (metadata read is automatic). Do not use a token that can edit source or workflows.
- Repository secret `TELEGRAM_BOT_TOKEN`: your private bot token.
- Repository secret `TELEGRAM_CHAT_ID`: the positive numeric ID of your **private chat with that bot**, not a group/channel or the bot's ID. Open your bot in Telegram and send `/start` first.

Never put tokens or Android signing keys in commits, workflow inputs, or chat. Protect the default branch and review changes to this runner and to the private source before running it. Standard GitHub-hosted runners are used. No build caches are uploaded. Pull requests and ordinary pushes cannot trigger the build; only the authorized main-branch request marker or manual dispatch do.

## Run

Open **Actions → Crypto Android private build → Run workflow** on `main`. Optionally enter the reviewed full 40-character SHA at the tip of the private `feature/crypto-receiver` branch. Leaving it blank pins the private branch tip at fetch. The workflow refuses a different SHA, so a moving branch cannot silently change the requested build. Android compilation, unit tests, lint, signatures/alignment and Android 17 emulator tests must pass before delivery. Telegram receives four debug/testing APKs, checksums, results and build metadata under a single report. Any package above the Bot API per-file limit is split privately into byte parts; recombine in numbered order, then verify its SHA-256 before use.

These are **debug preview APKs**, not updates for an existing owner-signed app. Do not uninstall an existing Owner package just to install the preview. Use a disposable test device/profile or emulator. Keep the original private CI in place until the first end-to-end delivery has succeeded.

## Private delivery report

A successful run sends one private, formatted Telegram message with Cairo/UTC timestamps, build duration, source revision, package versions, sizes and verification counts. All seven verified deliverables reply to that message: the Owner and Receiver debug APKs, both Android test APKs, test results, build metadata and SHA-256 checksums. A partial upload never marks the report complete. No raw logs, sources, caches, uploaded artifacts or APKs go into this public repository. The optional `source_sha` input pins a specific feature head; a blank input pins the private feature head at fetch time. The optional `.github/crypto-build.request` marker contains only a public timestamp and can request a build from `main` with the workflow’s exact commit message. Do not add private branch data to this marker.
