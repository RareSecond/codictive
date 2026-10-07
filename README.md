# codictive infra

The single VPS that hosts my personal apps — either permanently, or as a first
home before something grows into infrastructure of its own.

Everything about the box is declared here and applied with Ansible. The host is
disposable: if it burns down, provision a new VPS at any provider, point
`inventory/hosts.yml` at it, run `make converge`, and re-run each app's deploy
workflow.

Today it serves **static sites**. The `codictive_edge` Docker network and the
compose stack under `/srv/stack` are the seams where containerised apps will
attach later.

## How it fits together

```
sites.yml ──► Ansible ──► Caddyfile on the VPS ──► TLS + routing + file serving
                  │
                  └──► /srv/sites/<site>/  ◄── rsync from each app's CI
                            releases/<run>-<sha>/   the uploaded files
                            current -> releases/…   the live one
```

Two independent halves, which is the point:

- **This repo owns the host.** Which sites exist, what domains they answer to,
  TLS, headers, caching, firewall. Changing any of it is an Ansible run.
- **Each app's CI owns its own bytes.** A deploy uploads a new release directory
  and flips a symlink. It never touches proxy config and needs no root.

A release is a whole directory, and going live is a single `rename()`. So a
deploy is atomic — nobody is served a half-uploaded site — and rolling back is
just pointing the symlink at the previous directory.

## Prerequisites

- A VPS running Debian 12+ or Ubuntu 22.04+, with root SSH access. Nothing else
  needs doing to it by hand.
- Ansible 2.15+ locally (`brew install ansible`). No Galaxy collections — only
  builtin modules are used.
- DNS A/AAAA records pointing at the VPS **before** you add a site, since Caddy
  requests a certificate as soon as it sees the hostname.

## First-time setup

1. **Point the inventory at the box** — set `ansible_host` in
   `inventory/hosts.yml`.

2. **Add your SSH key** to `admin_ssh_keys` in
   `inventory/group_vars/all.yml`. The playbook disables password
   authentication, so this is what keeps you able to log in.

3. **Create a deploy keypair** for CI and add the public half to
   `deploy_ssh_keys`:

   ```sh
   ssh-keygen -t ed25519 -f ~/.ssh/codictive-deploy -C github-actions -N ''
   ```

4. **Converge**:

   ```sh
   make ping      # confirm SSH works
   make converge
   ```

   Run `make check` only against a host that has already converged once. On a
   fresh box it reports cascading false failures, because check mode doesn't
   create anything: `apt` can't find `docker-ce` before the repository exists,
   and `copy` can't write into directories that were never made. It's a
   drift-detection tool, not a preflight.

5. **Store the GitHub secrets.** Set them once at the organisation or account
   level and every app repo can use `secrets: inherit`:

   | Secret            | Value                                             |
   | ----------------- | ------------------------------------------------- |
   | `SSH_HOST`        | The VPS address                                   |
   | `SSH_KEY`         | Contents of `~/.ssh/codictive-deploy` (private)   |
   | `SSH_KNOWN_HOSTS` | Output of `ssh-keyscan -t ed25519 <host>`         |

   `SSH_KNOWN_HOSTS` is required rather than trust-on-first-use: a deploy
   should fail loudly if the host key ever changes.

## Adding a static site

Point DNS at the VPS, then add an entry to `sites.yml`:

```yaml
static_sites:
  - name: blog
    domains:
      - blog.example.com
    redirects:
      - www.blog.example.com
    spa: false
```

```sh
make sites
```

That creates `/srv/sites/blog`, serves a placeholder page, and gets a
certificate. Then in the app's repo:

```yaml
# .github/workflows/deploy.yml
name: Deploy
on:
  push:
    branches: [main]

jobs:
  deploy:
    uses: codictive/infra/.github/workflows/deploy-static.yml@main
    with:
      site: blog
      build_command: npm run build
      dist: dist
    secrets: inherit
```

Push to `main` and it's live. A site with no build step just omits
`build_command` and sets `dist` to whatever directory holds the files.

### Site options

