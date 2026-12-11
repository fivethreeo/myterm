# Building and sideloading MyTerm

## Install an IPA

1. Set up [SideStore](https://sidestore.io/) on your iPhone using its official instructions.
2. On [MyTerm's GitHub Actions page](https://github.com/fivethreeo/myterm/actions/workflows/build-ios.yml), open a successful **Build iOS sideload app** run. Download **myterm-ios-sidestore-ipa** and unzip the artifact to get `MyTerm.ipa`. Alternatively, build the IPA below.
3. Move the IPA to Files on your iPhone. In SideStore, use **My Apps → +** to select the IPA. SideStore signs the unsigned IPA for your device; a downloaded IPA alone isn't an installed app.

You can also use a compatible edition of AltStore. Follow your sideloader's setup and refresh instructions separately.

## Build the unsigned IPA on macOS

Use Xcode 26 or newer, with its iOS SDK and command-line tools selected. From the repository root:

```sh
sh scripts/build_ipa.sh 1
```

The script builds the Release scheme for iPhone with code signing disabled, packages `Payload/MyTerm.app`, and verifies the zip. The result is `build/MyTerm.ipa`. The argument is the build number; increase it on subsequent releases. GitHub Actions runs the same script using its workflow run number.

## Create and serve a standalone source

Use Python 3.9 or newer. The iPhone must be able to reach the address advertised in the source; don't use `localhost` or `127.0.0.1` for the phone. Replace `192.168.1.50` below with the IPv4 address of the computer serving the files. Put the phone and computer on the same trusted network, and allow inbound TCP port 8000 on that computer.

```sh
python3 scripts/make_sidestore_source.py \
  --ipa build/MyTerm.ipa \
  --store-dir build/sidestore \
  --source-url http://192.168.1.50:8000/source.json

python3 scripts/serve_sidestore_source.py \
  --store-dir build/sidestore \
  --bind 192.168.1.50 \
  --port 8000
```

The first script writes `source.json`, an icon, and a versioned IPA. The second serves them in the foreground; stop it with Ctrl+C. For hosting that survives an SSH disconnect, run the server in a dedicated tmux window. Check the URL with `curl -f http://192.168.1.50:8000/source.json`, and try it in Safari on the iPhone before adding it in **SideStore → Browse → Sources → +**. Paste the full URL including `/source.json`.

The Python server is for a trusted LAN: it has no TLS or authentication and defaults to loopback unless you set `--bind`. If the sideloader rejects plain HTTP, or if you need access outside your LAN, use HTTPS static hosting instead. Generate the catalog with that HTTPS URL and publish the directory's files together. For a new release, rebuild with a higher build number and rerun `make_sidestore_source.py`. If the address changes, regenerate the source with the new URL and add that URL in SideStore.

## Add MyTerm to an existing WebEasy source

If you're already hosting WebEasy, use its existing store directory and catalog rather than the standalone generator:

```sh
python3 scripts/publish_to_webeasy.py \
  --store-dir ../webeasy/dev-host/public/store \
  --ipa build/MyTerm.ipa
```

The script preserves the other apps and publishes the versioned IPA and icon before updating `source.json`. Reapply the entry after a WebEasy publish that regenerates the catalog.
