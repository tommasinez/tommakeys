# tommakeys

Headless macOS agent (Apple Silicon) that makes the volume, mute and brightness keys
control an external monitor over DDC/CI. No window, no menu bar icon.

- Volume and mute go to the monitor only while it is the sound output.
- Brightness goes to the monitor only while the pointer is on it.
- Each press moves by one of 16 segments, like macOS; hold Shift+Option for a quarter of a segment.
- On macOS 27 the system's own popup shows the new level, and you can drag its bar with the mouse.
  On other versions the classic macOS indicator appears instead.

## Install

```bash
brew tap tommasinez/tommakeys https://github.com/tommasinez/tommakeys
brew install tommasinez/tommakeys/tommakeys
brew services start tommakeys
```

Then allow `tommakeys` in System Settings > Privacy & Security > Accessibility.
macOS may ask for this permission again after an upgrade.

The log is in `$(brew --prefix)/var/log/tommakeys.log`.

## Privacy

The Accessibility permission lets the agent see key presses. It only acts on the
volume, mute and brightness keys, and it stores and sends nothing.

## Limitations

- It uses private macOS APIs, so a macOS update can break it.
- The monitor must support DDC/CI, and the cable, dock or adapter must pass it through.
- With several external monitors it controls only the first one it finds.

## Check the connection

`tommakeys --selftest` simulates the keys, prints the monitor's values and restores them.

## License

MIT
