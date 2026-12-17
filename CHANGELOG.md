# Changelog

## 0.1.1 (unreleased)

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
