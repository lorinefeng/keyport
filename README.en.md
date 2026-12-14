<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="poc/assets/brand/dark.webp">
    <source media="(prefers-color-scheme: light)" srcset="poc/assets/brand/light.webp">
    <img alt="KeyPort" src="poc/assets/brand/dark.webp" width="320">
  </picture>
</p>

<h3 align="center">Give your agents a link, not your secrets.</h3>

<p align="center">
  <strong>An AI-native first, local-first personal API workspace for macOS.</strong><br>
  Configure once, reuse across agents — keeping secrets out of agent context while unifying API onboarding, background media generation, and project spend on your Mac.
</p>

<p align="center">
  <a href="README.md">简体中文</a> · <strong>English</strong>
</p>

<p align="center">
  <a href="https://github.com/lorinefeng/keyport/releases/latest"><strong>Download Latest DMG</strong></a> ·
  <a href="docs/assets/keyport-product-promo.mp4">Product Video (MP4)</a> ·
  <a href="#quick-start">Quick Start</a> ·
  <a href="#how-it-works">How It Works</a> ·
  <a href="#security--boundaries">Security & Boundaries</a> ·
  <a href="CHANGELOG.md">Changelog</a>
</p>

<p align="center">
  <sub>Apple Silicon Mac · macOS 13.5+ · Free & MIT Licensed · No server to deploy, no account required</sub>
</p>

<p align="center">
  <img src="docs/assets/hero-showcase-en.gif" alt="KeyPort API Resources workspace transitioning between Dark Machine and Light Sky themes" width="860">
</p>

---

## Why KeyPort?

If you build daily with Codex, Claude Code, OpenCode, or other coding agents, this loop probably feels painfully familiar:

- Get a new API key, drop it into a `.env` file or paste it into chat — risking secret leakage into model context through file reads and tool output;
- Switch projects, reconfigure your endpoints; switch agents, reinstall your tools;
- Try a brand-new image, video, speech, or custom API — spend time parsing docs, writing glue code, and babysitting async polling loops;
- End up with generated media scattered across chats and spend the end of the month reconciling bills across half a dozen provider dashboards.

KeyPort collapses that entire loop into one native macOS app. Configure an API once, then pass a single link in any agent session:

```text
Use keyport://api/seedream to generate a set of product posters for the current project and save them to the project folder.
```

Your agent discovers the schema and invokes the operation; KeyPort's local gateway injects the real credential only when calling the registered upstream, keeping secrets out of agent context; long-running jobs finish in the background and land cleanly in your project gallery with usage tracked automatically.

---

## What You Get

KeyPort is more than a secret-hiding proxy — it brings **secret isolation, multi-agent reuse, self-onboarding APIs, background asset delivery, and project spend tracking** together into one ready-to-use local workspace.

### 1. Keep Secrets Out of Agent Context — Stay in Control

- **Grant API access, never expose the key**: API keys are encrypted in macOS Keychain and injected by the local gateway only when sending requests to your registered upstream endpoints. Keys never enter chats, tool arguments, or generated code.
- **Copy one link, unlock a capability**: A `keyport://api/...` link bundles endpoint, operations, parameter schema, docs, and permissions together. Rotate your key later and existing links keep working.
- **Set limits per operation and model — revoke anytime**: Choose per-call approval (with macOS Dock bounce alerts when KeyPort is in the background) or direct authorization scoped by operations, expiration, daily call caps, and token limits. Toggle **individual models on or off** right in the editor — disabled models are blocked before leaving the gateway.

<p align="center">
  <img src="docs/assets/resource-edit-dark.jpg" alt="KeyPort Edit Resource panel showing Interface Structure, model toggles, and authorization controls" width="420">
</p>

### 2. Switch Agents Freely — Let AI Connect New APIs for You

- **Switch coding agents without reconfiguring your APIs**: In **Agent Integration**, sync in one click for **Codex, Claude Code, OpenCode, DeepSeek Harness** (Skill + local CLI; the other four also support local MCP), and **WorkBuddy**. Using another agent? Copy the built-in **Install Prompt**. Managed Skills and MCP configs stay in sync across app updates.
- **Use image, video, audio, and internal APIs — not just chat models**: Ships with **12 built-in provider presets** (OpenAI, Anthropic, Google Gemini, DeepSeek, Kimi, Alibaba Cloud Bailian, Zhipu GLM, MiniMax, Volcengine, Tencent Cloud, xAI, and GitHub), plus self-hosted local models, custom HTTP(S) endpoints, and OpenAPI 3.x import — preserving native parameters without forcing everything into an OpenAI-compatible wrapper.
- **New API out today? Hand over the docs and let your agent wire it up**: No waiting for provider updates or writing an MCP server. Open **Create Resource → Connect Agent**, paste an official docs URL or provider name, and your agent drafts, validates, and submits a declarative Resource Manifest. You simply review the endpoint and enter credentials in a native prompt (or reuse an existing key for the same Base URL and auth scheme via **Touch ID**), and your agent resumes immediately.
- **API changed? Let your agent adapt it without starting over**: Need a newly added parameter (like transparent PNG background) or binary file response? Your agent can revise the Manifest in place (`resource revise`) within the approved scope while keeping the original link, Keychain secret, and usage history intact.

