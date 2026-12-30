# App security contract

Slipway manages the server, firewall, TLS, shared Postgres, deploys and backups. Each app still owns the security of its own container, routes and forms.

Nothing in this kit has run on real accounts yet. Verify each item below in your own app tests and on a live server.

## Run as a non-root user

Set a non-root `USER` in your Dockerfile. Use a named user such as `USER node` or a numeric ID such as `USER 1000:1000`. Never leave `USER` empty, and never run as `0` or `root`.

1. Create an unprivileged user and group during the image build.
2. Give that user ownership of only the folders the app must write to, such as `/tmp`.
3. Switch to that user with `USER` before the `CMD` or `ENTRYPOINT` line.
4. Make sure the app needs no Linux capabilities and no privilege escalation (`no-new-privileges`).

Slipway's deploy workflow does not block root app images today. Each service repo must enforce a non-root `USER` itself.

## Enforce per-route rate limits

Slipway's Cloudflare module creates one zone-wide flood limit. By default it allows 300 requests per 10 seconds per IP per Cloudflare edge data center.

That edge rule does not stop password spraying, credential stuffing or abuse of slow routes. Because Slipway does not verify Authenticated Origin Pulls at the origin, traffic through another Cloudflare zone can also bypass your zone's edge rule.

Each app must enforce its own rate limits:

1. Limit login, signup, password reset, token and expensive write routes by both visitor IP and account identifier.
2. Return HTTP `429` with a `Retry-After` header when a client hits a limit.
3. Read the visitor IP from the `CF-Connecting-IP` header. `templates/service/config/deploy.yml` sets `proxy.forward_headers: true` so `kamal-proxy` passes it through.
4. Never trust a raw `X-Forwarded-For` header alone when Cloudflare sits in front of the app.

## Use Turnstile inside the app, never on health routes

Put Cloudflare Turnstile inside your app for public forms, login, signup and other abuse-prone routes. Render the browser widget in your UI and verify the Turnstile token on your server against Cloudflare's `siteverify` API.

WARNING: Never place a Cloudflare challenge on `/up` or `/version.json`. Never turn on Cloudflare Free Bot Fight Mode.

1. Keep `GET /up` and `GET /version.json` free of bot challenges and login walls. Both `deploy.yml` and `rollback.yml` poll both paths over the public URL with `curl` and require HTTP `200`. UptimeRobot also polls `/up`.
2. Leave Cloudflare Free **Bot Fight Mode** turned off. On the Cloudflare Free plan, WAF rules cannot skip Bot Fight Mode. It can block deploy checks and uptime probes.
3. Exclude `/up` and `/version.json` from any custom Cloudflare challenge rule you add by hand.

## Keep admin interfaces private

Do not expose an admin panel, debug UI or internal metrics endpoint on your public `proxy.host` without strong authentication. When an admin interface is for operators only, keep it off the public internet.

The default tailnet policy gives admins TCP 22 on app servers only (`infra/modules/tailnet/main.tf`). Its TCP 443 grant is for the self-hosted Infisical server only. So the default policy does not allow tailnet HTTPS access to an app server.

WARNING: Never run `tailscale funnel` for an admin interface. Funnel publishes the port to the public internet.

1. Change the tailnet policy in `infra/modules/tailnet/main.tf` first, with owner review. Add an admin-only grant for the tailnet HTTPS listener port (TCP 443 by default) on that server, plus matching policy `tests` that deny app CI tags and `tag:agent`. Apply that change before publishing the UI.
2. Serve the admin interface on a separate internal port inside the container, not on the public `app_port`.
3. Bind any published admin or accessory port to loopback only (`127.0.0.1:<local-port>:<container-port>`), never to `0.0.0.0` or a bare port number. Keep this local target port apart from the tailnet HTTPS listener port (TCP 443 by default).
4. Proxy the local loopback port to the tailnet HTTPS listener with `tailscale serve`, using the same pattern as [self-hosted-infisical.md](self-hosted-infisical.md).

   ```sh
   ssh root@<server> tailscale serve --bg <local-port>
   ssh root@<server> tailscale serve status
   ```

5. Check `tailscale serve status` right after. Confirm that it serves on the tailnet HTTPS listener and that `Funnel` is off.

## Respect the deploy and database contract

Each app must also meet the runtime rules in [add-an-app.md](add-an-app.md) and [design.md](design.md):

1. Serve `GET /up` with HTTP `200` only after the schema is current and Postgres answers. Check no cache and no third-party API in `/up`.
2. Serve `GET /version.json` with HTTP `200` and `{"sha": "<full-commit-sha>"}`. Accept `ARG GIT_SHA` in the Dockerfile.
3. Run schema migrations through the separate `migrate_command` in `.kamal/hooks/pre-deploy` as `<db>_owner`. Never run DDL when starting on the server, because `<db>_app` has no DDL rights.
4. Keep durable data in Postgres or external object storage. Slipway backs up only the Postgres database on `platform-db`, not Docker volumes or container files.
5. Stay within the default `statement_timeout` of 60 seconds and `idle_in_transaction_session_timeout` of 5 minutes on `<db>_app`, or pass explicit flags to `scripts/app-database.sh`.
