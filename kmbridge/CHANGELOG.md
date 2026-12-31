# Changelog

Released versions of KMBridge, newest first.

## 2.1.0 — 2027-01-01

### Added

- RGB lights can now dim, set colour temperature and pick a colour, with more wiring options.
- Cloud service vouchers are new; the System page can show and renew AI, remote access and cloud recognition subscriptions.
- KNX can connect to interfaces with IP Secure enabled, and remote ETS can use the same secure connection.
- KNX Data Secure can send and receive group-address telegrams that are encrypted. This is a licensed feature; the secure tunnel itself needs no license.
- KNX connection settings can search the local network for interfaces, pick a tunnel, test the connection, and show stability over the last day.
- Automations can run once at a chosen time, then delete themselves.
- Internet access can be turned on while creating the admin account.
- ETS import now recognises devices in the cloud and supports direct import with rule-based recognition.
- Thermostats now work. Device details can control lights, curtains, air conditioners and fans.
- A new Project page can export a handover report and a layout template. Both need the integrator-tools license.
- Bus diagnostics can export the raw bytes a device answered, for support to inspect.
- The web interface is now available in German.

### Improved

- The KNX page and the telegrams page make connection health and encrypted telegrams easier to see.
- Saving an automation rule now checks that trigger and comparison values match the device property type.
- One-off notices such as a crash or a rolled-back update can be dismissed.
- When a module is off, the page shows an overview and lets you enable it in place.
- ETS import recognition can be cancelled and retried, and excluded devices can be restored.
- Imports now split air conditioners and thermostats more clearly. After a mode or wiring change, Matter and HomeKit keep the same accessory.
- The device editor is grouped into basic info, ecosystems, KNX bindings and advanced parameters.
- Importing colour lights from Home Assistant now recognises more colour wiring.
- The Devices page can create a device with Agents.

### Fixed

- Tunable white lights with no range set now run at 2700–6500 K.
- Air conditioner and thermostat setpoints are rounded to the configured step before they are sent.
- TCP tunnel connections to some KNX/IP interfaces no longer drop and reconnect repeatedly.
- Creating an automation from a template no longer clears the template after a device is chosen.
- Exclude, confirm and merge on the ETS import result page now decide which devices are imported.
- A bridge started from a container can roll back a failed update, and installing an older version now takes effect.
- Append-importing a backup now points rules at the devices imported with them, instead of another device with the same number.
- Matter controllers show the bridge's actual firmware version. Mixed colours set by chromaticity no longer drift.
- Toasts now appear top-centre. Successful switch actions no longer show a toast that covers the controls.

### Heads-up

- Backups do not include KNX secure-tunnel or Data Secure keys. After a restore or a move to another device, import the keyring again on the KNX page.
- ETS import no longer uses the AI model configured on the Agents page. Recognition runs in the cloud; the AI review needs a cloud-recognition subscription.
- Thermostats created before this version run as heating-only after the upgrade. To change the wiring, open the thermostat and save it once. Old backups that contain thermostats cannot be restored as a whole.
- Curtains wired with only up, down and stop no longer accept a target position. Use open or close.
- RGB lights on HomeKit no longer offer colour temperature. The web UI, automations, Agents and Matter can still set it.

## 2.0.50 — 2026-11-04

### Heads-up

- Changes up to and including this release were not tracked here; entries start with the next release.