<p align="center">
  <img src="docs/assets/agent-integration-light.jpg" alt="KeyPort Agent Integration page with one-click sync for coding agents and universal install prompt" width="860">
</p>

### 3. Close the Chat, Not the Task — Keep Every Creation Organized

- **Close the chat and let long-running jobs finish in the background**: Video and complex media generations take minutes — no need to burn agent context polling for status. For operations with declared task tracking, the local gateway polls in the background, resumes across restarts, and downloads results automatically. If generation succeeds but download fails, re-query the original receipt instead of paying twice.
- **Keep generated images, videos, and audio organized by project**: Direct binary responses, media download links, and JSON-embedded Base64 payloads are streamed straight to disk. Agents automatically discover, create, and bind projects by working directory so assets and receipts land in frosted project folders — browse full images and video thumbnails in-app, reveal original files in Finder, or assign uncategorized outputs into a project anytime.

<p align="center">
  <img src="docs/assets/assets-projects-dark.jpg" alt="KeyPort Generation Status & Assets showing frosted project folders and media outputs" width="860">
</p>

### 4. See What Every Project Costs, Built Natively for macOS

- **Know what AI spends on each project without juggling provider dashboards**: Track calls, tokens (split across input, cache read/write, and output), streaming time-to-first-token, and metered multimodal units (images, video seconds, characters, credits, or requests). Sync public model pricing, override per-operation rates, distinguish confirmed/estimated/reserved/unknown spend, and set monthly soft budget alerts (80% / 100%) per project.
- **No server to deploy, no account to create — just install and run**: Built natively with Swift & SwiftUI with no Docker or cloud relay. Features a background gateway, menu bar presence, Dock approval alerts, Sparkle in-app updates, secret-free JSON config export/import across Macs, five crafted themes (Tide, Grove, Rose, Sky, and Dark Machine), and Simplified Chinese, Traditional Chinese, and English UI.

<p align="center">
  <img src="docs/assets/settings-themes-light.jpg" alt="KeyPort Settings showing five native themes and language switching" width="860">
</p>

---

## How It Works

```mermaid
flowchart TB
    subgraph caller["Callers (Never See Raw Keys)"]
        A["AI Agents / Local Scripts<br/>Skill · MCP · CLI"]
    end

    subgraph mac["Your Mac · KeyPort Local Workspace"]
        G["KeyPort Local Gateway<br/>Auth · Model Toggles · Limits · Polling"]
        K["macOS Keychain<br/>Encrypted API Keys"]
        W["Project Gallery & Usage<br/>Saved Assets · Spend Tracking"]
        G -.->|"Read bound key"| K
        G -->|"Save assets & spend"| W
    end

    subgraph upstream["Target Services (Registered Endpoints Only)"]
        U["Upstream APIs / Local Models<br/>LLM · Image · Video · Audio · HTTP"]
    end

    A <-->|"Send keyport:// link & params<br/>Receive redacted result & paths"| G
    G <-->|"Inject auth at egress<br/>Receive data & async media"| U
```

Closing the KeyPort window leaves the background gateway running to handle agent calls, poll async jobs, and accept new resource requests. Local scripts can use `keyport-cli` under the exact same credentials and authorization rules.

---

## Quick Start

> **Requirements**: Apple Silicon Mac (M-series), macOS 13.5 or later.

### Step 1: Install and Open KeyPort

