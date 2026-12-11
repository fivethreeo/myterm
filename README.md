# MyTerm

MyTerm is a compact SSH terminal for iPhone (iOS 17+).

- Passwords, Ed25519 keys, and saved host profiles.
- Targets 90 columns in portrait on an iPhone SE.
- One scrollable key row, with customizable tmux and Vim shortcuts.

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
| **Buffers** | `next`, `prev`, `first`, `last`, `list` | Vim prefix → `:bnext` → Return |

Four more levels start empty. Set the prefixes in **Keys → Prefixes**: tmux defaults to `C-b`; Vim defaults to `Esc` to return to Normal mode.

Use the **tmux** or **vim** recorder button so a shortcut follows future prefix changes. For tmux, this also adds a brief pause after opening the `:` prompt. Literal chords don't get that pause.

## Clipboard access from the remote terminal

OSC 52 lets remote apps copy UTF-8 text to the iPhone clipboard. Clipboard read requests require **Send Once** approval for the displayed SSH host. Denied requests get no reply. iOS may also ask for paste permission.

To try copying from an SSH shell:

```sh
printf '\033]52;c;%s\a' "$(printf 'Hello from SSH' | base64)"
```

### Automatic copying in tmux and Vim

On the SSH host, add to `~/.tmux.conf`:

```tmux
set -s set-clipboard external
set -g allow-passthrough on
set -g mode-keys vi
```

Reload with `tmux source-file ~/.tmux.conf`. In copy mode (`C-a [` with a `C-a` prefix), press `Space` to start selecting and `Enter` to copy to MyTerm.

Install [vim-oscyank](https://github.com/ojroques/vim-oscyank) on the same host. Add to `~/.vimrc`:

```vim
if !empty($TMUX)
  let g:oscyank_osc52 = "\ePtmux;\e\e]52;c;%s\x07\e\\"
endif

augroup YankToTmux
  autocmd!
  autocmd TextYankPost * if !empty($TMUX) | call system('tmux load-buffer -', @") | endif
  autocmd TextYankPost * call OSCYank(@")
augroup END
```

Vim sends the unnamed register to MyTerm after yanks, deletes, and changes. Inside tmux, it also updates the tmux paste buffer. Only enable passthrough in sessions you trust. Clipboard reads still require approval.

### Custom yank shortcuts

The [vim-tbone](https://github.com/tpope/vim-tbone) mapping sends the selected lines to the tmux paste buffer without using OSC 52:

```vim
let mapleader = " "
xnoremap <Leader>tc :Tyank<CR>
```

In Visual mode, press `Space t c` to run `:Tyank`, or `y` to also copy to the iPhone through the hook above.

For the custom tmux `Ctrl-y` shortcut, add this to `~/.tmux.conf` on the SSH host:

```tmux
bind -n C-y run-shell -b "tmux save-buffer - | DISPLAY=:0 xclip -in -selection clipboard" \; display-message "Copied tmux buffer to clipboard"
```

Reload the tmux config. This shortcut requires `xclip` and access to display `:0` on the SSH host. It copies to that host's X11 clipboard, not to MyTerm.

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
