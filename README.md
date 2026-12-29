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

- **Input Monitoring**, needed to reach the keyboard's light. Key presses are not read.
- **Automation**, needed to ask Flow for its timer state.

After a code change, macOS may ask for them again, because the app is signed ad hoc.

To remove it, run `./flowled.sh uninstall`.

## How it works

Every 2 seconds, `main.swift` asks Flow for its state through Flow's AppleScript commands
and writes the Caps Lock LED through IOKit's HID API. The Caps Lock key keeps working, but
the light no longer shows whether it is on. Quitting the app gives the light back.

Options: `--work-only` keeps the light off during breaks (the installed app uses it), and
`--test` blinks the light three times.

State changes are logged to `~/Library/Logs/FlowLED.log`.