| Key         | Default  | Meaning                                                       |
| ----------- | -------- | ------------------------------------------------------------- |
| `name`      | required | Identifier, directory name, and the `site` input for CI       |
| `domains`   | required | Every hostname served from these files                        |
| `redirects` | `[]`     | Hostnames that 301 to the first entry in `domains`            |
| `spa`       | `false`  | Fall back to `/index.html`, which client-side routers need    |
| `headers`   | `{}`     | Extra response headers, as a `name: value` mapping            |

Non-SPA sites serve `/404.html` for unknown paths when that file exists.

## Operating it

Deploys are managed from the box with `site-release`:

```sh
ssh deploy@<host> site-release list blog       # releases, newest first, * = live
ssh deploy@<host> site-release rollback blog   # back to the previous one
```

Rollback is instant — the files are already there. The five most recent
releases are kept (`keep_releases`); older ones are pruned on each deploy.

```sh
make check                       # what would change, without changing it
make sites                       # after editing sites.yml
make proxy                       # re-render the Caddyfile and reload
docker compose -f /srv/stack/docker-compose.yml logs -f caddy
tail -f /srv/caddy/logs/blog.log
```

## Layout

```
inventory/          Which host, and every tunable (paths, image, ACME email)
sites.yml           The registry of what this VPS serves
playbooks/site.yml  The one playbook; roles are selected with --tags
roles/
  common/           Packages, timezone, swap, unattended security upgrades
  hardening/        SSH config, fail2ban, UFW
  docker/           Docker from upstream apt, with log rotation
  deploy_user/      The unprivileged CI user and the site-release helper
  sites/            Per-site directories and placeholder pages
  caddy/            Caddyfile generation and the edge compose stack
.github/workflows/  The reusable deploy workflow app repos call
```

## Things worth knowing

- **Swap is a safety margin, not capacity.** A 2 GB file with `vm.swappiness=10`
  keeps a memory spike from OOM-killing a container, but if you're steadily in
  swap the answer is a bigger droplet. Resizing the file isn't automatic —
  change `swap_size_mb`, then `swapoff /swapfile && rm /swapfile` and converge.
- **Docker bypasses UFW.** A container that publishes a port punches through the
  firewall regardless of UFW rules, because Docker writes its iptables rules
  first. When apps land here, bind them to `127.0.0.1` or leave them unpublished
  on the `codictive_edge` network and route through Caddy.
- **Config is bind-mounted as a directory, never as a single file.** A file
  bind-mount pins an inode, and Ansible's `template` writes via a temp file plus
  a rename — so the container would keep reading the original file forever and
  every `caddy reload` would silently be a no-op on an unchanged config. Hence
  `/srv/caddy/conf` → `/etc/caddy`. The same trap applies to any config file
  mounted into a future app container.
- **The Caddyfile is generated.** Editing it on the host works until the next
  converge overwrites it. Change `sites.yml` or the template instead.
- **A bad site entry can't break the proxy.** The rendered Caddyfile is passed
  through `caddy validate` before it replaces the live one, so the play fails
  and the running config stays up.
- **Certificates live in `/srv/caddy/data`.** Worth backing up — restoring it
  avoids re-issuing every certificate and running into Let's Encrypt rate
  limits when you rebuild the host.
- **CI installs dependencies without a cache.** Fine at this size; if builds
  get slow, that's the first thing to add to the workflow.

## Flitster container application

`proxy_sites` in `sites.yml` now registers reverse-proxied applications alongside
static sites. Flitster joins `codictive_edge` as `flitster:3000`; Caddy forwards all
requests, including server functions, to its Node server.

The `flitster` role installs `/srv/apps/flitster/compose.yml` and the root-only
`/usr/local/sbin/flitster-release` helper. Before applying it, provision a
0400 `phase-service-token` in that app directory, owned by UID/GID 1000. Store
`DATABASE_URL`, optional `DIRECT_URL`, and `LIBRARY_OWNER_ID` in Phase Cloud app
`flitster`, environment `production`. Both containers fetch these at startup. Flitster is intentionally public without proxy authentication. Anyone who can
reach the URL can edit its shared library. Caddy validation mounts the configuration
directory to support imported snippets for other proxy sites.

