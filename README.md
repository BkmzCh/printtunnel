# PrintTunnel

Containerized **CUPS + Avahi (mDNS) + OpenVPN sidecar** bridge for reliable remote printing across NAT, CGNAT, and mobile/residential ISP links.

PrintTunnel shares a single OpenVPN network namespace (`network_mode: "service:vpn-client"`) between the VPN tunnel and CUPS, automatically discovers local printers over **mDNS/IPP**, **USB**, and **TCP `9100` (Zebra ZPL / SNMP)**, and keeps the services alive with a built-in watchdog.

> **Companion Gateway Required (`proxy-ovpn`):** `PrintTunnel` is the remote-site half of a two-part system built together with [**proxy-ovpn**](https://github.com/BkmzCh/proxy-ovpn). Running `proxy-ovpn` on a public VPS and `PrintTunnel` on an inexpensive **bare Linux host / SBC (e.g., Orange Pi Zero)** lets you centrally print to **older-revision USB, JetDirect (`:9100`), and Zebra ZPL printers** behind CGNAT, mobile ISPs, or strict office NAT — just generate the client profile & HTTPS BasicAuth route in one command:
> ```bash
> ./admin-ovpn.sh make cups-wh1 -ports 633 -name cups-wh1
> ```
> and drop `cups-wh1.ovpn` into `conf/vpn/client.ovpn` on your Orange Pi Zero / Linux box.

---

## Architecture

```mermaid
flowchart LR
    Remote["Remote App / ERP / Workstation"] -->|"IPP / Socket 9100 via VPN"| Server["OpenVPN Gateway"]
    Server -->|"tun0 encrypted tunnel"| VPN["vpn-client (OpenVPN Sidecar)"]

    subgraph Host["Remote Warehouse / Office Host (Docker)"]
        VPN -. "shared network_mode" .- CUPS["cups_service (CUPS + Avahi + D-Bus)"]
        CUPS -->|"mDNS / IPP"| IPP["Network IPP Printers"]
        CUPS -->|"USB passthrough"| USB["USB Printers"]
        CUPS -->|"TCP 9100 (ZPL / Raw)"| ZPL["Zebra / Legacy Thermal Printers"]
    end
```

---

## Key Features

- **NAT & CGNAT Traversal:** CUPS runs inside the `vpn-client` container network namespace — no inbound port forwarding or public IP required at the remote site.
- **3-Channel Printer Auto-Discovery (`entrypoint.sh`):**
  1. **mDNS / IPP (`avahi-browse _ipp._tcp`):** automatically adds IPP Everywhere queues while skipping printers already configured manually.
  2. **USB (`lpinfo -v`):** registers directly attached USB printers (`/dev/bus/usb`) as raw queues.
  3. **TCP `9100` (`nmap` + probes):** probes open JetDirect ports with Zebra ZPL `~HI` first, falls back to SNMP `sysName` (`.1.3.6.1.2.1.1.5.0`), and names unrecognized devices by IP.
- **Non-Destructive Sync:** checks existing CUPS queues (`lpstat -p`) before adding so custom manual configs and PPDs are preserved across restarts.
- **Avahi mDNS Reflector:** enables reflector between `eth0` and `tun0` for seamless network printer discovery.
- **ZPL Debug Capture:** optional `DEBUG_CAPTURE=true` launches a `socat` listener on port `9100` writing raw ZPL payloads to `/tmp/debug.zpl`.
- **Self-Healing Watchdog:** monitors `cupsd` and `avahi-daemon` every 10 seconds and exits non-zero if either dies so Docker restarts the container cleanly.

---

## Project Layout

```text
.
├── Dockerfile
├── docker-compose.yml
├── entrypoint.sh
├── .env.example
└── conf/
    ├── vpn/           # Place client.ovpn here (gitignored)
    └── cups/
        ├── config/    # Persistent CUPS state (gitignored)
        └── logs/      # CUPS logs (gitignored)
```

---

## Quick Start

> **Tip:** `PrintTunnel` is also bundled as the `clients/printtunnel` Git submodule inside [**BkmzCh/proxy-ovpn**](https://github.com/BkmzCh/proxy-ovpn) (`git clone --recurse-submodules https://github.com/BkmzCh/proxy-ovpn.git`).

1. Clone the repository and create your environment file:
   ```bash
   git clone https://github.com/BkmzCh/printtunnel.git
   cd printtunnel
   cp .env.example .env
   ```
2. Edit `.env` (set a strong `CUPS_ADMIN_PASSWORD` and adjust `CUPS_EXTERNAL_PORT` / `DOMAIN_NAME` if needed).
3. Place your OpenVPN client profile at `conf/vpn/client.ovpn`.
4. Start the stack:
   ```bash
   docker compose up -d --build
   docker compose logs -f cups
   ```
5. Access the CUPS web UI strictly **over your VPN** at `http://<tun0-ip>:<CUPS_EXTERNAL_PORT>`.

---

## Configuration

| Variable | Default | Description |
| :--- | :--- | :--- |
| `CUPS_EXTERNAL_PORT` | `633` | Port CUPS listens on inside the VPN namespace |
| `DOMAIN_NAME` | `cups.local` | CUPS `ServerName` |
| `CUPS_ADMIN_PASSWORD` | `admin` | Admin password env variable passed to the container |
| `DEBUG_CAPTURE` | `false` | When `true`, starts a `socat` raw ZPL sniffer on TCP `9100` -> `/tmp/debug.zpl` |

---

## Security Notice

> **Important:** `entrypoint.sh` configures CUPS with `AuthType None` and `Allow All` to simplify headless VPN-internal printing behind an authenticated gateway (such as Traefik with BasicAuth or strict per-client `nftables` rules). **Never expose this container directly to the public internet or an untrusted LAN.** Restrict access strictly to trusted VPN peers.

Note: the `cups` container runs with `privileged: true` and `/dev/bus/usb` passthrough to support USB label printers and `avahi-daemon`.

---

## License

MIT — see [LICENSE](LICENSE).
