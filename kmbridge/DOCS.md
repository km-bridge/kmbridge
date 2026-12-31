# KMBridge

KNX gateway with native Matter and HomeKit, and built-in AI agents. It keeps working without internet; online
features (updates, activation, AI, ETS recognition, remote access) are used only after you turn on internet access
in KMBridge.

## Getting started

1. Start the app and select **Open Web UI** (port 8080 on this host).
2. Create the admin account.
3. Set up the KNX interface and the devices, then pair Matter or HomeKit controllers.

Documentation: <https://kmbridge.net/docs>

## Network

The app uses the host's network: mDNS discovery, IPv6 and KNX multicast do not pass a container network.

- **Web UI**: TCP 8080. Another program already on that port keeps the web UI from starting.
- **Matter**: UDP 5540, or the next free port up to 5549 when another Matter app holds it; controllers follow the
  advertised port.

## Data, backups and updates

- Configuration, the license and updates installed from the web UI are kept in the app's data, which Home
  Assistant backups include.
- **Updates**: install them in the KMBridge web UI (it restarts by itself), or update the app. After an app
  update the newer of the two runs; a version installed from the web UI keeps running until then, older ones
  included.

## Forgotten admin password

From an SSH app that can reach Docker (protection mode off):

```sh
docker exec -it $(docker ps -qf name=kmbridge) kmbridge --reset-password
```

Then restart the app.

## Support

- Release notes: [CHANGELOG.md](CHANGELOG.md) and <https://kmbridge.net/docs/reference/changelog>
- Issues: <https://github.com/km-bridge/kmbridge/issues>
- Technical support: <support@kmbridge.net> · <https://kmbridge.net/contact>
