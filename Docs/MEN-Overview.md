# How MEN works

**Mesh Encrypted Network (MEN)** routes selected TACTIX Meridian traffic on Mac through a paired gateway. In the Sydney1 setup, **Browser, Dot, Agents and Services** each use a separate encrypted connection through the Raspberry Pi. Websites see Sydney1’s public IP.

[![Four parallel lanes from Meridian through the Pi to Sydney1. HTTPS continues to the website.](MEN-Route.svg)](MEN-Route.svg)

## Follow one HTTPS request

1. **Meridian** checks the request against Shields. If allowed, the Rust helper opens a stream on the Browser lane. The Mac and Sydney1 authenticate each other using that lane’s keys.
2. **The Pi** forwards encrypted packets both ways. It sees timing and volume. The destination hostname stays inside the tunnel.
3. **Sydney1** sees the home IP and hostname. It resolves the name, checks for public addresses and connects to the site. HTTPS protects page contents all the way to the site. Plain HTTP is readable from Sydney1 onward.

The Dot lane carries the hosted browser’s stream to your Mac. The hosted browser makes its own connections to websites. Other Mac apps keep their usual routes.

## If the route drops

If either hop fails, affected requests stop while the helper reconnects. There’s no direct fallback.

**Settings → Status** checks reachability to Sydney1 even with MEN off. It stops before contacting a website. Redis and PostgreSQL checks run separately on the Pi.

[Settings and coverage](MEN.md#use) · [Transport details](MEN.md#design) · [Pinned relay setup](MEN-Oracle.md#pin-the-exit-through-a-lan-relay)
