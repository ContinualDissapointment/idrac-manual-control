# idrac-manual-control
Built for my proxmox dell system, this script attempts to undo the traditional idrac settings, until necessary temp threshholds are reached, and fights back against iDRAC overriding
your settings when non-Dell PCIe cards (e.g. LSI HBAs) are detected.

- `ipmitool` — install with `apt install ipmitool`
- Root access on the host

## Usage

### One-shot (apply fan speed once and show current RPMs)
```bash
sudo bash dell-fan-control.sh
```

### Install as a persistent systemd service (recommended)
```bash
sudo bash dell-fan-control.sh --install
```
This copies the script to `/usr/local/sbin/`, creates a systemd unit, and
starts it immediately. The daemon re-applies your target speed every 60 seconds
so iDRAC can't quietly steal control back.

### Other commands
```bash
sudo bash dell-fan-control.sh --status   # show current fan RPMs
sudo bash dell-fan-control.sh --auto     # restore iDRAC automatic control
```

## Configuration

Edit the variables at the top of the script (or in the systemd unit file at
`/etc/systemd/system/dell-fan-control.service`):

| Variable | Default | Description |
|---|---|---|
| `FAN_SPEED` | `20` | Target fan speed as a percentage (1–100) |
| `CHECK_INTERVAL` | `60` | Seconds between re-apply checks |
| `TEMP_LIMIT` | `65` | °C inlet temp above which iDRAC auto control is restored |

After changing the service config, apply with:
```bash
systemctl restart dell-fan-control
```

## Notes

- On service stop (shutdown/reboot), iDRAC auto control is automatically
  restored so the server doesn't stay locked at a fixed speed with no OS running.
- The daemon monitors inlet temperature and hands back to iDRAC if it exceeds
  `TEMP_LIMIT`, resuming manual control once the temp drops.
- Non-Dell PCIe cards are the most common cause of iDRAC snapping fans back to
  full speed — this script exists specifically to counter that.