Apply `ansible-playbook playbooks/site.yml --tags flitster`, upload images using
Flitster's `deploy/publish.sh`, activate them as an administrator, then run
`make proxy`. See Flitster's `deploy/README.md` for the full procedure.

CI can upload compressed Docker images to `/srv/apps/flitster/incoming`, but the
deploy user's permissions remain unchanged: activation requires an administrator.
The release helper runs migrations, waits for HTTP health, and restores the previous
application image if startup fails. Database migrations are not reversed. Release
IDs are recorded in `current` and `previous`; retain those images for rollback.


## Phase and infrastructure deployment

The infrastructure workflow applies this repository's existing Ansible playbook.
It prepares the shared VPS; GAINS application publishing is a separate step.

Install the local dependencies and authenticate to Phase:

```sh
python3 -m venv .venv
. .venv/bin/activate
pip install --no-cache-dir -r requirements.txt
phase auth
```

In Phase, configure app `codictive`, environment `production`, with:

| Secret | Purpose |
| --- | --- |
| `INFRA_SSH_HOST` | VPS address, overriding the inventory host |
| `INFRA_SSH_KEY` | Unencrypted root SSH private key |
| `INFRA_SSH_KNOWN_HOSTS` | Verified OpenSSH known-hosts entry for that address |

Add that key's public half to `admin_ssh_keys`, keeping your personal key too.
The playbook checks this before replacing root's authorized keys. Verify the
server's host-key fingerprint using your provider console or an existing trusted
connection before storing it. Infrastructure credentials are separate from the
unprivileged static-site deploy key.

Local commands fetch these credentials directly from Phase:

```sh
make validate  # Ansible syntax only; no Phase or VPS connection
make ping
make check     # inspect drift on an already-provisioned host
make converge  # apply the existing host configuration
```

Override the Phase context with `PHASE_APP` and `PHASE_ENV` when needed.
The SSH helper uses private temporary files, checks the server identity, masks
Phase-fetched credentials in GitHub logs, and cleans up after Ansible exits.

In GitHub, create the `production` environment and store `PHASE_SERVICE_TOKEN`
there: a read-only token scoped to `codictive/production`. Optional environment
variables are `PHASE_APP` (defaults to `codictive`) and `PHASE_HOST` (for self-hosted
Phase). The workflow checks Ansible syntax on pull requests, converges on pushes
to `main`, and supports manual runs on `main` that default to a drift check.
Production runs are serialized. Its `converge` operation applies all existing
roles; it does not build or upload GAINS.

## What GAINS still needs

GAINS is a Node 24 server with PostgreSQL, Google sign-in and MCP endpoints. It
cannot use the static-site release workflow. The current infrastructure registry
has no GAINS entry, and its existing app role is specific to Flitster.

Before GAINS can be deployed:

- Choose its production domain, point DNS at this VPS, and add its Caddy route.
  Caddy must route all app/auth/MCP/discovery paths and overwrite `X-Real-IP`.
- Add a GAINS runtime on the private `codictive_edge` network, with Node 24,
  its built server and matching Prisma engine, restart supervision and `/health`
  readiness checks. Its current systemd/nginx files are standalone templates;
  this VPS uses Docker and Caddy.
- Configure a Phase app named `gains` with separate development and production
  environments. Required app values are `DATABASE_URL`, `DIRECT_DATABASE_URL`,
  `BETTER_AUTH_SECRET`, `GOOGLE_CLIENT_ID`, `GOOGLE_CLIENT_SECRET`, `APP_ORIGIN`
  and `BETTER_AUTH_URL`. Set production runtime options such as `NODE_ENV`,
  `HOST` and `PORT` as appropriate for the container.
- Wire Phase into GAINS development, migrations and production startup. The
  infrastructure Phase integration above does not inject GAINS's app secrets.
  GAINS's current `npm start` requires a `.env` file; Phase startup should run
  the Node server directly or make that file optional.
- Add GAINS's application workflow to build/publish a release, apply committed
  migrations, start it, check readiness and retain the previous app release.
  Application rollback does not reverse database migrations.
- Configure Google's exact callback at the chosen origin's
  `/api/auth/callback/google`, verify database backup/restore arrangements,
  and connect ChatGPT to the public `/mcp` endpoint.
