# KMBridge

Deployment files and install instructions for KMBridge. Documentation in other languages is on the website:
[Chinese](https://kmbridge.net/zh/docs) · [German](https://kmbridge.net/de/docs).

The KMBridge software is proprietary ([LICENSE](LICENSE)). The files in `docker/`, `deploy/` and `scripts/` are MIT
([LICENSE-MIT](LICENSE-MIT)).

## Docker

```sh
curl -fsSLO https://raw.githubusercontent.com/km-bridge/kmbridge/main/deploy/compose.yaml
docker compose up -d
```

Open `http://<host IP>:8080` and create the admin account. Images are published for `linux/amd64`, `linux/arm64`
and `linux/arm/v5`.

- **Host networking is required**: Matter and HomeKit discovery (mDNS), IPv6 and KNX multicast do not pass Docker's NAT.
- **Data** (configuration, license, updates installed from the web UI) lives in the `kmbridge-data` volume.
- **Updates**: install them from the web UI, or pull a newer image. After pulling a newer image the bridge runs the
  newer of the two; a version installed from the web UI keeps running until then, older ones included.
- **Forgot the admin password**: `docker exec -it kmbridge kmbridge --reset-password`, then
  `docker restart kmbridge`.

## Home Assistant

Add this repository in the app store, called the add-on store in older versions ([open in Home Assistant](https://my.home-assistant.io/redirect/supervisor_add_addon_repository/?repository_url=https%3A%2F%2Fgithub.com%2Fkm-bridge%2Fkmbridge), or add
`https://github.com/km-bridge/kmbridge` by hand), install **KMBridge** and select **Open Web UI**. For 64-bit ARM and
x86-64 (`aarch64`, `amd64`); it uses the host's network, and Home Assistant backups include its data and the updates
installed from its web UI.

## Linux and routers

```sh
curl -fsSL https://kmbridge.net/install.sh | sh
```

Without curl: `wget -qO- https://kmbridge.net/install.sh | sh`. Run it as root. The script picks the program for the
processor (x86-64, ARM64, 32-bit ARM), checks it against `SHA256SUMS`, installs it into one directory (`/opt/kmbridge`;
on routers a USB disk) and registers it with the service manager it finds.

- The program is `bin/kmbridge` (online updates replace it), the data is in `configs/`.
- Run the script again to repair the installation; a newer version installed from the web UI is kept.
- `--dry-run` shows what would be done; `--uninstall` removes the program and keeps the data; `--purge` removes both.
  All options: `curl -fsSL https://kmbridge.net/install.sh | sh -s -- --help`.

## Manual download

Binaries for ARMv5, ARM64 and x86-64 Linux are on [kmbridge.net/download](https://kmbridge.net/download), with
`SHA256SUMS` to check them against.

## Documentation, support and security

- Documentation: [kmbridge.net/docs](https://kmbridge.net/docs)
- Release notes: [kmbridge.net/docs/reference/changelog](https://kmbridge.net/docs/reference/changelog)
- Support: [support@kmbridge.net](mailto:support@kmbridge.net) · [kmbridge.net/contact](https://kmbridge.net/contact)
- Vulnerabilities: [SECURITY.md](SECURITY.md)
