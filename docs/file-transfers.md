# Transfer files with MyTerm

Install the current MyTerm build from [SideStore](sidestore.md) and make sure
your SSH server supports SFTP. You can transfer one file at a time in either
direction.

## Send a file from iPhone to the SSH host

1. Open MyTerm after installing the update. Save an SSH host and connect to
   verify its host key if you haven't already.
2. In **Files**, share a file and choose **MyTerm**. If it isn't in the row of
   apps, tap **More**. No Shortcut is needed.
3. Confirm the saved host, enter your SSH password or saved-key passphrase if
   needed, and tap **Upload**. Keep the share sheet open until it reports
   success.

If you sideload, keep the MyTerm Share extension enabled and allow its App
Group when signing. MyTerm only makes credentials available to the extension
through the iOS Keychain; passwords and passphrases aren't saved.

The default destination is `~/Uploads` on the remote account, not on the
iPhone. You can enter a different subfolder, such as `Uploads/Receipts`.
MyTerm creates missing folders and never overwrites an existing file. After
an interrupted transfer, you can remove a leftover hidden `.myterm-*.part`
file once the upload has stopped.

## Send a file from the SSH host to iPhone

On the SSH host, install [`myterm-send`](../scripts/myterm-send) from a MyTerm
checkout. The command needs Python 3:

```sh
install -Dm755 scripts/myterm-send "$HOME/.local/bin/myterm-send"
```

In the MyTerm session, run the command from the directory containing the file:

```sh
~/.local/bin/myterm-send -- "report.pdf"
```

MyTerm shows the remote host and path. Tap **Download**, then
**Share or Save to Files**. Only the request goes through the terminal; MyTerm
downloads the bytes over SFTP on the same SSH connection. Run the command on
the host MyTerm connected to directly, not inside a second SSH hop.

### With tmux and Copilot

Use tmux 3.3 or later. In the pane visible in MyTerm, run:

```sh
tmux set-option -p allow-passthrough on
```

Only enable passthrough in a pane you trust. When Copilot is running in that
pane on the SSH host, ask it to run the same `myterm-send` command from the
directory containing the file. No pane ID or absolute file path is needed.
Even if the command's output is captured, the script uses `TMUX_PANE` to deliver
the request to the visible terminal without typing into the shell. You still
have to approve the download on the iPhone.

If no prompt appears, make sure the pane is visible in the foreground MyTerm
session and no dialog is already open. If the command can't find the file,
check the working directory where Copilot ran it.