1. Download the latest `-macOS-arm64-development.dmg` from [GitHub Releases](https://github.com/lorinefeng/keyport/releases/latest), drag `KeyPort.app` into `/Applications`, and launch it.
2. **First-launch note**: GitHub development previews are ad-hoc signed and not yet notarized with an Apple Developer ID. If macOS displays *"cannot be verified"* or *"Apple could not verify KeyPort is free of malware"*, dismiss the dialog, open **System Settings → Privacy & Security**, and click **Open Anyway** next to KeyPort ([Apple support guide](https://support.apple.com/en-us/102445)).
3. If macOS prompts for background service permission, follow KeyPort's prompt to enable it under **System Settings → General → Login Items & Extensions**.

<details>
<summary>Optional: Verify DMG SHA-256 checksum and app signature integrity</summary>

Download both `-macOS-arm64-development.dmg` and `SHA256SUMS.txt` from the same release into `~/Downloads` (adjust the filename for other versions):

```sh
cd "$HOME/Downloads"
dmg='KeyPort-0.6.4-macOS-arm64-development.dmg'
awk -v dmg="$dmg" '$2 == dmg {print}' SHA256SUMS.txt | /usr/bin/shasum -a 256 -c -
```

Continue once you see `OK` next to the DMG filename. After copying to `/Applications`, you can also verify the bundle signature integrity:

```sh
/usr/bin/codesign --verify --deep --strict --verbose=2 /Applications/KeyPort.app
```

</details>

### Step 2: Run Your First Local Call (No API Key Needed)

1. Open **Agent Integration** in KeyPort and click **Sync** next to your client (Codex, Claude Code, OpenCode, etc.).
2. Once synced, the card displays a **free local trial receipt**, confirming the end-to-end link between your client and the KeyPort gateway.

### Step 3: Add Your First API and Hand It to an Agent

- **Preset or custom API**: Open **Resource → Create Resource**, pick a built-in provider preset, enter a self-hosted/custom URL, or import OpenAPI 3.x JSON. Run **Test Connection**, save, and authorize.
- **Let your agent read the docs**: Open **Create Resource → Connect Agent**, enter an official docs URL or provider name, paste the generated prompt into your agent, and approve with your API key in the native popup.
- Copy the `keyport://api/...` link and send it along with your task in a new agent session.

---

## Terminal & Script Usage

Once installed in `/Applications`, terminal workflows and scripts can call the same authorized resources via the bundled CLI ([Node.js example](poc/examples/read-studio.mjs)):

```sh
kp=/Applications/KeyPort.app/Contents/MacOS/keyport-cli

"$kp" doctor                                      # Free local connectivity test
"$kp" list                                        # List configured resources and URIs
"$kp" describe keyport://api/my-service           # Inspect operations, schema, and metering
"$kp" invoke keyport://api/my-service readTask '{"path":{"id":"job-42"}}'
```

---

## Security & Boundaries

KeyPort is explicit about its trust model and avoids claims of absolute security:

- **Key isolation & local storage**: API keys are encrypted in macOS Keychain and never enter agent chat context or generated code. Resource definitions, call receipts, media assets, and spend history stay on your Mac with no cloud account or relay.
- **Egress & redaction guardrails**: The gateway injects credentials only when calling registered endpoints, disables cross-host redirects and inherited proxies, and blocks recognized credential echoes in responses.
- **Local user scope**: When direct authorization is enabled, processes running under the same macOS login account that can reach the local gateway share that approved scope (you can narrow operations, disable models, set limits, or revoke access anytime). Plain HTTP endpoints transmit requests in cleartext between the gateway and upstream.
- **Current preview scope**: Releases currently target Apple Silicon Macs without Apple notarization. Resource Manifest v1 supports `none`, `bearer`, and `apiKeyHeader` authentication along with JSON/form requests and binary/link/embedded media delivery (OAuth, signed requests, multipart uploads, and remote execution are out of scope for now). Project dollar budgets are soft alerts; hard enforcement applies at the resource level via daily call limits, token thresholds, and per-model toggles.

See [Security Policy](SECURITY.md) *(Chinese)* and [Architecture & Threat Model](docs/architecture.md) *(Chinese)* for full details.

---

## Further Documentation

> Note: Detailed technical docs below are currently maintained in Chinese.

| Document | Topic |
|---|---|
| [Installation, Upgrade & Uninstall](docs/install.md) | Full setup, in-place upgrades, rollback, config export/import, and removal |
| [Resource Builder & Manifest v1](docs/resource-manifest.md) | Agent-driven onboarding, in-place revision, async tasks, and media delivery |
| [Projects, Metering & Budgets](docs/project-usage.md) | Working-directory project binding, asset gallery, pricing, and monthly budgets |
| [Changelog](CHANGELOG.md) | Release history and feature evolution |
| [Contributing & Building](CONTRIBUTING.md) | Local builds, verification suites, and adding provider presets |
| [Documentation Index](docs/README.md) | Architecture, protocol specs, validation evidence, and upstream notes |

---

## Acknowledgements & License

KeyPort builds upon great open-source work (see [Upstream Source Notes](docs/upstream.md) and [Third-Party Notices](THIRD_PARTY_NOTICES.md)):

- [OneCLI](https://github.com/onecli/onecli) (Apache-2.0): Credential injection transforms, egress address classification, and response redaction rules
- [CC Switch](https://github.com/farion1231/cc-switch) (MIT): Provider preset data, partial MCP config merge adapters, and usage pricing architecture
- [Vercel Skills](https://github.com/vercel-labs/skills) (MIT): Local Agent Skill discovery and offline sync

Released under the [MIT License](LICENSE). Free and open source.
