# MyTerm

A compact native SSH terminal for iPhone, designed for small screens. MyTerm runs on iOS 17 or newer.

- **SSH:** Passwords, OpenSSH Ed25519 keys, host fingerprint verification, and saved host profiles. Reuse a saved key across several hosts or select a different key for each.
- **Small screens:** Targets 90 columns in portrait on an iPhone SE. Eight key slots share a single scrollable accessory row; the level chooser and combo preview overlay the terminal rather than resizing it.
- **Shortcuts:** Record and name key combos, add literal text, reorder keys and levels, and use built-in tmux and Vim presets.

**Install:** Download an unsigned IPA from [GitHub Actions](https://github.com/fivethreeo/myterm/actions/workflows/build-ios.yml), then follow the [SideStore guide](docs/sidestore.md). It also covers publishing a source and serving it with Python.

## Connecting and managing keys

Enter the host, username, and port, then use a password or import an OpenSSH Ed25519 **private** key from Files. Tap **Save host** to keep a named profile. Each profile can select a different saved key or reuse the same one. Importing a key is temporary unless you tap **Save imported key to Keychain**; passphrase-protected keys are supported. MyTerm does not save passwords or passphrases. Verify the server's SHA-256 host fingerprint on first connection. If a subsequent key differs, MyTerm blocks the connection; only use **Forget trusted host key** after confirming a legitimate rotation.

While connected to a trusted server, scroll to the session controls and tap **Add public key** to authorize the key used for the connection. For a first password login, select the saved key you intend to use for that host before connecting. **Generate SSH key** creates a fresh key through the authenticated connection, removes the temporary files on the server, and saves the key in this iPhone’s Keychain for reuse. Neither action updates `~/.ssh/authorized_keys` until you tap **Authorize**. Leave the original login method available until you verify that **Saved key** works on reconnect. Forgetting a shared key removes it from the iPhone for every profile, not from any server.

When generating a key, leave the passphrase fields blank for Keychain protection alone, or set and confirm a passphrase for an additional layer of encryption. MyTerm applies it on the iPhone, never sends it to the server, and asks for it when you use that key to log in. Saving an encrypted key imported from Files preserves passphrase protection.

Use **Export public key** in the connection form for a selected saved key, or in the terminal for the connection key. It opens the iOS share sheet with only the OpenSSH public key, never the private key or passphrase.

## Small screens and the key bar

The first level starts with:

`Ctrl-A` · `:` · `tab` · `drag arrows` · `home` · `end` · `ctrl` · `alt`

Swipe sideways on the row outside the arrow pad to reach more keys. Drag the arrow pad out from center for one step. Hold in that direction for one step every quarter second after a half-second pause, or return to center or lift your finger for another immediate step. Tap a modifier to apply it to the next key, or double-tap to lock it. Tap a locked modifier to turn it off.

Swipe up on the key row outside the arrow pad to open the left-aligned level chooser above it. The chooser lists only levels with keys. Tap a level to switch, or tap outside the chooser on the terminal to dismiss it.

The terminal has no top bar. Scroll to the end of level 1 for session controls, including **Customize keys**, **Generate SSH key**, **Add public key**, **Export public key**, **Hide keyboard**, and **Disconnect**. If level 1 has no keys, these controls are also available on the first level that has keys. Tap the terminal to show the keyboard again.

Double-tap the arrow pad to make swipes on the terminal send arrow keys instead of scrolling. Each step gives a light haptic tick, and the pad turns yellow while locked. Double-tap the pad again to restore normal scrolling.

## Recording shortcuts

In **Keys**, name a level or add, edit, and delete any key. Use **Button name (optional)** to label a key or combo. The editor records presses in order. With the iPhone keyboard, tap **Ctrl**, **Alt**, or **Shift** before typing the next key. With an external keyboard, press the chord directly. Record Ctrl+Alt+C as one press, or Ctrl+A then C as two.

Use **Clear combo** to re-record just the button you are editing, without deleting it. To change the order, tap **Reorder** for keys or **Reorder levels** for levels, drag the handles, then tap **Done** to save.

Use **Type text** beside the recorder to add a string as one step. For example, record Ctrl+A, tap **Type text**, enter `:next`, then tap **Add**. Add the Return key (`↵`) separately if you want the shortcut to submit the command.

When you tap a combo, its sequence appears in the upper-left corner of the terminal for five seconds without resizing the terminal.

Enable **Return to first level after tap** on a key or combo to switch back to level 1 after sending it, even if level 1 has no keys. The option is off by default.

## tmux windows and Vim buffers

| Level | Preset buttons | Example |
| --- | --- | --- |
| **Windows** | `next`, `prev`, `last`, `list`, `new` | tmux prefix → `:next` → Return |
| **Buffers** | `next`, `prev`, `first`, `last`, `list` | Vim prefix → `:bnext` → Return |

There are four additional empty levels. Tap **tmux** or **vim** in the recorder to add a prefix step to any combo. In **Keys → Prefixes**, record one key or chord to change either prefix. The defaults are `C-b` for tmux and `Esc` for Vim. If your tmux uses `C-a`, record Ctrl+A as its prefix. Saved prefix steps use the current setting; literal Ctrl+A or Ctrl+B strokes don't change.

For tmux, MyTerm sends the prefix and `:`, waits briefly for the command prompt, then sends the command and Return. Use the **tmux** step, not a literal prefix chord, to get that pause. In Vim, the default `Esc` returns to Normal mode before sending the colon command.

## Building

Open `MyTerm.xcodeproj` in Xcode 26 or newer and run the **MyTerm** scheme on an iOS 17+ simulator. For a signed device build, select your development team under **Signing & Capabilities** and set a unique bundle identifier if needed. The standalone source tools expect the stock bundle identifier from the unsigned build.

To package an unsigned IPA on macOS, or learn how to install an Actions artifact and host a source, see [Building an IPA and using SideStore](docs/sidestore.md).

## Checks

```sh
swiftc MyTerm/KeyLayout.swift Tests/KeyLayoutChecks.swift -o /tmp/myterm-key-checks
/tmp/myterm-key-checks
swiftc MyTerm/RemoteKeyCommands.swift Tests/RemoteKeyChecks.swift -o /tmp/myterm-remote-key-checks
/tmp/myterm-remote-key-checks
swiftc MyTerm/SSHKeyProtection.swift Tests/SSHKeyProtectionChecks.swift -o /tmp/myterm-key-protection-checks
/tmp/myterm-key-protection-checks
python3 -m unittest discover -s Tests -p 'test_*.py'
```

On an iPhone SE simulator, enable the software keyboard and run `stty size` in an SSH shell to check for 90 columns. Hide and show the keyboard to verify that the row count updates. Swipe up to open the chooser and check that the terminal grid does not move, empty levels are omitted, and the arrow pad still sends arrows. Check a level switch and one connection with each authentication method.
