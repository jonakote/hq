# hq

Self-hosted tool stack. One subfolder per tool, each its own independent
`docker-compose.yml` — no top-level compose file or orchestration here; a
reverse proxy and shared Docker network are managed outside this repo, at
the host/Portainer level.

## Tools

| Folder | Tool | What it is |
|---|---|---|
| `hermes/` | [Hermes Agent](https://github.com/NousResearch/hermes-agent) | The agent gateway running this repo's own assistant. |
| `grafana/` | Grafana + Loki | Dashboards and log aggregation. |
| `postgres/` | Postgres + pgAdmin | **Shared** database instance — see below. |
| `jenkins/` | Jenkins agent installer | Cross-platform agent/node setup scripts (not a compose stack). |
| `hindsight/` | [Hindsight](https://github.com/vectorize-io/hindsight) | Long-term memory engine for AI agents (retain/recall/reflect). |
| `privatebin/` | [PrivateBin](https://github.com/PrivateBin) | Self-hosted, zero-knowledge-encrypted pastebin — our Hastebin alternative. |
| `paperclip/` | [Paperclip](https://github.com/paperclipai/paperclip) | Open-source self-hosted AI agent management/orchestration platform. |
| `multica/` | [Multica](https://github.com/multica-ai/multica) | Self-hosted team workspace server for AI coding agents (web + API). |
| `rustfs/` | [RustFS](https://github.com/rustfs/rustfs) | **Shared** S3-compatible object storage — see below. |

## Shared Postgres

`postgres/` is the one shared database instance every other multi-container
tool connects to, rather than each running its own embedded Postgres.
`hindsight/` and `privatebin/` and `paperclip/` and
`multica/` all join its `hq-postgres` external Docker network and
connect to it by the hostname `postgres`, using a dedicated role + database
each (provisioned by `postgres/init/10-app-databases.sh` — see that file for
what to run by hand if the instance already existed before this was added).

**Bring `postgres/` up first** (or at least once) before any of the above —
their init SQL depends on it, and the `hq-postgres` network has to exist for
them to join it.

To add a new multi-container tool, follow this pattern rather than giving it
its own embedded database: join `hq-postgres`, add its role/db to
`postgres/init/10-app-databases.sh`, and connect via hostname `postgres`.

## Shared RustFS

`rustfs/` is the one shared S3-compatible object storage instance for tools
that need it, mirroring the Postgres pattern above. No stack in this repo
currently joins its `hq-rustfs` external Docker network (its former
consumers, `openproject/` and `appflowy/`, were both removed) — it's kept
running as shared infra for the next multi-container tool that needs it.
Unlike Postgres, RustFS's S3 API has a single root
identity rather than per-app IAM roles, so every consuming app reuses the
same root `RUSTFS_ACCESS_KEY`/`RUSTFS_SECRET_KEY` — set identical values in
both the `rustfs/` Coolify resource and each consumer's, the same way
`HINDSIGHT_API_TENANT_API_KEY` is kept identical across the Hindsight and
Hermes deployments below. Each consuming app still gets its own bucket,
created on first boot by `rustfs/docker-compose.yml`'s `rustfs-bucket-init`
one-shot service — add a line there for a new app's bucket, the same way
`postgres/init/10-app-databases.sh` provisions a role/db per app.

**Bring `rustfs/` up first** (or at least once) before any of the above —
the `hq-rustfs` network has to exist for them to join it.

## Multica

`multica/` is Multica's self-hosted server — `multica-backend` (Go API +
WebSocket) and `multica-frontend` (Next.js web UI), each with its own
Coolify domain (`SERVICE_FQDN_MULTICA_BACKEND_8080` /
`SERVICE_FQDN_MULTICA_FRONTEND_3000`). It joins `hq-postgres` (role/db
"multica", role name configurable via `MULTICA_DB_USER`, same
configurable-role-name pattern as `OPENPROJECT_DB_USER`) — bring `postgres/`
up first. It does not use `hq-rustfs`: without S3 configured, uploads land
in its own `multica-backend-uploads` volume instead, matching upstream's
documented fallback. Each team member's AI coding tool (Claude Code, Codex,
etc.) is still driven by a local `multica` CLI + daemon running on that
person's own machine, outside this stack — see upstream's
[SELF_HOSTING.md](https://github.com/multica-ai/multica/blob/main/SELF_HOSTING.md)
for connecting one. The one exception is the Hermes deployment itself:
the `hermes` container runs the Multica daemon itself: a setup script (the
`multica-daemon` entry under `configs:` in `hermes/docker-compose.yml`) installs the CLI, logs in with
`MULTICA_TOKEN`, and registers the daemon as an s6-supervised service next
to the gateway, so it registers that container's `hermes` CLI as a runtime. Set `MULTICA_SERVER_URL`,
`MULTICA_APP_URL`, and `MULTICA_TOKEN` (a `mul_...` personal access token
from Multica's Settings > API Tokens) on the hermes Coolify resource.

`JWT_SECRET` is required (generate with `openssl rand -hex 32`, set once,
never rotate after real users exist). Set `FRONTEND_ORIGIN` to
`multica-frontend`'s own HTTPS domain once Coolify assigns it, and
`NEXT_PUBLIC_API_URL`/`NEXT_PUBLIC_WS_URL` on `multica-frontend` to
`multica-backend`'s HTTPS domain, so the browser can reach the API
directly. Configure `RESEND_API_KEY` or the `SMTP_*` vars for email
verification codes — without either, codes only appear in
`docker compose logs multica-backend`, which is fine for solo testing but
not for a real team. Several optional upstream integrations (Google OAuth,
GitHub App, chat-bot integrations, the server-side LLM assist layer, 2FA/
passkeys, S3/CloudFront, Redis-backed rate limiting) were trimmed from the
compose file entirely rather than left blank — see
`multica/docker-compose.yml`'s header comment for the full list and how to
add any of them back.

## Shared memory across agents

Hindsight stores durable memories in the shared Postgres database. The API
now requires its configured tenant bearer key and is exposed through Coolify
on port 8888; set the service's generated `SERVICE_FQDN_HINDSIGHT_API_8888`
domain in Coolify. Keep `HINDSIGHT_API_TENANT_API_KEY` identical in the
Hindsight and Hermes deployments. Hermes reaches the API internally at
`http://hindsight-api:8888` over `hq-postgres`; the API key is passed through
the Hermes deployment environment, not committed here.

Memory is shared per repository across coding agents (the Hindsight coding
agent integration defaults to `coding-agent::<git-repository>`), rather than
mixing unrelated repositories into one bank. For Hermes, after the Hindsight
stack is deployed, open a shell in the Hermes container and run
`hermes plugins install hindsight`, then `hermes memory setup` and select
Hindsight with Local External. Ensure `$HERMES_HOME/hindsight/config.json`
contains these non-secret settings (the API URL/key are injected by Compose):

```json
{
  "mode": "local_external",
  "api_url": "http://hindsight-api:8888",
  "bank_id_template": "coding-agent::{project}",
  "retain_source": "hermes"
}
```

The template makes Hermes use the same bank as other coding agents while
working in that repository. Outside a repository Hermes uses its fallback
bank. Restart/redeploy the Hermes gateway after setup and confirm with
`hermes memory status`.

On the host where Claude Code, Codex CLI, or another supported coding agent
runs, install Hindsight's native hooks/MCP integration for detected clients:

```sh
npx @vectorize-io/hindsight-coding-agents install all --server self-hosted --api-url https://<hindsight-coolify-domain>
```

Configure the API token locally as `HINDSIGHT_API_TOKEN` or in
`~/.hindsight/coding-agent.json` (`apiToken`); never put it in this repo or in
shell history. The integration's default bank naming is harness-neutral, so
Claude Code and Codex share memory for the same repository. Confirm it has
written memories with `npx @vectorize-io/hindsight-coding-agents stats`.

## Hermes Webapp

`hermes/docker-compose.yml` runs a `hermes-init` one-shot service
before `hermes` starts (`depends_on: condition: service_completed_successfully`).
It sets `webapp.enabled`/`host`/`port` in `config.yaml` on the shared volume,
inline in the compose file — there's no env var for these keys (and a known bug
with `${VAR}`-expanded ports — NousResearch/hermes-agent#160418 — rules out
writing them as YAML interpolation anyway), so this runs on every deploy
instead, idempotently, rather than needing a manual `docker exec` each time
the volume is fresh (e.g. after deleting and redeploying the container).

Set `HERMES_WEBAPP_PUBLIC_URL` in Coolify to the HTTPS domain routed to
port 9120 — the init script applies it to `webapp.public_url` if non-empty.
Set `HERMES_DASHBOARD_OAUTH_CLIENT_ID` too (create one at
portal.nousresearch.com/local-dashboards, format `agent:{instance_id}`) so
Nous Portal OAuth is the Webapp's sign-in provider — no `HERMES_DASHBOARD_
BASIC_AUTH_*` vars are set, so the password provider never activates.

## Private tailnet access for Hermes

`hermes/docker-compose.yml` also runs a `tailscale` sidecar sharing the
`hermes` service's network namespace (`network_mode: service:hermes`).
Because the Webapp is bound to `0.0.0.0:9120` inside that namespace, it's
immediately reachable at this node's tailnet address — no `tailscale serve`
proxy config needed, and no Coolify domain/public exposure required for
this path.

Setup:
1. Generate an auth key in the Tailscale admin console (reusable, tagged —
   e.g. `tag:hq`) and set `TS_AUTHKEY` in Coolify. Never commit it.
2. Once the sidecar joins, the node appears in your tailnet as `hermes`
   (MagicDNS: `hermes.<your-tailnet>.ts.net`). Reach the Webapp at
   `http://hermes.<your-tailnet>.ts.net:9120` from any enrolled device.
3. `TS_EXTRA_ARGS: --ssh` is set, so Tailscale SSH works straight into this
   node too (`ssh user@hermes.<your-tailnet>.ts.net`), gated by your
   tailnet's ACLs instead of distributed keys.

To make your own workstations reachable the same way (so Hermes, or you,
can SSH into them by tailnet name): run `tailscale up --ssh` on each one.
No server-side config needed — Tailscale SSH authenticates via tailnet
identity, not keys. Once enabled, address them the same way:
`ssh user@<device-name>.<your-tailnet>.ts.net`.

## Compose conventions

- `expose:`, never `ports:` — the external proxy handles host exposure.
- `${VAR:-default}` for anything safe to default; `${VAR:?message}` for
  anything that must never silently default (secrets, keys).
- Every service gets a `healthcheck:` and `restart: unless-stopped`.
- Named volumes, never bind-mounted host paths (except read-only config
  files like `privatebin/conf.php`).
