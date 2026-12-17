# MyTerm

MyTerm is a compact SSH terminal for iPhone (iOS 17+).

- Passwords, Ed25519 keys, and saved host profiles.
- First-class tmux and Vim support, with configurable prefixes and dedicated window and buffer shortcuts.
- Compact key bar with easy-to-edit custom keys and scrollable levels. Targets 90 columns in portrait on iPhone SE.
- A Lock Screen Live Activity shows the current SSH address if Live Activities are enabled. It does not keep SSH running in the background.

**Install:** Build the IPA locally (preferred) or get one from [GitHub Actions](https://github.com/fivethreeo/myterm/actions/workflows/build-ios.yml). See the [SideStore guide](docs/sidestore.md).

## Connecting and managing keys

1. Enter the host, username, and port. Use a password or an OpenSSH Ed25519 private key.
2. Verify the server's SHA-256 fingerprint on first connection. If it changes, verify the rotation before forgetting the old fingerprint.
3. Use **Save host** for a named profile. Profiles can share a saved key or use different keys.

- **Save imported key to Keychain:** Keep a key from Files. Otherwise the import is temporary. An encrypted import keeps its passphrase protection.
- **Generate SSH key:** Create a key on the server, remove its temporary files, and save the key in the iPhone Keychain. An optional passphrase adds encryption on the iPhone and is never sent to the server.
- **Add public key:** Add the connection key to `~/.ssh/authorized_keys` after confirmation. For a first password login, select the intended saved key before connecting.
- **Export public key:** Share the public key for the selected or connected key. No private key or passphrase is shared.

MyTerm doesn't save passwords or passphrases. Test the new key before retiring your old login method. Forgetting a key removes it from the iPhone, not from the server.

## File transfers

[Share a file from iPhone to `~/Uploads`, or use `myterm-send` to save a remote file to Files](docs/file-transfers.md). Both directions use SFTP.

## Small screens and the key bar

The first level starts with:

`Ctrl-A` · `:` · `tab` · `drag arrows` · `home` · `end` · `ctrl` · `alt`

- **Swipe sideways** outside the arrow pad for more keys.
- **Swipe up** outside the arrow pad to choose a non-empty level. The chooser overlays the terminal; tap outside to dismiss it.
- **Drag the arrow pad** for one step. Hold to repeat. Double-tap to toggle arrow swipes on the terminal itself.
- **Tap a modifier** for the next key, double-tap to lock, and tap again to unlock.

There's no top bar. Session controls are at the end of level 1, or the first populated level if level 1 is empty. Tap the terminal to bring back the keyboard.

## Recording shortcuts

Open **Keys** to name, edit, and reorder buttons and levels. Record a hardware chord directly, or tap **Ctrl**, **Alt**, or **Shift** before typing on the phone.

- **Type text** adds a string as one step. Record Return separately to submit it.
- **Clear combo** lets you start over without deleting the button.
- **Return to first level after tap** optionally sends you back to level 1.

A tapped combo appears in the upper-left corner for five seconds. It doesn't resize the terminal.

## tmux windows and Vim buffers

| Level | Preset buttons | Example |
| --- | --- | --- |
| **Windows** | `next`, `prev`, `last`, `list`, `new` | tmux prefix → `:next` → Return |
| **Buffers** | `next`, `prev`, `first`, `last`, `list`, `new`, `saveall` | `new` opens an empty buffer (`:enew`); `saveall` writes all changed buffers (`:wall`). |

Four more levels start empty. Set the prefixes in **Keys → Prefixes**: tmux defaults to `C-b`; Vim defaults to `Esc` to return to Normal mode.

Use the **tmux** or **vim** recorder button so a shortcut follows future prefix changes. For tmux, this also adds a brief pause after opening the `:` prompt. Literal chords don't get that pause.

## Clipboard access from the remote terminal

OSC 52 copies text to the **iPhone clipboard**. The **tmux paste buffer** stays on the SSH host, and the optional `Ctrl-y` binding copies from that buffer to the **host's X11 clipboard**, not to the iPhone.

If a remote app asks to read the iPhone clipboard, MyTerm shows the requesting host. Tap **Send Once** to approve. Denied requests get no reply, and iOS may also ask for paste permission.

To try copying from an SSH shell:

```sh
printf '\033]52;c;%s\a' "$(printf 'Hello from SSH' | base64)"
```

### tmux: copy to the iPhone or the host desktop

On the SSH host, add to `~/.tmux.conf`:

```tmux
set -s set-clipboard on
set -g mode-keys vi
```

Use `on` for trusted sessions: it lets programs in tmux panes write to the clipboard. With `external`, only tmux's own copy mode can do that; Vim yanks and the shell test above won't reach MyTerm from inside tmux.

If you also want `Ctrl-y` to copy the current tmux buffer to the host desktop, add this binding. It requires `xclip` and access to display `:0` on the SSH host:

```tmux
bind -n C-y run-shell -b "tmux save-buffer - | DISPLAY=:0 xclip -in -selection clipboard" \; display-message "Copied tmux buffer to clipboard"
```

Reload with `tmux source-file ~/.tmux.conf`. To copy to the iPhone, open copy mode (`C-a [` with a `C-a` prefix), press `Space` to start selecting, then press `Enter`.

### Vim: copy on yank

Install [vim-oscyank](https://github.com/ojroques/vim-oscyank) on the SSH host and add this to `~/.vimrc`. The hook sends the unnamed register to the iPhone after yanks, deletes, and changes. Inside tmux, it also updates the tmux paste buffer:

```vim
augroup YankToTmux
  autocmd!
  autocmd TextYankPost * if !empty($TMUX) | call system('tmux load-buffer -', @") | endif
  autocmd TextYankPost * call OSCYank(@")
augroup END
```

If you want to copy selected lines **only to tmux**, install [vim-tbone](https://github.com/tpope/vim-tbone) and map `Space t c` in Visual mode:

```vim
let mapleader = " "
xnoremap <Leader>tc :Tyank<CR>
```

## Building

Open `MyTerm.xcodeproj` in Xcode 26+ and run **MyTerm** on an iOS 17+ simulator. To run on a device from Xcode, set your team under **Signing & Capabilities**.

For an unsigned IPA and source hosting, see [Building and sideloading MyTerm](docs/sidestore.md).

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

On an iPhone SE simulator, use `stty size` to check for 90 columns. Verify that hiding the keyboard changes the row count, but opening the level chooser doesn't. Try each authentication method and the arrow pad.
