# MacVitals for Omarchy

A bar widget for the [Omarchy](https://omarchy.org) shell, made for Apple Silicon Macs: CPU load as a sparkline in the bar, and a popup with a live chart, per-core load, memory, swap, disk, temperature and fan speed. The popup can hold each fan at a speed you choose.

The readings work on any machine. Setting the fan speed needs an Apple Silicon Mac.

<img src="preview.png" alt="The MacVitals popup: CPU chart and per-core load, memory, swap, disk, temperature, and each fan held at its own manual speed" width="335">

## Install

```bash
omarchy plugin add https://github.com/Sojiroh/omarchy-macvitals --enable
```

Enabling it puts the widget in the right section of the bar. Move it with `omarchy bar move sojiroh.macvitals --section center`.

## Requirements

- Omarchy 4.6 or newer.
- `btop`, which Omarchy installs, for the middle click and the popup's button.
- Nothing else: the plugin reads `/proc` and `/sys`, runs `df`, and makes no network requests.

The manual fan speed needs more, and only that part does: see [Manual fan speed](#manual-fan-speed).

## Remove

```bash
omarchy plugin remove sojiroh.macvitals
```

That takes the widget off the bar and deletes the plugin's folder. If you installed the udev rule for the manual fan speed, turn the manual speed off first, then remove the rule:

```bash
sudo rm /etc/udev/rules.d/90-macvitals-fan-control.rules
sudo udevadm control --reload
```

The fan targets go back to root-only at the next boot. The plugin keeps one file of its own, `$XDG_RUNTIME_DIR/omarchy-macvitals-fan.json`, which the system clears when you log out.

## Use

| Action | Result |
| --- | --- |
| Hover | Tooltip with CPU and memory use |
| Click | Open or close the popup |
| Middle click | Open `btop` |

In the bar, the widget shows the last eight CPU readings as columns, newest last, and the current load as a percentage. It turns to the warning color at 75% and the urgent color at 90%.

The popup shows:

- Uptime.
- CPU: current load, the last two minutes as a chart, one column per core, and the load average.
- Memory, and swap when the machine has any.
- Disk use of `/`.
- Processor temperature, when a sensor is found.
- Fan speed in RPM, when the fans report one, and the manual fan control described below.

Readings are taken every two seconds. Nothing is read while the bar is hidden, the session is locked, or a fullscreen window covers the bar, unless the popup is open.

## Sensors

- **Temperature** comes from the first thermal zone named for the CPU or SoC (`x86_pkg`, `cpu`, `soc`, `acpitz`), else from a `coretemp`, `k10temp`, `zenpower` or `cpu_thermal` hwmon chip. Without one, the row is hidden.
- **Fans** are every hwmon fan that has `fanN_input`, `fanN_min` and `fanN_max`. Without any, the row is hidden.

## Manual fan speed

This part is for Apple Silicon Macs running a kernel whose `macsmc_hwmon` driver accepts fan targets. It was written and tested against `linux-aurora` 7.4, where the driver treats a target as a lease that expires unless it is written again (`fan_lease_s`, 120 seconds by default).

The controls only appear when the fans belong to `macsmc_hwmon` and every `fanN_target` is writable by your user. Fans of any other driver are shown but never written: a target of 0 means "automatic" only to this driver.

### Setup

The targets are writable by root only. The udev rule in `udev/` gives the `wheel` group write access. The plugin never installs it or asks for root itself; you copy it in by hand:

```bash
sudo cp ~/.config/omarchy/plugins/sojiroh.macvitals/udev/90-macvitals-fan-control.rules /etc/udev/rules.d/
sudo udevadm control --reload
sudo udevadm trigger --subsystem-match=hwmon --action=add
```

Then reload the plugin with `omarchy-shell shell reloadPlugins`, or log in again.

### How it behaves

- **One speed for all fans** is how it starts. Turning the switch on takes over at the speed the fans are already turning; the slider then sets one level for every fan, from each fan's minimum (0%) to its maximum (100%). Turning the switch off hands the fans back to the firmware.
- **A speed per fan**: on a machine with more than one fan, turn off "Same speed for all fans". Each fan then has its own switch and slider, so one can stay automatic while another is held. Turning the option back on gives every fan the fastest of the manual speeds.
- A speed is written when you release the slider.
- The plugin writes the targets of the manual fans again every third of the lease, so a speed holds for as long as the shell runs.
- The speeds are saved in `$XDG_RUNTIME_DIR/omarchy-macvitals-fan.json` and applied again when the widget is rebuilt, so they survive a shell restart or a plugin reload. They last for the login session: after a reboot the firmware is in charge again.
- The kernel ends manual control at suspend. After resume the plugin sets the speeds again within a third of the lease (40 seconds by default).
- If a write fails, the plugin goes back to automatic for every fan and says so under the fan row.

### Safety

The firmware does no thermal management of a fan in manual mode, so a low manual speed under load lets the machine run hotter than it otherwise would. Two things limit that:

- At 95 °C the plugin raises every manual fan to 100%. They stay there until you lower them.
- The kernel driver keeps its own guard temperature and takes the fans over when it is reached.

If the shell stops for good, nothing renews the leases and the kernel returns the fans to the firmware when they expire.

## Translations

The plugin follows the language Omarchy is set to. It ships English, Spanish, Portuguese (Brazil), French, German, Italian, Japanese, Chinese (Simplified) and Korean; any other language shows English. The translations were machine-written and corrections are welcome.

To add a language, copy `i18n/en.json` to `i18n/<code>.json` (the codes are in `$OMARCHY_PATH/default/i18n/locales.json`) and translate the values. A file named for the base language, as `es.json` is, serves every regional code of it.

## License

[MIT](LICENSE)
