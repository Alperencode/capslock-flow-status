# capslock-flow-status

Turns the MacBook's Caps Lock light into a status light for the Flow focus timer
(`design.yugen.Flow`).

| Flow | Light |
|---|---|
| Focus session running | On |
| Paused, on a break, not started or closed | Off |

## Install

Requires macOS and the Xcode Command Line Tools.

```bash
./flowled.sh install
```

This builds `~/Applications/FlowLED.app` and starts it at every login. macOS asks for
two permissions:

- **Input Monitoring**, needed to reach the keyboard's light. The only key it
  listens for is Caps Lock.
- **Automation**, needed to ask Flow for its timer state.

After a code change, macOS asks for them again, because the app is signed ad hoc.

To remove it, run `./flowled.sh uninstall`.

## How it works

`main.swift` reads Flow's timer through its AppleScript commands and writes the Caps Lock LED
through IOKit's HID API. Flow sends no event when its timer changes, so it has to be asked:

- every 2 seconds while the Mac is in use
- every 10 seconds without keyboard or mouse input, and when the current session is due to end
- never while Flow is closed; its launch arrives as a macOS event

The Caps Lock key keeps working, but the light no longer shows whether it is on. Quitting the
app gives the light back.

Options: `--work-only` keeps the light off during breaks (the installed app uses it), and
`--test` blinks the light three times.

Only problems are logged, to the macOS system log:

```bash
log show --last 1h --predicate 'subsystem == "local.flowled"'
```
