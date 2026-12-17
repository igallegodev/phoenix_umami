# Changelog

## 0.1.2 (2026-12-17)

- The visitor's IP is now also sent in the payload's `ip` field, which
  Umami (2.11 and later) uses before any header. Before, a reverse proxy in
  front of Umami (e.g. nginx setting `X-Real-IP`) made every visitor appear
  to come from the app server. An `ip` sent by the browser is overwritten.

## 0.1.1 (2026-12-17)

- New `:client_ip_header` option: the request header that holds the
  visitor's real IP (e.g. `"cf-connecting-ip"` behind Cloudflare). The
  proxy sends that address to Umami instead of `conn.remote_ip`, falling
  back to `conn.remote_ip` when the header is missing or invalid.

## 0.1.0 (2026-12-17)

First release.

- `PhoenixUmami`: runtime configuration, the cached tracker script and
  page-view forwarding, plus `event_attrs/2` for Umami events.
- `PhoenixUmami.Proxy`: a Plug that serves the tracker script and the
  page-view endpoint from your own site.
- `PhoenixUmami.Components.script/1`: the tracker's `<script>` tag.
